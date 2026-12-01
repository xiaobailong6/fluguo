# Prism 后续两项实施记录

日期：2026-12-01。依据为 [移植方案](prism-ui-motion-phase2-plan-2026-12-01.md)。本批状态：**弹窗位移收尾已完成；列表分帧与刷新调度保持原实现，尚未启用。**

## 已落地的弹窗收尾

应用实现仅调整 [GlassPopupTransition](<E:/Github Local/fluguo/lib/ui/widgets/glass/glass_popup_transition.dart:82>) 的位移映射：使用无过冲的临界阻尼响应，并修正有限时长的末端残差，起止位置精确、末端斜率归零。透明度继续用原曲线。

生效范围为共用该组件的锚定选择菜单、普通 / 进度对话框、播放器居中设置面板和电视选择面板。当前这组路径已经一起验证，因此直接更新共享组件；没有留下仅部分页面启用的实验开关。

- 保留默认 10 dp、锚定菜单 12 dp、电视面板 4 dp 的位移范围；时长仍为进入 340 ms / 退出 260 ms，电视上限 200 ms，减少动画立即到位。
- 保留所有尺寸、锚点、安全区、内部滚动、颜色、字体、圆角及现有命中关系；没有缩放模糊层。
- 仍使用原路由的动画进度，没有额外 controller、ticker 或计时器。选择结果不等动画结束才返回，路由继续按原生命周期清理。
- 同一路由中途反向时绘制位置连续；这里没有实现反向速度连续，也不在不同弹窗实例之间共享运动状态。
- `showModalBottomSheet` 的可拖拽底部面板、`ControlPresence` 的锁屏按钮、页面路由和业务状态更新均沿用原实现。

位移曲线采用本地 `AppSpring` 同类末端修正思路，参考来源已补入 `THIRD_PARTY_NOTICES.md`，未引入 Prism 包依赖。

## 布局及交互验证

改动前先生成真实组件的截图基线，改动后比较完整静止画面的 RGBA 像素：

| 维度 | 检查范围 |
| --- | --- |
| 窗口 | 390 × 760 手机、1000 × 760 桌面 |
| 主题 | 浅色、深色 |
| 排版 | LTR、RTL |
| 弹层 | 锚定菜单、普通对话框、播放器居中面板 |

共 **24 组静止画面逐像素一致**；另保存运动中关键帧并查看代表性图像。此证据来自 Flutter widget 渲染场景，不是 Android / Windows 真机视频背景的验收。

新增 `test/popup_settle_test.dart` 的 10 项回归覆盖：有界单调位移、原透明度、正文不逐帧重建、布局尺寸、中途反向、45 / 120 / 270 ms 入场时点选择立即返回、退出后的遮罩清理和再次打开、电视 Enter 激活、减少动画、键盘避让及 RTL。

扩展验证发现下载测试原先点击整张卡片的中心，假仓库没有海报时会碰到独立的“重试海报”按钮。切回旧位移映射后同项失败仍可复现。已将该测试文件的卡片点击 / 长按目标明确到卡片标题，保留原业务断言；未修改下载界面或海报重试实现。

最终验证使用 Flutter 3.47.4 / Dart 3.13.3：

- 标准版相关 14 个测试文件及 1 个截图验证文件：**89 项通过**。
- `ALL_SOURCES=true` 下弹窗、搜索和下载的 6 个测试文件：**55 项通过**。
- `flutter analyze --no-pub lib test scripts`：**零诊断**。
- 改动 Dart 文件格式检查和 `git diff --check` 通过。
- 不是两版完整测试集；未重跑与此次 UI 位移无关的原生 Go 测试。

标准版回归包含 `popup_settle`、`glass_popup_motion`、`glass_dialog`、`control_motion`、`app_keyboard_focus`、`app_page_transition`、`player_keyboard`、`player_screen_lock`、`mini_player_controls`、`search_content_motion`、`progressive_search`、`ui_performance`、`shell_scroll_motion`、`downloads_management`。全站源检查为其中的 `popup_settle`、`glass_popup_motion`、`glass_dialog`、`search_content_motion`、`progressive_search`、`downloads_management`。

日志与预览保存在忽略目录 `build/`：

- `popup-settle-final.log`、`popup-settle-all-sources.log`、`popup-settle-analyze.log`。
- `popup-layout-baseline.log`、`popup-baseline-*.rgba`、`popup-before-*.png`、`popup-after-*.png`。
- `popup_layout_preview_test.dart`：本机截图检查工具，基线记录使用 `POPUP_RECORD_BASELINE=true`，默认执行前后比较。
- `popup-download-baseline.log`：旧位移映射下复现的测试误点；`popup-download-regression.log`：目标修正后下载和弹窗 37 项通过。

## 列表调度为何没有启用

已检查本机设备与工具链：未发现可用 Android 目标，Flutter doctor 报告缺少 Android SDK，同时缺少 Windows 原生构建所需 Visual Studio C++ 工具链。本机浏览器目标不能替代本项目原生播放器和文件桥接场景的性能证据。

因此，本轮无法完成方案要求的目标设备 profile 对照。没有根据 debug widget 测试耗时推断帧率收益，也没有先启用一个未经测量的缓存缩减策略。搜索结果、错误、权限变化、分页、焦点和滚动仍按原时序处理。

第 6 项后续仍须先在具备工具链的目标设备上，测量带关键词进入搜索页的 build / raster 峰值及首次结果显示时间；只有证实瓶颈来自屏外构建，才尝试局部 `scrollCacheExtent` 策略。通用路由暂停、全局动画等待、整页延迟刷新和 `NextFrame` 占位均未移植。

本批没有新增依赖或改动 `pubspec.yaml` / `pubspec.lock`，没有修改 `source/`、`live/`、参考项目 `prism_ui/`。没有构建安装包、提交或推送；真实设备上的动态背景闪烁、帧耗时与最终观感仍需后续验证。
