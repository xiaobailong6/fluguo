import 'dart:async';

import 'package:media_kit/media_kit.dart';

import 'diary_service.dart';

typedef VideoPropertyReader = Future<String> Function(String name);
typedef PlaybackSurfaceSample = ({int generation, bool hasTexture});

class _FirstFrameWindow {
  _FirstFrameWindow(this.start, this.position, this.surface, this.pts);

  final Duration start;
  final Duration position;
  final PlaybackSurfaceSample? surface;
  final Future<double?> pts;
  bool finishing = false;
}

/// 只观察当前播放器，不修改视频实例、解码偏好或显示比例。
class PlaybackVideoDiagnostics {
  StreamSubscription<VideoParams>? _subscription;
  StreamSubscription<Duration>? _positionSubscription;
  String? _boundSignature;
  int _binding = 0;
  int _sample = 0;
  bool _disposed = false;
  String? _last;
  _FirstFrameWindow? _firstFrame;
  bool _firstFrameReported = false;

  /// 由现有健康检查定时器驱动。两个 video-pts 样本描述视频时钟，
  /// Surface 代次和纹理只描述输出生命周期，均不能证明屏幕上已呈现一帧。
  Future<void> checkFirstFrame(
    Player player, {
    required int episode,
    required Duration elapsed,
    required bool Function() allowed,
    required PlaybackSurfaceSample? Function(Player)? surface,
  }) async {
    if (_disposed || _firstFrameReported) return;
    final native = player.platform;
    bool eligible() {
      final state = player.state;
      return DiaryService.traceEnabled &&
          allowed() &&
          state.playing &&
          !state.completed &&
          !state.buffering &&
          state.track.video.id != 'no' &&
          state.tracks.video.any(
            (track) =>
                (state.track.video.id == 'auto' ||
                    state.track.video.id == track.id) &&
                track.id != 'auto' &&
                track.id != 'no' &&
                track.image != true &&
                track.albumart != true,
          );
    }

    if (native is! NativePlayer || !eligible()) {
      interruptFirstFrame();
      return;
    }
    final position = player.state.position;
    final window = _firstFrame;
    if (window == null || position < window.position) {
      _firstFrame = _FirstFrameWindow(
        elapsed,
        position,
        surface?.call(player),
        _videoPts(native),
      );
      return;
    }
    if (window.finishing ||
        position == window.position ||
        elapsed - window.start < const Duration(seconds: 4)) {
      return;
    }
    window.finishing = true;
    final output = surface?.call(player);
    final params = player.state.videoParams;
    final current = await _videoPts(native);
    final first = await window.pts;
    if (!identical(window, _firstFrame)) return;
    if (!eligible()) {
      interruptFirstFrame();
      return;
    }
    _firstFrameReported = true;
    _firstFrame = null;
    final progress = switch ((first, current)) {
      (null, _) || (_, null) => 'unknown',
      (final a?, final b?) when b > a => 'advancing',
      (final a?, final b?) when b < a => 'backward',
      _ => 'unchanged',
    };
    final size = (params.w ?? 0) > 0 && (params.h ?? 0) > 0
        ? '${params.w}x${params.h}'
        : 'unknown';
    DiaryService.trace(
      () =>
          '[FirstFrame] episode=$episode videoTrack=present '
          'positionMs=${window.position.inMilliseconds}->${position.inMilliseconds} '
          'size=$size videoPts=$progress '
          'surfaceGeneration=${window.surface?.generation ?? 'unknown'}->${output?.generation ?? 'unknown'} '
          'hasTexture=${output?.hasTexture ?? 'unknown'}',
    );
  }

  static Future<double?> _videoPts(NativePlayer native) async {
    try {
      final raw = await native
          .getProperty('video-pts')
          .timeout(const Duration(milliseconds: 500));
      final value = double.tryParse(raw);
      return value != null && value.isFinite ? value : null;
    } catch (_) {
      return null;
    }
  }

  /// 暂停、跳转或进入后台时废弃正在收集的样本。同次打开保留已记录标记。
  void interruptFirstFrame() => _firstFrame = null;

