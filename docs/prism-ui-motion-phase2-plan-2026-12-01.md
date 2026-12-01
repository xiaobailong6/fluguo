# Prism UI 后续两项移植方案

日期：2026-12-01。此文保留实施前的方案。后续状态：**第 5 项弹窗位移已接入；第 6 项因尚无原生 profile 证据，保留现有调度**。具体改动和检查见 [本批实施记录](prism-ui-motion-phase2-implementation-2026-12-01.md)。按钮回弹、底栏胶囊、状态图标见 [第一批实施记录](prism-ui-motion-implementation-2026-12-01.md)。

评估依据为当时 FlGuo 工作区、本地 `prism_ui/` 源码及本机 Flutter 3.47.4 SDK 源码。评估阶段没有修改应用实现或执行设备 profile；后续实施记录单独列出实际验证结果。本地 Prism 版本标记为 0.1.3，不据此推断远端最新版本。

## 建议与顺序

| 项目 | 建议实施方式 | 预期价值 | 风险 / 改动量 |
| --- | --- | --- | --- |
| 5. 弹窗、面板动画收尾 | 先在现有 `GlassPopupTransition` 内试用有限时长、无过冲的阻尼位移；保留路由与透明度规则 | 打开与落位更柔和，视觉收益需对照确认 | 中低 / 小；需要核对反向关闭、锚点、模糊和输入 |
| 6. 分帧构建、列表刷新调度 | 先测量，再单独试验普通列表的屏外构建预算 | 如果首帧确实被屏外构建占用，可能降低转场期间的构建峰值 | 中 / 中；收益尚未证实 |
| 第 6 项中的通用路由暂停、整页延迟刷新 | 暂不移植 | 当前收益不明确，容易延迟用户看到最新状态 | 中高至高 / 大 |

建议顺序：**弹窗小范围试点 → 视觉与交互验收 → 搜索页性能基线 → 有证据再做列表试点**。两项独立交付，性能实验不作为弹窗改动的前置条件。

## 5. 弹窗与面板：保留现有路径，细调位移

### 当前已经具备什么

- [GlassPopupRoute](<E:/Github Local/fluguo/lib/ui/widgets/glass/glass_popup_transition.dart:9>) 管理主题、根导航、遮罩和关闭规则；现有进入 / 退出时长为 340 / 260 ms，电视上限 200 ms，减少动画时归零。
- [GlassPopupTransition](<E:/Github Local/fluguo/lib/ui/widgets/glass/glass_popup_transition.dart:82>) 已有淡入淡出及小位移，正反向使用相同映射，途中反向时画面位置不会因切换曲线突变。默认纵向 10 dp、锚定菜单 12 dp、电视选择面板横向 4 dp。
- 当前明确避免缩放带背景模糊的弹层。锚定位置、向上 / 向下展开、安全区和键盘避让由现有布局负责。
- [ControlPresence](<E:/Github Local/fluguo/lib/ui/widgets/control_presence.dart:7>) 实际用于播放器锁定 / 解锁按钮，隐藏时立即撤出点击、焦点与语义，再完成淡出。它不是另一类弹窗。

因此，第 5 项是现有动效的细调，不需要重新实现弹窗系统，也不能将已有的反向位置连续性算作新收益。

### 推荐方案 A：由路由进度驱动的阻尼位移

1. 在 `GlassPopupTransition` 拆开透明度和位移的进度映射。透明度继续使用当前有界、单调的映射；位移试用归一化的临界阻尼曲线，确保起点、终点精确且终点速度收敛，不产生越过最终位置的回弹。
2. 仍只读取路由传入的 `animation`，不增加独立运行的 `AppSpring` 或 ticker。路由何时完成退出，视觉动画就何时结束，避免路由先移除、弹簧还没播完。
3. 位移映射正反向一致，保留中途反向时的位置连续性。曲线换成阻尼形式**不等于**反向时仍保持速度连续；这一方案不承诺物理速度连续。
4. 位移距离、时长档位和最终几何保持现有值。首轮无过冲；如果对比没有明显改善，保留现有曲线即可。
5. 保留 `AnimatedBuilder.child` 复用，避免每帧构建选项正文。保持现有变换与命中关系，不改成按压组件的 `PaintScale` 命中策略，也不增加接管手势的容器。
6. 减少动画直接到最终状态。快速关闭、失活、隐藏和销毁时不引入新计时器；如发现现有生命周期问题，单独以复现用例修复。

