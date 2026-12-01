import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../app_motion.dart';
import '../app_scope.dart';
import '../app_spring.dart';
import '../theme/glass_style.dart';
import 'glass/glass_surface.dart';
import 'text_metrics.dart';

/// 应用内瞬时反馈统一走顶部气泡；确认、输入和进度对话框不属于通知。
///
/// [actionLabel] 与 [onAction] 一起给出一个可撤销的操作（例如长按海报
/// 快速追剧后的「撤销」），样式仍走同一块液态玻璃，不用 Material SnackBar。
void showAppNotice(
  BuildContext context,
  String message, {
  Duration duration = const Duration(seconds: 4),
  String? actionLabel,
  VoidCallback? onAction,
}) {
  if (!context.mounted) return;
  AppNotice.of(context).show(
    message,
    duration: duration,
    actionLabel: actionLabel,
    onAction: onAction,
  );
}

/// 可在 await 前捕获，完成后只检查根 Overlay，不再访问已退出页面的 context。
class AppNotice {
  AppNotice._(
    this._overlay,
    this._theme,
    this._style,
    this._foreground,
    this._reduced,
    this._television,
  );

  final OverlayState? _overlay;
  final ThemeData _theme;
  final GlassStyle _style;
  final Color _foreground;
  final bool _reduced;
  final bool _television;
  static final _active = Expando<_NoticeHandle>();

  static AppNotice of(BuildContext context) {
    final theme = Theme.of(context);
    final scope = context.dependOnInheritedWidgetOfExactType<AppScope>();
    // 只订阅决定档位的三个开关：整份 MediaQuery 会把键盘开合、文本缩放这类
    // 无关变化也算成依赖，让这条浮层跟着重建。
    final tier =
        scope?.glass == false ||
            scope?.television == true ||
            MediaQuery.highContrastOf(context)
        ? GlassTier.none
        : MediaQuery.disableAnimationsOf(context) ||
              MediaQuery.accessibleNavigationOf(context)
        ? GlassTier.reduced
        : GlassTier.full;
    final base = GlassStyleResolver.tier(context, tier);
    // 通知浮在页面上，采用反差表面而非沿用页面玻璃底色；近不透明染色
    // 隔离封面/视频细节，浅深主题均能看出胶囊轮廓，关闭玻璃时完全不透。
    final colors = readableColors(
      theme.colorScheme.inverseSurface.withValues(
        alpha: tier == GlassTier.none ? 1 : .98,
      ),
      theme.colorScheme.onInverseSurface,
    );
    return AppNotice._(
      Overlay.maybeOf(context, rootOverlay: true),
      theme,
      GlassStyle(
        tier: tier,
        blurSigma: base.blurSigma,
        tint: colors.background,
        // 不叠内容高光或底缘暗带，保证文字下方只有已校验对比度的底色。
        sheen: Colors.transparent,
        rimHighlight: colors.foreground.withValues(alpha: .20),
        rimShadow: Colors.transparent,
        shadow: const [
          BoxShadow(
            color: Color(0x26000000),
            blurRadius: 24,
            offset: Offset(0, 8),
          ),
          BoxShadow(
            color: Color(0x1A000000),
            blurRadius: 6,
            offset: Offset(0, 2),
          ),
        ],
        borderWidth: 1,
      ),
      colors.foreground,
      AppMotion.reduced(context),
      scope?.television ?? false,
    );
  }

  /// 检查纯黑和纯白底下的最小对比度，覆盖任意图片/视频背景。
  @visibleForTesting
  static ({Color background, Color foreground}) readableColors(
    Color tint,
    Color preferred,
  ) {
    double worst(Color foreground, Color background) => math.min(
      contrast(foreground, Color.alphaBlend(background, Colors.black)),
      contrast(foreground, Color.alphaBlend(background, Colors.white)),
    );
    preferred = preferred.withValues(alpha: 1);
    var background = tint;
    Color choose() {
      if (worst(preferred, background) >= 4.5) return preferred;
      return worst(Colors.black, background) >= worst(Colors.white, background)
          ? Colors.black
          : Colors.white;
    }

    var foreground = choose();
    if (worst(foreground, background) < 4.5) {
      // 极端自定义中灰主题必要时取消透视，优先保证文字可读，而非强行透明。
      background = background.withValues(alpha: 1);
      foreground = choose();
    }
    return (background: background, foreground: foreground);
  }

  @visibleForTesting
  static double contrast(Color foreground, Color background) {
    final first = foreground.computeLuminance();
    final second = background.computeLuminance();
    return (math.max(first, second) + .05) / (math.min(first, second) + .05);
  }

