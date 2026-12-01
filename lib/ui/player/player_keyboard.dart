import 'package:flutter/material.dart';

import '../widgets/focus_ring.dart';

/// 在焦点控件处理按键前分发，防止空格同时触发按钮和播放动作。
/// 当前路由内允许焦点落在选集等控件，文本框和覆盖路由保持优先。
class PlayerKeyboard extends StatefulWidget {
  const PlayerKeyboard({
    super.key,
    required this.enabled,
    required this.onKey,
    required this.onCancel,
    required this.child,
  });
  final bool Function() enabled;
  final KeyEventResult Function(KeyEvent) onKey;
  final VoidCallback onCancel;
  final Widget child;

  @override
  State<PlayerKeyboard> createState() => _PlayerKeyboardState();
}

class _PlayerKeyboardState extends State<PlayerKeyboard>
    with WidgetsBindingObserver {
  bool _active = true;

  @override
  void initState() {
    super.initState();
    _active =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    FocusManager.instance.addEarlyKeyEventHandler(_key);
    FocusManager.instance.addListener(_focusChanged);
  }

  bool get _eligible {
    if (!mounted ||
        !_active ||
        !widget.enabled() ||
        focusedTextField() != null) {
      return false;
    }
    final route = ModalRoute.of(context);
    if (route?.isCurrent == false) return false;
    // 内层 Navigator 的路由仍可为 current；根级无焦点弹窗由外层路由挡住。
    var navigator = Navigator.maybeOf(context);
    while (navigator != null) {
      if (ModalRoute.of(navigator.context)?.isCurrent == false) return false;
      navigator = navigator.context.findAncestorStateOfType<NavigatorState>();
    }
    final focusContext = FocusManager.instance.primaryFocus?.context;
    final focusedRoute = focusContext == null
        ? null
        : ModalRoute.of(focusContext);
    return focusedRoute == null || focusedRoute == route;
  }

  void _focusChanged() {
    if (!_eligible) widget.onCancel();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 无焦点弹窗也会改变路由可见性，不能等到松键才结束倍速。
    ModalRoute.of(context);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_eligible) widget.onCancel();
    });
  }

  @override
  void didUpdateWidget(PlayerKeyboard oldWidget) {
    super.didUpdateWidget(oldWidget);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_eligible) widget.onCancel();
    });
  }

  KeyEventResult _key(KeyEvent event) {
    if (!_eligible) {
      widget.onCancel();
      return KeyEventResult.ignored;
    }
    return widget.onKey(event);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _active = state == AppLifecycleState.resumed;
    if (!_active) widget.onCancel();
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_key);
    FocusManager.instance.removeListener(_focusChanged);
    WidgetsBinding.instance.removeObserver(this);
    widget.onCancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