Prism [dialog.dart](<E:/Github Local/fluguo/prism_ui/lib/dialog.dart:33>) 的核心视觉是 1.2 → 1 缩放，退出时保留当下缩放再淡出；这里仅借鉴阻尼收尾和中断处理的原则。其缩放、液态遮罩、尺寸与按钮样式不适合直接用于当前玻璃面板。

需要区分两种“重开”：同一个动画控制器反向再正向，可保持当前绘制位置；真实弹窗被 pop 后重新 push 是两个路由实例，应各自管理生命周期，不跨实例共享弹簧、焦点或结果。

### 接入范围

| 场景 | 当前接入点 | 本次建议 |
| --- | --- | --- |
| 锚定选择菜单 | `glass_selector.dart`、`choice_panel.dart` → `GlassAnchoredPopup` | 第一试点；覆盖上下展开、RTL、窗口边缘及键盘弹出 |
| 普通确认 / 信息对话框 | `glass_dialog.dart` → `GlassPopupTransition` | 第一试点；保留返回值、内部滚动、按钮位置与模态行为 |
| 播放设置居中卡片 | [showPlayerPanel](<E:/Github Local/fluguo/lib/ui/player/playback_sheets.dart:97>) | 同一共享组件的后续接入；确认仍无背景模糊，视频持续播放 |
| 不可取消的进度对话框 | `showGlassDialog(dismissible: false)` | 扩展回归后接入；遮罩 / 系统返回不可关闭，程序显式 pop 仍有效 |
| 可拖拽底部面板 | [showPlayerSheet](<E:/Github Local/fluguo/lib/ui/player/playback_sheets.dart:51>)、下载任务详情面板 | 保留 `showModalBottomSheet` 与 `AppMotion.sheet`；不叠加另一套位移动画 |
| 锁屏控件显隐 | `ControlPresence` | 保留当前单调淡入淡出；没有必要给透明度增加弹簧 |

上述普通菜单、对话框和居中播放器卡片共用 `GlassPopupTransition`。若分批验证，需添加内部可选策略且默认保留现状，先由试点调用方启用；不能直接改共享默认值后声称只影响普通菜单。

### 暂不选方案 B：路由本身保留速度的弹簧控制

真正让弹层反向时保留速度，需要处理路由动画控制器、反向剩余时间、状态通知及路由移除时点。沿用第一批组件的独立 `AppSpring` 并不能自动满足这些契约。Flutter SDK 的 `widgets/routes.dart` 中，`popped` 通常早于退出动画完成，`completed` 和 `finalizeRoute` 对应后续清理；不能为了等待弹簧擅自改变调用方收到结果的时机。

若将来确实需要明显弹性或拖拽跟手，再独立设计路由控制方案。对当前 4–12 dp 的轻移，这一复杂度暂不划算。

### 验收与回退

- 相同主题、字号、窗口下比较静止截图和控件矩形；面板尺寸、锚点、文字换行与滚动范围一致。
- 检查多个入场时点关闭、连点选项、重复开关；返回值只提交一次，无残留遮罩、无监听泄漏。实际 Navigator 路由测试与动画控制器测试均需覆盖。
- 透明度始终在 0–1；不缩放玻璃。滚动背景与播放背景下检查闪烁，浅 / 深主题、RTL、减少动画、电视均需覆盖。
- 保留鼠标、触摸、键盘和遥控器的命中与焦点行为；进度弹窗的关闭限制不能失效。
- 复用 `glass_popup_motion_test.dart`、`glass_dialog_test.dart`、`control_motion_test.dart`、`app_keyboard_focus_test.dart`，新增用例只补足真实路由中断等缺口。
- 若无明显观感提升或出现闪烁，仅撤回位移策略。无需回退第一批按钮、底栏和图标改动。

