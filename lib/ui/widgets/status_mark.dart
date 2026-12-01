import 'package:flutter/material.dart';

import '../app_motion.dart';
import '../app_scope.dart';
import '../app_spring.dart';
import 'paint_scale.dart';

/// 定尺寸装饰标记，只改变绘制。当前语义立即更新；已有标记首次挂载不重播。
class StatusMark extends StatefulWidget {
  const StatusMark({
    super.key,
    required this.visible,
    required this.child,
    this.scale = true,
  });

  final bool visible;
  final bool scale;
  final Widget child;

  @override
  State<StatusMark> createState() => _StatusMarkState();
}

class _StatusMarkState extends State<StatusMark>
    with SingleTickerProviderStateMixin {
  late final _presence = AppSpring(vsync: this, value: widget.visible ? 1 : 0);
  Duration _duration = AppMotion.state;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    context.dependOnInheritedWidgetOfExactType<AppScope>();
    _duration = AppMotion.of(context, AppMotion.state);
    _presence.enabled =
        !AppMotion.reduced(context) && TickerMode.valuesOf(context).enabled;
  }

  @override
  void didUpdateWidget(StatusMark oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.visible != widget.visible) {
      _presence.animateTo(
        widget.visible ? 1 : 0,
        duration: _duration,
        bounce: widget.visible ? .35 : 0,
      );
    }
  }

  @override
  void dispose() {
    _presence.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ExcludeSemantics(
      excluding: !widget.visible,
      child: AnimatedBuilder(
        animation: _presence,
        child: widget.child,
        builder: (context, child) => !widget.visible && _presence.value <= 0
            ? const SizedBox.shrink()
            : Opacity(
                // 新状态的读屏语义不等淡入进度；透明旧标记不参与语义。
                alwaysIncludeSemantics: widget.visible,
                opacity: _presence.value.clamp(0.0, 1.0),
                child: PaintScale(
                  scale: widget.scale
                      ? (.86 + .14 * _presence.value).clamp(.86, 1.025)
                      : 1,
                  child: child!,
                ),
              ),
      ),
    ),
  );
}
