import 'dart:async';
import 'dart:io';

import 'package:duanju_app/app_device.dart';
import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/merged_export.dart';
import 'package:duanju_app/download_collections.dart';
import 'package:duanju_app/download_converter.dart';
import 'package:duanju_app/download_overview.dart';
import 'package:duanju_app/download_ui_signals.dart';
import 'package:duanju_app/media_pipeline.dart';
import 'package:duanju_app/merge_queue.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/downloads/downloads_page.dart';
import 'package:duanju_app/ui/downloads/downloaded_drama_page.dart';
import 'package:duanju_app/ui/widgets/drama_tile.dart';
import 'package:duanju_app/ui/widgets/glass/glass_surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _Repository extends FakeRepository {
  final removed = <String>[];

  @override
  Future<DownloadBatchResult> controlDownloadBatch(
    String command,
    List<String> ids,
  ) async {
    if (command == 'remove') {
      removed.addAll(ids);
      jobs = jobs!.where((job) => !ids.contains(job.id)).toList();
      downloadChanges.value++;
    }
    return DownloadBatchResult(completed: ids);
  }

  @override
  Future<PlaybackPlan?> localPlayback(
    Drama drama,
    Episode episode, {
    bool playback = false,
  }) async => PlaybackPlan(url: '/local/${episode.number}.mp4', local: true);
}

class _Executor implements MediaExecutor {
  final probeErrors = <String, String>{};
  Completer<MediaProbe>? probeGate;
  Completer<void>? cancelGate;
  int cancels = 0;

  @override
  Future<MediaProbe> probe(String file) async {
    if (probeGate case final gate?) return gate.future;
    if (probeErrors[file] case final message?) throw AppFailure(message);
    return MediaProbe({
      'format': {'duration': '12'},
      'streams': [
        {'codec_type': 'video', 'codec_name': 'h264'},
      ],
    });
  }

  @override
  Future<void> run(
    List<String> args, {
    double duration = 0,
    void Function(double)? progress,
  }) async {}

  @override
  Future<void> cancel() async {
    cancels++;
    if (cancelGate case final gate?) await gate.future;
    final gate = probeGate;
    if (gate != null && !gate.isCompleted) {
      gate.completeError(AppFailure('已取消合并'));
    }
  }
}

class _ConversionRepository extends _Repository {
  @override
  Future<DownloadConversion> beginConversion(String id) async =>
      (input: '/work/input.mp4', key: '', output: '/work/output.mp4');

  @override
  Future<void> finishConversion(String id, String result) async {
    jobs = [
      for (final job in jobs!)
        if (job.id == id)
          downloadJob(
            job.drama,
            job.episode.number,
            state: result == 'done' ? 'completed' : 'failed',
          )
        else
          job,
    ];
  }
}

class _DanmakuRepository extends _Repository {
  final cacheCalls = <String>[];
  final pending = Completer<DownloadJob>();
  int cancellations = 0;
  @override
  bool get supportsOfflineDanmaku => true;
  @override
  Future<DownloadJob> cacheDownloadDanmaku(
    DownloadJob job,
    int durationMs, {
    bool automatic = false,
  }) {
    cacheCalls.add(job.id);
    expect(automatic, isFalse);
    expect(durationMs, 12000);
    return pending.future;
  }

  @override
  Future<void> cancelDownloadDanmaku({bool automatic = false}) async {
    cancellations++;
    if (!pending.isCompleted) pending.completeError(AppFailure('已取消'));
  }
}

class _ProgressExecutor extends _Executor {
  void Function(double)? progress;
  final done = Completer<void>();
  @override
  Future<void> run(
    List<String> args, {
    double duration = 0,
    void Function(double)? progress,
  }) {
    this.progress = progress;
    return done.future;
  }

  @override
  Future<void> cancel() async {
    if (!done.isCompleted) done.completeError(AppFailure('取消'));
  }
}

class _TestMergedLibrary extends MergedLibrary {
  _TestMergedLibrary({required super.directory});
  void publishTaskProgress() => notifyListeners();

  // setUp 在真实异步区构造库。让 UI 发起的删除也在这里执行实际文件和索引写入。
  final _ioZone = Zone.current;
  Future<Map<String, String>>? removal;

  @override
  Future<Map<String, String>> remove(Set<String> ids) {
    final result = _ioZone.run(() => super.remove(ids));
    removal = result;
    return result;
  }
}

class _Fixture {
  _Fixture(this.overview, this.converter, this.merges);
  final DownloadOverview overview;
  final DownloadConverter converter;
  final MergeQueue merges;
  bool disposed = false;

  void dispose() {
    if (disposed) return;
    disposed = true;
    merges.dispose();
    converter.dispose();
    overview.dispose();
  }
}

