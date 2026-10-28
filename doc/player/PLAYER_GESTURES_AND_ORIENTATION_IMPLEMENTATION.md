# 播放器手势与方向实施计划

> 执行方式：本会话直接实施，使用 executing-plans 与 test-driven-development 流程。

**目标：** 左右长按临时 2×，安全恢复基础速度；沿用系统左右横屏能力，遵循系统旋转锁。

**架构：** 继续使用播放器现有手势状态机和异步速度队列。方向由 SystemChrome 交给系统处理，不新增传感器插件或画布旋转。页面负责窗口指标变化时的拖动清理，控制器不随转向重建。

**技术栈：** Flutter 3.41.3 / FVM、video_player、flutter_test。

**需求：** [需求文档](PLAYER_GESTURES_AND_ORIENTATION_REQUIREMENTS.md)

## 全局约束

- 用户已批准建议规则；系统旋转锁开启时不绕过锁定，关闭后自动翻转。
- 固定临时 2×，松手恢复基础倍速；保留缓冲回退和最多一次重试。
- 触摸锁定时双侧长按仍生效，左右横屏转向不解除触摸锁。
- 保留竖屏视频、电视与退出全屏既有方向策略。
- 不新增依赖；不将自动化方向请求测试当作真机传感器验收。

## 重点检查

1. 基础速度高于 2× 时仍恢复正确；锁屏与普通播放左右行为一致。
2. 暂停、错误、完成、后台或切集后无重试和倍速残留。
3. 速度设置失败或异步命令过期时无错误提示状态或下一会话污染。
4. 同宽高的安全区变化保持触摸锁、控制器和播放状态；拖动安全取消。
5. 全屏方向请求不与退出竞态；系统物理翻转和旋转锁仍需真机验证。

## Task 1：双侧长按与临时速度生命周期

**文件：** player_gestures.dart、player_state.dart、player_playback_commands.dart、player_session_lifecycle.dart、player_gesture_layer.dart；测试 player_page_test.dart。

**接口：** 保留手势层的公开回调；内部复用 `_stopSpeedBoost`、`_queueSpeedBoostChange`。

- [x] 为普通播放两侧/中线的进入与基础速度恢复增加测试；将锁屏左侧旧断言改为应进入 2×。
- [x] 添加暂停、完成、错误、速度设置失败与异步取消的回归，先运行观察预期失败。
- [x] 去掉右侧限制和多余状态；补齐入口条件、速度失败与终止清理，测试转绿。

## Task 2：方向策略与转向中的交互

**文件：** player_page.dart、player_controls_state.dart；测试 player_page_test.dart。

**接口：** 使用现有 `_applyFullScreenSystemUi` / `_idlePreferredOrientations`；窗口指标变化通过 WidgetsBindingObserver 清理拖动。

- [x] 增加同宽高安全区变化、锁屏与控制器保留测试，以及拖动中指标变化的撤销测试。
- [x] 如回归暴露缺口，先验证失败，再补齐交互清理；保留现有双横屏方向请求并解释系统锁语义。
- [x] 验证退出全屏、竖屏视频和现有播放器测试。

## Task 3：全量验证与交付记录

- [x] 执行 `fvm dart format lib test`、`fvm flutter analyze`、`fvm flutter test` 与 SDK 一致性检查。
- [x] 自查差异及需求覆盖，更新需求状态、索引与测试结果。
- [x] 明确记录真机尚未验证的方向触发、系统旋转锁、安全区与交叉场景。

## 执行记录

- 2026-10-28：使用当前 checkout 的独立功能分支，保留本会话未提交需求文档；无其他既有代码改动。
- 方向策略已提供双横屏声明；本次不增加强制方向或传感器轮询。


### 实现与审查结果

- 双侧长按：普通与触摸锁定状态均支持，去掉右半屏专属状态；保持固定 2× 与原倍速恢复。
- 临时状态：暂停、完成、失败、后台及会话切换时清理；倍速设置失败时停止临时状态并恢复基础速度。
- 速度写入：菜单与长按共用串行队列，代次守卫丢弃尚未执行的过期命令；基础速度写入中不接受新长按。换控制器时重置队列，旧 native Future 不阻塞新会话。
- 方向：保留现有左右横屏系统声明及系统旋转锁语义；不新增传感器插件。窗口指标变化时取消定位与亮度/音量拖动，保持触摸锁和播放控制器。
- 独立只读审查发现菜单与旧恢复命令竞态；已增加先失败后通过的回归并修复，复审未发现 P1/P2 问题。
- Ruling：保留系统自动旋转方案；物理姿态与旋转锁不可用 Widget 测试证明，保留真机验收项。

### 验证记录（2026-10-28）

| 检查 | 结果 |
| --- | --- |
| 改动前播放器测试 | 65 通过，2 跳过 |
| 新增回归先失败 | 复现左侧不倍速、暂停/完成未恢复、设置失败残留、转向拖动未取消、菜单速度被覆盖、跨会话速度阻塞 |
| 改动后 `fvm flutter test test/features/player/player_page_test.dart` | 79 通过，2 个既有跳过；最终全量运行也包含这些测试 |
| `fvm dart format lib test` | 255 个文件检查，最终 0 个改动 |
| `fvm flutter analyze --no-pub` | No issues found |
| `./tool/check_flutter_sdk.sh` | SDK 配置一致：3.41.3 |
| `git diff --check` | 通过 |
| 原样全量 `fvm flutter test --no-pub --reporter expanded` | 下载用例挂起，2 分 13 秒后中止；此前 772 通过、3 跳过、2 失败（其后又新增 2 项播放器回归） |
| 最终全量排除单个挂起用例 | 774 通过、3 跳过、2 项基线失败，无新失败 |

最终全量命令：

```bash
fvm flutter test --no-pub --reporter expanded \
  --name '^(?!waiting Wi-Fi asks before a one-time cellular resume$).*'
```

以下问题在 `af20c8e` 的独立源码快照中再次复现，未修改相关代码或测试：

1. `test/features/home/nav_overlay_test.dart` → `collapsed root row shows a transparent primary feed label`：位置断言预期 40.5，实际 52.5。
2. `test/features/detail/detail_page_test.dart` → `returning from the player expands the group of the played episode`：滚动查找抛出 `Bad state: No element`。
3. `test/features/download/download_management_page_test.dart` → `waiting Wi-Fi asks before a one-time cellular resume`：在基线单独运行 25 秒仍未完成，停止该测试进程。工作分支原样全量也在同一用例挂起。该用例不计入最终排除后的通过数。

前两项在基线的 home/detail 两文件测试中得到 51 通过、2 失败，错误与工作分支一致。

### 待真机验收

- Android 手机与 iPhone：旋转锁关闭时物理左右横屏往返；开启时不自动翻转，关闭后恢复。
- 翻转中的播放连续性、安全区、触摸锁、长按、菜单与退出全屏。
- iPad 多任务、Android 大屏/折叠屏的窗口方向限制与降级表现。

自动化验证了方向请求、窗口安全区变化和状态保留，未将这些等同于传感器与系统锁验收；本次未安装或发布应用。
