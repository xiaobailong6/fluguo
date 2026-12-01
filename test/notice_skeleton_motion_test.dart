import 'package:duanju_app/ui/app_motion.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/widgets/app_notice.dart';
import 'package:duanju_app/ui/widgets/skeleton_pulse.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'app_notice_test.dart' show mountNotice;
import 'support/fakes.dart';

final _notice = find.byKey(const ValueKey('app-notice'));
double _slide(WidgetTester tester) => tester
    .widget<Transform>(
      find.ancestor(of: _notice, matching: find.byType(Transform)).first,
    )
    .transform
    .entry(1, 3);
double _opacity(WidgetTester tester) => tester
    .widget<Opacity>(
      find.ancestor(of: _notice, matching: find.byType(Opacity)).first,
    )
    .opacity;

Widget _frame(
  Widget child, {
  bool reduced = false,
  bool accessible = false,
  bool hidden = false,
  bool television = false,
}) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(
      disableAnimations: reduced,
      accessibleNavigation: accessible,
    ),
    child: TickerMode(
      enabled: !hidden,
      child: AppScope(
        repository: FakeRepository(),
        formFactor: television ? FormFactor.television : FormFactor.phone,
        child: child,
      ),
    ),
  ),
);

void main() {
  testWidgets(
    'notice has bounded spring settling with original opacity and immediate action',
    (tester) async {
      final context = await mountNotice(tester);
      var actions = 0;
      showAppNotice(
        context,
        '已加入追剧',
        actionLabel: '撤销',
        onAction: () => actions++,
      );
      await tester.pump();
      final size = tester.getSize(_notice);
      expect(_slide(tester), -4);
      var peak = 0.0;
      for (var i = 1; i <= 20; i++) {
        await tester.pump(const Duration(milliseconds: 17));
        final offset = _slide(tester);
        if (offset > peak) peak = offset;
        expect(offset, inInclusiveRange(-4, .321));
        expect(tester.getSize(_notice), size);
        expect(
          _opacity(tester),
          closeTo(AppMotion.curve.transform(i / 20), .001),
        );
        if (i == 4) {
          await tester.tap(find.text('撤销'));
          expect(actions, 1);
        }
      }
      expect(peak, greaterThan(.02));
      expect(_slide(tester), 0);
      expect(_opacity(tester), 1);
      await tester.pumpAndSettle();
      expect(tester.binding.transientCallbackCount, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'replacement during exit preserves position, latest action and expiry',
    (tester) async {
      final context = await mountNotice(tester);
      var oldActions = 0;
      var newActions = 0;
      showAppNotice(
        context,
        '旧提示',
        actionLabel: '撤销',
        onAction: () => oldActions++,
      );
      await tester.pumpAndSettle();
      final element = tester.element(_notice);
      await tester.tap(find.byTooltip('关闭通知'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      final before = _slide(tester);
      final beforeOpacity = _opacity(tester);
      showAppNotice(
        context,
        '新提示',
        duration: const Duration(seconds: 1),
        actionLabel: '撤销',
        onAction: () => newActions++,
      );
      await tester.pump();
      expect(tester.element(_notice), same(element));
      expect(_slide(tester), closeTo(before, .000001));
      expect(_opacity(tester), closeTo(beforeOpacity, .000001));
      expect(find.text('旧提示'), findsNothing);
      await tester.tap(find.text('撤销'));
      expect(oldActions, 0);
      expect(newActions, 1);
      await tester.pump(const Duration(milliseconds: 999));
      expect(_notice, findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1));
      final ignore = find.ancestor(
        of: _notice,
        matching: find.byType(IgnorePointer),
      );
      expect(
        ignore.evaluate().any((e) => (e.widget as IgnorePointer).ignoring),
        isTrue,
      );
      await tester.pump(AppMotion.exit);
      expect(_opacity(tester), closeTo(0, .000001));
      await tester.pump(const Duration(milliseconds: 17));
      expect(_notice, findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'notice settles on inactive and expires without background tickers',
    (tester) async {
      final context = await mountNotice(tester);
      showAppNotice(context, '后台前', duration: const Duration(seconds: 1));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      await tester.pump();
      expect(_slide(tester), 0);
      expect(_opacity(tester), 1);
      expect(tester.binding.transientCallbackCount, 0);
      await tester.pump(const Duration(seconds: 1));
      expect(_notice, findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(tester.binding.transientCallbackCount, 0);
    },
  );

  testWidgets(
    'live reduced-motion and hidden overlay finish an exiting notice safely',
    (tester) async {
      final mode = ValueNotifier(0);
      addTearDown(mode.dispose);
      late BuildContext target;
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => ValueListenableBuilder<int>(
            valueListenable: mode,
            builder: (context, mode, _) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(disableAnimations: mode == 1),
              child: TickerMode(enabled: mode != 2, child: child!),
            ),
          ),
          home: Builder(
            builder: (context) {
              target = context;
              return const Scaffold();
            },
          ),
        ),
      );
      for (final next in [1, 2]) {
        showAppNotice(target, '隐藏途中');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 90));
        await tester.tap(find.byTooltip('关闭通知'));
        await tester.pump();
        mode.value = next;
        await tester.pump();
        await tester.pump();
        expect(_notice, findsNothing);
        expect(tester.binding.transientCallbackCount, 0);
        expect(tester.takeException(), isNull);
        mode.value = 0;
        await tester.pump();
      }
    },
  );

  testWidgets('television notice finishes within the existing 200ms limit', (
    tester,
  ) async {
    late BuildContext target;
    await tester.pumpWidget(
      _frame(
        Builder(
          builder: (context) {
            target = context;
            return const Scaffold();
          },
        ),
        television: true,
      ),
    );
    showAppNotice(target, '电视提示');
    await tester.pump();
    await tester.pump(AppMotion.televisionMax);
    expect(_slide(tester), 0);
    expect(_opacity(tester), 1);
    await tester.tap(find.byTooltip('关闭通知'));
    await tester.pump();
    await tester.pump(AppMotion.televisionMax);
    expect(_opacity(tester), closeTo(0, .000001));
    await tester.pump(const Duration(milliseconds: 17));
    expect(_notice, findsNothing);
  });

  testWidgets(
    'skeleton region shares one ticker without rebuilding or moving content',
    (tester) async {
      var builds = 0;
      late Animation<double> opacity;
      final marker = GlobalKey();
      await tester.pumpWidget(
        _frame(
          SkeletonPulse(
            active: true,
            builder: (context, animation) {
              builds++;
              opacity = animation;
              return Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('正在加载'),
                    for (var i = 0; i < 3; i++)
                      FadeTransition(
                        opacity: animation,
                        child: SizedBox(
                          key: i == 0 ? marker : null,
                          width: 100,
                          height: 60,
                          child: const ColoredBox(color: Colors.grey),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      );
      final rect = tester.getRect(find.byKey(marker));
      final count = builds;
      expect(opacity.value, 1);
      expect(tester.binding.transientCallbackCount, 1);
      await tester.pump(const Duration(milliseconds: 800));
      expect(opacity.value, closeTo(.72, .00001));
      expect(builds, count);
      expect(tester.getRect(find.byKey(marker)), rect);
      expect(
        find.ancestor(
          of: find.text('正在加载'),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is FadeTransition && identical(widget.opacity, opacity),
          ),
        ),
        findsNothing,
      );
      await tester.pump(const Duration(milliseconds: 800));
      expect(opacity.value, closeTo(1, .00001));
      await tester.pumpWidget(const SizedBox());
      expect(tester.binding.transientCallbackCount, 0);
    },
  );

  for (final mode in [
    'reduced',
    'accessible',
    'hidden',
    'inactive',
    'television',
  ]) {
    testWidgets('skeleton stops and restores original paint for $mode', (
      tester,
    ) async {
      late Animation<double> opacity;
      Widget pulse(bool active) => SkeletonPulse(
        active: active,
        builder: (_, animation) {
          opacity = animation;
          return FadeTransition(
            opacity: animation,
            child: const SizedBox(width: 100, height: 60),
          );
        },
      );
      await tester.pumpWidget(_frame(pulse(true)));
      await tester.pump(const Duration(milliseconds: 400));
      expect(opacity.value, lessThan(1));
      await tester.pumpWidget(
        _frame(
          pulse(mode != 'inactive'),
          reduced: mode == 'reduced',
          accessible: mode == 'accessible',
          hidden: mode == 'hidden',
          television: mode == 'television',
        ),
      );
      await tester.pump();
      expect(opacity.value, 1);
      expect(tester.binding.transientCallbackCount, 0);
      await tester.pump(const Duration(seconds: 3));
      expect(opacity.value, 1);
      await tester.pumpWidget(_frame(pulse(true)));
      await tester.pump(const Duration(milliseconds: 400));
      expect(opacity.value, lessThan(1));
      await tester.pumpWidget(const SizedBox());
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'skeleton pauses under a route and while application is inactive',
    (tester) async {
      late Animation<double> opacity;
      late BuildContext target;
      await tester.pumpWidget(
        _frame(
          SkeletonPulse(
            active: true,
            builder: (context, animation) {
              opacity = animation;
              target = context;
              return FadeTransition(
                opacity: animation,
                child: const SizedBox.expand(),
              );
            },
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 400));
      final dialog = showDialog<void>(
        context: target,
        builder: (_) => const AlertDialog(content: Text('覆盖')),
      );
      await tester.pumpAndSettle();
      expect(opacity.value, 1);
      expect(tester.binding.transientCallbackCount, 0);
      Navigator.of(target).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await dialog;
      await tester.pump(const Duration(milliseconds: 400));
      expect(opacity.value, lessThan(1));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      await tester.pump();
      expect(opacity.value, 1);
      expect(tester.binding.transientCallbackCount, 0);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(opacity.value, lessThan(1));
      await tester.pumpWidget(const SizedBox());
      expect(tester.binding.transientCallbackCount, 0);
    },
  );
}