void main() {
  final first = drama('download-a', title: '已下载甲');
  final second = drama('download-b', title: '已下载乙');
  final partial = drama('partial', title: '仍在下载');
  late Directory root;
  late _TestMergedLibrary library;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('downloads-management-');
    library = _TestMergedLibrary(directory: root);
    await library.ensureInitialized();
    debugMergedExportSupported = true;
  });
  tearDown(() async {
    library.dispose();
    await root.delete(recursive: true);
    debugMergedExportSupported = false;
  });

  Finder poster(String id) => find.byWidgetPredicate(
    (widget) => widget is ProgressPoster && widget.drama.id == id,
  );

  // 假仓库没有海报，卡片中心会出现独立的“重试海报”按钮。
  // 打开/选择卡片应点标题，避免把卡片业务回归变成图片重试测试。
  Finder posterTitle(WidgetTester tester, String id) => find.descendant(
    of: poster(id),
    matching: find.text(tester.widget<ProgressPoster>(poster(id)).drama.title),
  );

  // 第一帧挂载路由并启动 ticker；运行中的不定进度条不能用 pumpAndSettle。
  Future<void> pumpTransition(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
  }

  Future<void> closeTaskSheet(WidgetTester tester) async {
    final close = find.widgetWithText(TextButton, '关闭').hitTestable();
    expect(close, findsOneWidget);
    await tester.tap(close);
    await pumpTransition(tester);
    expect(find.byType(BottomSheet), findsNothing);
  }

  Future<void> confirmVideoRemoval(WidgetTester tester) async {
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pump();
    final removal = library.removal;
    expect(removal, isNotNull, reason: '确认后应发起成品库删除');
    expect(await tester.runAsync(() => removal!), isEmpty);
    await tester.pumpAndSettle();
  }

  Future<_Fixture> mount(
    WidgetTester tester,
    _Repository repository, {
    FormFactor form = FormFactor.phone,
    void Function(List<DownloadJob>)? onMerge,
    MediaExecutor? executor,
    Size? size,
    double textScale = 1,
    Drama? detail,
  }) async {
    final media = executor ?? _Executor();
    await tester.binding.setSurfaceSize(
      size ??
          (form == FormFactor.window
              ? const Size(1100, 900)
              : const Size(390, 844)),
    );
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final store = await openStore();
    final overview = DownloadOverview(
      repository,
      store,
      interval: const Duration(hours: 1),
      idleInterval: const Duration(hours: 1),
    );
    final converter = DownloadConverter(repository, overview, executor: media);
    final merges = MergeQueue(
      repository,
      library: library,
      save: (merge, task) async {
        onMerge?.call(task.jobs);
        return 'test-save';
      },
      executor: () => media,
    );
    final fixture = _Fixture(overview, converter, merges);
    addTearDown(fixture.dispose);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: AppScope(
            repository: repository,
            formFactor: form,
            child: child!,
          ),
        ),
        home: detail == null
            ? DownloadsPage(
                store: store,
                downloads: overview,
                converter: converter,
                merges: merges,
              )
            : DownloadedDramaPage(
                danmakuExecutor: media,
                store: store,
                downloads: overview,
                drama: detail,
                merges: merges,
              ),
      ),
    );
    await tester.pumpAndSettle();
    return fixture;
  }

  testWidgets('下载进度20次只构建目标行，离屏归档与详情不构建', (tester) async {
    final repository = _Repository()
      ..jobs = [
        downloadJob(first, 1),
        downloadJob(first, 2, state: 'downloading', progress: .1),
        downloadJob(second, 3, state: 'paused'),
      ];
    final fixture = await mount(tester, repository);
    final counts = <String, int>{};
    debugDownloadBuild = (key) =>
        counts.update(key, (n) => n + 1, ifAbsent: () => 1);
    addTearDown(() => debugDownloadBuild = null);
    for (var i = 1; i <= 20; i++) {
      repository.jobs = [
        downloadJob(first, 1),
        downloadJob(
          first,
          2,
          state: 'downloading',
          progress: i / 25,
          bytes: i * 1024,
        ),
        downloadJob(second, 3, state: 'paused'),
      ];
      await fixture.overview.refresh();
      await tester.pump();
    }
    expect(counts, {'job:${first.id}:2': 20});
    expect(find.text('80%'), findsOneWidget);
    await tester.tap(find.text('已下载 1'));
    await tester.pumpAndSettle();
    counts.clear();
    repository.jobs = [
      downloadJob(first, 1),
      downloadJob(first, 2, state: 'downloading', progress: .85),
      downloadJob(second, 3, state: 'paused'),
    ];
    await fixture.overview.refresh();
    await tester.pump();
    expect(counts, isEmpty);
    await tester.tap(posterTitle(tester, first.id));
    await tester.pumpAndSettle();
    counts.clear();
    repository.jobs = [
      downloadJob(first, 1),
      downloadJob(first, 2, state: 'downloading', progress: .9),
      downloadJob(second, 3, state: 'paused'),
    ];
    await fixture.overview.refresh();
    await tester.pump();
    expect(counts, isEmpty);
    repository.jobs = [
      downloadJob(first, 1),
      downloadJob(first, 2),
      downloadJob(second, 3, state: 'paused'),
    ];
    await fixture.overview.refresh();
    await tester.pumpAndSettle();
    expect(counts['detail:${first.id}'], greaterThan(0));
    expect(find.textContaining('另有 1 集未完成'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    fixture.dispose();
  });

  testWidgets('转换20次只刷新对应行，错误和完成不等待节流', (tester) async {
    final repository = _ConversionRepository()
      ..jobs = [
        downloadJob(first, 1, state: 'paused'),
        downloadJob(second, 2, state: 'paused'),
      ];
    final executor = _ProgressExecutor();
    final fixture = await mount(tester, repository, executor: executor);
    repository.jobs = [
      downloadJob(first, 1, state: 'converting'),
      downloadJob(second, 2, state: 'paused'),
    ];
    await fixture.overview.refresh();
    await tester.pump();
    expect(executor.progress, isNotNull);
    final counts = <String, int>{};
    debugDownloadBuild = (key) =>
        counts.update(key, (n) => n + 1, ifAbsent: () => 1);
    addTearDown(() => debugDownloadBuild = null);
    var external = 0;
    fixture.converter.addListener(() => external++);
    for (var i = 1; i <= 20; i++) {
      executor.progress!(i / 25);
      await tester.pump();
    }
    expect(counts, {'job:${first.id}:1': 20});
    expect(external, 20);
    expect(find.text('正在处理 80%'), findsOneWidget);
    executor.done.completeError(AppFailure('转换失败'));
    await tester.pump();
    await tester.pump();
    expect(find.text('下载失败'), findsOneWidget);
    expect(counts['page'], greaterThan(0));
    await tester.pumpWidget(const SizedBox.shrink());
    fixture.dispose();
  });

  testWidgets('合并20次只刷新目标海报，兼容外部listener并立即处理终态', (tester) async {
    final executor = _Executor()..probeGate = Completer<MediaProbe>();
    final repository = _Repository()
      ..jobs = [
        downloadJob(first, 1),
        downloadJob(first, 2),
        downloadJob(second, 1),
        downloadJob(second, 2),
      ];
    final fixture = await mount(tester, repository, executor: executor);
    await tester.tap(find.text('已合并'));
    await tester.pumpAndSettle();
    fixture.merges.add(repository.jobs!.take(2).toList());
    fixture.merges.add(repository.jobs!.skip(2).toList());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final task = fixture.merges.tasks.first;
    final counts = <String, int>{};
    debugDownloadBuild = (key) =>
        counts.update(key, (n) => n + 1, ifAbsent: () => 1);
    addTearDown(() => debugDownloadBuild = null);
    var external = 0;
    fixture.merges.addListener(() => external++);
    for (var i = 1; i <= 20; i++) {
      task
        ..progress = i / 25
        ..mergeProgress = i / 25;
      library.publishTaskProgress();
      await tester.pump();
    }
    expect(counts, {'merge:${task.id}': 20});
    expect(external, 20);
    expect(find.text('80%'), findsOneWidget);
    task.state = MergeState.done;
    library.publishTaskProgress();
    await tester.pump();
    expect(poster(first.id), findsNothing);
    expect(counts['page'], 1);
    task.state = MergeState.running;
    fixture.merges.cancel(task);
    fixture.merges.cancel(fixture.merges.tasks.last);
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    fixture.dispose();
  });

  testWidgets('切页退出选择模式，权限失效立即隐藏与修正可选集合', (tester) async {
    final repository = _Repository()
      ..jobs = [downloadJob(first, 1), downloadJob(first, 2, state: 'paused')];
    final fixture = await mount(tester, repository, form: FormFactor.window);
    await tester.longPress(find.text('第 2 集'));
    await tester.pumpAndSettle();
    expect(find.text('已选择 1 集'), findsOneWidget);
    await tester.tap(find.text('已下载 1'));
    await tester.pumpAndSettle();
    await tester.longPress(posterTitle(tester, first.id));
    await tester.pumpAndSettle();
    await tester.tap(posterTitle(tester, first.id));
    await tester.pumpAndSettle();
    expect(find.text('已选择 1 部'), findsOneWidget);
    await tester.tap(find.text('下载中 1'));
    await tester.pumpAndSettle();
    expect(find.text('已选择 1 集'), findsNothing);
    await tester.tap(find.text('已下载 1'));
    await tester.pumpAndSettle();
    expect(find.text('已选择 1 部'), findsNothing);
    await tester.longPress(posterTitle(tester, first.id));
    await tester.pumpAndSettle();
    await tester.tap(posterTitle(tester, first.id));
    await tester.pumpAndSettle();
    expect(find.text('已选择 1 部'), findsOneWidget);
    await fixture.overview.store.setSourceEnabled(first.source, false);
    await tester.pumpAndSettle();
    expect(poster(first.id), findsNothing);
    expect(find.text('已选择 0 部'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    fixture.dispose();
  });

  testWidgets('运行中海报同排状态与完整百分比，查看关闭不会取消或重启', (tester) async {
    final gate = Completer<MediaProbe>();
    final executor = _Executor()..probeGate = gate;
    final repository = _Repository()
      ..jobs = [downloadJob(first, 1), downloadJob(first, 2)];
    final fixture = await mount(
      tester,
      repository,
      executor: executor,
      size: const Size(320, 844),
    );
    await tester.tap(find.text('已合并'));
    await tester.pumpAndSettle();
    fixture.merges.add(repository.jobs!);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final task = fixture.merges.tasks.single;
    task.progress = .42;
    task
      ..phase = 'merging'
      ..mergeProgress = .42;
    library.publishTaskProgress();
    await tester.pump();
    var tile = tester.widget<ProgressPoster>(poster(first.id));
    expect(tile.inlineStatus, isFalse);
    expect(tile.progressLabel, '42%');
    expect(tile.showMenuButton, isFalse);
    expect(find.byTooltip('成品菜单'), findsNothing);
    expect(find.text('42%'), findsOneWidget);
    final source = find.descendant(
      of: poster(first.id),
      matching: find.text(SourceSite.byId(first.source).name),
    );
    expect(
      tester.getCenter(find.text('合并中')).dy,
      greaterThan(tester.getBottomLeft(source).dy),
    );
    await tester.tap(posterTitle(tester, first.id));
    await pumpTransition(tester);
    expect(executor.cancels, 0);
    expect(task.state, MergeState.running);
    expect(find.text('取消合并任务？'), findsNothing);
    task.progress = .99;
    task.mergeProgress = .99;
    library.publishTaskProgress();
    await tester.pump();
    expect(find.text('99%'), findsNWidgets(2));
    await closeTaskSheet(tester);
    tile = tester.widget<ProgressPoster>(poster(first.id));
    expect(tile.progressLabel, '99%');
    expect(executor.cancels, 0);
    expect(fixture.merges.tasks, hasLength(1));
    expect(fixture.merges.tasks.single, same(task));
    expect(task.state, MergeState.running);
    expect(tester.takeException(), isNull);
    fixture.merges.cancel(task);
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    fixture.dispose();
  });

  for (final scale in [1.0, 2.0, 3.0]) {
    testWidgets('下载列表 320 宽、$scale倍字体不溢出', (tester) async {
      final repository = _Repository()
        ..jobs = [downloadJob(first, 100000, state: 'paused')];
      final fixture = await mount(
        tester,
        repository,
        size: const Size(320, 844),
        textScale: scale,
      );
      expect(find.text('第 100000 集'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      fixture.dispose();
    });
  }

  testWidgets('同一次长按连续跨行拖选、反向收缩和取消不播放', (tester) async {
    final repository = _Repository()
      ..jobs = [for (var i = 1; i <= 30; i++) downloadJob(first, i)];
    final fixture = await mount(tester, repository, detail: first);
    final firstCard = find.byKey(ValueKey('${first.id}:1'));
    final fifthCard = find.byKey(ValueKey('${first.id}:5'));
    final gesture = await tester.startGesture(tester.getCenter(firstCard));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('已选择 1 集'), findsOneWidget);
    await gesture.moveTo(tester.getCenter(fifthCard));
    await tester.pump();
    expect(find.text('已选择 5 集'), findsOneWidget);
    await gesture.moveTo(tester.getCenter(firstCard));
    await tester.pump();
    expect(find.text('已选择 1 集'), findsOneWidget);
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(find.byType(DownloadedDramaPage), findsOneWidget);
    expect(find.text('已选择 1 集'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    fixture.dispose();
  });

  testWidgets('弹幕更新遵循所选分集、可停止且320宽大字不溢出', (tester) async {
    final repository = _DanmakuRepository()
      ..jobs = [downloadJob(first, 1), downloadJob(first, 2)];
    final fixture = await mount(
      tester,
      repository,
      detail: first,
      size: const Size(320, 844),
      textScale: 2,
    );
    expect(find.text('离线弹幕 · 0/2 集 · 0 条'), findsOneWidget);
    await tester.tap(find.byTooltip('编辑'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('${first.id}:2')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('更新所选弹幕'));
    await tester.pump();
    expect(repository.cacheCalls, ['${first.id}:2']);
    expect(find.text('停止缓存'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('停止缓存'));
    await tester.pumpAndSettle();
    expect(repository.cancellations, 1);
    expect(fixture.overview.jobs.every((job) => job.completed), isTrue);
    expect(find.text('更新所选弹幕'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    fixture.dispose();
  });

  for (final scale in [2.0, 3.0]) {
    testWidgets('已下载分集 320 宽、$scale倍字体及编辑态不溢出', (tester) async {
      final repository = _Repository()
        ..jobs = [
          for (var number = 100000; number < 100012; number++)
            DownloadJob(
              id: '${first.id}:$number',
              drama: first,
              episode: Episode({'vip': true}, number),
              state: 'completed',
              actualQuality: 1080,
              bytes: 1024,
            ),
          downloadJob(first, 100012, state: 'paused'),
        ];
      final fixture = await mount(
        tester,
        repository,
        detail: first,
        size: const Size(320, 844),
        textScale: scale,
      );
      final firstCard = find.byKey(ValueKey('${first.id}:100000'));
      final secondCard = find.byKey(ValueKey('${first.id}:100001'));
      expect(tester.getSize(firstCard).height, greaterThan(64));
      expect(
        tester.getTopLeft(secondCard).dy - tester.getTopLeft(firstCard).dy,
        closeTo(tester.getSize(firstCard).height + 12, .01),
      );
      expect(find.textContaining('另有 1 集未完成'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip('编辑'));
      await tester.pumpAndSettle();
      await tester.tap(firstCard);
      await tester.pumpAndSettle();
      expect(find.text('已选择 1 集'), findsOneWidget);
      expect(tester.takeException(), isNull);
      // 横向起拖后跨行，验证放大字体后的命中行距与网格一致。
      final gesture = await tester.startGesture(tester.getCenter(secondCard));
      await gesture.moveBy(const Offset(30, 0));
      await tester.pump();
      await gesture.moveTo(tester.getCenter(firstCard));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.text('已选择 2 集'), findsOneWidget);
      expect(tester.takeException(), isNull);
      final scrollable = tester.state<ScrollableState>(
        find.descendant(
          of: find.byType(CustomScrollView),
          matching: find.byType(Scrollable),
        ),
      );
      final edgeDrag = await tester.startGesture(tester.getCenter(secondCard));
      await edgeDrag.moveBy(const Offset(30, 0));
      await tester.pump();
      final viewport = tester.getRect(find.byType(CustomScrollView));
      final edge = Offset(viewport.center.dx, viewport.bottom - 4);
      await edgeDrag.moveTo(edge);
      await tester.pump(); // ticker 的首帧建立时间原点。
      const frame = Duration(milliseconds: 32);
      await tester.pump(frame);
      final step = scrollable.position.pixels;
      expect(step, greaterThan(0));
      // 同一边缘的下一次 pointer move 不得清零时钟，等时帧应继续匀速前进。
      await edgeDrag.moveTo(edge + const Offset(1, 0));
      await tester.pump(frame);
      expect(scrollable.position.pixels - step, closeTo(step, .01));
      await edgeDrag.up();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      fixture.dispose();
    });
  }

  testWidgets('删除失败展示错误且重试发送 remove，运行中删除不显示', (tester) async {
    final repository = _Repository()
      ..jobs = [
        DownloadJob(
          id: '${first.id}:1',
          drama: first,
          episode: Episode(const {}, 1),
          state: 'removing',
          error: '文件被占用',
        ),
        downloadJob(second, 1, state: 'removing'),
      ];
    final fixture = await mount(tester, repository);
    expect(find.text('删除失败'), findsOneWidget);
    expect(find.text('文件被占用'), findsOneWidget);
    expect(find.text(second.title), findsNothing);
    expect(find.byTooltip('继续'), findsNothing);
    final retry = find.byTooltip('重试删除');
    expect(retry, findsOneWidget);
    expect(
      tester
          .widget<Icon>(find.descendant(of: retry, matching: find.byType(Icon)))
          .icon,
      Icons.delete_outline_rounded,
    );
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(repository.controls, ['remove|${first.id}:1']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    fixture.dispose();
  });

  testWidgets('导出授权期间权限变更不会调用系统复制', (tester) async {
    var allowed = true;
    var copies = 0;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(AppDevice.channel, (call) async {
      if (call.method == 'requestVideoExport') {
        allowed = false;
        return true;
      }
      if (call.method == 'exportVideo') copies++;
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(AppDevice.channel, null),
    );
    final video = MergedVideo(
      id: 'unused',
      drama: first,
      episodes: [1, 2],
      bytes: 1,
      createdAt: DateTime.now(),
      fileName: 'video.mp4',
    );
    await expectLater(
      exportMergedVideo(
        library,
        video,
        checkAccess: () {
          if (!allowed) throw AppFailure('权限已变更');
        },
      ),
      throwsA(isA<AppFailure>()),
    );
    expect(copies, 0);
  });

  for (final form in [FormFactor.phone, FormFactor.window]) {
    testWidgets('已下载长按、全选、取消与批量删除 ${form.name}', (tester) async {
      final repository = _Repository()
        ..jobs = [
          downloadJob(first, 1),
          downloadJob(first, 2),
          downloadJob(second, 1),
          downloadJob(partial, 1),
          downloadJob(partial, 2, state: 'downloading'),
        ];
      final fixture = await mount(tester, repository, form: form);
      await tester.tap(find.text('已下载 3'));
      await tester.pumpAndSettle();
      final menu = find.descendant(
        of: poster(first.id),
        matching: find.byTooltip('剧集菜单'),
      );
      expect(menu, findsOneWidget);
      expect(
        find.descendant(of: menu, matching: find.byType(GlassSurface)),
        findsOneWidget,
      );
      expect(tester.getSize(menu), const Size(44, 44));
      expect(
        tester.getSize(
          find.descendant(of: menu, matching: find.byType(GlassSurface)),
        ),
        const Size(30, 30),
      );
      await tester.tap(menu);
      await tester.pumpAndSettle();
      expect(find.text('合并剧集'), findsOneWidget);
      expect(find.text('删除剧集'), findsOneWidget);
      expect(find.byType(Divider), findsNothing);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(poster(partial.id), findsOneWidget);
      expect(
        find.descendant(
          of: poster(partial.id),
          matching: find.byTooltip('剧集菜单'),
        ),
        findsNothing,
      );
      await tester.longPress(posterTitle(tester, first.id));
      await tester.pumpAndSettle();
      expect(find.text('全选'), findsOneWidget);
      expect(find.text('取消全选'), findsNothing);
      expect(
        tester
            .widgetList<ProgressPoster>(find.byType(ProgressPoster))
            .every((item) => item.selected == false),
        isTrue,
      );
      expect(find.byTooltip('剧集菜单'), findsNothing);
      await tester.tap(find.text('全选'));
      await tester.pumpAndSettle();
      expect(find.text('取消全选'), findsOneWidget);
      expect(
        tester
            .widgetList<ProgressPoster>(find.byType(ProgressPoster))
            .every((item) => item.selected == true),
        isTrue,
      );
      await tester.tap(find.text('取消全选'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widgetList<ProgressPoster>(find.byType(ProgressPoster))
            .every((item) => item.selected == false),
        isTrue,
      );
      await tester.tap(posterTitle(tester, first.id));
      await tester.tap(posterTitle(tester, partial.id));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除 2 部'));
      await tester.pumpAndSettle();
      expect(find.textContaining('下载中/处理中的分集'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '删除'));
      await tester.pumpAndSettle();
      expect(repository.removed.toSet(), {
        '${first.id}:1',
        '${first.id}:2',
        '${partial.id}:1',
      });
      expect(
        repository.jobs!.any((job) => job.drama.id == partial.id && job.active),
        isTrue,
      );
      expect(repository.jobs!.any((job) => job.drama.id == second.id), isTrue);
      expect(poster(first.id), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      fixture.dispose();
    });
  }

  testWidgets('未完成分集徽标与站源同排，完成后才显示海报菜单', (tester) async {
    final repository = _Repository()
      ..jobs = [
        downloadJob(first, 3),
        downloadJob(first, 1),
        downloadJob(first, 2),
        downloadJob(first, 4, state: 'paused'),
        downloadJob(first, 5, state: 'failed'),
        downloadJob(first, 6, state: 'converting'),
      ];
    final fixture = await mount(tester, repository);
    await tester.tap(find.text('已下载 1'));
    await tester.pumpAndSettle();
    expect(find.text('3 集未完成'), findsOneWidget);
    final tile = tester.widget<ProgressPoster>(poster(first.id));
    expect(tile.inlineStatus, isTrue);
    expect(tile.showMenuButton, isFalse);
    expect(find.byTooltip('剧集菜单'), findsNothing);
    final source = find.descendant(
      of: poster(first.id),
      matching: find.text(SourceSite.byId(first.source).name),
    );
    expect(
      tester.getCenter(source).dy,
      closeTo(tester.getCenter(find.text('3 集未完成')).dy, 1),
    );
    repository.jobs = [
      for (final job in repository.jobs!)
        downloadJob(job.drama, job.episode.number),
    ];
    await fixture.overview.refresh();
    await tester.pumpAndSettle();
    expect(find.text('3 集未完成'), findsNothing);
    expect(find.byTooltip('剧集菜单'), findsOneWidget);
    expect(repository.removed, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    fixture.dispose();
  });

  testWidgets('已合并海报菜单可直接删除单个成品', (tester) async {
    final video = (await tester.runAsync(
      () => library.create(first, [1, 2], (file) async {
        await File(file).writeAsString('merged-single');
      }),
    ))!;
    final repository = _Repository()..jobs = [downloadJob(first, 1)];
    final fixture = await mount(tester, repository);
    await tester.tap(find.text('已合并 1'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('成品菜单'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(find.text('删除 1 项？'), findsOneWidget);
    await confirmVideoRemoval(tester);
    expect(library.videos, isEmpty);
    expect(
      File('${root.path}/media/${video.id}/video.mp4').existsSync(),
      isFalse,
    );
    expect(repository.removed, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    fixture.dispose();
  });

  testWidgets('合并失败徽标在站源下方，三点菜单仅删除失败任务并保留分集', (tester) async {
    const cause = '第 2 集的画面或声音格式和其余集不同，无法无损合并。请分开选择格式相同的集，或删除后重新下载这些集。';
    const message = '读取分集（第 2 集）：$cause';
    final executor = _Executor()..probeErrors['/local/2.mp4'] = cause;
    final repository = _Repository()
      ..jobs = [downloadJob(first, 1), downloadJob(first, 2)];
    final fixture = await mount(tester, repository, executor: executor);
    await tester.tap(find.text('已合并'));
    await tester.pumpAndSettle();
    fixture.merges.add([downloadJob(first, 1), downloadJob(first, 2)]);
    await tester.pumpAndSettle();

    expect(find.text('已合并 · 失败 1'), findsOneWidget);
    expect(poster(first.id), findsOneWidget);
    expect(find.byType(ExpansionTile), findsNothing);
    expect(find.text('清除任务记录'), findsNothing);
    expect(tester.widget<ProgressPoster>(poster(first.id)).status, '合并失败');
    final failedPoster = tester.widget<ProgressPoster>(poster(first.id));
    expect(failedPoster.inlineStatus, isFalse);
    expect(failedPoster.showMenuButton, isTrue);
    final source = find.descendant(
      of: poster(first.id),
      matching: find.text(SourceSite.byId(first.source).name),
    );
    expect(
      tester.getCenter(find.text('合并失败')).dy,
      greaterThan(tester.getBottomLeft(source).dy),
    );
    expect(find.textContaining(cause), findsNothing);
    expect(find.byTooltip('成品菜单'), findsNothing);
    await tester.tap(posterTitle(tester, first.id));
    await tester.pumpAndSettle();
    expect(find.text(message), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '重新合并'), findsOneWidget);
    await closeTaskSheet(tester);
    expect(find.text(message), findsNothing);
    expect(poster(first.id), findsOneWidget);
    await tester.tap(find.byTooltip('失败任务菜单'));
    await tester.pumpAndSettle();
    expect(find.text('删除'), findsOneWidget);
    expect(find.text('合并剧集'), findsNothing);
    expect(find.text('导出到 Movies'), findsNothing);
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pumpAndSettle();
    expect(fixture.merges.tasks, isEmpty);
    expect(repository.jobs, hasLength(2));
    expect(repository.removed, isEmpty);
    expect(library.videos, isEmpty);
    expect(find.text('合并失败'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    fixture.dispose();
  });

  for (final message in ['外部导出失败：无权限', '外部导出未完成：无权限']) {
    testWidgets('done 合并任务不再展示旧导出记录：$message', (tester) async {
      final repository = _Repository()
        ..jobs = [downloadJob(first, 1), downloadJob(first, 2)];
      final fixture = await mount(tester, repository);
      fixture.merges.add(repository.jobs!);
      await tester.pumpAndSettle();
      final task = fixture.merges.tasks.single;
      expect(task.state, MergeState.done);
      task.message = message;
      await tester.tap(find.text('已合并'));
      await tester.pumpAndSettle();
      expect(find.byType(ExpansionTile), findsNothing);
      expect(find.text('任务记录 1'), findsNothing);
      expect(find.text('清除任务记录'), findsNothing);
      expect(poster(first.id), findsNothing);
      expect(find.text(message), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      fixture.dispose();
    });
  }

  for (final needsConversion in [false, true]) {
    testWidgets('合并弹窗${needsConversion ? '先转换再合并' : '直接合并'}，始终仅一条阶段进度', (
      tester,
    ) async {
      final executor = _Executor()..probeGate = Completer<MediaProbe>();
      final repository = _Repository()
        ..jobs = [downloadJob(first, 1), downloadJob(first, 2)];
      final fixture = await mount(tester, repository, executor: executor);
      await tester.tap(find.text('已合并'));
      await tester.pumpAndSettle();
      fixture.merges.add(repository.jobs!);
      await tester.pump();
      await tester.tap(posterTitle(tester, first.id));
      await pumpTransition(tester);
      final sheet = find.byType(BottomSheet);
      final bars = find.descendant(
        of: sheet,
        matching: find.byType(LinearProgressIndicator),
      );
      expect(find.text('检查'), findsOneWidget);
      expect(bars, findsOneWidget);
      expect(tester.widget<LinearProgressIndicator>(bars).value, isNull);
      final task = fixture.merges.tasks.single;
      task
        ..needsConversion = needsConversion
        ..conversionTotal = needsConversion ? 3 : 0
        ..conversionCompleted = needsConversion ? 1 : 0
        ..conversionProgress = needsConversion ? .25 : null
        ..mergeProgress = needsConversion ? null : .67
        ..phase = needsConversion ? 'converting' : 'merging'
        ..status = needsConversion ? '正在转换第 2 集' : '正在合并视频';
      library.publishTaskProgress();
      await tester.pump();
      expect(find.text('检查'), findsNothing);
      expect(find.text(task.status), findsOneWidget);
      expect(bars, findsOneWidget);
      if (needsConversion) {
        expect(find.text('1 转换异常分集（1/3）'), findsOneWidget);
        expect(find.text('2 合并视频'), findsNothing);
        expect(find.text('25%'), findsOneWidget);
        expect(
          find.descendant(of: sheet, matching: find.text('0%')),
          findsNothing,
        );
        expect(tester.widget<LinearProgressIndicator>(bars).value, .25);
        task
          ..conversionCompleted = 3
          ..conversionProgress = 1
          ..mergeProgress = .67
          ..phase = 'merging';
        library.publishTaskProgress();
        await tester.pump();
        expect(find.textContaining('转换异常分集'), findsNothing);
        expect(find.text('2 合并视频'), findsOneWidget);
        expect(find.text('100%'), findsNothing);
        expect(find.text('67%'), findsOneWidget);
        expect(bars, findsOneWidget);
        expect(tester.widget<LinearProgressIndicator>(bars).value, .67);
      } else {
        expect(find.textContaining('转换异常分集'), findsNothing);
        expect(find.text('合并视频'), findsOneWidget);
        expect(find.text('67%'), findsOneWidget);
      }
      task
        ..phase = 'saving'
        ..status = '正在保存视频';
      library.publishTaskProgress();
      await tester.pump();
      expect(find.text('保存视频'), findsOneWidget);
      expect(find.textContaining('转换异常分集'), findsNothing);
      expect(find.text('67%'), findsNothing);
      expect(bars, findsOneWidget);
      expect(tester.widget<LinearProgressIndicator>(bars).value, isNull);
      await closeTaskSheet(tester);
      fixture.merges.cancel(task);
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      fixture.dispose();
    });
  }

  testWidgets('取消和清理时按钮禁用，海报显示取消中，结束仍保留海报', (tester) async {
    final executor = _Executor()
      ..probeGate = Completer<MediaProbe>()
      ..cancelGate = Completer<void>();
    final repository = _Repository()
      ..jobs = [downloadJob(first, 1), downloadJob(first, 2)];
    final fixture = await mount(tester, repository, executor: executor);
    await tester.tap(find.text('已合并'));
    await tester.pumpAndSettle();
    fixture.merges.add(repository.jobs!);
    await tester.pump();
    await tester.tap(posterTitle(tester, first.id));
    await pumpTransition(tester);
    await tester.tap(find.widgetWithText(OutlinedButton, '取消合并'));
    await pumpTransition(tester);
    await tester.tap(find.widgetWithText(FilledButton, '取消合并'));
    await pumpTransition(tester);
    final task = fixture.merges.tasks.single;
    expect(task.cancelling, isTrue);
    expect(executor.cancels, 1);
    final cancelling = find.widgetWithText(OutlinedButton, '正在取消');
    expect(tester.widget<OutlinedButton>(cancelling).onPressed, isNull);
    await tester.tap(cancelling);
    await tester.pump();
    expect(executor.cancels, 1);
    expect(find.text('取消合并任务？'), findsNothing);
    expect(tester.widget<ProgressPoster>(poster(first.id)).status, '取消中');
    task
      ..cancelling = false
      ..cleaning = true;
    library.publishTaskProgress();
    await tester.pump();
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '清理中'))
          .onPressed,
      isNull,
    );
    expect(find.widgetWithText(FilledButton, '重新合并'), findsNothing);
    task
      ..cleaning = false
      ..cancelling = true;
    executor.cancelGate!.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await closeTaskSheet(tester);
    expect(poster(first.id), findsOneWidget);
    expect(tester.widget<ProgressPoster>(poster(first.id)).status, '已取消');
    await tester.tap(posterTitle(tester, first.id));
    await pumpTransition(tester);
    expect(find.widgetWithText(FilledButton, '重新合并'), findsOneWidget);
    expect(find.byType(ExpansionTile), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    fixture.dispose();
  });

  testWidgets('删除运行任务立即隐藏并恢复操作，原生退出前禁止删除原分集', (tester) async {
    final executor = _Executor()
      ..probeGate = Completer<MediaProbe>()
      ..cancelGate = Completer<void>();
    final repository = _Repository()
      ..jobs = [downloadJob(first, 1), downloadJob(first, 2)];
    final fixture = await mount(tester, repository, executor: executor);
    await tester.tap(find.text('已合并'));
    await tester.pumpAndSettle();
    fixture.merges.add(repository.jobs!);
    await tester.pump();
    await tester.longPress(posterTitle(tester, first.id));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(posterTitle(tester, first.id));
    await tester.pump();
    await tester.tap(find.text('删除 1 部'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(fixture.merges.tasks, isEmpty);
    expect(poster(first.id), findsNothing);
    expect(find.text('删除 1 部'), findsNothing);
    expect(executor.cancelGate!.isCompleted, isFalse);
    expect(fixture.merges.usesDownload(repository.jobs!.first.id), isTrue);
    await tester.tap(find.text('已下载 1'));
    // TabBarView在目标页落定后交付点击；分页位移由downloads_pager_test单独验证。
    // 此处继续验证任务原生退出前的删除保护与新页选择，不提前点屏外海报。
    await tester.pumpAndSettle();
    final incoming = posterTitle(tester, first.id).hitTestable();
    expect(incoming, findsOneWidget);
    await tester.longPress(incoming);
    await pumpTransition(tester);
    expect(find.text('已选择 0 部'), findsOneWidget);
    await tester.tap(posterTitle(tester, first.id));
    await tester.pump();
    await tester.tap(find.text('删除 1 部'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('所选分集正在合并'), findsOneWidget);
    expect(find.text('删除 1 部已下载剧集？'), findsNothing);
    expect(repository.removed, isEmpty);
    executor.cancelGate!.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(fixture.merges.usesDownload(repository.jobs!.first.id), isFalse);
    expect(repository.removed, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    fixture.dispose();
  });

  testWidgets('已合并海报标注范围，多选删除不删原分集', (tester) async {
    final one = (await tester.runAsync(() async {
      final firstVideo = await library.create(first, [1, 2], (file) async {
        await File(file).writeAsString('merged-one');
      });
      await library.create(second, [1, 3], (file) async {
        await File(file).writeAsString('merged-two');
      });
      return firstVideo;
    }))!;
    final repository = _Repository()
      ..jobs = [downloadJob(first, 1), downloadJob(first, 2)];
    final fixture = await mount(tester, repository);
    await tester.tap(find.text('已合并 2'));
    await tester.pumpAndSettle();
    // 徽标已从左下移到站源下面，两个成品各一个。
    expect(find.text('已合并'), findsNWidgets(2));
    expect(find.textContaining('第 1-2 集'), findsOneWidget);
    expect(find.textContaining('第 1、3 集'), findsOneWidget);
    await tester.longPress(posterTitle(tester, first.id));
    await tester.pumpAndSettle();
    expect(find.text('全选'), findsOneWidget);
    await tester.tap(find.text('全选'));
    await tester.pumpAndSettle();
    expect(find.text('取消全选'), findsOneWidget);
    expect(
      tester
          .widgetList<ProgressPoster>(find.byType(ProgressPoster))
          .every((item) => item.selected == true),
      isTrue,
    );
    await tester.tap(find.text('删除 2 部'));
    await tester.pumpAndSettle();
    expect(find.textContaining('原分集和已导出副本保留'), findsOneWidget);
    await confirmVideoRemoval(tester);
    expect(library.videos, isEmpty);
    expect(repository.removed, isEmpty);
    expect(repository.jobs, hasLength(2));
    expect(
      File('${root.path}/media/${one.id}/video.mp4').existsSync(),
      isFalse,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    fixture.dispose();
  });

  testWidgets('已合并海报三点菜单与短剧海报同尺寸，可导出到 Movies', (tester) async {
    final video = (await tester.runAsync(
      () => library.create(first, [1, 2], (file) async {
        await File(file).writeAsString('merged-export');
      }),
    ))!;
    final repository = _Repository()
      ..jobs = [downloadJob(first, 1), downloadJob(first, 2)];
    final fixture = await mount(tester, repository);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(AppDevice.channel, (call) async {
      if (call.method == 'requestVideoExport') return true;
      if (call.method == 'exportVideo') {
        expect(call.arguments['source'], contains(video.id));
        return null;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(AppDevice.channel, null),
    );
    await tester.tap(find.text('已合并 1'));
    await tester.pumpAndSettle();
    final menu = find.byTooltip('成品菜单');
    expect(
      tester.widget<ProgressPoster>(poster(first.id)).inlineStatus,
      isFalse,
    );
    final source = find.descendant(
      of: poster(first.id),
      matching: find.text(SourceSite.byId(first.source).name),
    );
    final badge = find.descendant(
      of: poster(first.id),
      matching: find.text('已合并'),
    );
    expect(
      tester.getCenter(badge).dy,
      greaterThan(tester.getBottomLeft(source).dy),
    );
    expect(menu, findsOneWidget);
    expect(tester.getSize(menu), const Size(44, 44));
    expect(
      tester.getSize(
        find.descendant(of: menu, matching: find.byType(GlassSurface)),
      ),
      const Size(30, 30),
    );
    expect(
      find.descendant(of: menu, matching: find.byType(GlassSurface)),
      findsOneWidget,
    );
    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(find.text('导出到 Movies'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);
    expect(find.byType(Divider), findsNothing);
    await tester.tap(find.text('导出到 Movies'));
    await tester.pumpAndSettle();
    expect(
      File('${root.path}/media/${video.id}/video.mp4').existsSync(),
      isTrue,
    );
    expect(library.videos, hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
    fixture.dispose();
  });
}
