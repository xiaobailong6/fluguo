import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/explore/explore_hero.dart';
import 'package:duanju_app/ui/widgets/button_feedback.dart';
import 'package:duanju_app/ui/widgets/cover_image.dart';
import 'package:duanju_app/ui/widgets/drama_tile.dart';
import 'package:duanju_app/ui/widgets/glass/glass_feedback.dart';
import 'package:duanju_app/ui/widgets/glass/glass_surface.dart';
import 'package:duanju_app/ui/widgets/paint_scale.dart';
import 'package:duanju_app/ui/widgets/status_mark.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'ui_performance_test.dart' show mountShell;

Widget frame(Widget child, {bool reduced = false, bool hidden = false}) =>
    MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduced),
        child: AppScope(
          repository: FakeRepository(),
          formFactor: FormFactor.phone,
          child: TickerMode(
            enabled: !hidden,
            child: Scaffold(body: Center(child: child)),
          ),
        ),
      ),
    );

Finder feedbackFor(Finder target) =>
    find.ancestor(of: target, matching: find.byType(GlassFeedback)).first;
double scaleOf(WidgetTester tester, Finder feedback) => tester
    .widget<PaintScale>(
      find.descendant(of: feedback, matching: find.byType(PaintScale)).first,
    )
    .scale;

Future<(double, double)> releaseFrames(
  WidgetTester tester,
  Finder feedback,
) async {
  var minimum = 1.0;
  var maximum = 1.0;
  await tester.pump();
  for (var i = 0; i < 26; i++) {
    await tester.pump(const Duration(milliseconds: 8));
    final value = scaleOf(tester, feedback);
    if (value < minimum) minimum = value;
    if (value > maximum) maximum = value;
  }
  expect(scaleOf(tester, feedback), 1);
  return (minimum, maximum);
}

