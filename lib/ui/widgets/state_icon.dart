import 'package:flutter/material.dart';

import '../app_motion.dart';
import '../app_scope.dart';
import '../app_spring.dart';

/// 借鉴上游 ToggleIconSwitcher 的轻缩放反馈，但只保留当前图标。
/// 按钮、焦点和语义立即反映最新状态，快速切换不会积累退出图标。
class StateIcon extends StatefulWidget {
  const StateIcon(
    this.icon, {
    super.key,
    this.size,
    this.color,
    this.semanticLabel,
  });
  final IconData icon;
  final double? size;
  final Color? color;
  final String? semanticLabel;

  @override
  State<StateIcon> createState() => _StateIconState();
}

class _StateIconState extends State<StateIcon>
    with SingleTickerProviderStateMixin {
  late final _spring = AppSpring(vsync: this, value: 1);
  Duration _duration = AppMotion.state;

  bool get _still =>
      AppMotion.reduced(context) || !TickerMode.valuesOf(context).enabled;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    context.dependOnInheritedWidgetOfExactType<AppScope>();
    final duration = AppMotion.of(context, AppMotion.state);
    if (duration != _duration && _spring.isAnimating) {
      _spring.animateTo(1, duration: duration, bounce: .24);
    }
    _duration = duration;
    _spring.enabled = !_still;
  }

  @override
  void didUpdateWidget(StateIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.icon != widget.icon) {
      if (_still) {
        _spring.jumpTo(1);
      } else {
        // 静止时给新图标一次轻压；快速再切换沿用当前运动，不重置位置或速度。
        if (!_spring.isAnimating) _spring.jumpTo(.86);
        _spring.animateTo(1, duration: _duration, bounce: .24);
      }
    }
  }

  @override
  void dispose() {
    _spring.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _spring,
    child: Icon(
      widget.icon,
      size: widget.size,
      color: widget.color,
      semanticLabel: widget.semanticLabel,
    ),
    builder: (context, child) {
      final value = _still ? 1.0 : _spring.value.clamp(.8, 1.035);
      return Opacity(
        opacity: (.6 + .4 * value).clamp(0.0, 1.0),
        child: Transform.scale(
          scale: value,
          transformHitTests: false,
          child: child,
        ),
      );
    },
  );
}
