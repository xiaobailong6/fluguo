import 'dart:async';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/download_danmaku.dart';
import 'package:duanju_app/download_overview.dart';
import 'package:duanju_app/download_preferences.dart';
import 'package:duanju_app/media_pipeline.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _Repository extends FakeRepository {
  final cacheCalls = <String>[];
  int cancels = 0;
  bool fail = false;
  @override
  bool get supportsOfflineDanmaku => true;
  @override
  Future<PlaybackPlan?> localPlayback(
    Drama drama,
    Episode episode, {
    bool playback = false,
  }) async {
    expect(playback, isFalse);
    return PlaybackPlan(url: '/${episode.number}.mp4', local: true);
  }

  @override
  Future<DownloadJob> cacheDownloadDanmaku(
    DownloadJob job,
    int durationMs, {
    bool automatic = false,
  }) async {
    expect(durationMs, 60000);
    expect(automatic, isTrue);
    cacheCalls.add(job.id);
    if (fail) throw AppFailure('网络不可用');
    return job;
  }

  @override
  Future<void> cancelDownloadDanmaku({bool automatic = false}) async {
    cancels++;
  }
}

class _Executor implements MediaExecutor {
  Completer<MediaProbe>? gate;
  int probes = 0;
  static MediaProbe get valid => MediaProbe({
    'format': {'duration': '60'},
  });
  @override
  Future<MediaProbe> probe(String file) async {
    probes++;
    return gate?.future ?? valid;
  }

  @override
  Future<void> run(
    List<String> arguments, {
    double duration = 0,
    void Function(double)? progress,
  }) async {}
  @override
  Future<void> cancel() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('旧下载偏好兼容且弹幕开关可往返', () {
    expect(DownloadPreferences.fromJson({}).danmaku, isTrue);
    expect(
      DownloadPreferences.fromJson(
        const DownloadPreferences(danmaku: false).toJson(),
      ).danmaku,
      isFalse,
    );
    expect(
      () => DownloadPreferences.fromJson({'danmaku': 'true'}),
      throwsFormatException,
    );
  });

  test('只缓存新完成分集，失败不重试且不改变视频状态', () async {
    final store = await openStore();
    final show = drama('danmaku');
    final repository = _Repository()
      ..fail = true
      ..jobs = [
        downloadJob(show, 1),
        downloadJob(show, 2, state: 'converting'),
      ];
    final overview = DownloadOverview(
      repository,
      store,
      interval: const Duration(hours: 1),
    );
    await overview.refresh();
    final executor = _Executor();
    final cache = DownloadDanmakuCache(
      repository,
      overview,
      executor: executor,
    );
    addTearDown(() {
      cache.dispose();
      overview.dispose();
    });
    await pumpEventQueue();
    expect(repository.cacheCalls, isEmpty);
    repository.jobs = [downloadJob(show, 1), downloadJob(show, 2)];
    await overview.refresh();
    await pumpEventQueue();
    expect(repository.cacheCalls, ['${show.id}:2']);
    expect(overview.jobs.every((job) => job.completed), isTrue);
    await overview.refresh();
    await pumpEventQueue();
    expect(repository.cacheCalls, hasLength(1));
  });

  test('探测期间关闭开关会取消且不能继续请求网络', () async {
    final store = await openStore();
    final show = drama('cancel-cache');
    final repository = _Repository()
      ..jobs = [downloadJob(show, 1, state: 'converting')];
    final overview = DownloadOverview(
      repository,
      store,
      interval: const Duration(hours: 1),
    );
    await overview.refresh();
    final executor = _Executor()..gate = Completer<MediaProbe>();
    final cache = DownloadDanmakuCache(
      repository,
      overview,
      executor: executor,
    );
    addTearDown(() {
      cache.dispose();
      overview.dispose();
    });
    repository.jobs = [downloadJob(show, 1)];
    await overview.refresh();
    await pumpEventQueue();
    expect(executor.probes, 1);
    await store.setDownloadPreferences(
      store.downloadPreferences.copyWith(danmaku: false),
    );
    executor.gate!.complete(_Executor.valid);
    await pumpEventQueue();
    expect(repository.cancels, 1);
    expect(repository.cacheCalls, isEmpty);
  });

  test('自动导出后删除副本时跳过缓存', () async {
    final store = await openStore();
    await store.setAutoExport(true);
    await store.setDeleteAfterAutoExport(true);
    final show = drama('export-cache');
    final repository = _Repository()
      ..jobs = [downloadJob(show, 1, state: 'converting')];
    final overview = DownloadOverview(
      repository,
      store,
      interval: const Duration(hours: 1),
    );
    await overview.refresh();
    final executor = _Executor();
    final cache = DownloadDanmakuCache(
      repository,
      overview,
      executor: executor,
    );
    addTearDown(() {
      cache.dispose();
      overview.dispose();
    });
    repository.jobs = [downloadJob(show, 1)];
    await overview.refresh();
    await pumpEventQueue();
    expect(executor.probes, 0);
    expect(repository.cacheCalls, isEmpty);
  });
}
