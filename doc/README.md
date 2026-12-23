# 文档索引

仓库入口文档在根目录：`README.md`（使用与现状）、`ARCHITECTURE.md`（架构）、`AGENTS.md`（贡献约定）。产品、设计与方案文档集中在本目录。

## 目录结构

```text
doc/
├── README.md                                 # 本索引
├── codebase/
│   └── CODEBASE_MAP.md                       # 代码文件地图（逐文件索引）
├── merge/
│   ├── 2026-09-27_docs-app-flows-and-prototypes_into_refactor-code-structure.md # 分支合并、冲突处理与验证记录
│   └── 2026-10-01_refactor-code-structure_into_playback-startup-trace.md # 播放追踪与结构重构的冲突解决日志
├── interview/
│   └── PROJECT_TECHNICAL_HIGHLIGHTS.md       # 项目技术亮点、原理与面试问答
├── hot-update/
│   ├── APK_DOWNLOAD_AND_RELEASE_GUIDE.md     # 下载模式配置、自有服务器/蒲公英发布部署与回滚指南
│   ├── AUTOMATED_APK_RELEASE_DESIGN.md       # 自动构建、双通道上传、博客双入口与两项输入发布方案（待实现）
│   ├── APP_UPDATE_ADMIN_AND_RELEASE_DESIGN.md # 后台统一管理更新配置、本机构建器与自动发布修订方案
│   ├── APK_UPDATE_REMINDER_REQUIREMENTS.md   # Android 更新提醒、站内下载与确认安装需求
│   ├── IN_APP_APK_UPDATE_DESIGN.md           # 站内下载、校验与确认安装设计
│   ├── IN_APP_APK_UPDATE_IMPLEMENTATION.md   # 实施计划、验证与真机验收边界
│   ├── PGYER_API_DOWNLOAD_IMPLEMENTATION.md # 清单提供 API Key，手机无网页解析与下载的实施记录
│   └── PGYER_PUBLIC_PAGE_MIGRATION_PLAN.md   # 已确认：公开页寻址、后端清理与迁移验收记录
├── detail/
│   ├── EPISODE_GRID_PLAN.md               # 两页共享选集胶囊、行对齐与验证记录
│   ├── REALTIME_UNAVAILABLE_SOURCE_ORDER.md # 确认非资源结果实时置底、交互保护与滚动锚点
│   └── SOURCE_SWITCH_IMPLEMENTATION.md       # 单击切源、三源并发与稳定来源弹窗
├── design/
│   ├── DESIGN_SYSTEM.md                      # 夜幕影院设计规范
│   └── BOTTOM_TAB_SHATTER_IMPLEMENTATION_PLAN.md # 底栏抛球、彩色碎片与图标回弹实施方案
├── player/
│   ├── ANDROID_DEVICE_DEBUG.md             # 安卓真机来源/播放失败日志开关、抓取步骤与分类说明
│   ├── PLAYER_WINDOWS.md               # 应用内小窗和系统画中画的实现与验收
│   ├── PLAYER_GESTURES_AND_ORIENTATION_REQUIREMENTS.md # 双侧长按二倍速与横屏自动翻转需求
│   ├── PLAYER_GESTURES_AND_ORIENTATION_IMPLEMENTATION.md # 实施计划、验证与待真机验收记录
│   ├── SKIP_SEGMENTS_USABILITY_REQUIREMENTS.md # 当前位置标记、跳过撤销与自动连播开关需求
│   ├── FAILURE_SOURCE_SWITCH_PLAN.md        # 在线失败时同集换源、起播后提交与详情同步
│   ├── AUTO_SOURCE_SWITCH_REQUIREMENTS.md   # 播放异常自动换源、同集续播与手动接管
│   └── PLAYBACK_PREFERENCES_LAYOUT_PROPOSAL.md # 详情顺序、剧集工具栏与自适应菜单实施
├── search/
│   ├── SEARCH_SUBMIT_ALL_SOURCES_PLAN.md      # 显式提交与全来源搜索需求和实现
│   ├── SEARCH_MULTI_SELECT_PLAN.md            # 来源多选补查、统一提交与跨搜索代次隔离
│   ├── SEARCH_COLLAPSIBLE_HEADER_PLAN.md      # 搜索工具栏随滚动收起为单行摘要的交互与验证
│   ├── SEARCH_SOURCE_VISIBILITY_PLAN.md       # 搜索进度、来源状态与补查/重试交互优化
│   ├── AGGREGATED_SEARCH_REQUIREMENTS.md      # 综合/按来源搜索、保守影片聚合与分页需求
│   ├── SEARCH_IDENTITY_NORMALIZATION_REQUIREMENTS.md # 季号等价写法聚合需求与误合并边界
│   └── SEARCH_IDENTITY_NORMALIZATION_VALIDATION.md # 设计决策、真实来源样本与验证边界
├── flows/
│   ├── README.md                             # 应用流程剖析与原型图主题入口
│   ├── NAVIGATION_MAP.md                     # 启动链路、AppShell 骨架与全局导航地图
│   ├── USER_FLOWS.md                         # 浏览/搜索/详情换源/续播/追更/设置流程
│   ├── PLAYBACK_PIPELINE.md                  # 播放全链路十步流水线与降级路径
│   ├── PLAYBACK_STARTUP_OPTIMIZATION_PLAN.md # 点击到首帧的全链路复核与待实施优化
│   ├── SOURCE_SEARCH_SKIP_IMPLEMENTATION.md # 三项改造设计约束、历史验证与待验收项
│   ├── CACHE_DOWNLOAD_FLOWS.md               # 缓存体系与下载任务生命周期
│   ├── BACKGROUND_DOWNLOAD_REQUIREMENTS.md   # 离线视频后台下载需求、平台限制与验收
│   ├── IOS_BACKGROUND_DOWNLOAD_REQUIREMENTS.md # iOS 后台下载范围、系统限制和真机验收
│   └── PROTOTYPES.md                         # 全部页面 ASCII 原型图（线框+注解）
├── native-android/
│   └── ANDROID_NATIVE_PLAN.md                # 安卓原生版重写工作规划（技术选型/模块映射/分期排期）
├── website/
│   ├── WEBSITE_INTRO.md                      # 官网介绍文案与截图使用/重生成说明
│   └── screenshots/                          # 公开的播放器截图，含来源名称的原图仅供本地使用
├── follow/
│   └── FOLLOW_UPDATES_REQUIREMENTS.md        # 追更、更新检查与提醒需求
├── recommendation/
│   ├── DEEPSEEK_MIGRATION_REQUIREMENTS.md   # DeepSeek 供应商迁移需求、兼容验收、部署与回滚（待实施）
│   ├── ARK_DIRECT_SETUP.md                 # 方舟客户端直连验证配置与安全边界
│   ├── CLIENT_RECOMMENDATION_API.md         # 推荐客户端 HTTP 接口与错误处理
│   ├── CLIENT_RECOMMENDATION_DEVELOPMENT_REQUIREMENTS.md # 推荐客户端迁移、分页、匹配与验收需求
│   ├── README.md                            # 推荐客户端开发交接入口
│   └── LLM_RECOMMENDATION_BACKEND_REQUIREMENTS.md # 「猜你喜欢」唯一现行需求与后端实现契约
├── backend/
│   └── BACKEND_TECHNICAL_REQUIREMENTS.md     # V1.1 后端技术需求
├── cast/
│   └── CAST_PLAN.md                          # 投屏功能方案（待确认电视型号后启动）
├── tv/
│   └── TV_ADAPTATION_PLAN.md                 # 最小 TV 适配需求方案（feature/tv-adaptation 分支）
├── splash/
│   └── SPLASH_PLAN.md                        # 闪屏页开发技术书（Logo + Jive）
├── home/
│   ├── HOME_EMPTY_LIST_SOURCE_FALLBACK_REQUIREMENTS.md # 首页首屏无内容自动恢复与临时换源
│   └── HOME_HOT_BANNERS_AND_DOUBAN_FEEDS_REQUIREMENTS.md # 每日热门轮播与豆瓣榜单需求建议
├── tmdb/
│   ├── TMDB_CURATED_FEEDS_REQUIREMENTS.md    # TMDB 自建榜单与当前 VOD 源精准匹配需求
│   ├── TMDB_CURATED_STREAMING_GRID_DEVELOPMENT_PLAN.md # TMDB 榜单固定卡位、流式 VOD 匹配与来源切换开发计划
│   ├── TMDB_CATALOG_LANGUAGE_AND_LATEST_FILTER_PLAN.md # 语言/地区元数据与新片榜清洗计划
│   └── TMDB_CATALOG_BACKEND_API_REQUIREMENTS.md # TMDB Catalog 后端需求与接口契约
├── vod-source/
│   ├── SYNCNEXT_SOURCE_INTEGRATION_PLAN.md   # Syncnext / 动画接口接入方案
│   ├── VOD_SOURCE_PERSONALIZATION_DISCOVERY.md # JTBD、机会方案树、方案比较与验证实验
│   ├── VOD_SOURCE_PERSONALIZATION_DESIGN.md  # 原地管理态、置顶/置底、本机编辑与选源筛选方案
│   ├── VOD_SOURCE_PERSONALIZATION_IMPLEMENTATION.md # P0 实施与验证记录
│   └── SOURCE_HEALTH_UNIFICATION_REQUIREMENTS.md # 分能力健康记录、真实请求采集与自动备用退避需求
└── archive/
    ├── mvp/                                  # 第一版需求与排期
    ├── cache/                                # 缓存与下载
    └── vod-source/                           # 已完成的多源切换方案
```