## 6. 分帧构建与列表刷新：先证明工作发生在哪里

### 现状决定了收益范围

| 当前结构 | 对移植方案的影响 |
| --- | --- |
| [DramaSliverGrid](<E:/Github Local/fluguo/lib/ui/widgets/drama_grid.dart:90>) 已用 `SliverGrid.builder` | 已按需创建列表元素；再包一层 `NextFrame` 不会减少总工作量 |
| [SearchPage](<E:/Github Local/fluguo/lib/ui/search/search_page.dart:224>) 只监听结果区；缓存匹配和联网结果渐进展示 | 不应为等转场而延迟第一批结果、最终结果或错误；输入框应保持响应 |
| [ExplorePage](<E:/Github Local/fluguo/lib/ui/explore/explore_page.dart:521>) 已有内容入场、骨架和分页实例保留 | 根页 Tab / 分类切换不等同于新路由入场，不能仅监听 ModalRoute 就认为覆盖这些情况 |
| [详情页选集](<E:/Github Local/fluguo/lib/ui/detail/detail_page.dart:1465>) 按组构建，每组 30 集 | 不存在一次构建全部长剧集的必然问题；标题、播放 / 下载按钮、预开媒体不适合延迟 |
| 下载页已有增量同步与局部订阅 | 不为动画延后进度终态、删除、失败和权限更新；也不触碰连续拖选 |
| Tab 按需创建，隐藏页暂停动画，返回保留实例 | 不应重复实现一套页面延迟挂载或快照系统 |

已有 [2026-11-27 性能记录](performance-2026-11-27.md) 中的下载微基准测的是原生同步成本，不能用它证明 Flutter 路由首帧或列表绘制有瓶颈。

### Prism 中可取与不宜直接搬入的部分

| 机制 | 本地源码行为 | 取舍 |
| --- | --- | --- |
| [ArrivalCacheExtentMixin](<E:/Github Local/fluguo/prism_ui/lib/route_motion_hold.dart:210>) | 屏外布局缓存由 0 → 120 px → 默认值，等待路由与全局动画收尾 | 借鉴按阶段控制屏外构建；不照搬清零缓存与全局等待 |
| [NextFrame](<E:/Github Local/fluguo/prism_ui/lib/route_motion_hold.dart:251>) | 首帧占位，下帧挂载实际子树；默认占位没有尺寸 | 当前不做整页移植；会增加内容出现延迟，默认占位还可能改变布局 / 滚动范围 |
| [RouteMotionHoldMixin](<E:/Github Local/fluguo/prism_ui/lib/route_motion_hold.dart:64>) | 转场期间合并更新，随后等待全局 transient callbacks，等待上限 500 ms | 当前不移植通用状态拦截；播放器或加载指示等活动可使无关页面等待至上限 |
| [DeferredPushRouteMixin](<E:/Github Local/fluguo/prism_ui/lib/deferred_push.dart:12>) | 自建路由控制器，暂时静默 ticker，首帧后恢复；有 hold 时最多等 50 ms | 暂不移植；会介入路由时间和开始时机，不只是延迟构建一块 UI |

屏外布局缓存不是网络缓存、海报磁盘缓存或视频预加载。Flutter SDK `rendering/viewport.dart` 也说明缓存区域中的子项会参与布局，并用于部分辅助滚动行为；缩减缓存仍须验证滚动与可访问性。

### 第一候选：带关键词进入搜索页时的屏外构建

候选入口是 `source_actions.dart` → `SearchPage(query: ...)` → `_resultsBody` 中的 `CustomScrollView`。只有结果在路由转场期间到达、且屏外子项构建产生明显峰值时，这个试点才有价值。空查询进入搜索页主要展示搜索记录；结果到达时转场已经结束的场景，也不应额外等待。

