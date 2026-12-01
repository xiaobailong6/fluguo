import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/widgets/glass/glass_feedback.dart';
import 'package:duanju_app/ui/widgets/glass/glass_selection_track.dart';
import 'package:duanju_app/ui/widgets/paint_scale.dart';
import 'package:duanju_app/ui/widgets/state_icon.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

Widget _frame(
  Widget child, {
  bool hidden = false,
  bool reduced = false,
  FormFactor formFactor = FormFactor.phone,
}) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: reduced),
    child: TickerMode(
      enabled: !hidden,
      child: AppScope(
        repository: FakeRepository(),
        formFactor: formFactor,
        child: Center(child: child),
      ),
    ),
  ),
);

double _pressScale(WidgetTester tester) =>
    tester.widget<PaintScale>(find.byType(PaintScale)).scale;

double _iconScale(WidgetTester tester) => tester
    .widget<Transform>(
      find.descendant(
        of: find.byType(StateIcon),
        matching: find.byType(Transform),
      ),
    )
    .transform
    .entry(0, 0);

void main() {
  testWidgets('绘制缩放保持原命中、语义矩形与锚点，无外扩点击区域', (tester) async {
    final key = GlobalKey();
    var taps = 0;
    final semantics = tester.ensureSemantics();
    Widget button(double scale) => PaintScale(
      scale: scale,
      child: Semantics(
        key: key,
        label: 'fixed target',
        button: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => taps++,
          child: const SizedBox(width: 100, height: 60),
        ),
      ),
    );
    await tester.pumpWidget(_frame(button(1)));
    final rect = tester.getRect(find.byKey(key));
    final semanticsRect = tester.getSemantics(find.byKey(key)).rect;
    for (final scale in [.96, 1.008, 1.0]) {
      await tester.pumpWidget(_frame(button(scale)));
      expect(tester.getRect(find.byKey(key)), rect);
      expect(tester.getSemantics(find.byKey(key)).rect, semanticsRect);
      await tester.tapAt(Offset(rect.left + .5, rect.center.dy));
      final afterInside = taps;
      await tester.tapAt(Offset(rect.left - .2, rect.center.dy));
      expect(taps, afterInside);
    }
    expect(taps, 3);
    semantics.dispose();
  });

  testWidgets('按压、释放、快速再按连续，点击立即发生且右键不产生压感', (tester) async {
    var taps = 0;
    var builds = 0;
    await tester.pumpWidget(
      _frame(
        GlassFeedback(
          child: Builder(
            builder: (_) {
              builds++;
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => taps++,
                child: const SizedBox(width: 100, height: 60),
              );
            },
          ),
        ),
      ),
    );
    final center = tester.getCenter(find.byType(GlassFeedback));
    final press = await tester.startGesture(center);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final before = _pressScale(tester);
    expect(before, lessThan(.99));
    await press.up();
    expect(taps, 1);
    await tester.pump();
    expect(_pressScale(tester), closeTo(before, 1e-9));
    await tester.pump(const Duration(milliseconds: 48));
    final release = _pressScale(tester);
    final again = await tester.startGesture(center);
    await tester.pump();
    expect(_pressScale(tester), closeTo(release, 1e-9));
    await tester.pump(const Duration(milliseconds: 20));
    await again.cancel();
    await tester.pumpAndSettle();
    expect(taps, 1);
    expect(_pressScale(tester), 1);
    expect(builds, 1);
    final right = await tester.startGesture(
      center,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryButton,
    );
    await tester.pumpAndSettle();
    expect(_pressScale(tester), 1);
    await right.up();
    expect(taps, 1);
    expect(tester.binding.transientCallbackCount, 0);
  });

  for (final mode in ['hidden', 'reduced', 'inactive', 'disabled']) {
    testWidgets('按住期间 $mode 结束动画与旧按压，恢复后不补播', (tester) async {
      Widget button({bool enabled = true}) => GlassFeedback(
        enabled: enabled,
        child: const SizedBox(width: 100, height: 60),
      );
      await tester.pumpWidget(_frame(button()));
      final press = await tester.startGesture(
        tester.getCenter(find.byType(GlassFeedback)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      expect(_pressScale(tester), lessThan(1));
      if (mode == 'inactive') {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
      } else {
        await tester.pumpWidget(
          _frame(
            button(enabled: mode != 'disabled'),
            hidden: mode == 'hidden',
            reduced: mode == 'reduced',
          ),
        );
      }
      expect(_pressScale(tester), 1);
      expect(tester.binding.transientCallbackCount, 0);
      await press.cancel();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(_frame(button()));
      expect(_pressScale(tester), 1);
      expect(tester.binding.transientCallbackCount, 0);
    });
  }

  testWidgets('键盘触发仍只执行一次，焦点与原按钮实例保留', (tester) async {
    final focus = FocusNode();
    final key = GlobalKey();
    var taps = 0;
    await tester.pumpWidget(
      _frame(
        GlassFeedback(
          child: TextButton(
            key: key,
            focusNode: focus,
            onPressed: () => taps++,
            child: const Text('button'),
          ),
        ),
      ),
    );
    focus.requestFocus();
    await tester.pumpAndSettle();
    final element = key.currentContext;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(taps, 1);
    expect(focus.hasFocus, isTrue);
    expect(key.currentContext, same(element));
    expect(_pressScale(tester), 1);
    await tester.pumpWidget(const SizedBox());
    focus.dispose();
  });

  testWidgets('图标快速切换沿用当前帧，失活立即归位且不恢复旧图标', (tester) async {
    Widget icon(IconData data) => StateIcon(data, semanticLabel: 'latest');
    await tester.pumpWidget(_frame(icon(Icons.play_arrow)));
    await tester.pumpWidget(_frame(icon(Icons.pause)));
    await tester.pump(const Duration(milliseconds: 45));
    final before = _iconScale(tester);
    await tester.pumpWidget(_frame(icon(Icons.play_arrow)));
    expect(_iconScale(tester), closeTo(before, 1e-9));
    expect(find.byIcon(Icons.pause), findsNothing);
    expect(find.byIcon(Icons.play_arrow), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(_iconScale(tester), 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('胶囊只刷新装饰，按钮实例布局不变，电视在200ms落位', (tester) async {
    var builds = 0;
    var selected = 0;
    late StateSetter update;
    final keys = List.generate(3, (_) => GlobalKey());
    await tester.pumpWidget(
      _frame(
        StatefulBuilder(
          builder: (context, setState) {
            update = setState;
            return SizedBox(
              width: 300,
              child: GlassSelectionTrack(
                context: context,
                selectedIndex: selected,
                height: 48,
                children: [
                  for (var i = 0; i < 3; i++)
                    Builder(
                      builder: (_) {
                        builds++;
                        return SizedBox(
                          key: keys[i],
                          height: 48,
                          child: Text('tab$i'),
                        );
                      },
                    ),
                ],
              ),
            );
          },
        ),
        formFactor: FormFactor.television,
      ),
    );
    final rects = [for (final key in keys) tester.getRect(find.byKey(key))];
    final elements = [for (final key in keys) key.currentContext];
    update(() => selected = 2);
    await tester.pump();
    final changedBuilds = builds;
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      expect(builds, changedBuilds);
      for (var j = 0; j < keys.length; j++) {
        expect(keys[j].currentContext, same(elements[j]));
        expect(tester.getRect(find.byKey(keys[j])), rects[j]);
      }
    }
    final indicator = find.byKey(const ValueKey('liquid-nav-indicator'));
    expect(tester.getRect(indicator), rects[2]);
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('胶囊隐藏与减少动画中途立即归位，恢复不补播', (tester) async {
    Widget frame(int selected, {bool hidden = false, bool reduced = false}) =>
        _frame(
          Builder(
            builder: (context) => SizedBox(
              width: 300,
              child: GlassSelectionTrack(
                context: context,
                selectedIndex: selected,
                height: 48,
                children: const [Text('a'), Text('b'), Text('c')],
              ),
            ),
          ),
          hidden: hidden,
          reduced: reduced,
        );
    final indicator = find.byKey(const ValueKey('liquid-nav-indicator'));
    await tester.pumpWidget(frame(0));
    final start = tester.getRect(indicator);
    await tester.pumpWidget(frame(2));
    await tester.pump(const Duration(milliseconds: 40));
    await tester.pumpWidget(frame(2, hidden: true));
    expect(tester.getRect(indicator), start.shift(const Offset(200, 0)));
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pumpWidget(frame(2));
    await tester.pumpWidget(frame(0));
    await tester.pump(const Duration(milliseconds: 40));
    await tester.pumpWidget(frame(0, reduced: true));
    expect(tester.getRect(indicator), start);
    expect(tester.binding.transientCallbackCount, 0);
  });
}