## 约定

- 当前有效文档按主题放在 `doc/<topic>/`，不要直接堆在 `doc/` 根下（本 README 除外）。
- 功能完成后整份文档移入 `doc/archive/<topic>/`，并同步更新本索引的状态。
- 新主题先建同名目录，归档沿用同一主题名（例如有效文档在 `vod-source/`，完成后进 `archive/vod-source/`）。
- 仓库根目录只保留 `README.md`、`ARCHITECTURE.md`、`AGENTS.md`。

## 当前有效

| 文档 | 状态 | 说明 |
| --- | --- | --- |
| [`codebase/CODEBASE_MAP.md`](codebase/CODEBASE_MAP.md) | 持续生效 | 代码文件地图：`lib/` 逐文件作用索引，新增/移动/删除文件时须同步 |
| [`merge/2026-09-27_docs-app-flows-and-prototypes_into_refactor-code-structure.md`](merge/2026-09-27_docs-app-flows-and-prototypes_into_refactor-code-structure.md) | 已完成 | `docs/app-flows-and-prototypes` 合并至 `refactor/code-structure` 的任务拆分、冲突决策与验证记录 |
| [`merge/2026-10-01_refactor-code-structure_into_playback-startup-trace.md`](merge/2026-10-01_refactor-code-structure_into_playback-startup-trace.md) | 待审查，未提交 | `refactor/code-structure` 合入播放追踪分支的冲突取舍、回归测试及既有测试问题对照 |
| [`interview/PROJECT_TECHNICAL_HIGHLIGHTS.md`](interview/PROJECT_TECHNICAL_HIGHLIGHTS.md) | 持续生效 | 基于当前实现的项目介绍、技术原理、权衡、面试追问与 STAR 案例 |
| [`hot-update/APK_UPDATE_REMINDER_REQUIREMENTS.md`](hot-update/APK_UPDATE_REMINDER_REQUIREMENTS.md) | 现行需求 | Android 更新提醒、站内下载、校验与用户确认安装，浏览器为主动选择的失败兜底 |
| [`hot-update/APK_DOWNLOAD_AND_RELEASE_GUIDE.md`](hot-update/APK_DOWNLOAD_AND_RELEASE_GUIDE.md) | 发布操作指南 | version.json 下载模式选择、自有服务器/蒲公英配置、上传部署、兼容与回滚 |
| [`hot-update/AUTOMATED_APK_RELEASE_DESIGN.md`](hot-update/AUTOMATED_APK_RELEASE_DESIGN.md) | 原方案，已修订 | 原本机独占配置与发布设计；后台统一管理方案替代其入口与配置归属 |
| [`hot-update/APP_UPDATE_ADMIN_AND_RELEASE_DESIGN.md`](hot-update/APP_UPDATE_ADMIN_AND_RELEASE_DESIGN.md) | 待实现修订方案 | 独立 App 更新后台管理 Key/版本/产物，后台统一生成清单，本机构建器执行自动发布任务 |
| [`hot-update/IN_APP_APK_UPDATE_DESIGN.md`](hot-update/IN_APP_APK_UPDATE_DESIGN.md) | 已确认实施 | 下载状态、文件与包身份校验、系统授权与安装器接入设计 |
| [`hot-update/IN_APP_APK_UPDATE_IMPLEMENTATION.md`](hot-update/IN_APP_APK_UPDATE_IMPLEMENTATION.md) | 实施与验证记录 | 下载、Android 通道、弹窗与自动化验证；真机授权与覆盖安装单独验收 |
| [`hot-update/PGYER_API_DOWNLOAD_IMPLEMENTATION.md`](hot-update/PGYER_API_DOWNLOAD_IMPLEMENTATION.md) | 现行补充 | 用户授权公开清单提供 Key，手机直调蒲公英安装 API，无网页下载 |
| [`hot-update/PGYER_PUBLIC_PAGE_MIGRATION_PLAN.md`](hot-update/PGYER_PUBLIC_PAGE_MIGRATION_PLAN.md) | 已实施，生产待迁移 | 手机 WebView 公开页获取下载链接、复用站内下载器，以及后端更新接口清理与旧客户端迁移 |
| [`design/DESIGN_SYSTEM.md`](design/DESIGN_SYSTEM.md) | 持续生效 | 「夜幕影院」深色主题设计规范（颜色/字号/组件 Token），UI 改动须遵守 |
| [`design/BOTTOM_TAB_SHATTER_IMPLEMENTATION_PLAN.md`](design/BOTTOM_TAB_SHATTER_IMPLEMENTATION_PLAN.md) | 已实施，经模拟器验证 | 底栏抛球、九片翻转彩色碎片与图标回弹 |
| [`player/PLAYER_WINDOWS.md`](player/PLAYER_WINDOWS.md) | 已实现，待真机验收 | 应用内悬浮播放、Android 和 iOS 画中画、生命周期及验证清单 |
| [`player/PLAYER_GESTURES_AND_ORIENTATION_REQUIREMENTS.md`](player/PLAYER_GESTURES_AND_ORIENTATION_REQUIREMENTS.md) | 核心代码已实现，待真机验收 | 左右侧长按临时 2×、横屏 180° 自动翻转、旋转锁策略及交叉场景验收 |
| [`player/PLAYER_GESTURES_AND_ORIENTATION_IMPLEMENTATION.md`](player/PLAYER_GESTURES_AND_ORIENTATION_IMPLEMENTATION.md) | 实施与验证记录 | 速度队列、转向拖动清理、自动化回归与既有测试问题 |
| [`player/SKIP_SEGMENTS_USABILITY_REQUIREMENTS.md`](player/SKIP_SEGMENTS_USABILITY_REQUIREMENTS.md) | 核心代码与自动化验证完成，待真机验收 | P1：当前位置标记片头/片尾、设置撤销、自动片头撤销、片尾执行前取消窗口与自动连播开关 |
| [`player/PLAYBACK_PREFERENCES_LAYOUT_PROPOSAL.md`](player/PLAYBACK_PREFERENCES_LAYOUT_PROPOSAL.md) | 已实现并经 iOS 模拟器验证 | 用户指定的来源/简介/工具栏/剧集顺序、分隔线、状态对齐及动态菜单 |
| [`search/AGGREGATED_SEARCH_REQUIREMENTS.md`](search/AGGREGATED_SEARCH_REQUIREMENTS.md) | 核心代码与自动化验证完成，待真机验收 | P1：综合/按来源双模式、保守影片身份聚合、来源选择、流式结果与分页/刷新预算 |
| [`search/SEARCH_IDENTITY_NORMALIZATION_REQUIREMENTS.md`](search/SEARCH_IDENTITY_NORMALIZATION_REQUIREMENTS.md) | 已实施，自动化及 iOS 模拟器验证完成 | 第四季/第4季等价表达、版本隔离、原文保留与验收样例；年份缺失关联另行评估 |
| [`search/SEARCH_IDENTITY_NORMALIZATION_VALIDATION.md`](search/SEARCH_IDENTITY_NORMALIZATION_VALIDATION.md) | 实施与验证记录 | 身份算法决策、回归入口、真实来源快照及待真机验收项 |
| [`flows/README.md`](flows/README.md) | 持续生效 | 应用流程剖析与原型图主题入口（基于 v1.1.0+5 盘点），改版/重构规划的现状底稿 |
| [`flows/NAVIGATION_MAP.md`](flows/NAVIGATION_MAP.md) | 持续生效 | 启动链路、AppShell 骨架、全局导航地图与路由/弹层方式盘点 |
| [`flows/USER_FLOWS.md`](flows/USER_FLOWS.md) | 持续生效 | 内容浏览、搜索、详情换源、续播、收藏追更、设置的用户流程与状态分支 |
| [`flows/PLAYBACK_PIPELINE.md`](flows/PLAYBACK_PIPELINE.md) | 持续生效 | 播放全链路十步流水线、播放模式五态与降级回退路径 |
| [`flows/PLAYBACK_STARTUP_OPTIMIZATION_PLAN.md`](flows/PLAYBACK_STARTUP_OPTIMIZATION_PLAN.md) | 待实施 | 点击到首帧计时、请求复用、前台网络优先及原生/代理对照实验 |
| [`flows/SOURCE_SEARCH_SKIP_IMPLEMENTATION.md`](flows/SOURCE_SEARCH_SKIP_IMPLEMENTATION.md) | 自动化与 iOS 模拟器验证完成，待真机验收 | 来源健康、综合搜索、片段撤销的实现与独立审阅记录、基线问题及真机待验收项 |
| [`flows/CACHE_DOWNLOAD_FLOWS.md`](flows/CACHE_DOWNLOAD_FLOWS.md) | 持续生效 | 缓存配额/磁盘布局/TTL 与下载任务生命周期、网络策略 |
| [`flows/BACKGROUND_DOWNLOAD_REQUIREMENTS.md`](flows/BACKGROUND_DOWNLOAD_REQUIREMENTS.md) | Android 已实现，待真机验证 | 锁屏与切后台后继续下载、系统中断恢复、平台差异与真机验收 |
| [`flows/IOS_BACKGROUND_DOWNLOAD_REQUIREMENTS.md`](flows/IOS_BACKGROUND_DOWNLOAD_REQUIREMENTS.md) | P0 已接入，待真机验收 | iOS 后台传输与整批队列的能力边界、流量授权、中断恢复和离线验收 |
| [`flows/PROTOTYPES.md`](flows/PROTOTYPES.md) | 持续生效 | 全部页面 ASCII 原型图集（线框 + 区块注解 + 宽屏断点） |
| [`native-android/ANDROID_NATIVE_PLAN.md`](native-android/ANDROID_NATIVE_PLAN.md) | 规划稿（待评审） | 安卓原生版重写规划：技术选型、Flutter→Kotlin 模块映射、P0–P8 分期排期与验收清单 |
| [`website/WEBSITE_INTRO.md`](website/WEBSITE_INTRO.md) | 持续生效 | 官网介绍文案底稿：主/副标语、四张截图逐图文案、功能亮点短句与重生成方式 |
| [`follow/FOLLOW_UPDATES_REQUIREMENTS.md`](follow/FOLLOW_UPDATES_REQUIREMENTS.md) | 待实施 | 收藏与追更关系、详情页动态按钮、前台更新检查、红点提醒和卡片更新状态 |
| [`recommendation/README.md`](recommendation/README.md) | 客户端核心链路已实现，待真机联调 | 后端推荐客户端开发与联调入口 |
| [`recommendation/DEEPSEEK_MIGRATION_REQUIREMENTS.md`](recommendation/DEEPSEEK_MIGRATION_REQUIREMENTS.md) | 方案 B 已选定，待实施 | DeepSeek 服务端适配、配置、预算、客户端兼容验收与部署回滚 |
| [`recommendation/CLIENT_RECOMMENDATION_API.md`](recommendation/CLIENT_RECOMMENDATION_API.md) | 可联调 | 推荐 HTTP 接口、数据模型、Cursor、事件与错误处理 |
| [`recommendation/CLIENT_RECOMMENDATION_DEVELOPMENT_REQUIREMENTS.md`](recommendation/CLIENT_RECOMMENDATION_DEVELOPMENT_REQUIREMENTS.md) | 核心链路已实现，待真机联调 | 匿名主体持久化、后端迁移、VOD 匹配、分页状态机与验收清单 |
| [`recommendation/ARK_DIRECT_SETUP.md`](recommendation/ARK_DIRECT_SETUP.md) | 历史过渡方案 | 仅供本地 Debug/Profile 验证，禁止作为生产链路 |
| [`recommendation/LLM_RECOMMENDATION_BACKEND_REQUIREMENTS.md`](recommendation/LLM_RECOMMENDATION_BACKEND_REQUIREMENTS.md) | 后端已部署，客户端核心链路已迁移 | 跨端推荐总需求：匿名主体、Cursor 幂等分页、容量与成本保护、客户端 VOD 最终验证 |
| [`backend/BACKEND_TECHNICAL_REQUIREMENTS.md`](backend/BACKEND_TECHNICAL_REQUIREMENTS.md) | 进行中 | V1.2 后端：VOD 源目录、远程配置，以及可选的邮箱密码注册/登录 |
| [`vod-source/SYNCNEXT_SOURCE_INTEGRATION_PLAN.md`](vod-source/SYNCNEXT_SOURCE_INTEGRATION_PLAN.md) | 第二期进行中 | 接入 SyncnextPlugin 源；动画接口 Dart Adapter + 通用 JS 插件运行时 |
| [`vod-source/VOD_SOURCE_PERSONALIZATION_DISCOVERY.md`](vod-source/VOD_SOURCE_PERSONALIZATION_DISCOVERY.md) | 产品假设，待验证 | JTBD、三类机会与九个备选方案、POC 选择和原型验证门槛 |
| [`vod-source/VOD_SOURCE_PERSONALIZATION_DESIGN.md`](vod-source/VOD_SOURCE_PERSONALIZATION_DESIGN.md) | P0 已实现，待真机验收 | 选择/管理原地切换、置顶/置底、个人编辑与筛选；新增/删除/停用保留后续评审 |
| [`vod-source/VOD_SOURCE_PERSONALIZATION_IMPLEMENTATION.md`](vod-source/VOD_SOURCE_PERSONALIZATION_IMPLEMENTATION.md) | P0 自动化验证完成 | 共享管理态、四处排序同步、742 项回归通过及 3 项基线问题记录 |
| [`player/FAILURE_SOURCE_SWITCH_PLAN.md`](player/FAILURE_SOURCE_SWITCH_PLAN.md) | 实施与验证记录 | 播放失败手动换源、同集匹配、五秒回退续播、起播确认与返回来源同步 |
| [`player/AUTO_SOURCE_SWITCH_REQUIREMENTS.md`](player/AUTO_SOURCE_SWITCH_REQUIREMENTS.md) | 首版已实现，待真机验收 | 播放失败后自动查找同片同集、限时试播、进度保护与手动接管 |
| [`detail/REALTIME_UNAVAILABLE_SOURCE_ORDER.md`](detail/REALTIME_UNAVAILABLE_SOURCE_ORDER.md) | 实施与验证记录 | 非资源结果按确认顺序实时置底、200ms 合并、交互保护与同集匹配三态 |
| [`detail/SOURCE_SWITCH_IMPLEMENTATION.md`](detail/SOURCE_SWITCH_IMPLEMENTATION.md) | 实施与验证记录 | 单击切源、三源并发、全部来源弹窗稳定列表与停止/续测 |
| [`vod-source/ONE_TAP_SOURCE_DIAGNOSTIC_PLAN.md`](vod-source/ONE_TAP_SOURCE_DIAGNOSTIC_PLAN.md) | 实施与验证记录 | 单源自动选样本检测搜索/详情/媒体入口、逐步进度、并排按钮与次级清除操作 |
| [`vod-source/SOURCE_HEALTH_UNIFICATION_REQUIREMENTS.md`](vod-source/SOURCE_HEALTH_UNIFICATION_REQUIREMENTS.md) | 核心代码与自动化验证完成，待真机验收 | P0：共享分能力健康记录、真实请求结果、有限冷却/试探、手动恢复与旧记录迁移 |
| [`cast/CAST_PLAN.md`](cast/CAST_PLAN.md) | 待启动 | 投屏功能方案：Cast/DLNA/AirPlay 路线对比与分期计划；待确认电视型号与广告过滤取舍后进入 P0 验证 |
| [`tv/TV_ADAPTATION_PLAN.md`](tv/TV_ADAPTATION_PLAN.md) | 开发中 | 最小 TV 适配需求方案：FR-1~FR-4 已实现（`feature/tv-adaptation` 分支），待真机实测 |
| [`splash/SPLASH_PLAN.md`](splash/SPLASH_PLAN.md) | 开发中 | 闪屏页：原生消白闪 + Flutter 展示 Logo 与「Jive」词标，源就绪后进首页 |
| [`home/HOME_EMPTY_LIST_SOURCE_FALLBACK_REQUIREMENTS.md`](home/HOME_EMPTY_LIST_SOURCE_FALLBACK_REQUIREMENTS.md) | 已实现，待真机验收 | 首页首屏超时、异常或无内容时，全屏显示进度，允许随时取消，每批并发探测 3 个备用源，首个有效结果临时接管首页 |
| [`home/HOME_HOT_BANNERS_AND_DOUBAN_FEEDS_REQUIREMENTS.md`](home/HOME_HOT_BANNERS_AND_DOUBAN_FEEDS_REQUIREMENTS.md) | 需求建议稿，待评审 | 每日一次豆瓣名单、首页热门轮播、独立豆瓣热门栏目；身份映射、图片、缓存降级及验收 |
| [`tmdb/TMDB_CURATED_FEEDS_REQUIREMENTS.md`](tmdb/TMDB_CURATED_FEEDS_REQUIREMENTS.md) | 客户端核心已实现 | TMDB 最新/最热/高分榜单、单批请求预算与当前 VOD 源严格匹配；待配置定时发布环境及署名 |
| [`tmdb/TMDB_CURATED_STREAMING_GRID_DEVELOPMENT_PLAN.md`](tmdb/TMDB_CURATED_STREAMING_GRID_DEVELOPMENT_PLAN.md) | 待实施 | Catalog 固定排名卡片、VOD 搜索流式更新、共享池命中、来源切换与默认 VOD 分类隔离方案 |
| [`tmdb/TMDB_CATALOG_LANGUAGE_AND_LATEST_FILTER_PLAN.md`](tmdb/TMDB_CATALOG_LANGUAGE_AND_LATEST_FILTER_PLAN.md) | 待服务端实施 | Catalog 原始语言/来源地区契约、新片候选池拆分、海外长寿日播剧清洗、验收与发布计划 |
| [`tmdb/TMDB_CATALOG_BACKEND_API_REQUIREMENTS.md`](tmdb/TMDB_CATALOG_BACKEND_API_REQUIREMENTS.md) | 待后端评审 | TMDB Catalog 服务范围、榜单口径、API 契约、缓存降级、海报、安全、部署和验收标准 |