  void bind(Player player, {bool Function()? allowed}) {
    if (_disposed) return;
    final platform = player.platform;
    // 先关闭上一个绑定；播放恢复时不在 Surface/decoder 切换中读取属性。
    observe(const Stream<VideoParams>.empty());
    final binding = _binding;
    var reading = false;
    void probe(VideoParams params) {
      if (reading ||
          _disposed ||
          !DiaryService.traceEnabled ||
          platform is! NativePlayer ||
          allowed?.call() == false ||
          !player.state.playing ||
          player.state.buffering ||
          player.state.position < const Duration(seconds: 2)) {
        return;
      }
      final signature =
          '${params.w}/${params.h}/${params.dw}/${params.dh}/${params.pixelformat}';
      if (_boundSignature == signature) return;
      reading = true;
      unawaited(
        _log(
          params,
          platform.getProperty,
          binding,
          eligible: () =>
              allowed?.call() != false &&
              player.state.playing &&
              !player.state.buffering,
        ).then((accepted) {
          reading = false;
          if (accepted && !_disposed && binding == _binding) {
            _boundSignature = signature;
          }
        }),
      );
    }

    unawaited(_subscription?.cancel());
    _subscription = player.stream.videoParams.listen(
      probe,
      onError: (Object _) {},
    );
    _positionSubscription = player.stream.position.listen(
      (_) => probe(player.state.videoParams),
    );
    probe(player.state.videoParams);
  }

  /// 可注入属性读取器，离线测试无需加载 mpv。
  void observe(
    Stream<VideoParams> parameters, {
    VideoPropertyReader? read,
    VideoParams? initial,
  }) {
    if (_disposed) return;
    unawaited(_subscription?.cancel());
    unawaited(_positionSubscription?.cancel());
    _positionSubscription = null;
    interruptFirstFrame();
    _firstFrameReported = false;
    _boundSignature = null;
    final binding = ++_binding;
    _sample++;
    _last = null;
    _subscription = parameters.listen((value) {
      unawaited(_log(value, read, binding).then<void>((_) {}));
    }, onError: (Object _) {});
    if (initial != null) {
      unawaited(_log(initial, read, binding).then<void>((_) {}));
    }
  }

  Future<bool> _log(
    VideoParams params,
    VideoPropertyReader? read,
    int binding, {
    bool Function()? eligible,
  }) async {
    final sample = ++_sample;
    if (_disposed ||
        !DiaryService.traceEnabled ||
        read == null ||
        binding != _binding ||
        (params.w ?? 0) <= 0 ||
        (params.h ?? 0) <= 0) {
      return false;
    }
    try {
      // 白名单属性不涉及地址、请求头或解密参数；关闭 trace 时连读取也不执行。
      final values = await Future.wait([
        for (final key in const [
          'hwdec-current',
          'current-vo',
          'video-codec',
          'container-fps',
        ])
          read(key),
      ]);
      if (_disposed ||
          !DiaryService.traceEnabled ||
          binding != _binding ||
          eligible?.call() == false ||
          sample != _sample) {
        return false;
      }
      final message =
          '[Video] hwdec=${_safe(values[0])} vo=${_safe(values[1])} '
          'codec=${_safe(values[2])} fps=${_safe(values[3])} '
          'pixel=${_safe(params.pixelformat ?? '')} '
          'size=${params.w}x${params.h} display=${params.dw ?? params.w}x${params.dh ?? params.h}';
      if (message == _last) return true;
      _last = message;
      DiaryService.trace(() => message);
      return true;
    } catch (_) {
      // 原生属性可能在切集/释放时不可用，诊断失败绝不进入播放恢复流程。
      return false;
    }
  }

  static String _safe(String value) {
    final text = value.trim();
    return text.isEmpty
        ? 'unknown'
        : RegExp(r'^[a-zA-Z0-9_.+ -]{1,80}$').hasMatch(text)
        ? text
        : '[redacted]';
  }

  /// 同一 Player 换媒体也要使上一媒体尚未返回的属性查询失效。
  void reset() {
    interruptFirstFrame();
    _firstFrameReported = false;
    _sample++;
    _boundSignature = null;
    _last = null;
  }

  void dispose() {
    _disposed = true;
    interruptFirstFrame();
    _binding++;
    _sample++;
    unawaited(_subscription?.cancel());
    unawaited(_positionSubscription?.cancel());
    _positionSubscription = null;
    _subscription = null;
  }
}