  void show(
    String message, {
    Duration duration = const Duration(seconds: 4),
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    final overlay = _overlay;
    if (overlay == null || !overlay.mounted || message.trim().isEmpty) return;
    // 复用同一个入口和 State，替换文字而不是让两个 liveRegion 同时发声。
    final existing = _active[overlay];
    if (existing != null) {
      existing.update(this, message, duration, actionLabel, onAction);
      return;
    }
    late final _NoticeHandle handle;
    final entry = OverlayEntry(
      builder: (context) => Positioned(
        left: 0,
        right: 0,
        top: 0,
        child: Theme(
          data: handle.notice._theme,
          child: _NoticeBubble(
            key: handle.key,
            message: handle.message,
            style: handle.notice._style,
            foreground: handle.notice._foreground,
            reduced: handle.notice._reduced,
            television: handle.notice._television,
            actionLabel: handle.actionLabel,
            onAction: handle.onAction,
            onClose: handle.dismiss,
            onDispose: handle.disposed,
          ),
        ),
      ),
    );
    handle = _NoticeHandle(
      entry,
      this,
      message,
      () {
        if (identical(_active[overlay], handle)) _active[overlay] = null;
      },
      actionLabel: actionLabel,
      onAction: onAction,
    );
    _active[overlay] = handle;
    overlay.insert(entry);
    handle.resetTimer(duration);
  }
}

class _NoticeHandle {
  _NoticeHandle(
    this.entry,
    this.notice,
    this.message,
    this.onRemove, {
    this.actionLabel,
    this.onAction,
  });
  AppNotice notice;
  String message;
  String? actionLabel;
  VoidCallback? onAction;
  final key = GlobalKey<_NoticeBubbleState>();
  final OverlayEntry entry;
  final VoidCallback onRemove;
  Timer? timer;
  bool _removed = false;

  void resetTimer(Duration duration) {
    timer?.cancel();
    timer = Timer(duration, dismiss);
  }

  void update(
    AppNotice value,
    String text,
    Duration duration,
    String? label,
    VoidCallback? action,
  ) {
    notice = value;
    message = text;
    actionLabel = label;
    onAction = action;
    key.currentState?.reveal();
    entry.markNeedsBuild();
    resetTimer(duration);
  }

  void dismiss() {
    if (_removed) return;
    timer?.cancel();
    final state = key.currentState;
    if (state == null) {
      remove();
    } else {
      state.dismiss(remove);
    }
  }

  void remove() {
    if (_removed) return;
    _removed = true;
    timer?.cancel();
    entry.remove();
    entry.dispose();
    onRemove();
  }

  void disposed() {
    timer?.cancel();
    if (!_removed) {
      _removed = true;
      // Overlay 整体退出时入口仍关联旧 Overlay，先解除关联才能释放入口。
      entry.remove();
      entry.dispose();
    }
    onRemove();
  }
}

class _NoticeBubble extends StatefulWidget {
  const _NoticeBubble({
    super.key,
    required this.reduced,
    required this.television,
    required this.message,
    required this.style,
    required this.foreground,
    required this.onClose,
    required this.onDispose,
    this.actionLabel,
    this.onAction,
  });
  final String message;
  final GlassStyle style;
  final Color foreground;
  final VoidCallback onClose;
  final VoidCallback onDispose;
  final bool reduced;
  final bool television;

  /// 可撤销操作的文案；为空时气泡只显示一行消息。
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  State<_NoticeBubble> createState() => _NoticeBubbleState();
}

class _NoticeBubbleState extends State<_NoticeBubble>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _controller;
  late final _slide = AppSpring(vsync: this, value: 0);
  late final _motion = Listenable.merge([_controller, _slide]);
  bool _exiting = false;
  bool _initialized = false;
  bool _mediaReduced = false;
  bool _tickerEnabled = true;
  bool _foreground = true;
  VoidCallback? _onExit;

  bool get _animate =>
      !widget.reduced && !_mediaReduced && _tickerEnabled && _foreground;

