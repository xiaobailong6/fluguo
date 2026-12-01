import 'dart:math' as math;

import 'package:flutter/gestures.dart' show kPrimaryButton;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../../app_motion.dart';
import '../../app_scope.dart';
import '../../app_spring.dart';
import '../paint_scale.dart';
import '../press_feedback_controller.dart';

/// 仅提供反馈，不注册点击/拖动识别器，保留子按钮的手势、焦点和语义。
class GlassFeedback extends StatefulWidget {
  const GlassFeedback({
    super.key,
    required this.child,
    this.radius = 20,
    this.enabled = true,
    this.scaleOnPress = true,
    this.controller,
    this.decorate = true,
  });
  final Widget child;
  final double radius;
  final bool enabled;
  final bool scaleOnPress;
  final PressFeedbackController? controller;
  final bool decorate;

  @override
  State<GlassFeedback> createState() => _GlassFeedbackState();
}

class _GlassFeedbackState extends State<GlassFeedback>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  late final _press = AppSpring(vsync: this, value: 0);
  late final _look = AppSpring(vsync: this, value: 0);
  late final _motion = Listenable.merge([_press, _look]);
  bool _hovered = false;
  bool _pressed = false;
  bool _active = true;
  bool _still = false;
  Duration _pressDuration = AppMotion.press;
  Duration _releaseDuration = AppMotion.state;
  int? _pointer;
  Offset? _origin;
  int _activation = 0;
  bool _pendingSync = false;

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _active = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    _attachController();
  }

  void _attachController() {
    _activation = widget.controller?.activation ?? 0;
    widget.controller?.addListener(_controllerChanged);
  }

  void _controllerChanged() {
    // Material 会在构建中同步 disabled 状态；绘制反馈放到本帧末读取。
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      if (_pendingSync) return;
      _pendingSync = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _pendingSync = false;
        if (mounted) _readController();
      });
    } else {
      _readController();
    }
  }

  void _readController() {
    final controller = widget.controller;
    if (controller == null) return;
    final activated = controller.activation != _activation;
    _activation = controller.activation;
    _pressed = controller.value.contains(WidgetState.pressed);
    _hovered = controller.value.contains(WidgetState.hovered);
    _sync(completed: activated);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    context.dependOnInheritedWidgetOfExactType<AppScope>();
    _still =
        AppMotion.reduced(context) || !TickerMode.valuesOf(context).enabled;
    _pressDuration = AppMotion.of(context, AppMotion.press);
    _releaseDuration = AppMotion.of(context, AppMotion.state);
    if (!TickerMode.valuesOf(context).enabled) _clear();
    _sync();
  }

  void _clear() {
    _pressed = _hovered = false;
    _pointer = null;
    _origin = null;
  }

  void _sync({bool completed = false}) {
    final enabled =
        widget.enabled &&
        _active &&
        !(widget.controller?.value.contains(WidgetState.disabled) ?? false);
    final animated = enabled && !_still;
    _press.enabled = animated;
    _look.enabled = animated;
    final pressed = enabled && _pressed && !completed;
    if (!animated || !widget.scaleOnPress) {
      _press.jumpTo(0);
    } else {
      _press.animateTo(
        pressed ? 1 : 0,
        duration: pressed ? _pressDuration : _releaseDuration,
        bounce: pressed ? 0 : .4,
        // 首帧之前就松手时，从当前位置施加一次有限冲量，不跳帧也不等动画再点击。
        initialVelocity: completed && _press.value < .5
            ? math.max(45, _press.velocity)
            : null,
      );
    }
    if (!widget.decorate) {
      _look.jumpTo(0);
      return;
    }
    _look.animateTo(
      pressed
          ? 1
          : enabled && _hovered
          ? .5
          : 0,
      duration: pressed ? _pressDuration : _releaseDuration,
      bounce: 0,
    );
  }

  void _release({bool completed = false}) {
    final accepted = completed && _pressed;
    _pointer = null;
    _origin = null;
    _pressed = false;
    _sync(completed: accepted);
  }

  @override
  void didUpdateWidget(GlassFeedback oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?.removeListener(_controllerChanged);
      _attachController();
      _clear();
    }
    if (!widget.enabled) _clear();
    _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _active = state == AppLifecycleState.resumed;
    if (!_active) _clear();
    _sync();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.controller?.removeListener(_controllerChanged);
    _press.dispose();
    _look.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (focused) {
        if (!focused && widget.controller == null) _release();
      },
      onKeyEvent: (_, event) {
        if (widget.controller == null &&
            widget.enabled &&
            const [
              LogicalKeyboardKey.enter,
              LogicalKeyboardKey.space,
              LogicalKeyboardKey.select,
            ].contains(event.logicalKey)) {
          if (event is KeyDownEvent) {
            _pressed = true;
            _sync();
          }
          if (event is KeyUpEvent) _release(completed: true);
        }
        return KeyEventResult.ignored;
      },
      child: MouseRegion(
        onEnter: (_) {
          if (widget.controller == null && widget.enabled) {
            _hovered = true;
            _sync();
          }
        },
        onExit: (_) {
          if (widget.controller != null) return;
          _hovered = false;
          _release();
        },
        child: Listener(
          onPointerDown: (event) {
            if (widget.controller != null ||
                !widget.enabled ||
                !_active ||
                _pointer != null ||
                event.buttons & kPrimaryButton == 0) {
              return;
            }
            _pointer = event.pointer;
            _origin = event.position;
            _pressed = true;
            _sync();
          },
          onPointerMove: (event) {
            // 进入滚动后立即取消压感，不能让一整段滑动一直保持按下。
            if (event.pointer == _pointer &&
                _origin != null &&
                (event.position - _origin!).distance > 12) {
              _release();
            }
          },
          onPointerUp: (event) {
            if (event.pointer == _pointer) _release(completed: true);
          },
          onPointerCancel: (event) {
            if (event.pointer == _pointer) _release();
          },
          child: AnimatedBuilder(
            animation: _motion,
            builder: (context, child) {
              final value = _look.value.clamp(0.0, 1.0);
              return PaintScale(
                scale: (1 - .04 * _press.value).clamp(.95, 1.008),
                child: !widget.decorate
                    ? child!
                    : DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(widget.radius),
                          boxShadow: [
                            if (value > 0)
                              BoxShadow(
                                color: Colors.black.withValues(
                                  alpha: .10 * value,
                                ),
                                blurRadius: 6,
                                offset: Offset(0, 2 - value),
                              ),
                          ],
                        ),
                        child: Stack(
                          fit: StackFit.passthrough,
                          children: [
                            child!,
                            Positioned.fill(
                              child: IgnorePointer(
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(
                                      widget.radius,
                                    ),
                                    border: Border.all(
                                      color: Colors.white.withValues(
                                        alpha: .22 * value,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
              );
            },
            child: RepaintBoundary(child: widget.child),
          ),
        ),
      ),
    );
  }
}
