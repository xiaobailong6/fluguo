import 'package:duanju_app/ui/widgets/press_slider_thumb.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Future<
  ({
    Uint8List resting,
    Uint8List active,
    Uint8List released,
    List<String> events,
  })
>
exercise(
  WidgetTester tester,
  SliderComponentShape shape, {
  required bool rtl,
  required bool vertical,
  bool enabled = true,
  SliderComponentShape Function(bool dragging)? shapeBuilder,
}) async {
  final key = GlobalKey();
  final focus = FocusNode();
  var value = 40.0;
  var dragging = false;
  final events = <String>[];
  await tester.pumpWidget(
    MaterialApp(
      home: Directionality(
        textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
        child: Scaffold(
          body: Center(
            child: RepaintBoundary(
              key: key,
              child: SizedBox(
                width: vertical ? 60 : 300,
                height: vertical ? 300 : 60,
                child: RotatedBox(
                  quarterTurns: vertical ? -1 : 0,
                  child: StatefulBuilder(
                    builder: (context, update) => SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        thumbShape: shapeBuilder?.call(dragging) ?? shape,
                        trackHeight: 4,
                      ),
                      child: Slider(
                        focusNode: focus,
                        value: value,
                        min: 0,
                        max: 100,
                        onChangeStart: enabled
                            ? (v) {
                                events.add('start:$v');
                                update(() => dragging = true);
                              }
                            : null,
                        onChanged: enabled
                            ? (v) {
                                events.add('value:$v');
                                update(() => value = v);
                              }
                            : null,
                        onChangeEnd: enabled
                            ? (v) {
                                events.add('end:$v');
                                update(() => dragging = false);
                              }
                            : null,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  Future<Uint8List> pixels() async => (await tester.runAsync(() async {
    final image =
        await (key.currentContext!.findRenderObject() as RenderRepaintBoundary)
            .toImage(pixelRatio: 1);
    final data = (await image.toByteData())!.buffer.asUint8List();
    image.dispose();
    return data;
  }))!;
  final resting = await pixels();
  final center = tester.getCenter(find.byType(Slider));
  final gesture = await tester.startGesture(center);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 120));
  await gesture.moveBy(vertical ? const Offset(0, -50) : const Offset(50, 0));
  await tester.pumpAndSettle();
  final active = await pixels();
  await gesture.up();
  if (enabled) expect(events.last, 'end:$value');
  await tester.pumpAndSettle();
  final released = await pixels();
  if (enabled) {
    focus.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
  }
  await tester.pumpWidget(const SizedBox());
  focus.dispose();
  return (resting: resting, active: active, released: released, events: events);
}

void main() {
  testWidgets('竖屏滑块保留原6到10半径，完整按住不叠加放大', (tester) async {
    final original = await exercise(
      tester,
      const RoundSliderThumbShape(),
      rtl: false,
      vertical: false,
      shapeBuilder: (dragging) =>
          RoundSliderThumbShape(enabledThumbRadius: dragging ? 10 : 6),
    );
    final animated = await exercise(
      tester,
      const RoundSliderThumbShape(),
      rtl: false,
      vertical: false,
      shapeBuilder: (dragging) => PressSliderThumb(
        enabledThumbRadius: dragging ? 10 : 6,
        restingRadius: 6,
        activeRadius: 10,
      ),
    );
    expect(animated.events, original.events);
    expect(listEquals(animated.resting, original.resting), isTrue);
    expect(listEquals(animated.active, original.active), isTrue);
    expect(listEquals(animated.released, original.released), isTrue);
  });
  for (final rtl in [false, true]) {
    for (final vertical in [false, true]) {
      testWidgets('滑块仅改变按压绘制，静止像素与输入时序一致 rtl=$rtl vertical=$vertical', (
        tester,
      ) async {
        final original = await exercise(
          tester,
          const RoundSliderThumbShape(enabledThumbRadius: 8),
          rtl: rtl,
          vertical: vertical,
        );
        final animated = await exercise(
          tester,
          const PressSliderThumb(enabledThumbRadius: 8),
          rtl: rtl,
          vertical: vertical,
        );
        expect(animated.events, original.events);
        expect(listEquals(animated.resting, original.resting), isTrue);
        expect(listEquals(animated.released, original.released), isTrue);
        expect(listEquals(animated.active, original.active), isFalse);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('减少动画及禁用时绘制与原滑块一致', (tester) async {
    for (final enabled in [false, true]) {
      final original = await exercise(
        tester,
        const RoundSliderThumbShape(enabledThumbRadius: 8),
        rtl: false,
        vertical: false,
        enabled: enabled,
      );
      final still = await exercise(
        tester,
        PressSliderThumb(enabledThumbRadius: 8, animate: !enabled),
        rtl: false,
        vertical: false,
        enabled: enabled,
      );
      expect(still.events, original.events);
      expect(listEquals(still.resting, original.resting), isTrue);
      expect(listEquals(still.active, original.active), isTrue);
      expect(listEquals(still.released, original.released), isTrue);
    }
  });
}
