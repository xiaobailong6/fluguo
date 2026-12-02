import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../playback_preferences.dart';
import '../../playback_video_configuration.dart';
import '../../playback_session.dart';
import 'playback_video_ready.dart';

Player _player({bool limited = false}) => Player(
  configuration: PlayerConfiguration(
    bufferSize: (limited ? 4 : 32) * 1024 * 1024,
    logLevel: MPVLogLevel.error,
  ),
);

/// 全集播放页退出时交还给来路的播放现场。
typedef PlaybackHandback = ({
  Player player,
  VideoController video,
  PlaybackPlan plan,
  Duration position,
});

class PlaybackHandle {
  PlaybackHandle({
    required AppRepository repository,
    required LocalStore store,
    required DramaDetail detail,
    required int index,
    double position = 0,
    bool autoplay = true,
    bool preopen = true,
    Player? adoptedPlayer,
    VideoController? adoptedVideo,
    PlaybackPlan? adoptedPlan,
    String? mediaHistoryId,
    this.returnable = false,
    @visibleForTesting Player Function({bool limited})? playerFactory,
    @visibleForTesting
    VideoController Function(Player, VideoControllerConfiguration)?
    videoFactory,
  }) : _originalDramaId = detail.drama.id {
    // 剧场预览等场景可直接接管正在播的播放器：复用同一 Player 和
    // VideoController，画面不重新缓冲；接管后播放器归本会话所有。
    // 接管必须沿用创建时的输出；未登记的外部控制器按默认输出处理，
    // 不能因为设置刚切到直通就给已有 GPU 输出写入 mediacodec。
    final configuration = adoptedPlayer != null && adoptedVideo != null
        ? PlaybackVideoConfiguration.of(adoptedPlayer) ??
              PlaybackVideoConfiguration(
                TelevisionDecoder.optimized,
                defaultTargetPlatform,
              )
        : PlaybackVideoConfiguration(
            store.playbackPreferences.televisionDecoder,
            defaultTargetPlatform,
          );
    final createPlayer = playerFactory ?? _player;
    final main = adoptedPlayer ?? createPlayer(limited: false);
    final standby = preopen ? createPlayer(limited: true) : null;
    configuration.bind(main);
    _videos[main] =
        adoptedVideo ?? configuration.createVideo(main, factory: videoFactory);
    if (standby != null) {
      _videos[standby] = configuration.createVideo(
        standby,
        factory: videoFactory,
      );
    }
    session = PlaybackSession(
      repository: repository,
      store: store,
      detail: detail,
      player: main,
      standby: standby,
      index: index,
      position: position,
      autoplay: autoplay,
      adoptedPlan: adoptedPlayer == null ? null : adoptedPlan,
      mediaHistoryId: mediaHistoryId,
      videoConfiguration: configuration,
      prepareVideo: (player) => preparePlaybackVideo(_videos[player]!),
      videoOutputIdentity: _outputIdentity,
      diagnosticSurface: (player) {
        final output = _videos[player]?.notifier.value;
        if (output == null) return null;
        return (
          generation: output.surfaceGeneration(),
          hasTexture: (output.id.value ?? -1) >= 0,
        );
      },
      finishVideoHandoff: () => SchedulerBinding.instance.endOfFrame,
      resetVideo: (player, position) =>
          resetPlaybackVideo(_videos[player]!, position, warmOutput: false),
      createSparePlayer: preopen
          ? () {
              final spare = createPlayer(limited: true);
              _videos[spare] = configuration.createVideo(
                spare,
                factory: videoFactory,
              );
              _observeVideo(spare);
              return spare;
            }
          : null,
      disposeVideo: (player) async {
        _unobserveVideo(player);
        _videos.remove(player);
      },
    );
    _observeVideo(main);
    if (standby != null) _observeVideo(standby);
  }

  late final PlaybackSession session;
  final _videos = <Player, VideoController>{};
  final _outputListeners = <Player, VoidCallback>{};

  Object? _outputIdentity(Player player) {
    final output = _videos[player]?.notifier.value;
    final rect = output?.rect.value;
    final id = output?.id.value;
    if (output == null ||
        id == null ||
        id < 0 ||
        rect == null ||
        rect.width <= 1 ||
        rect.height <= 1 ||
        (player.state.width ?? 0) <= 1 ||
        (player.state.height ?? 0) <= 1) {
      return null;
    }
    return (
      id,
      rect,
      output.surfaceGeneration(),
      player.state.width,
      player.state.height,
    );
  }

  void _observeVideo(Player player) {
    final video = _videos[player]!;
    Object? last = _outputIdentity(player);
    void changed() {
      final identity = _outputIdentity(player);
      if (identity == last) return;
      last = identity;
      session.videoOutputChanged(player);
    }

    final subscriptions = <StreamSubscription<dynamic>>[
      player.stream.width.listen((_) => changed()),
      player.stream.height.listen((_) => changed()),
    ];
    Listenable? surface;
    void platformChanged() {
      surface?.removeListener(changed);
      final output = video.notifier.value;
      surface = output?.surfaceChanges();
      surface?.addListener(changed);
      changed();
    }

    video.id.addListener(changed);
    video.rect.addListener(changed);
    video.notifier.addListener(platformChanged);
    platformChanged();
    _outputListeners[player] = () {
      video.id.removeListener(changed);
      video.rect.removeListener(changed);
      video.notifier.removeListener(platformChanged);
      surface?.removeListener(changed);
      for (final subscription in subscriptions) {
        unawaited(subscription.cancel());
      }
    };
  }

  void _unobserveVideo(Player player) =>
      _outputListeners.remove(player)?.call();

  /// 页面销毁时是否应把播放现场交还给来路（如剧场预览）。
  /// 只有仍停留在首集且回传被索取时才会真正交接，避免泄漏。
  final bool returnable;
  final String _originalDramaId;

  /// 季首不是原剧首集，必须连作品身份一起校验才能交还剧场。
  bool get canHandback =>
      returnable &&
      session.index == 0 &&
      session.detail.drama.id == _originalDramaId;

  /// dispose 时已捕获的现场；dispose 与路由返回的先后顺序不定，
  /// 调用方通过 [consumeHandback] 统一拉取，两种时序都能拿到。
  PlaybackHandback? _handback;

  VideoController video(Player player) => _videos[player]!;

  PlaybackHandback? _tryHandback() {
    if (!canHandback) return null;
    final taken = session.takeOver();
    if (taken == null) return null;
    _unobserveVideo(taken.player);
    final video = _videos.remove(taken.player);
    if (video == null) return null;
    return (
      player: taken.player,
      video: video,
      plan: taken.plan,
      position: taken.player.state.position,
    );
  }

  /// 索取回传的播放现场。
  ///
  /// dispose 已发生则返回其捕获的现场；尚未发生则当场主动回传，
  /// 之后 dispose 不会再重复交接。没有可回传内容时返回 null。
  PlaybackHandback? consumeHandback() {
    final stored = _handback;
    if (stored != null) {
      _handback = null;
      return stored;
    }
    return _tryHandback();
  }

  void dispose() {
    _handback ??= _tryHandback();
    for (final player in _outputListeners.keys.toList()) {
      _unobserveVideo(player);
    }
    session.dispose();
  }
}