  Duration _duration(Duration normal) => !_animate
      ? Duration.zero
      : widget.television && normal > AppMotion.televisionMax
      ? AppMotion.televisionMax
      : normal;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
    _controller = AnimationController(vsync: this)
      ..addStatusListener((status) {
        if (status == AnimationStatus.dismissed && _exiting) {
          _finishExit();
        }
      });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _mediaReduced =
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.accessibleNavigationOf(context);
    _tickerEnabled = TickerMode.valuesOf(context).enabled;
    _syncMotion();
    if (!_initialized) {
      _initialized = true;
      _controller.forward();
      _slide.animateTo(1, duration: _duration(AppMotion.enter), bounce: .4);
    }
  }

  void _syncMotion() {
    _slide.enabled = _animate;
    _controller.duration = _duration(AppMotion.enter);
    _controller.reverseDuration = _duration(AppMotion.exit);
    if (!_animate) _controller.value = _exiting ? 0 : 1;
  }

  void _finishExit() {
    // 减少动画或隐藏状态可能在 build 中变化，不能在此时拆除根 Overlay。
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _exiting && _controller.isDismissed) _onExit?.call();
      });
    } else {
      _onExit?.call();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _syncMotion();
  }

  void reveal() {
    _onExit = null;
    setState(() => _exiting = false);
    _controller.forward();
    // 复用 Prism 式连续弹簧；退出途中被新消息接替时保留当前位移和速度。
    _slide.animateTo(1, duration: _duration(AppMotion.enter), bounce: .4);
  }

  void dismiss(VoidCallback onExit) {
    if (_exiting) return;
    setState(() => _exiting = true);
    _onExit = onExit;
    if (!_animate || _controller.value == 0) {
      onExit();
    } else {
      _slide.animateTo(
        0,
        duration: _duration(AppMotion.exit) * _controller.value,
        bounce: 0,
      );
      _controller.reverse();
    }
  }

  @override
  void didUpdateWidget(covariant _NoticeBubble oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncMotion();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _slide.dispose();
    _controller.dispose();
    widget.onDispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final textStyle = Theme.of(
      context,
    ).textTheme.bodyMedium?.copyWith(color: widget.foreground, height: 1.45);
    // 测量按 (文案, 样式, 缩放器) 记忆化：这条浮层每次重建都要量一遍文字，
    // 而结果只依赖这三项；maxLines 保持与原来一致（不限行）。
    final textWidth = measureTextLine(
      text: widget.message,
      style: textStyle,
      scaler: MediaQuery.textScalerOf(context),
      direction: Directionality.of(context),
      maxLines: null,
    ).width;
    // 只订阅尺寸与内边距，键盘开合不再触发这条提示重建。
    final padding = MediaQuery.paddingOf(context);
    final available = math.max(
      0.0,
      MediaQuery.sizeOf(context).width -
          math.max(16, padding.left) -
          math.max(16, padding.right),
    );
    // 预留内容边距、提示图标、间距和关闭按钮触控区域；带撤销时再加一格。
    final bubbleWidth = math.min(
      math.min(560.0, available),
      (textWidth + 100 + (widget.actionLabel == null ? 0 : 76)).ceilToDouble(),
    );
    return SafeArea(
      bottom: false,
      minimum: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Align(
        alignment: Alignment.topCenter,
        child: AnimatedSize(
          duration: _duration(AppMotion.state),
          curve: AppMotion.curve,
          alignment: Alignment.topCenter,
          child: SizedBox(
            width: bubbleWidth,
            child: Semantics(
              container: true,
              liveRegion: true,
              child: IgnorePointer(
                ignoring: _exiting,
                child: AnimatedBuilder(
                  animation: _motion,
                  builder: (context, child) {
                    final value = AppMotion.curve.transform(_controller.value);
                    return Opacity(
                      opacity: value,
                      child: Transform.translate(
                        offset: Offset(
                          0,
                          _animate
                              ? -4 * (1 - _slide.value.clamp(0.0, 1.08))
                              : 0,
                        ),
                        child: child,
                      ),
                    );
                  },
                  child: GlassSurface(
                    key: const ValueKey('app-notice'),
                    style: widget.style,
                    radius: GlassRadius.pill,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
                      child: Row(
                        children: [
                          Icon(
                            Icons.info_outline_rounded,
                            color: widget.foreground,
                            size: 20,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              widget.message,
                              style: textStyle,
                              maxLines: 1,
                              softWrap: false,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if ((widget.actionLabel, widget.onAction) case (
                            final label?,
                            final action?,
                          ))
                            Padding(
                              padding: const EdgeInsets.only(left: 4),
                              child: TextButton(
                                onPressed: action,
                                style: TextButton.styleFrom(
                                  foregroundColor: widget.foreground,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                  ),
                                  minimumSize: const Size(0, 36),
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  textStyle: const TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                child: Text(label),
                              ),
                            ),
                          IconButton(
                            tooltip: '关闭通知',
                            onPressed: widget.onClose,
                            icon: Icon(
                              Icons.close_rounded,
                              color: widget.foreground,
                              size: 18,
                            ),
                          ),
                        ],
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
  }
}
