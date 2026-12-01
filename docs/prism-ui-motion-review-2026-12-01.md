# Prism UI 动画移植清单与风险评估

日期：2026-12-01。范围：本地 `prism_ui/` 源码与 FlGuo 当前工作区的静态对照。此文保留初次评估结论；用户后续授权的第一批按钮、底栏、状态图标改动，另见 [实施记录](prism-ui-motion-implementation-2026-12-01.md)。初次评估没有修改应用实现或依赖，没有运行 Prism 示例、设备对比或性能测试。

第 5、6 项的进一步核对、接入范围和验收条件见 [后续两项移植方案](prism-ui-motion-phase2-plan-2026-12-01.md)。后续第 5 项已接入，第 6 项尚未启用；实际改动与验证见 [本批实施记录](prism-ui-motion-phase2-implementation-2026-12-01.md)。

本地参考库的 `pubspec.yaml` 标注版本 0.1.3、Flutter >=3.47.0、Dart >=3.10.0。目录未包含独立 `.git`，不能将父项目的 Git HEAD 当作 Prism 的版本；以下结论针对这份本地源码，不声称它对应远端最新提交。

## 结论

可以在保留现有布局、主题和业务交互的条件下，借鉴部分动画机制。最适合移植的是有速度连续性的弹簧运动、轻量按压反馈、选中指示器及状态图标的收尾。

不能承诺整库替换也没有影响。Prism 的导航、弹层、列表和液态玻璃同时涉及布局、输入、快照与渲染；这些组件应单独评估。当前项目已经具备许多对应动画，工作重点是改进运动过程，而非重复添加动画或换成 Prism 的界面。

“不影响布局”在本建议中指：静止时的位置、尺寸、字体、圆角、颜色、间距和滚动范围保持一致；动画过程中只允许有限的绘制变换。命中区域、焦点、语义、业务状态更新时机仍遵循当前应用。布局相同并不自动意味着命中测试和运行成本相同。

## 建议移植清单

| 顺序 | 内容与用户可见变化 | 本地接入点 | 风险与边界 |
| --- | --- | --- | --- |
| 1 | 连续弹簧基础：快速反向、连点时接着当前速度运动，结束后精确归位 | `AppMotion`，独立的小型运动控制器 | 中低。保留现有时长档位；只对少数交互启用，不能把所有曲线统一换成会越界的弹簧。 |
| 2 | 按钮按下与松开更柔和，回弹更自然 | `GlassFeedback` | 中低。保持现有按下缩至 0.96、静止为 1 的设计；先不增加跟手拖拽、膨胀或鼠标悬停缩放。保留滚动取消、键盘反馈及原命中区域。 |
| 3 | 底栏选中胶囊在连续切换时更连贯，伸展随运动自然收回 | `GlassSelectionTrack` | 中低。只动画装饰指示器；按钮的 Row、点击回调、导航实例、颜色与最终宽度保持现状，选中状态立即生效。 |
| 4 | 追剧、收藏、播放状态等图标切换收尾更细腻 | `StateIcon`，已有使用点按场景选择 | 低至中。保留现有 IconData 与尺寸，只取回弹节奏；不引入 Prism 字形引擎。当前已有轻缩放，不应再叠加一层重复动画。 |
| 5 | 普通弹窗/面板落位更柔和，快速关闭再打开时保持连续 | `GlassPopupTransition`、`ControlPresence` | 中。优先仅调整位移收尾，透明度独立限制在 0–1；带背景模糊的弹窗继续避免缩放。不能延迟退出点击、焦点与语义。 |
| 6 | 页面进入时减少首帧卡顿或列表刷新与转场抢时间 | `AppMotion.page`，普通列表的纯显示层 | 中至高，需先测量。只借鉴分帧/渐进缓存思路；不延迟播放、权限、错误、下载终态或用户切换，不在播放器上等待网络和全局动画静止。 |

建议第一批范围为 1–4，优先验证 2、3 的实际观感；第 5 项在玻璃弹窗专项验证后进行，第 6 项以性能证据决定是否实施。

