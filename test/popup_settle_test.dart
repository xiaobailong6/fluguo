import 'package:duanju_app/ui/app_motion.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/widgets/choice_panel.dart';
import 'package:duanju_app/ui/widgets/glass/glass_dialog.dart';
import 'package:duanju_app/ui/widgets/glass/glass_popup_transition.dart';
import 'package:duanju_app/ui/widgets/glass/glass_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

Transform panelTransform(WidgetTester tester) => tester.widget<Transform>(
  find
      .descendant(
        of: find.byType(GlassPopupTransition),
        matching: find.byType(Transform),
      )
      .first,
);

double panelOpacity(WidgetTester tester) => tester
    .widget<Opacity>(
      find
          .descendant(
            of: find.byType(GlassPopupTransition),
            matching: find.byType(Opacity),
          )
          .first,
    )
    .opacity;

Widget host(
  Widget child, {
  FormFactor form = FormFactor.phone,
  bool reduced = false,
  bool rtl = false,
  double keyboard = 0,
}) => MaterialApp(
  builder: (context, page) => MediaQuery(
    data: MediaQuery.of(context).copyWith(
      disableAnimations: reduced,
      viewInsets: EdgeInsets.only(bottom: keyboard),
    ),
    child: Directionality(
      textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
      child: AppScope(
        repository: FakeRepository(),
        formFactor: form,
        child: page!,
      ),
    ),
  ),
  home: Scaffold(body: child),
);

