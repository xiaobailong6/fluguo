# 上游增量移植评估（2026-12-02）

本轮最值得带回 fluguo 的是 Android 短剧播放的首帧诊断。现有 mpv 会话能识别播放进度停滞，但声音和进度正常、视频始终没有出画时，需要额外证据才能定位。建议先补诊断，自动恢复的触发条件待真机样本验证后再定。

本地评估基线为 `43255cf8`（`1.0.107+207`）。GitHub 官方 Compare API 显示，自上轮 `f0d3c2a` 到 `756660e` 共 6 条提交（含 1 条合并），涉及 38 个文件。上游末次提交时间为北京时间 2026-12-02 11:46:40。此次为源码评估，未进行设备复现或构建。[上游固定版本差异](https://github.com/Xanerix/guoapp/compare/f0d3c2a44616e8bb0812f9c13819f9cbc38e6d40...756660ea74b10d0bfd0a53078abe5a09951b7e09)

## 可以独立吸收的改进

上游在 ExoPlayer 已就绪、正在播放、有可播放视频轨且 Surface 可用时，观察当前媒体的首帧回调与渲染计数；持续 4 秒没有新帧才报错。这个区分能解释为什么音频播放正常而视频一直黑屏。[上游播放器修复](https://github.com/Xanerix/guoapp/commit/c73db94061c6d867a5fe2c84005876046d89d3f2)

本地有三个与移植判断直接相关的细节。

1. `PlaybackHealth.stalled` 观察前台播放位置，位置持续推进就会刷新计时。它能发现 20 秒的进度停滞，覆盖不到上述情况。[播放健康检查](lib/playback_recovery.dart)
2. `preparePlaybackVideo` 用纹理、尺寸、Surface 代次和可用的视频时间戳判断备用播放器是否预热。Android 控制器收到有效尺寸时也能完成 `waitUntilFirstFrameRendered`，同一个控制器还可能跨集复用。单独使用这个 Future 会把上集的完成状态或本集的尺寸通知当成本集已出画。[预热逻辑](lib/ui/player/playback_video_ready.dart) · [Android 控制器](packages/media_kit_video/lib/src/video_controller/android_video_controller/real.dart)
3. 当前 `PlaybackVideoDiagnostics` 在拿不到有效宽高时跳过日志。建议先在已启用诊断、前台主播放器有视频轨且进度推进时，按每次媒体打开记录一次尺寸、视频时间戳是否推进和 Surface 是否重建，缺失字段保留为未知。这样能区分未取得尺寸、解码未推进、渲染待查等情况。真机验证至少覆盖正常慢首帧、纯音频、暂停或缓冲、竖屏连续换集和后台恢复，再决定哪些信号适合触发自动恢复。[本地诊断](lib/playback_video_diagnostics.dart) · [输出身份与交接](lib/ui/player/playback_handle.dart)

## P1 实施与验证

P1 已在本地实现。Android 短剧播放时开启「调试日志」，在「播放调试日记」中查找 `[FirstFrame]`。当前集有视频轨、在前台播放且进度推进时，两次采样至少相隔 4 秒，每次打开最多写一条记录。日志包含集数、播放位置、尺寸、视频时间戳变化、Surface 代次和纹理状态。纯音频和封面轨会跳过，切集、暂停、缓冲、拖动和进入后台会废弃在途窗口。标准版 8 个播放相关测试文件共 132 项通过，`flutter analyze --no-pub lib test scripts` 通过。未做 Android 真机黑屏复现。

## 其余改动的取舍

| 上游改动 | 本地判断 |
| --- | --- |
| `c73db94` 纯音频误判、不可解码视频轨回退 mpv、竖屏软解绿边 | fluguo 当前短剧会话使用 mpv，界面没有上游按 `_audioDetected` 显示封面的分支。视频轨支持判断、ImageReader 裁剪和 ExoPlayer → mpv 回退可作为以后接入 Media3 的验收项。 |
| `b5f55f9` Android 播放时自动息屏 | 上游给自绘 ExoPlayer 纹理补亮屏。fluguo 的短剧画面使用本地 media_kit 的 `Video`，默认随播放状态申请、释放亮屏锁。当前路径已覆盖普通播放亮屏。 |
| `3f3db35`、`6758acd`（合并）、`6bb9fea` 站源内容中译英及后续修复 | 本地应用固定为简体中文。英语界面进入排期后，可一起引入按需下载模型、相同文本请求合并、600 条缓存和翻译结束后再释放实例。上游实现仅用于 Android/iOS，约 30 MB 模型需下载，并同时将 iOS 最低版本从 15.1 调到 15.5。英文标点和双行布局也随功能一并评估。 |
| `756660e` iOS 自定义 libmpv 预编译包 | 上游把定制 Mpv 的源码编译移到独立工作流，常规设备包下载固定 SHA-256 的二进制。fluguo 的 iOS 工作流目前关闭，主工程构建脚本也没有编译这份定制 mpv 的步骤。恢复 iOS 构建并采用该后端时，再评估预编译收益。 |

播放器取舍可从本地会话、画面组件和依赖内的亮屏逻辑交叉核对。[播放会话](lib/playback_session.dart) · [短剧画面](lib/ui/player/player_video.dart) · [亮屏锁管理](packages/media_kit_video/lib/src/video/video_texture.dart) · [上游亮屏修复](https://github.com/Xanerix/guoapp/commit/b5f55f96a499962245b26e9e4c85aae37e513306)

翻译和 iOS 构建的前置条件见本地入口及上游提交。[应用语言](lib/ui/app.dart) · [iOS 构建](scripts/build_ios.py) · [CI](.github/workflows/build.yml) · [翻译修复](https://github.com/Xanerix/guoapp/commit/6bb9feaf5fd2eef582f0e05bfe4cdf324ad63ed9) · [iOS 预编译改动](https://github.com/Xanerix/guoapp/commit/756660ea74b10d0bfd0a53078abe5a09951b7e09)