## 值得提取的源码机制

### 连续运动与弹簧收尾

- [Prism `_Spring`](<E:/Github Local/fluguo/prism_ui/lib/navigation_dock.dart:363>) 重定向时从当前值和速度建立新模拟；已有 ticker 继续走，不在每次指针移动时重新启动计时。
- [Prism `SpringCurve`](<E:/Github Local/fluguo/prism_ui/lib/motion.dart:12>) 将弹簧映射成有限时长的曲线并修正终点残差。它适合单次效果，但“换成 SpringCurve”本身不等同于重定向时保留速度。
- [Prism 路由 `settleTo`](<E:/Github Local/fluguo/prism_ui/lib/page_transition.dart:379>) 展示从当前位置与速度继续收尾的方式。可借鉴数学机制，不必引入其整套路由类。
- 本地 [AppMotion](<E:/Github Local/fluguo/lib/ui/app_motion.dart:15>) 已统一时长、减少动画和电视端限制。新机制应服从这里，明确停止条件和最终值，不能让隐藏页留下动画或无期限抖动。

弹簧可以超过目标值；这对轻微缩放或位移可能是设计的一部分，但不能直接用于透明度、负尺寸或无界的胶囊位置。应分别处理运动量与受限属性。首先采用克制参数，实际强度以设备对比决定，不能照搬 Prism 所有参数。

### 按压反馈

本地 [GlassFeedback](<E:/Github Local/fluguo/lib/ui/widgets/glass/glass_feedback.dart:7>) 已用 Listener 提供反馈，不接管子按钮的点击识别器；包含滚动取消、禁用及键盘反馈。应在这个边界内更换运动实现。

[Prism ElasticPress](<E:/Github Local/fluguo/prism_ui/lib/navigation_dock.dart:649>) 会膨胀并随指针产生拉伸。它的 [hitTest](<E:/Github Local/fluguo/prism_ui/lib/navigation_dock.dart:1075>) 还允许变换后的外侧区域命中，并非严格保持原点击边界。因此不能整类照搬，再声称完全不影响交互。初期不移植跟手拉扯、扩展命中区域或其自定义点击识别器。

已核对的 ElasticPress 与 AnimatedGlyph 实现没有直接接入本地的减少动画、电视限时及隐藏态收尾规则；复用时必须补齐，不能仅凭库的全局配置假定所有效果都符合本地契约。

### 胶囊与图标

本地 [GlassSelectionTrack](<E:/Github Local/fluguo/lib/ui/widgets/glass/glass_selection_track.dart:8>) 已有连续位置插值及运动中的伸展，而且已有快速反向、RTL、动态菜单数量与减少动画的测试。Prism 的新增价值在速度衔接和弹性收尾，不需要移植 NavigationDock 的拖动切页、透镜或液态玻璃。

[Prism AnimatedGlyph](<E:/Github Local/fluguo/prism_ui/lib/icons/animated_glyph.dart:10>) 组合字形填充和短暂放大；本地 [StateIcon](<E:/Github Local/fluguo/lib/ui/widgets/state_icon.dart:8>) 已立即显示最新图标并做轻缩放。建议只微调当前组件的运动，不引入新的图标外观，也不为了播完动画而延迟播放/收藏状态。

## 不适合在本轮整套移植的内容

