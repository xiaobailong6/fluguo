# Prism 按钮、角标及滑块交互补齐

日期：2026-12-01。参考本地 Prism UI 0.1.3，沿用项目现有 Material 控件和运动策略。本批不新增依赖，不替换主题、导航、列表或播放器，不启用骨架呼吸和分帧列表调度。

## 问题与接入范围

第一批只更新了已有 `GlassFeedback`，短剧横幅按钮没有包裹，海报仍使用原 `AnimatedScale`，三点菜单只有内部 30px 圆钮带反馈。手指在首帧前松开时，原弹簧尚未偏离零点，目标又回零，因此没有可见缩放。组件级测试通过不代表所有实际按钮均已接入。

| 控件 | 本批行为 |
| --- | --- |
| `ExploreHero` 立即观看/继续观看、宽屏详情 | 原 FilledButton 接入按压和已接受点击反馈 |
| `DramaTile`、`ProgressPoster` | 手机及桌面海报改用绘制缩放；电视保持原按压与焦点放大。菜单独立，不带整张海报缩放 |
| `PosterMenuButton` | 完整 44px 触控区驱动一个反馈，内部玻璃不再重复包裹；原 30px 外观及菜单锚点保持 |
| `FollowPill`、`FollowIcon` | 保留追剧回调、状态图标与文字占位，增加按钮自身反馈 |
| 详情页播放、下载选集 | 保留 ready/禁用判断及焦点，增加按压反馈 |
| 已有 `GlassFeedback` 使用点 | 增强释放收尾，并为仍有效的短按增加轻点冲量 |
| 追剧心形、下载选择圈/勾和边框 | 在原固定槽位内绘制过渡；初始已存在状态不重播，取消后的语义立即退出，绘制结束移除子内容 |
| 横屏/小窗进度与音量 Slider | 只在按压时将滑块头最多放大 18%，静止尺寸不变 |
| 竖屏播放器 Slider | 保留原 6→10 半径、轨道变化和布局尺寸，仅平滑绘制半径，不叠加额外放大 |

此范围不等于应用所有按钮均采用新反馈。导航或菜单操作依旧立即执行，组件隐藏/离场时不为播完回弹而延迟业务。

## 实现边界

- `ButtonFeedback` 持有 `PressFeedbackController`，将它传给原 Material 按钮的 `statesController`，通过 `wrap` 在原点击已接受时通知反馈并立即调用原回调。没有新增点击/拖动识别器。
- 受控海报的长按、滚动取消、子按钮操作不会触发轻点补播。菜单的扩大触控区也可驱动反馈。`PaintScale` 继续只改变绘制，保留布局、命中与语义坐标。
- `AppSpring.animateTo` 可接收显式初速度；通常仍保留当前速度。有效轻点且缩放不足时施加一次有限冲量，避免跳到缩小值或用定时器延迟点击。按住目标 0.96，绘制范围 0.95–1.008，释放仍在 200ms 内归位。
- 新接入按钮采用纯缩放，不附加玻璃边框/阴影；没有装饰的反馈不启动无用的装饰动画。减少动画、隐藏、失活、禁用遵循现有策略。
- `StatusMark` 只用于装饰，忽略输入；可见状态变化时才启动动画，不持续呼吸。选择状态、播放状态及辅助语义不等动画。
- `PressSliderThumb` 复用 Slider 自带 `activationAnimation` 和原圆形滑块绘制，不新增 ticker；保留 `Slider`、`getPreferredSize`、onChangeStart/onChanged/onChangeEnd 和实际 seek 回调。播放进度本身不做弹簧插值。

## 已完成验证

Flutter 3.47.4，所有测试带 `--no-pub --dart-define=DISABLE_REMOTE_IMAGES=true`，未改依赖锁文件。

- 标准版核心回归 54 项及 1 项布局截图测试通过，扩展回归 131 项通过：合计 **185 项相关测试 + 1 项截图测试**，不是全项目完整测试集。
- 全站源版 `ALL_SOURCES=true` 的 10 个相关测试文件 **84 项通过**，包含新交互/滑块、原动效、海报菜单、追剧、下载管理、页面保留、键盘、小窗及竖屏系统手势。
- 最终 `flutter analyze --no-pub lib test scripts` 零诊断，17 个改动 Dart 文件格式检查及 `git diff --check` 通过。
- 新增 `prism_interaction_integration_test.dart`：实际 AppShell 短剧页控件、真实 ExploreHero 快速轻点、海报与菜单隔离、触控区边角和锚点、长按/子按钮/滚动取消、禁用/隐藏/减少动画/失活、键盘和连点、角标语义与选择状态。
- ExploreHero 首帧前按下/松开的采样：最小缩放约 **0.98007**，释放峰值约 **1.00199**，200ms 后精确回到 1；点击计数在动画推进前已经增加。
- 新增 `press_slider_thumb_test.dart`：横向/旋转纵向、LTR/RTL 下新旧 Slider 的输入事件序列一致；静止与释放后的 RGBA 像素一致，按压时仅绘制有差异。减少动画、禁用及竖屏完整按住时的原半径也有对照。
- 在生产代码修改前保存布局基线；手机 390×900/宽屏 1000×900 × 浅/深主题 × LTR/RTL × 未选/已选，共 **16 组完整静止画面逐像素一致**。画面包含实际横幅、海报、角标与三点菜单。
- 截图对照使用 widget 测试字体与图片占位，验证同一渲染环境下的前后差异，不作为设备字体、实际海报或视频背景画质验证。
- 扩展回归包含原弹簧/玻璃反馈、海报菜单、追剧、下载拖选、大字体布局、分类分页/浮栏、键盘/遥控焦点、锁屏、小窗、竖屏系统手势、预加载和 seek 控制器。

验证产物位于忽略目录 `build/`：`press-baseline.log`、`press-core-regression.log`、`press-extended-regression.log`、`press-all-sources.log`、`press-analyze-final.log`、`press-baseline-*.rgba`、`press-before-*.png`、`press-after-*.png`；布局工具为 `press_layout_preview_test.dart`。

这些是 Flutter widget 渲染与假播放器回归，不是 Android 真机录屏或 profile 证据。本批没有构建/安装 APK，没有验证用户当前安装包；需重新编译安装包含本次代码的版本才能在手机上使用。无需额外开关，系统减少动画设置仍会被尊重。
