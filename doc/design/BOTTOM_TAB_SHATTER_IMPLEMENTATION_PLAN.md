# 底栏抛球与彩色碎片实施方案

> 实施时按步骤使用 `superpowers:executing-plans`。复选框用于记录完成状态。

**目标**是在 Jive 的首页、搜索、我的之间切换时，让小球从旧图标抛向新图标，撞开九片翻转的彩色碎片，新图标在同一时刻轻弹。

**架构**由 `FloatingNavBar` 识别直接点按并管理动画生命周期。新增一个 `CustomPainter` 绘制球和碎片，用同一时钟驱动目标图标的轻弹。切页由 `AppShell` 的现有回调处理。

**技术栈**为 FVM 锁定的 Flutter 3.41.3、`AnimationController`、`CustomPainter` 和 `flutter_test`。绘制使用 Flutter Canvas。

**设计依据**为已选定的浏览器预览「撞开彩色碎片」。下表记录移植到 Flutter 的首轮参数。

## 动效规格

| 阶段 | 参数与效果 |
| --- | --- |
| 触发 | 用户点按另一项时同步调用 `onSelect`，页面和选中态按原有时机更新。起点为旧图标中心，终点为新图标中心。 |
| 飞行 | 球半径 5 dp，琥珀渐变和旋转亮纹，尾迹逐点变淡。弧线最高处比图标中心高 19 dp。实际横向距离 `≤ 100 dp` 飞行 165 ms，`> 100 dp` 飞行 205 ms。按距离选时长，匹配预览在宽窄底栏上的节奏。 |
| 碰撞 | 到达时移除球体，同帧出现 **9 片圆角彩色碎片**。从中心沿九个方向散开，最远约 33 dp，交替顺、逆时针翻转，带轻微下坠和缩小，295 ms 内淡出。 |
| 图标 | 与碎片同帧开始缩放，约 86 ms 达到 `1.12×`，约 171 ms 回到 `1.0×`。只缩放图标本体。 |
| 配色 | 球体按高光、主色、暗部使用日间 `#FFF0C1 / #BF771F / #744308`、夜间 `#FFF7D7 / #F2B84B / #9D5512`。碎片依次循环深金、红、青、紫，日间使用 `#AB5F05 / #BD4742 / #247D80 / #8053B0`，夜间使用 `#FFD47B / #FFA39A / #8CDEE2 / #C7ABFF`。 |

页面及选中态先于碰撞呈现。当前项重复点按继续交给现有回调，新增动画仅由用户主动切换到另一项触发。页面内入口自动打开搜索时也走正常选中流程。

## 文件与职责

| 文件 | 改动 |
| --- | --- |
| `lib/app/widgets/nav_tab_shatter.dart` | 新增动效时间轴和绘制。定义 `NavTabShatter`、`NavTabShatterPainter`。 |
| `lib/app/widgets/floating_nav_bar.dart` | 接入直接点按、测量图标中心、管理动画和取消条件，在原有导航层上绘制效果。 |
| `test/app/widgets/nav_tab_shatter_test.dart` | 校验飞行和碰撞的边界、碎片数量和缩放时机。 |
| `test/app/widgets/floating_nav_bar_test.dart` | 校验真实 Tab 点按入口、连续切换、程序切换、几何变化和生命周期。 |
| `doc/codebase/CODEBASE_MAP.md` | 新增动效文件条目并补充导航组件职责。 |

## 实施步骤

### 1. 实现飞行与碰撞绘制

