import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 只缩放绘制；命中、语义矩形与弹窗锚点仍使用原布局坐标。
class PaintScale extends SingleChildRenderObjectWidget {
  const PaintScale({super.key, required this.scale, required super.child});

  final double scale;

  @override
  RenderObject createRenderObject(BuildContext context) => _PaintScale(scale);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderObject renderObject,
  ) {
    (renderObject as _PaintScale).scale = scale;
  }
}

class _PaintScale extends RenderProxyBox {
  _PaintScale(this._scale);

  double _scale;

  set scale(double value) {
    if (_scale == value) return;
    _scale = value;
    markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_scale == 1 || size.isEmpty) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    final center = size.center(Offset.zero);
    final transform = Matrix4.diagonal3Values(
      _scale,
      _scale,
      1,
    )..setTranslationRaw(center.dx * (1 - _scale), center.dy * (1 - _scale), 0);
    layer = context.pushTransform(
      needsCompositing,
      offset,
      transform,
      super.paint,
      oldLayer: layer is TransformLayer ? layer as TransformLayer : null,
    );
  }
}