void main() {
  testWidgets('位移单调收尾，透明度、布局和正文实例保持原行为', (tester) async {
    final animation = AnimationController(vsync: tester);
    addTearDown(animation.dispose);
    const bodyKey = ValueKey('body');
    var builds = 0;
    await tester.pumpWidget(
      host(
        Center(
          child: GlassPopupTransition(
            animation: animation,
            child: Builder(
              builder: (_) {
                builds++;
                return const SizedBox(key: bodyKey, width: 160, height: 90);
              },
            ),
          ),
        ),
      ),
    );
    final element = tester.element(find.byKey(bodyKey));
    final layout = tester.getRect(find.byType(GlassPopupTransition));
    var previousY = 10.0;
    for (var frame = 0; frame <= 100; frame++) {
      animation.value = frame / 100;
      await tester.pump();
      final matrix = panelTransform(tester).transform;
      final y = matrix.storage[13];
      expect(y, inInclusiveRange(0, 10));
      expect(y, lessThanOrEqualTo(previousY));
      expect(matrix.storage[0], 1);
      expect(matrix.storage[5], 1);
      expect(tester.getRect(find.byType(GlassPopupTransition)), layout);
      expect(tester.getSize(find.byKey(bodyKey)), const Size(160, 90));
      expect(tester.element(find.byKey(bodyKey)), same(element));
      expect(
        panelOpacity(tester),
        closeTo(AppMotion.curve.transform(frame / 100), 1e-9),
      );
      previousY = y;
    }
    expect(previousY, 0);
    expect(builds, 1);
    // 起止都没有突兀的速度截断，末段精确归位。
    animation.value = .0001;
    await tester.pump();
    expect(10 - panelTransform(tester).transform.storage[13], lessThan(.00001));
    animation.value = .9999;
    await tester.pump();
    expect(panelTransform(tester).transform.storage[13], lessThan(.00001));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('途中反向保持当帧位移和透明度，没有独立的收尾ticker', (tester) async {
    final animation = AnimationController(
      vsync: tester,
      duration: AppMotion.enter,
      reverseDuration: AppMotion.exit,
    );
    addTearDown(animation.dispose);
    await tester.pumpWidget(
      host(
        Center(
          child: GlassPopupTransition(
            animation: animation,
            child: const SizedBox(width: 100, height: 60),
          ),
        ),
      ),
    );
    animation.forward();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    final before = panelTransform(tester).transform.storage[13];
    final opacity = panelOpacity(tester);
    animation.reverse();
    await tester.pump();
    expect(panelTransform(tester).transform.storage[13], before);
    expect(panelOpacity(tester), opacity);
    await tester.pump(const Duration(milliseconds: 20));
    final reversed = panelTransform(tester).transform.storage[13];
    expect(reversed, greaterThan(before));
    animation.forward();
    await tester.pump();
    expect(panelTransform(tester).transform.storage[13], reversed);
    await tester.pumpAndSettle();
    expect(panelTransform(tester).transform.storage[13], 0);
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final at in [45, 120, 270]) {
    testWidgets('真实对话框入场${at}ms选择立即返回，退场清理后可以重开', (tester) async {
      late BuildContext anchor;
      var backgroundTaps = 0;
      await tester.pumpWidget(
        host(
          Builder(
            builder: (context) {
              anchor = context;
              return TextButton(
                onPressed: () => backgroundTaps++,
                child: const Text('page'),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      final originalBarriers = find.byType(ModalBarrier).evaluate().length;
      var submissions = 0;
      int? value;
      final result = showGlassDialog<int>(
        anchor,
        builder: (context) => GlassDialogBody(
          title: '确认操作',
          actions: [
            FilledButton(
              onPressed: () {
                submissions++;
                Navigator.pop(context, 7);
              },
              child: const Text('确定'),
            ),
          ],
        ),
      );
      result.then((result) => value = result);
      await tester.pump();
      await tester.pump(Duration(milliseconds: at));
      final route = ModalRoute.of(tester.element(find.text('确定')))!;
      var removed = false;
      route.completed.then((_) => removed = true);
      final position = panelTransform(tester).transform.storage[13];
      await tester.tap(find.text('确定'));
      await tester.pump();
      expect(value, 7);
      expect(submissions, 1);
      expect(removed, isFalse);
      expect(
        panelTransform(tester).transform.storage[13],
        closeTo(position, .001),
      );
      await tester.pumpAndSettle();
      expect(removed, isTrue);
      expect(find.byType(GlassPopupTransition), findsNothing);
      // 首页路由自身也有透明 barrier；只要求弹窗的 barrier 已清理。
      expect(find.byType(ModalBarrier), findsNWidgets(originalBarriers));
      expect(tester.binding.transientCallbackCount, 0);
      await tester.tap(find.text('page'));
      await tester.pumpAndSettle();
      expect(backgroundTaps, 1);
      final again = showGlassDialog<void>(
        anchor,
        builder: (_) => const GlassDialogBody(title: '重新打开'),
      );
      await tester.pumpAndSettle();
      expect(find.text('重新打开'), findsOneWidget);
      await tester.tapAt(const Offset(2, 2));
      await tester.pumpAndSettle();
      await again;
      expect(find.byType(GlassPopupTransition), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final reduced in [false, true]) {
    testWidgets('电视时长与减少动画 reduced=$reduced，焦点仍能激活选项', (tester) async {
      late BuildContext anchor;
      await tester.pumpWidget(
        host(
          Builder(
            builder: (context) {
              anchor = context;
              return const Text('page');
            },
          ),
          form: FormFactor.television,
          reduced: reduced,
        ),
      );
      final result = showChoicePanel<int>(
        context: anchor,
        title: '选择来源',
        options: const [ChoiceOption(1, 'one'), ChoiceOption(2, 'two')],
        selected: 1,
        grid: ChoiceGrid.sources,
      );
      await tester.pump();
      final route = ModalRoute.of(tester.element(find.text('one')))!;
      expect(
        route.transitionDuration,
        reduced ? Duration.zero : AppMotion.televisionMax,
      );
      expect(
        route.reverseTransitionDuration,
        reduced ? Duration.zero : AppMotion.televisionMax,
      );
      await tester.pumpAndSettle();
      if (!reduced) expect(panelTransform(tester).transform.storage[12], 0);
      expect(FocusManager.instance.primaryFocus, isNotNull);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(await result, 1);
      expect(find.byType(GlassPopupTransition), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final rtl in [false, true]) {
    testWidgets('键盘弹出时锚点与边界保持有效 rtl=$rtl', (tester) async {
      late BuildContext anchor;
      await tester.pumpWidget(
        host(
          Align(
            alignment: Alignment.centerRight,
            child: Builder(
              builder: (context) {
                anchor = context;
                return const SizedBox(width: 50, height: 40);
              },
            ),
          ),
          rtl: rtl,
          keyboard: 260,
        ),
      );
      final result = showGlassSelector<int>(
        anchor: anchor,
        menuKey: const ValueKey('menu'),
        selected: 1,
        options: const [ChoiceOption(1, 'one'), ChoiceOption(2, 'two')],
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      final size = tester.getSize(find.byKey(const ValueKey('menu')));
      await tester.pumpAndSettle();
      final rect = tester.getRect(find.byKey(const ValueKey('menu')));
      expect(rect.size, size);
      expect(rect.left, greaterThanOrEqualTo(12));
      expect(rect.right, lessThanOrEqualTo(788));
      expect(rect.bottom, lessThanOrEqualTo(340));
      await tester.tap(find.text('two'));
      await tester.pumpAndSettle();
      expect(await result, 2);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('减少动画切换不改对话框尺寸且立即完整显示', (tester) async {
    final animation = AnimationController(vsync: tester, value: .35);
    addTearDown(animation.dispose);
    const bodyKey = ValueKey('content');
    Widget frame(bool reduced) => host(
      Center(
        child: GlassPopupTransition(
          animation: animation,
          child: const SizedBox(key: bodyKey, width: 200, height: 80),
        ),
      ),
      reduced: reduced,
    );
    await tester.pumpWidget(frame(false));
    final size = tester.getSize(find.byKey(bodyKey));
    await tester.pumpWidget(frame(true));
    expect(tester.getSize(find.byKey(bodyKey)), size);
    expect(find.byType(Opacity), findsNothing);
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
