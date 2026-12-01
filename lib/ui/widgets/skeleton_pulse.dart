import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../app_scope.dart';

/// 一个加载区域共用一次呼吸，只驱动装饰的绘制，不逐帧重建列表。
/// 借鉴 Prism UI 0.1.3 skeleton.dart 的余弦明暗节奏（GPL-3.0）。
class SkeletonPulse extends StatefulWidget {
  const SkeletonPulse({super.key, required this.active, required this.builder});

  final bool active;
  final Widget Function(BuildContext context, Animation<double> opacity)
  builder;

  @override
  State<SkeletonPulse> createState() => _SkeletonPulseState();
}

class _SkeletonPulseState extends State<SkeletonPulse>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  );
  late final _opacity = _controller.drive(const _Pulse());
  bool _allowed = false;
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = context.dependOnInheritedWidgetOfExactType<AppScope>();
    _allowed =
        !MediaQuery.disableAnimationsOf(context) &&
        !MediaQuery.accessibleNavigationOf(context) &&
        TickerMode.valuesOf(context).enabled &&
        (ModalRoute.isCurrentOf(context) ?? true) &&
        scope?.television != true;
    _sync();
  }

  @override
  void didUpdateWidget(SkeletonPulse oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _sync();
  }

  void _sync() {
    if (widget.active && _allowed && _foreground) {
      if (!_controller.isAnimating) _controller.repeat();
    } else {
      _controller.stop();
      // 静止状态恢复原占位颜色，恢复加载时从明亮端平滑开始。
      _controller.value = 0;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _opacity);
}

class _Pulse extends Animatable<double> {
  const _Pulse();

  @override
  double transform(double t) => .86 + .14 * math.cos(2 * math.pi * t);
}
