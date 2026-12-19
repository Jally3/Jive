# 首页首屏自动恢复 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 首页首屏失败或为空时，用户可随时取消自动探测，首个返回有效列表的来源临时接管首页。

**Architecture:** 浏览仓库隔离有效快照、合并请求、按源排队。首页恢复控制器管理同源复核、补页和分批并发；页面管理可见性、遮罩及临时来源。全局选源只响应用户手动操作。

**Tech Stack:** FVM Flutter 3.41.3、Dart、Riverpod、SharedPreferences、flutter_test。

**Spec:** [首页首屏无内容自动恢复与临时换源](../../../doc/home/HOME_EMPTY_LIST_SOURCE_FALLBACK_REQUIREMENTS.md)

## Global Constraints

- Flutter Android / iOS；仅「综合 → 全部」，同一过滤策略和一小时快照。有效旧列表不被空结果替换。
- 每批 3 个，每个最多等待 3 秒；不提前补位、不设整轮上限。不得写全局偏好、影响搜索或重复加载获胜页。
- 每次测试前检查内存，使用有超时和进程清理的 `fvm flutter test`；工作树已有需求文档和索引改动。

## Review Focus

1. 排队超时后不能再发请求，其他订阅者仍能得到结果。
2. 补页后切分类或重启不能再显示空缓存。
3. 上一批的迟到命中或同帧第二次命中不能覆盖首页。
4. 用户选择同一全局来源也要结束临时状态，取消后下拉不能自行切源。
5. 页面被覆盖、切后台、网络或过滤变化使未决结果失效。

---

### Task 1: 有效列表与快照

**Files:** `lib/data/vod_source/home_vod_browse_repository.dart`, `lib/features/home/controllers/paged_video_controller.dart`, `test/data/vod_source/home_vod_browse_repository_test.dart`.

**Interfaces:** `HomeVodBrowseRepository.firstPage` 返回已校验的 `VideoPage` 与 `fromCache`；`rememberPage(VodSource, VideoPage)` 保存获胜页；`PagedVideoController.installPage(VideoPage)` 保留真实页码。

- [x] 用真实缓存验证 `empty refresh keeps snapshot and cursor`：`expect(controller.items, hasLength(2))`，再加载请求第 3 页；重开缓存仍有旧列表。验证错误来源和空白标识被丢弃。
- [x] `fvm flutter test test/data/vod_source/home_vod_browse_repository_test.dart` 先确认空响应覆盖快照导致失败。
- [x] 在读取、写入和应用分页时校验条目，保留有效快照和过期时间，区分网络空页和空缓存。
- [x] 重跑同组，确认全部通过；单独核对快照改动。

### Task 2: 可取消的分批探测

**Files:** 新增 `lib/features/home/controllers/home_source_recovery.dart`、`test/features/home/home_source_recovery_test.dart`；修改浏览仓库与 `lib/data/video_repository.dart`。

**Interfaces:** `HomeSourceRecovery.run()` 返回 `Future<HomeSourceMatch?>`，从 `step`、`batch`、`completed`、`total` 读取进度，`cancel()` 使整轮失效。`HomeVodBrowseRepository.probe` 复用相同会话请求，超时与取消均释放试探。

- [x] 控制适配器返回顺序：`expect(requests, ['B','C','D'])`，前两个失败不补位，全部超时按 3/3/1；`expect(winner.source.id, 'F')`，同帧和迟到响应只提交一次。覆盖复核、重启补页、候选资格、取消排队和共享请求。
- [x] `fvm flutter test test/features/home/home_source_recovery_test.dart` 先验证新能力缺失。
- [x] 分批启动；有效结果立即完成，单批截止使未完成订阅失效。每次派发检查当前资格，使用列表健康、个人排序和自动请求标识。
- [x] 重跑控制器、浏览仓库和视频仓库测试，检查请求数与取消行为。

### Task 3: 首页生命周期与临时选源

**Files:** 修改 `lib/features/home/home_page.dart`、`lib/shared/source_selector.dart`、`lib/data/vod_source/vod_source_preferences.dart`；新增 `lib/features/home/widgets/home_source_progress.dart`、`test/features/home/home_source_recovery_widget_test.dart`。

**Interfaces:** 首页消费 `HomeSourceRecovery`、`installPage`，全局手选事件包含同 ID 选择。全屏遮罩由页面持有，取消和系统返回走同一入口。

- [x] Widget 测试 `expect(find.text('取消探测'), findsOneWidget)`、`expect(prefs.getString('selected_vod_source_id'), 'A')`，覆盖临时来源、手选、取消、失效和同源恢复。
- [x] `fvm flutter test test/features/home/home_source_recovery_widget_test.dart` 验证现有页面缺少遮罩。
- [x] 只从允许的加载入口发起，展示进度，绑定中断事件；获胜首屏、顶部、详情和频道同步；保留重试与切回。
- [x] 更新 `doc/codebase/CODEBASE_MAP.md`、需求和索引；执行 `fvm dart format lib test`、`fvm flutter analyze`、`fvm flutter test`，核对差异与未做的真机验证。

### 验证与交付

- [x] 核对 H01–H20、测试先失败再通过、必要的真实依赖与边界条件。
- [x] 检查每项变更范围与测试输出，保留用户既有工作树及未提交的需求稿。

### 审查与验证记录

- [x] 复现并修复插件会话排队和初始化取消、共享请求超时归因、无效影片识别和过滤缓存隔离问题。
- [x] 复现并修复取消后同源补页、普通搜索优先级、短列表下拉刷新、长别名提示及持久化失败问题。
- [x] SDK、格式和静态分析通过。默认配置全量测试 1,229 项通过、3 项跳过；开启 `JIVE_PLAYBACK_TRACE` 后补跑这 3 项和来源冷却诊断用例，4 项通过。
- [ ] 设备验收：Android / iOS 真机弱网、返回手势、网络切换、第三方来源、官方演示视频实际入口。
