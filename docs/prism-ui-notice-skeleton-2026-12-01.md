# 通知胶囊收尾与加载骨架轻呼吸

日期：2026-12-01。版本：1.0.107+207。参考本地 Prism UI 0.1.3 的 `banner.dart`、`skeleton.dart`；没有引入 Prism 包或修改参考目录。

## 接入范围

- 顶部 `AppNotice` 的位移改用现有 `AppSpring`，进入时轻微回弹，关闭时无新增回弹。保留原始 -4px 入场位移，落位过冲限制为 0.32px，终点精确归零；玻璃层不缩放。
- 原有透明度控制器继续决定出现、关闭及移除的时序。通知仍复用单个根 Overlay 入口，最新消息立即替换，撤销立即调用；显示计时不等待位移动画。退出途中更新消息时保留当前位移和速度。
- 通知响应实时减少动画、辅助导航、TickerMode 与应用生命周期；停止时直接收尾。退出过程中在 build 内改变偏好时，Overlay 移除推迟到该帧结束，避免构建期间拆树。电视采用现有 200ms 上限。
- 短剧页现有横幅与网格骨架共用 `SkeletonPulse` 的一个控制器，1600ms 周期，透明度在 0.72–1 之间平滑变化。只对装饰占位绘制明暗；“正在加载”文字及其语义、横幅背景、网格尺寸、间距和滚动结构保持。
- 只有当前加载分类且页面可见、应用在前台时运行。切分类、切底栏、被路由覆盖、应用失活、开启减少动画/辅助导航时停止并恢复原色。电视骨架保持静态。
- 数据就绪或失败时立即退出骨架，不等待一个呼吸周期。已有内容的刷新继续保留原内容和滚动位置。未给没有骨架的搜索页新增占位，也未修改数据请求、播放器或分页策略。

## 实现与验证边界

`SkeletonPulse.builder` 不订阅逐帧通知，只有占位的 `FadeTransition` 监听共享动画，因此呼吸不会逐帧构建列表。组件本身可跨加载/内容状态保留；不活跃时没有运行中的 ticker，销毁时清理控制器和生命周期监听。

`test/notice_skeleton_motion_test.dart` 覆盖逐帧位移和透明度、回弹边界、即时撤销、退出中替换、原计时、实时减少动画/隐藏/后台、电视时限、共享 ticker、无逐帧列表重建及路由覆盖。`test/explore_skeleton_test.dart` 检查真实短剧页与 AppShell 的骨架接入、四种形态、分类/底栏切换、加载完成/失败、刷新和滚动保留。

改动前保存手机/宽屏 × 浅/深主题 × LTR/RTL 共 8 组实际短剧加载页与通知组合画面。前后对照使用相同 widget 测试渲染环境，减少动画模式下比较完整 RGBA；这证明静止画面与布局一致，不代表真实设备字体、实际图片或 Android 渲染性能验收。

已完成验证（Flutter 3.47.4，`--no-pub --dart-define=DISABLE_REMOTE_IMAGES=true`）：

- 标准版 22 个相关测试文件共 **125 项通过**，另有 **1 项截图对照测试通过**，8 组完整静止画面逐像素一致。
- `ALL_SOURCES=true` 的相同 22 个测试文件共 **125 项通过**。
- `flutter analyze --no-pub lib test scripts` 无诊断；本轮 7 个 Dart 文件格式检查、`git diff --check` 通过。
- 范围包括通知/骨架、分页及顶栏间距、横幅布局、电视分类焦点、历史搜索、预取与 feed、键盘避让、滚动浮栏、追剧、既有按钮交互、搜索内容切换和弹窗。
- 首次批量测试因 Dart VM 报 `Out of memory` 中断；改为 `--concurrency=1` 后，两种版本的上述完整范围通过。未放宽业务或布局断言。这是相关回归，不是全项目全量测试或设备性能结论。

日志及画面对照工具在忽略目录 `build/`：`notice-skeleton-standard-final.log`、`notice-skeleton-all-sources.log`、`notice-skeleton-analyze.log`、`notice_skeleton_preview_test.dart`、`notice-skeleton-baseline-*.rgba` 和 `notice-skeleton-before/after-*.png`。

本次未构建或安装 APK，未做 Android 真机录屏或 profile；新增动效无需额外设置，安装包含此版本代码的新构建后生效。