| 内容 | 与“功能、布局保持不变”的冲突或待验证点 | 建议 |
| --- | --- | --- |
| `PrismApp`、Scaffold、主题、导航栏、按钮整套替换 | 自有字体、间距、形状、焦点与输入体系；会扩大改动范围 | 保留本地 Material/glass 组件。 |
| `CardRouteMixin`、`OpenContainer`、`DragBack` | 联动前后路由、页面快照、栏位、拖拽返回和关闭语义；本地已有嵌套导航、预测式返回、剧场及播放器生命周期 | 本轮不替换路由。普通静态详情页的共享元素过渡可后续单独试验。 |
| `SnapSheet`、`SheetNavigator` | 自有停靠高度、嵌套导航、滚动接管和键盘避让；默认停靠点包含 9/16 与 0.9 高度 | 与当前固定布局要求不符；仅考虑现有面板的呈现动画。 |
| `AnimatedVisibility`、`AnimatedEntries`、`KeyedAnimatedList` | widthFactor/heightFactor 或 SizeTransition 会改变布局；列表方案还接入自有 sliver 与 diff 生命周期 | 保留现有滚动组件；不在下载连续拖选期间动画改变行高。 |
| `LiquidGlass`、`Goo`、Dock 透镜与折射 | 自定义 shader、分层截取、图像缓存和重放；画质、GPU 成本及视频纹理的实际表现均需设备验证 | 不列为轻量动效移植。若将来需要更强玻璃外观，应作为独立实验。 |
| `ThemeCrossFade` | 通过整幅旧画面快照淡出，涉及 DPR 对应的图像内存和视频/弹层内容 | 暂缓；如有明显主题切换卡顿，先在非播放页面测量。 |

关键依据：

- 当前 [GlassPopupTransition](<E:/Github Local/fluguo/lib/ui/widgets/glass/glass_popup_transition.dart:92>) 明确避免缩放模糊层，以防与背景内容交互时闪烁。因此 Prism 弹窗的缩放、水滴变形不能直接套用。
- Prism [KeyedAnimatedList 行存在动画](<E:/Github Local/fluguo/prism_ui/lib/keyed_animated_list.dart:205>) 修改 heightFactor，会实际移动后续行；[SnapSheet](<E:/Github Local/fluguo/prism_ui/lib/snap_sheet.dart:26>) 定义自身的停靠点。
- Prism [ThemeCrossFade](<E:/Github Local/fluguo/prism_ui/lib/theme_cross_fade.dart:186>) 调用 toImageSync；液态玻璃也有 [捕获图像路径](<E:/Github Local/fluguo/prism_ui/lib/liquid_glass_capture.dart:777>)。这只是源码风险识别，不表示已经在本项目设备上复现了卡顿、黑屏或泄漏。
- [RouteMotionHold](<E:/Github Local/fluguo/prism_ui/lib/route_motion_hold.dart:64>) 可以延后显示更新，等待静止的函数设有 [500 ms 上限](<E:/Github Local/fluguo/prism_ui/lib/route_motion_hold.dart:286>)。本项目的视频、加载指示等可能持续活动，不能将全局“没有动画”作为核心状态发布前提。

## 第一批实施边界与验收

实现时建议提取少量运动算法，沿用本地 AppMotion 和已有组件，不增加 prism_ui 包依赖；保留来源与必要的原文件声明。初期不改现有组件尺寸、布局树、图标、主题或业务回调。

需要验证的不是“有动画”本身，而是以下契约：

1. 静止时布局及视觉基线一致：按钮边界、面板锚点、胶囊最终位置/宽度、字号与滚动范围均不变。
2. 动画中连点、快速反向不跳变；业务回调不等待动画完成；播放状态立即反映真实意图。
3. 按钮点击区域、键盘/遥控器焦点、长按、滚动取消、下载连续拖选和读屏语义保持原行为。
4. 减少动画/辅助导航立即到位；电视使用现有短时长策略；页面隐藏、应用失活或组件销毁后可靠停止并清理监听。
5. 改动不造成播放器重复创建、重新打开媒体、丢失滚动位置或 Tab 导航状态。
6. 用目标 Windows/Android 设备的 profile 模式比较相同操作的 build/raster 帧耗时、内存和空闲 ticker；没有实测前不承诺更省电、更快或所有设备零掉帧。

可复用现有验证入口：`test/glass_motion_test.dart`、`test/control_motion_test.dart`、`test/glass_popup_motion_test.dart`、`test/app_page_transition_test.dart`、`test/shell_scroll_motion_test.dart`、`test/player_keyboard_test.dart` 和 `test/downloads_management_test.dart`。将来实施时再补充速度连续性、边缘命中及实际接入场景的必要回归；本轮评估未执行这些测试，既有测试通过不等于新动画已经验收。
