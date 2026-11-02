# 共享选集网格实施计划

**Goal:** 播放器与详情页使用同一自然宽度选集胶囊，每行自然左对齐。
**Architecture:** `lib/shared/episode_grid.dart` 接收显示顺序的 episodes、selectedIndex 和索引点击回调；页面继续管理排序、百集分组及播放。恢复 Wrap + 原始 ChoiceChip，用 start 自然左对齐每行，不创建内部滚动容器。
**Tech Stack:** Flutter / Material / 现有 ChoiceChip，无新依赖。
**Spec:** 用户最新决定：“还是不要两端对齐，回到自然左对齐”。下文保留历次试验与验证记录，以本节和末尾当前方案为准。

## 约束与取值

- 按钮恢复最初 ChoiceChip 的自然宽度、主题字号、内边距、胶囊形状和触控占位，不按最长名称统一列数或高度。
- 横向固定间距 8dp，行间距 8dp，WrapAlignment.start 将每行按钮自然靠左排列。
- 取消强制多行、整排测高、固定宽度与额外长按展示策略；保留原有选择态和无障碍行为。
- 删除 DetailPageLayout 中已由共享组件取代的选集列数/比例规则；不更改页面边距和其他布局指标。
- 当前工作区包含大量既有未提交变更，在原位置增量修改，不提交、不覆盖其他工作。

## Review Focus

三位数集号宽度；长标题不撑宽；大字号/窄屏不溢出；倒序/分组索引映射不误播；无嵌套滚动。

## 执行步骤

- [x] 1. 为共享网格添加真实布局边界、末行、窄屏/大字号、长标题、选择回调与读屏测试，运行确认缺少组件时失败。
- [x] 2. 实现 EpisodeGrid({required List<Episode> episodes, required int selectedIndex, required ValueChanged<int> onEpisodeTap})，运行共享测试。
- [x] 3. 替换两页选集渲染、移除旧列数规则，更新旧布局断言并补两页共享网格/索引验证。
- [x] 4. 更新代码地图和文档索引，格式化、SDK 校验、静态分析、相关测试及完整测试；记录实际结果与既有失败。

## 首次等宽网格实施验证

- 共享网格 7 项：完整行左右边界、等宽与 8dp 间距、末行位置、三位数集号、窄屏/大字号减列、平板、长名称/语义/点击与空列表。
- 新增详情分组正倒序索引测试 2 项；播放器百集分组测试补充当前集点击身份验证。
- 相关回归（排除以下既有失败）：132 通过、2 跳过；`fvm flutter analyze` 与 `./tool/check_flutter_sdk.sh` 通过。
- 未筛选相关回归重现文档已记录的 `returning from the player expands the group of the played episode` 失败：测试在播放器菜单滚动定位阶段抛出 `Bad state: No element`，本轮未修改该场景。
- 未筛选 `fvm flutter test --reporter expanded`：1013 通过、3 跳过、2 失败，并在下载用例处无进展，于 90 秒终止（退出码 124），不能视为全量通过。
  - `collapsed root row shows a transparent primary feed label`：首页标签位置断言失败（期望 40.5，实际 52.5）。
  - `returning from the player expands the group of the played episode`：播放器菜单滚动定位失败。
  - `waiting Wi-Fi asks before a one-time cellular resume`：持续无进展。
  - 三项均已记录在 `doc/player/FAILURE_SOURCE_SWITCH_PLAN.md`；本轮未修改其断言以掩盖失败。
- 完整日志：`/tmp/jive-episode-full-tests.log`；相关通过日志：`/tmp/jive-episode-focused-tests.log`。
- 格式化与 `git diff --check` 通过。尚未进行模拟器/真机视觉验收。

## 后续调整：长集名完整换行（2026-11-02）

用户要求超宽集名直接换行。共享组件取消单行截断，按每个单元的实际文字宽度、主题字体和字号缩放测量多行高度，每行按钮以最长集名统一高度，仍保留等宽列、8dp 间隔和末行左对齐。普通按钮继续保持至少 44dp，高按钮采用 22dp 圆角，避免窄长胶囊的端部挤压首尾文字。

Flutter ChoiceChip 内部默认继承 maxLines=1，且其固有高度计算偏向单行；本轮显式解除行数限制并提供实际标签高度，不使用 IntrinsicHeight 重复测量。共享测试验证长名称确实形成多行、文字范围落在按钮内、大字号窄屏不截断、同排等高及点击索引。

本次调整验证：静态分析、SDK 一致性与差异检查通过；相关回归 133 通过、2 跳过，沿用排除既有 `returning from the player expands the group of the played episode` 的筛选。新增的大字号窄屏长名称测试通过，日志为 `/tmp/jive-episode-wrap-focused-tests.log`。本次未重复全量回归或进行模拟器视觉验收。

## 历史方案：按集名长度统一调整列数（2026-11-02）

用户认为窄列换行观感不佳，确认按集名长度减列。TextPainter 按主题字体、字号缩放和 locale 测量每组所有集名的单行宽度，取最长值加横向内边距，与原最小单元宽度取较大值后计算列数。普通集号在宽度允许时仍为 5 列，较长名称自然降低为 4/3/2/1 列；同组所有行使用相同列数。仅单列仍超宽或集名自带换行时保留多行完整显示，避免回到窄列高按钮。排序、百集分组和原始索引回调继续由页面管理。

共享测试新增三位数集号、短期号与加更名称的减列场景；长名称测试改为验证整组减至单列且不换行，大字号超长名称保留完整展示兜底。

本次验证：静态分析、SDK 一致性与差异检查通过；相关回归 136 通过、2 跳过，继续排除既有 `returning from the player expands the group of the played episode` 失败。日志为 `/tmp/jive-episode-length-focused-tests.log`。本次未重复全量回归或进行模拟器视觉验收。

## 历史方案：恢复初版自然宽度、每行两端对齐（2026-11-02）

用户明确拒绝“单行省略＋长按查看”和“完整换行增高”两种新策略，要求回到初版，只调整行两端对齐。本轮恢复原始 ChoiceChip，使用 WrapAlignment.spaceBetween；去掉最长标题测量、整组减列、等宽占位、强制行高和自定义标签排版。不再由一个超长集名影响其他按钮大小；行间距及最小横向间距均为 8dp。两页继续共享 EpisodeGrid 接口，保留排序/百集分组/选中态/点击映射。

共享测试改为真实检查各行两侧边界、自然宽度差异、长名称不撑大其他按钮、窄屏与大字号、选择语义与点击索引。

本次验证：相关回归 132 通过、2 跳过，静态分析、SDK 一致性与差异检查通过；继续排除已记录的 `returning from the player expands the group of the played episode`。补充在宽度松约束下铺满内容边界的测试；两项播放器返回测试等待路由入场动画后点击靠右的选集按钮，避免在按钮仍随路由移入时点到屏幕外。日志为 `/tmp/jive-episode-natural-focused-tests.log`。本轮未重复完整回归，未进行模拟器视觉验收。

## 当前方案：自然左对齐（2026-11-02）

按用户最新决定，将共享组件 WrapAlignment 改为 start，所有行从左排列，横纵间距均固定 8dp；保留自然宽度胶囊及现有主题、选中态、分组、排序和点击行为。更新共享组件和详情分组选集测试，验证每行左边界及相邻按钮固定间距。

左对齐调整验证：静态分析与差异检查通过；相关回归 132 通过、2 跳过，沿用排除既有 `returning from the player expands the group of the played episode` 的筛选。日志：`/tmp/jive-episode-left-focused-tests.log`。