void main() {
  testWidgets('下载卡片进入选择及连续切换不等动画，徽标在固定槽位内落位', (tester) async {
    bool? selected;
    late StateSetter update;
    await tester.pumpWidget(
      frame(
        StatefulBuilder(
          builder: (context, setState) {
            update = setState;
            return ProgressPoster(
              drama: drama('selection'),
              width: 160,
              progress: .3,
              caption: '已下载',
              cover: const ColoredBox(color: Colors.grey),
              selected: selected,
              showMenuButton: false,
              onTap: () => update(() => selected = selected != true),
              onLongPress: () => update(() => selected = true),
            );
          },
        ),
      ),
    );
    final poster = find.byType(ProgressPoster);
    final rect = tester.getRect(poster);
    await tester.longPress(poster);
    expect(selected, isTrue);
    await tester.pump();
    final marks = find.descendant(
      of: poster,
      matching: find.byType(StatusMark),
    );
    final circles = marks.evaluate().where(
      (e) => (e.widget as StatusMark).visible && (e.widget as StatusMark).scale,
    );
    expect(circles.length, greaterThanOrEqualTo(1));
    final scales = tester.widgetList<PaintScale>(
      find.descendant(of: marks, matching: find.byType(PaintScale)),
    );
    expect(scales.any((s) => s.scale < 1), isTrue);
    update(() => selected = false);
    await tester.pump(const Duration(milliseconds: 25));
    update(() => selected = true);
    await tester.pump(const Duration(milliseconds: 25));
    update(() => selected = null);
    await tester.pumpAndSettle();
    expect(tester.getRect(poster), rect);
    expect(find.byIcon(Icons.check_rounded), findsNothing);
    expect(tester.binding.transientCallbackCount, 0);
  });
  testWidgets('推荐卡真实按钮的首帧前轻点立即执行，且有可见收缩与回弹', (tester) async {
    var plays = 0;
    await tester.pumpWidget(
      frame(
        SizedBox(
          width: 390,
          child: ExploreHero(
            drama: drama('hero'),
            kicker: '推荐',
            meta: '共 12 集',
            action: '立即观看',
            onPlay: () => plays++,
            onDetail: () {},
          ),
        ),
      ),
    );
    final button = find.widgetWithText(FilledButton, '立即观看');
    final feedback = feedbackFor(button);
    final bounds = tester.getRect(button);
    final gesture = await tester.startGesture(bounds.center);
    await gesture.up();
    expect(plays, 1);
    final (minimum, maximum) = await releaseFrames(tester, feedback);
    expect(minimum, lessThan(.985));
    expect(maximum, greaterThan(1.001));
    expect(maximum, lessThanOrEqualTo(1.008));
    expect(tester.getRect(button), bounds);
    debugPrint('hero quick tap: min=$minimum max=$maximum settled=1');
    await tester.pumpAndSettle();
  });

  testWidgets('实际短剧页面立即观看、分类和底栏接入按压绘制', (tester) async {
    final store = await openStore();
    await mountShell(tester, store);
    final targets = [
      find.widgetWithText(FilledButton, '立即观看'),
      find.text('全部').first,
      find.byKey(const ValueKey('nav-explore')),
    ];
    for (final target in targets) {
      final feedback = feedbackFor(target);
      final gesture = await tester.startGesture(tester.getCenter(target));
      await tester.pump(kPressTimeout + const Duration(milliseconds: 1));
      await tester.pump(const Duration(milliseconds: 120));
      expect(scaleOf(tester, feedback), lessThan(.98));
      await gesture.cancel();
      await tester.pumpAndSettle();
      expect(scaleOf(tester, feedback), 1);
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('海报与菜单分别回弹，44px边角可点，菜单锚点不随绘制移动', (tester) async {
    var opens = 0;
    Offset? anchor;
    await tester.pumpWidget(
      frame(
        SizedBox(
          width: 160,
          child: DramaTile(
            drama: drama('poster', title: 'poster'),
            onTap: () => opens++,
            onMore: (value) => anchor = value,
          ),
        ),
      ),
    );
    final title = find.text('poster');
    final posterFeedback = feedbackFor(title);
    await tester.tap(title);
    expect(opens, 1);
    final (minimum, _) = await releaseFrames(tester, posterFeedback);
    expect(minimum, lessThan(.985));
    final menu = find.byTooltip('追剧菜单');
    final menuFeedback = feedbackFor(menu);
    final glass = find.descendant(
      of: menu,
      matching: find.byType(GlassSurface),
    );
    final visual = tester.getRect(glass);
    final rect = tester.getRect(menu);
    expect(rect.size, const Size(44, 44));
    // 触控区左下角在 30px 圆钮之外，也必须驱动同一个反馈。
    final gesture = await tester.startGesture(
      rect.bottomLeft + const Offset(3, -3),
    );
    await tester.pump(kPressTimeout + const Duration(milliseconds: 1));
    await tester.pump(const Duration(milliseconds: 120));
    expect(scaleOf(tester, menuFeedback), lessThan(.98));
    expect(scaleOf(tester, posterFeedback), 1);
    expect(tester.getRect(glass), visual);
    await gesture.up();
    expect(opens, 1);
    expect(anchor, visual.bottomRight);
    await tester.pumpAndSettle();
  });

  testWidgets('海报长按、子按钮和滚动取消不补播点击反馈', (tester) async {
    var taps = 0;
    var holds = 0;
    var retries = 0;
    await tester.pumpWidget(
      frame(
        SizedBox(
          height: 400,
          width: 180,
          child: SingleChildScrollView(
            child: Column(
              children: [
                ProgressPoster(
                  drama: drama('poster', title: 'poster'),
                  width: 160,
                  progress: 0,
                  caption: '等待',
                  cover: Center(
                    child: IconButton(
                      onPressed: () => retries++,
                      icon: const Icon(Icons.refresh),
                    ),
                  ),
                  onTap: () => taps++,
                  onLongPress: () => holds++,
                  showMenuButton: false,
                ),
                const SizedBox(height: 800),
              ],
            ),
          ),
        ),
      ),
    );
    final title = find.text('poster');
    final feedback = feedbackFor(title);
    await tester.tap(find.byIcon(Icons.refresh));
    expect(retries, 1);
    final (retryMin, _) = await releaseFrames(tester, feedback);
    expect(retryMin, 1);
    await tester.longPress(title);
    expect(holds, 1);
    expect(taps, 0);
    await tester.pumpAndSettle();
    final drag = await tester.startGesture(tester.getCenter(title));
    await drag.moveBy(const Offset(0, -90));
    await tester.pumpAndSettle();
    expect(scaleOf(tester, feedback), 1);
    await drag.up();
    final (cancelMin, _) = await releaseFrames(tester, feedback);
    expect(cancelMin, 1);
    expect(taps, 0);
  });

  for (final mode in ['disabled', 'reduced', 'hidden', 'inactive']) {
    testWidgets('受控按钮 $mode 立即归位，恢复后不重播', (tester) async {
      var taps = 0;
      Widget button({bool enabled = true}) => ButtonFeedback(
        builder: (_, feedback) => FilledButton(
          statesController: feedback,
          onPressed: feedback.wrap(enabled ? () => taps++ : null),
          child: const Text('go'),
        ),
      );
      await tester.pumpWidget(frame(button()));
      final press = await tester.startGesture(
        tester.getCenter(find.text('go')),
      );
      await tester.pump(kPressTimeout + const Duration(milliseconds: 1));
      await tester.pump(const Duration(milliseconds: 50));
      if (mode == 'inactive') {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
      } else {
        await tester.pumpWidget(
          frame(
            button(enabled: mode != 'disabled'),
            reduced: mode == 'reduced',
            hidden: mode == 'hidden',
          ),
        );
        await tester.pump();
      }
      expect(scaleOf(tester, find.byType(GlassFeedback)), 1);
      await press.cancel();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(frame(button()));
      await tester.pumpAndSettle();
      expect(scaleOf(tester, find.byType(GlassFeedback)), 1);
      expect(taps, 0);
      expect(tester.binding.transientCallbackCount, 0);
    });
  }

  testWidgets('受控按钮键盘一次、快速连点与禁用期间均保持原回调', (tester) async {
    var taps = 0;
    final focus = FocusNode();
    await tester.pumpWidget(
      frame(
        ButtonFeedback(
          builder: (_, feedback) => FilledButton(
            statesController: feedback,
            focusNode: focus,
            onPressed: feedback.wrap(() => taps++),
            child: const Text('go'),
          ),
        ),
      ),
    );
    focus.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(taps, 1);
    for (var i = 0; i < 5; i++) {
      await tester.tap(find.text('go'));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(taps, 6);
    await tester.pumpAndSettle();
    expect(scaleOf(tester, find.byType(GlassFeedback)), 1);
    await tester.pumpWidget(const SizedBox());
    focus.dispose();
  });

  testWidgets('追剧角标固定位置，语义立即变化，初次已有状态不重播', (tester) async {
    final semantics = tester.ensureSemantics();
    Widget cover(bool followed, {bool reduced = false}) => frame(
      SizedBox(
        width: 160,
        height: 240,
        child: DramaCover(drama: drama('badge'), followed: followed),
      ),
      reduced: reduced,
    );
    await tester.pumpWidget(cover(true));
    final mark = find.ancestor(
      of: find.byType(FollowHeart),
      matching: find.byType(StatusMark),
    );
    final rect = tester.getRect(find.byType(FollowHeart));
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pumpWidget(cover(false));
    expect(
      tester.getSemantics(find.byType(Scaffold)).toStringDeep(),
      isNot(contains('已追剧')),
    );
    await tester.pump(const Duration(milliseconds: 45));
    await tester.pumpWidget(cover(true));
    expect(
      tester.getSemantics(find.byType(Scaffold)).toStringDeep(),
      contains('已追剧'),
    );
    expect(tester.getRect(find.byType(FollowHeart)), rect);
    await tester.pumpAndSettle();
    expect(scaleOf(tester, mark), 1);
    await tester.pumpWidget(cover(false, reduced: true));
    await tester.pumpWidget(cover(true, reduced: true));
    expect(scaleOf(tester, mark), 1);
    expect(tester.binding.transientCallbackCount, 0);
    semantics.dispose();
  });
}