## 归档（`archive/`，功能已实现，仅作历史记录与验收依据）

### [`archive/mvp/`](archive/mvp/) — MVP 需求与排期

- [`APP_REQUIREMENTS_V1.md`](archive/mvp/APP_REQUIREMENTS_V1.md) — 最初的总需求（列表/搜索/详情/播放/最近观看）
- [`DEVELOPMENT_PLAN.md`](archive/mvp/DEVELOPMENT_PLAN.md) — 6 周开发排期（阶段 0–6，已全部完成）
- [`PHASE1_FEATURE_PRD.md`](archive/mvp/PHASE1_FEATURE_PRD.md) — 收藏、播放列表、可拖动预览进度条

### [`archive/cache/`](archive/cache/) — 缓存与下载体系

- [`CACHE_MANAGEMENT_PLAN.md`](archive/cache/CACHE_MANAGEMENT_PLAN.md) — 缓存体系权威总纲（本地代理、ContentKey、配额/LRU、广告过滤）
- [`CACHE_TTL_EVICTION_PRD.md`](archive/cache/CACHE_TTL_EVICTION_PRD.md) — TTL 自动过期清理（总纲第 6 节的时间维度补丁）
- [`DOWNLOAD_REQUIREMENTS_AND_TEST_PLAN.md`](archive/cache/DOWNLOAD_REQUIREMENTS_AND_TEST_PLAN.md) — 显式下载与离线播放需求及验收清单
- [`边播边下与广告过滤技术解析.md`](archive/cache/边播边下与广告过滤技术解析.md) — HLS/边播边下原理科普；其中 302 跳转等早期架构细节已废弃，方案以 PLAN 为准

### [`archive/vod-source/`](archive/vod-source/) — 多源切换（客户端侧已完成）

- [`VOD_SOURCE_SWITCH_PRD_AND_PLAN.md`](archive/vod-source/VOD_SOURCE_SWITCH_PRD_AND_PLAN.md) — 全局浏览源、搜索备用源探测、详情页切源、Adapter 抽象；后端演进由 [`backend/BACKEND_TECHNICAL_REQUIREMENTS.md`](backend/BACKEND_TECHNICAL_REQUIREMENTS.md) 接管

- [`player/ANDROID_PLAYBACK_COMPATIBILITY_PLAN.md`](player/ANDROID_PLAYBACK_COMPATIBILITY_PLAN.md)：Android 自动/兼容/标准视频输出模式、精确设备适配、确认重启与同集续播实施记录。