实施设计：

1. 在搜索结果列表附近加局部策略，默认关闭。不修改 `AppMotion.page`、`BackGesture`、Navigator 控制器或 `DramaFeed` 请求与通知机制。
2. 首次入场且当前路由正在正向动画时，试验较小但非零的 `scrollCacheExtent`。参数按实际行高、默认缓存和设备测量确定；不将 0 / 120 px 作为全平台固定配方。
3. 可见结果和当前视口立即构建，返回的最新数据立即显示。仅减少屏外提前布局，保留列表 key、控制器、滚动位置、网格行高、焦点结构和总数据量。
4. 当前路由入场结束后恢复默认缓存。用户开始滚动、发出焦点导航、快速返回或取消进入时，立即退出限制；计时兜底不超过当前配置的入场时长，重复数据通知不重置期限。
5. 减少动画、辅助导航、电视、非当前页面和动画已经完成的页面直接沿用默认策略。先做普通手机 / 桌面搜索路径，后续是否扩展由测量决定。
6. 回调绑定当前路由和页面代次，query、source、profileEpoch 变化或 dispose 后旧回调失效；移除监听和计时器。保留原有权限即时失效逻辑。
7. 同时检查恢复缓存后的几帧，避免把转场中的卡顿搬到转场结束那一刻。

### 列表刷新与分帧的进一步边界

首轮不缓存整份旧 UI，也不延后 `DramaFeed.notifyListeners()`。缓存 → 联网结果替换、分页追加、错误 / 重试、权限变化和用户主动切换都应按当前规则即时反映。

若 profile 后续证明存在重复、非关键的展示计算，先缩小监听和复用计算结果。只有可独立、可取消、没有点击或焦点语义的装饰工作才考虑移到下一帧；以页面与查询代次作为键，只留最新任务，使用明确时间上限，不等待全局动画静止。框架本来就可能合并同帧 build 请求，不能仅凭通知次数判断有收益。

将一个昂贵同步函数放进 `addPostFrameCallback` 仍会占用 UI isolate；它不会自动并行，也不会自动减少耗时。只有把真实工作拆开，并且不增加可见内容等待，分帧才值得采用。现有搜索骨架与真实网格的单元尺寸一致，也不代表总内容高度相同，不能用占位替换已显示列表来保证滚动不变。

### 性能验收与停止条件

1. 在目标 Windows / Android 设备的 profile 模式建立基线；可用现有 [PerfHud](<E:/Github Local/fluguo/lib/ui/widgets/perf_hud.dart:18>) 辅助观察，再用时间线定位构建、布局、图片解码或 raster 开销。HUD 是滚动窗口统计，不能替代单次操作记录。
2. 基线与试验使用相同数据、窗口、主题、刷新率和图片缓存条件；冷 / 热缓存分别记录，建议每种情形重复至少 20 次。对照带关键词入场、快缓存 / 慢联网、快速滚动、快速返回及再次打开。
3. 同时比较 build / raster 的 P95 与超预算帧数、首次结果显示时间、输入与焦点响应、滚动偏移和内存；观察窗口覆盖入场和缓存恢复之后。按实际刷新率判定预算，不以 debug 模式 FPS 作结论。
4. 如果主要瓶颈在 raster、背景模糊或图片解码，改变屏外构建不一定有效，应针对测得的开销另行处理。若没有可重复改善，或只是延后结果 / 延后卡顿，关闭试点。
5. 行为回归复用 `search_content_motion_test.dart`、`progressive_search_test.dart`、`app_page_transition_test.dart`、`ui_performance_test.dart` 和 `app_keyboard_focus_test.dart`；覆盖缓存 / 网络竞争、换查询、换用户、权限撤销、返回及滚动焦点。Widget 测试通过不能替代设备性能证据。

两项方案均以保留现有功能、主题和布局为约束。实际采用的机制和来源记录以实施记录及 `THIRD_PARTY_NOTICES.md` 为准。
