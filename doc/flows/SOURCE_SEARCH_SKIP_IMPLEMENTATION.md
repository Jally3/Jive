# 来源健康、聚合搜索与跳过体验实施摘要

状态：2026-10-29 核心实现、自动化与 iOS 模拟器验证完成；Android/iOS 真机验收待完成。2026-11-02 合并已执行计划与验收记录，移除中间截图和操作流水。以下测试结果均为历史记录，本次文档清理未重新运行应用测试。

需求入口：[来源健康](../vod-source/SOURCE_HEALTH_UNIFICATION_REQUIREMENTS.md)、[聚合搜索](../search/AGGREGATED_SEARCH_REQUIREMENTS.md)、[跳过体验](../player/SKIP_SEGMENTS_USABILITY_REQUIREMENTS.md)。

## 实现与设计约束

- 来源健康由共享 SourceHealthService 按连接指纹、能力、网络会话隔离记录。搜索空结果算成功；取消、缓存及已知离线保持中性。冷却为 10 分钟/30 分钟/2 小时，支持到期试探、旧操作隔离和版本化迁移；记录 24 小时失效，历史保留上限为 30 天/20 样本。
- Repository 在真实请求边界采样；同来源/连接/关键词/页号/网络会话请求复用，按消费者计数取消。详情及播放投影复用不重复采样，纯读状态不发网络请求。MacCMS、动画接口、示例影院保留结构化 HTTP 失败与 Retry-After。
- 列表检测和搜索健康分别展示，不能用列表成功清除搜索冷却。在线播放连续推进五秒后才记成功；离线及本地分片不提供上游成功证据。Repository 仅释放自有健康服务，释放幂等。
- 搜索聚合只派生展示身份，保留 VideoRef/globalId、历史和下载身份；同源不同 ID 保留为版本。综合/按来源模式共享结果，模式切换不发额外请求，当前源复核不覆盖普通模式偏好。
- 自动搜索当前源及最多三个备用源，备用并发两槽；每源每轮一页，失败页显式重试，自动轮次最多放行一个最早到期试探。刷新按固定范围与 generation 隔离，单源刷新移除旧投影和分页，保留他源组身份。
- 跳过策略继续使用过滤后秒数，进度使用原始时间轴。全局 JSON 串行事务、字段版本 CAS 撤销、200 条淘汰及写入失败恢复保证跨影片更新互不覆盖。
- 设置撤销窗口八秒；自动片头撤销恢复可信旧位置并保留最新暂停意图。片尾暂停并提供五秒取消窗口，后台不执行，返回后选择继续跳过或看完片尾；手动回看本集不再次强制跳过。
- 自动连播默认开启，在起播前初始化偏好；完成与延迟动作均检查前台、controller 身份及最新开关。旧回调不操作新 controller，重试保留本集回看屏蔽。
- 页面最终顺序为来源 → 简介 → 工具栏 → 剧集。检测反馈保留在来源行；菜单动态宽度及独立自定义输入以[布局说明](../player/PLAYBACK_PREFERENCES_LAYOUT_PROPOSAL.md)为准。

## 已覆盖的修复

自动化回归涵盖拖动落点屏蔽自动跳过、单源刷新残留卡片、到期试探饥饿/超额、后台完成切集、初始化失败健康记录，以及加载/失败状态下设置撤销和进入详情后关闭选源面板。失败 controller 异步释放，避免阻塞错误发布与回退控制器建立。

## 自动化验证

2026-10-29 历史结果：Flutter 3.41.3 SDK 配置一致，格式化及静态分析通过，普通 iOS Debug 模拟器构建成功。全量回归排除已知挂起用例后为 **843 通过、3 跳过、2 项既有失败**，不代表全量通过。

重新验证时先恢复已清理的依赖配置：

```bash
fvm flutter pub get
./tool/check_flutter_sdk.sh
fvm flutter analyze
fvm flutter test --reporter expanded \
  --name '^(?!waiting Wi-Fi asks before a one-time cellular resume$).*'
```

最后一条命令是排除挂起用例的诊断命令，不能替代完整验收。以下为历史已知问题，当前状态需重新验证，源码复现依据见[播放器实施记录](../player/PLAYER_GESTURES_AND_ORIENTATION_IMPLEMENTATION.md)：

1. `test/features/home/nav_overlay_test.dart`：`collapsed root row shows a transparent primary feed label`，位置断言期望 40.5、实际 52.5。
2. `test/features/detail/detail_page_test.dart`：`returning from the player expands the group of the played episode`，滚动查找出现 `Bad state: No element`。
3. `test/features/download/download_management_page_test.dart`：`waiting Wi-Fi asks before a one-time cellular resume` 挂起，原样全量曾因此中止。

## 模拟器验证范围

iPhone 17 / iOS 26.3 Debug 环境验证过聚合选源、健康冷却/恢复、当前点标记、片头撤销保留暂停意图、片尾取消/后台决策、连播开关，以及日间/夜间布局。

普通入口使用真实来源；受控入口 `tool/idb_scenario_app.dart` 使用内存偏好、两个正常来源和一个确定超时来源，并由真实 AVPlayer 播放本地 90 秒 MP4。它可复现交互，不证明外部网络质量、真实 CDN 或 HLS 广告过滤可用；本地媒体需要另行准备。测试后恢复普通入口及原有偏好。

本轮真实外部媒体未成功起播，不能将本地视频结果计为外部播放或播放健康成功。模拟器未覆盖 Android、物理设备或发布构建。

## 待真机验收及边界

- Android/iOS：Wi-Fi/蜂窝切换及断网恢复、锁屏和系统中断、后台原生完成事件、横竖屏撤销与标记、离线播放及真实 HLS 广告时间轴。
- TV 遥控器、读屏、真实来源长期可用性、UI 帧耗时与产品收益基线。
- Syncnext 脚本缺少结构化网络信息时，通用错误按 unknown 处理，不推断 HTTP 原因。
- 保留官方 demo 兜底；未增加后端依赖、远程遥测、直播、跨源业务身份合并或任意中段标记。发布构建与发布验收待完成。