- [x] 新增 `nav_tab_shatter_test.dart`，覆盖距离 100 和 101 dp 时的 165 / 205 ms 边界、轨迹的起点和终点及 19 dp 弧高。校验碰撞前 0 片、碰撞开始 9 片、结束后 0 片。用固定进度校验相邻两片转向相反，以及图标在碰撞后约 86 ms 达到 `1.12×`、171 ms 恢复。
- [x] 用 `fvm flutter test test/app/widgets/nav_tab_shatter_test.dart` 运行新增测试，确认动效实现缺失时无法通过。
- [x] 在 `nav_tab_shatter.dart` 定义不可变的 `NavTabShatter({required Offset from, required Offset to})`。提供 `Duration get travelDuration`、`Duration get duration`、`Offset ballCenterAt(Duration elapsed)`、`double iconScaleAt(Duration elapsed)` 和 `List<NavTabFragment> fragmentsAt(Duration elapsed)`。`NavTabFragment` 包含 `Offset center`、`Size size`、`double rotation`、`double opacity` 和 `int paletteIndex`。使用固定角度和散开距离，保持视觉稳定并支持按时间断言。
- [x] 定义 `NavTabShatterPainter({required Animation<double> progress, required NavTabShatter? Function() effect, required Brightness brightness})`，将 `progress` 传给 `CustomPainter(repaint: ...)`。以动画进度和 `duration` 得到当前帧时间，飞行阶段绘制球和尾迹，碰撞阶段绘制缩小并淡出的圆角碎片。尾迹沿已飞过路径取样。碎片旋转用正负方向交替，宽度随翻转变化。动效空闲时直接结束绘制。
- [x] 重跑绘制测试，确认全部通过。

### 2. 接入悬浮底栏与取消逻辑

- [x] 在 `floating_nav_bar_test.dart` 增加以下回归测试。使用固定时长 `pump`，因为现有背光持续呼吸。

  | 测试 | 断言 |
  | --- | --- |
  | 直接点按切换 | 当次点按即调用 `onSelect`，首帧新 Tab 已选中。碰撞帧只有目标图标缩放，文字和追更红点位置稳定。 |
  | 重复点按与程序切换 | 重复点当前项时仍调用现有回调，新增动效不启动。直接修改 `selectedIndex` 模拟程序切换，只有选中反馈。 |
  | 连续点按 | 从首页点搜索，飞行途中再点我的。旧飞行立即结束，从最近选中项向我的发起新一段，最终仅我的发生碰撞。 |
  | 动画中断 | 动画中开启减少动态效果、切到后台、被弹窗覆盖，或改变底栏几何尺寸时，清除绘制并恢复图标缩放。返回前台或关闭弹窗后不会补播。 |
  | 可触达性 | 动效绘制期间仍能点按各 Tab。保留原有选中语义和追更提示。 |

- [x] 用 `fvm flutter test test/app/widgets/floating_nav_bar_test.dart` 确认新增交互断言能检出缺失的动效。
- [x] 在 `FloatingNavBar` 把 `_NavItem.onTap` 接入内部处理函数。先记录用户点按的目标与当前已选中项，随即调用 `widget.onSelect`。由 `didUpdateWidget` 消费与新 `selectedIndex` 匹配的点按意图。程序切换清理当前动画，不生成抛球。若本帧没有对应的选中变化，清除未消费的意图。
- [x] 给每个图标加固定尺寸的测量锚点，缩放包在锚点内。选中更新后的帧末，使用源和目标图标的实际中心换算到绘制层局部坐标。帧末回调核对请求序号、当前目标、挂载状态和可动状态。无法测量时完成正常切页即可。键盘引起底栏整体移动时，局部坐标随底栏移动。
- [x] 复用底栏的 `TickerProviderStateMixin` 新建单次 `AnimationController`。在外层 `Stack` 内、毛玻璃裁切层之上加入 `IgnorePointer` 和 `RepaintBoundary` 包裹的 `CustomPaint`。为弧线和碎片在顶部预留约 24 dp 的画布范围。仅绘制层和目标图标监听动画帧，图标用 `Transform.scale` 实现碰撞反馈。
- [x] 复用 `_motionEnabled`、`_foreground` 和现有路由可见性判断。下一次有效点按、非点按切换、进入后台、路由覆盖、`TickerMode` 关闭、系统减少动态效果、底栏宽高变化或组件销毁时，作废待启动请求并清理正在播放的效果。尺寸变化按底栏实际宽高判断。清除会重置画布和图标缩放。
- [x] 在 `CODEBASE_MAP.md` 增加新文件和导航组件职责说明。重跑导航组件测试及首页导航集成回归，确认两者通过。

