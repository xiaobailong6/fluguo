import 'package:flutter/material.dart';

/// 借鉴 Prism Slider 的 activation 绘制反馈，沿用 Material 的布局与输入。
/// 仅改变滑块头，轨道、数值、手势和跳转时机仍由原 Slider 控制。
class PressSliderThumb extends RoundSliderThumbShape {
  const PressSliderThumb({
    required super.enabledThumbRadius,
    this.animate = true,
    this.restingRadius,
    this.activeRadius,
  });

  final bool animate;
  final double? restingRadius;
  final double? activeRadius;

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    final activation = animate
        ? Curves.easeOutCubic.transform(
            activationAnimation.value.clamp(0.0, 1.0),
          )
        : 0.0;
    final rest = restingRadius ?? enabledThumbRadius;
    final active = activeRadius ?? rest * 1.18;
    final radius = rest + (active - rest) * activation;
    final scale = animate && enabledThumbRadius > 0
        ? 1 + (radius / enabledThumbRadius - 1) * enableAnimation.value
        : 1.0;
    final canvas = context.canvas;
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.scale(scale);
    canvas.translate(-center.dx, -center.dy);
    super.paint(
      context,
      center,
      activationAnimation: activationAnimation,
      enableAnimation: enableAnimation,
      isDiscrete: isDiscrete,
      labelPainter: labelPainter,
      parentBox: parentBox,
      sliderTheme: sliderTheme,
      textDirection: textDirection,
      value: value,
      textScaleFactor: textScaleFactor,
      sizeWithOverflow: sizeWithOverflow,
    );
    canvas.restore();
  }
}
