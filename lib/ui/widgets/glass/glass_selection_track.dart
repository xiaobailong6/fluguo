import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_motion.dart';
import '../../app_scope.dart';
import '../../app_spring.dart';

/// 单个装饰胶囊保留当前位置与速度；按钮布局和选中回调不参与动画。
class GlassSelectionTrack extends StatefulWidget {
  const GlassSelectionTrack({
    super.key,
    required BuildContext context,
    required this.selectedIndex,
    required this.children,
    required this.height,
  });

  final int selectedIndex;
  final List<Widget> children;
  final double height;

  @override
  State<GlassSelectionTrack> createState() => _GlassSelectionTrackState();
}

class _GlassSelectionTrackState extends State<GlassSelectionTrack>
    with SingleTickerProviderStateMixin {
  late final _position = AppSpring(vsync: this, value: _selected);
  Duration _duration = AppMotion.navigation;

  double get _selected => widget.children.isEmpty
      ? 0
      : widget.selectedIndex.clamp(0, widget.children.length - 1).toDouble();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    context.dependOnInheritedWidgetOfExactType<AppScope>();
    _position.enabled =
        !AppMotion.reduced(context) && TickerMode.valuesOf(context).enabled;
    final duration = AppMotion.of(context, AppMotion.navigation);
    if (duration != _duration && _position.isAnimating) {
      _position.animateTo(_selected, duration: duration, bounce: .14);
    }
    _duration = duration;
  }

  @override
  void didUpdateWidget(GlassSelectionTrack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.children.length != oldWidget.children.length) {
      // 项目增删改变了坐标含义；直接落在新布局的实际选中项。
      _position.jumpTo(_selected);
    } else if (oldWidget.selectedIndex != widget.selectedIndex) {
      _position.animateTo(_selected, duration: _duration, bounce: .14);
    }
  }

  @override
  void dispose() {
    _position.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.children.isEmpty) return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: _position,
      child: Row(
        children: [for (final child in widget.children) Expanded(child: child)],
      ),
      builder: (context, buttons) => LayoutBuilder(
        builder: (context, constraints) {
          final count = widget.children.length;
          final width = constraints.maxWidth / count;
          final position = _position.value.clamp(0.0, count - 1.0);
          final logical = Directionality.of(context) == TextDirection.rtl
              ? count - 1 - position
              : position;
          // 仅移动途中微伸展，落位后恢复原宽；不会改变按钮布局或点击区域。
          final stretch = !_position.isAnimating
              ? 0.0
              : (_position.velocity.abs() / 12).clamp(0.0, 1.0) *
                    math.min(6, width * .06);
          final indicatorWidth = math.min(
            constraints.maxWidth,
            width + stretch * 2,
          );
          final left = (logical * width - stretch).clamp(
            0.0,
            constraints.maxWidth - indicatorWidth,
          );
          return SizedBox(
            height: widget.height,
            child: Stack(
              children: [
                Positioned(
                  left: left,
                  top: 0,
                  width: indicatorWidth,
                  height: widget.height,
                  child: IgnorePointer(
                    child: ExcludeSemantics(
                      child: DecoratedBox(
                        key: const ValueKey('liquid-nav-indicator'),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(
                            widget.height / 2,
                          ),
                          color: colors.secondaryContainer,
                          border: Border.all(
                            color: colors.onSecondaryContainer.withValues(
                              alpha: .08,
                            ),
                          ),
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              Color.alphaBlend(
                                Colors.white.withValues(alpha: .08),
                                colors.secondaryContainer,
                              ),
                              colors.secondaryContainer,
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                buttons!,
              ],
            ),
          );
        },
      ),
    );
  }
}