### 3. 验证真实切换和两套主题

- [ ] 使用 FVM 格式化本次修改的 Dart 文件，并执行以下检查。

  ```bash
  fvm flutter test test/app/widgets/nav_tab_shatter_test.dart test/app/widgets/floating_nav_bar_test.dart test/features/home/nav_overlay_test.dart
  fvm flutter analyze
  fvm flutter test
  ```

- [ ] 在 Android 和 iOS 上分别检查日间与夜间，录制首页 ↔ 搜索、首页 ↔ 我的。验收球从图标中心出发、九片碎片从目标图标散开、轻弹与碰撞同步。额外检查搜索键盘按现有约 300 ms 时机弹出时，剩余碎片跟随底栏或自然收尾。切换主题、横竖屏及系统减少动态效果后核对切页与触控。模拟器验收可先完成，真机体验另行确认。


## 实施验证记录

- Flutter 分析通过。底栏动效、导航组件及首页导航的定向测试共 43 项通过。
- 全量测试在下载页用例 `waiting Wi-Fi asks before a one-time cellular resume` 停滞。单独运行该用例也未结束。排除该用例后，1093 项通过、3 项跳过。
- iPhone 17 模拟器和 Android API 35 模拟器均已安装调试构建，在日间、夜间点按导航并录制切换。Android 录像中可见琥珀小球、尾迹及夜间的九片碎片。减少动态效果、尺寸变化、路由覆盖和前后台切换由组件测试覆盖。物理设备上的体验待验证。

## 琥珀暖彩调整（方案 A）

用户选择 A 并授权执行。相比纯金箔方案 B 和微虹彩方案 C，A 保留暖彩碰撞趣味，同时以主题金色为主。

本次仅修改 `nav_tab_shatter.dart`、`floating_nav_bar.dart` 和本文档：

- [x] 将 `context.appColors.accent` 传入绘制器，球主体使用主题色；以奶油色 `#FFF0C2` 和金色 `#C98924` 为高光、暗面混色参考。夜间提亮高光、减轻暗面。
- [x] 用固定在左上的柔和渐变高光替代旋转亮弧；缓存渐变与调色结果，不增加模糊、图层或动画控制器。
- [x] 九片碎片按固定顺序分配为 5 片金色（含浅金 `#FFD782`）、2 片蜜橙 `#EEA052`、2 片柔珊瑚 `#DE8A78`。辅助色与主题色混合，夜间适当提亮。
- [x] 用现有翻转余弦值控制碎片明暗；尾迹远端降低饱和度与透明度。球大小、飞行轨迹、时长、碎片数量与扩散距离保持当前实现。
- [x] 仅格式化本次 Dart 文件。按用户要求不运行测试、分析、设备预览或 APK 打包，视觉效果由用户本地手动检查。

此前验证记录只对应首轮实现，不代表本次配色调整已经验证。

## 柔和彩纸调整（后续方案 A）

用户选定柔和彩纸方案，替换上一轮的暖色碎片配色。九片沿圆周交错分布为 3 片主题金、2 片珊瑚粉 `#EB8F9B`、2 片湖水青 `#65BEC4`、2 片柔紫 `#B39ADD`，首尾也避免同色相邻。

日间向黑色混合 6% 增强浅底辨识度，夜间向白色混合 12% 提亮。翻转暗面改为同色混合中性黑（日间 22%、夜间 16%），避免青紫色与金色混合后变浑浊。调色仍按绘制器缓存。

保留琥珀小球、拖尾、碎片数量与大小、飞行和碰撞节奏。本次仅修改绘制配色并格式化，不运行测试、分析或重新构建安装，效果由用户手动检查。
