# Flutter 视频 App 架构设计

## 1. 文档目的

本文档基于 `doc/archive/mvp/APP_REQUIREMENTS_V1.md` 与 `doc/archive/vod-source/VOD_SOURCE_SWITCH_PRD_AND_PLAN.md`，定义第一版视频点播 App 的 Flutter 项目架构、目录结构、状态管理方案和关键技术约束。产品、设计与方案文档的目录见 `doc/README.md`。

目标是支持 Android 和 iOS MVP，并为后续接入自建后端、用户体系、会员能力和多设备同步保留扩展空间。

## 2. 架构总览

采用：

> **Feature-first + 轻量 Clean Architecture + Riverpod**

核心数据流：

```text
页面 Widget
    ↓
Riverpod Provider / Notifier
    ↓
VideoRepository
    ↓
VodSourceRegistry → VodSourceAdapter（按 sourceId 选择）
    ↓
VOD API / 本地存储
```

多源切换数据流：

```text
VodSourceRegistry（成功缓存优先启动，后台刷新缓存供下次启动使用）
    ↓ 提供 VodSource + 对应 Adapter
selectedVodSourceProvider（全局浏览源，持久化到 SharedPreferences）
    ↓
HomePage / SearchPage / DetailPage
    ↓
VideoRepository.fetchPage(source, ...) / fetchDetail(source, ref) ...
```

TMDB 策展榜单与 VOD 播放身份分离：

```text
后端定时刷新 → TMDB API → Catalog 快照
                              ↓
HomePage → TmdbCatalogRepository（ETag + 本地快照）→ CuratedFeedController
                                                     ↓
                     VideoRepository.fetchPage(当前源, 标题)
                                                     ↓
                       VideoMatcher 严格匹配 → VideoRef 播放身份
```

TMDB 只提供排序、标题、海报和评分；客户端只显示当前 VOD 源中有可信匹配的条目，详情与播放仍走原有 VOD 链路。

基本原则：

- 页面不直接调用 HTTP 或本地存储。
- Provider 负责状态管理和业务流程编排。
- Repository 屏蔽具体数据来源，方法必须接收 `VodSource` 或 `VideoRef`，不依赖一个可变的全局 `baseUrl`。
- 同一协议源复用 Adapter，仅传入不同配置（`VodSource.baseUri` 等）。
- 详情缓存键使用 `globalId = sourceId:sourceVideoId`，不同源缓存相互隔离。
- 来源注册表把远端目录、本地导入与手动开关合成同一快照。管理读取完整目录，浏览、关键词检索与跨源播放各取满足能力要求的已开启来源。关闭全局当前源时按目录优先级回退，内地来源优先。
- 首页选择和设置管理复用 `SourcePanel`。首页通过顶部「管理来源」在面板内维护来源，可展开网络受限分组。搜索、详情与播放器也可打开此管理页。搜索作用于当前查询，详情与播放器共用 `DetailMoreSourcesSheet` 并沿用同片匹配，播放器另校验当前集。个人备注与置顶保存在本机，健康记录由共享数据层维护。
- 播放器作为独立 Feature 管理资源生命周期。
- 第三方 VOD API 与自建后端通过 Repository/Data Source 解耦。

## 3. 推荐目录结构

```text
lib/
├── main.dart
├── app/
│   ├── app.dart            # ProviderScope + MaterialApp 组装
│   └── theme.dart          # 主题定义
├── shared/                 # 跨页面复用组件与通用状态视图
│   ├── app_states.dart     # 加载/空/错误等通用状态视图（原 lib/core/）
│   ├── app_toast.dart
│   ├── playback_scrubber.dart
│   ├── source_selector.dart
│   ├── video_card.dart
│   └── video_grid.dart
├── domain/                 # 纯业务模型，不依赖 UI/网络/存储实现
│   ├── vod_source.dart     # VodSource（详见 3.1）
│   ├── video.dart          # Video / VideoRef / PlaybackLine 等（详见 3.1）
│   └── ...
├── data/
│   ├── video_repository.dart    # VideoRepositoryImpl 统一入口，按 source/ref 请求
│   ├── library_repository.dart
│   ├── history_repository.dart
│   ├── vod_source/         # 多 VOD 源（详见 3.1）
│   │   ├── vod_source_config.dart
│   │   ├── vod_source_registry.dart
│   │   ├── vod_source_adapter.dart   # VodSourceAdapter 接口
│   │   ├── vod_source_preferences.dart
│   │   └── adapters/       # mac_cms_v10 / age / olevod / syncnext_plugin
│   ├── content/            # category_nav、category_blocklist、content_filter_policy
│   ├── playback/           # playback_session、playback_url_resolver、local_proxy、
│   │                       # hls_parser、ad_filter、content_type_sniffer、prefetch_policy
│   ├── cache/              # cache_manager、cache_index、cache_io、cache_ttl_policy、
│   │                       # content_key、cache_controller、cache_repository、
│   │                       # cache_providers、single_flight、url_normalizer
│   └── download/           # download_manager、download_task_manager、
│                           # download_providers、platform_disk_space
└── features/               # 每个页面/功能一个子目录
    ├── home/               # home_page、paged_video_controller
    ├── search/             # search_page、multi_source_search_controller
    ├── detail/             # detail_page、detail_source_controller、detail_more_sources_sheet
    ├── player/             # player_page 及 widgets/ 子组件
    ├── profile/            # profile_page
    ├── cache/              # cache_management_page
    ├── download/           # download_management_page
    └── settings/           # more_settings_page、source_management_page
```

上述结构仍遵循第 2 节的基本原则：页面不直接调用 HTTP 或本地存储，Provider 负责编排，Repository 屏蔽数据来源。每个 feature 再细分 `data/domain/application/presentation` 四层是长期方向，当前并未采用；测试目录 `test/` 镜像 `lib/`（`test/data/<子目录>/`、`test/features/<同名>/`、`test/shared/` 等）。逐文件的作用说明见 [`doc/codebase/CODEBASE_MAP.md`](doc/codebase/CODEBASE_MAP.md)，本节只维护目录级概括。

### 3.1 多 VOD 源模块（当前实现）

```text
lib/domain/
├── vod_source.dart          # VodSource 模型（id/name/baseUri/adapterType/search/enabled/priority/notification/featuredCategoryIds/pluginConfigUri）
├── video.dart               # Video 含 sourceId/sourceVideoId/globalId；VideoRef；PlaybackLine；VideoPage.total
├── video_feed.dart          # VideoFeed：updated/popular/newReleases/topRated

lib/data/
├── video_repository.dart    # VideoRepositoryImpl 统一入口，按 source/ref/feed 请求
└── vod_source/
    ├── vod_source_config.dart   # 缓存优先启动、后台更新；逐条隔离异常配置
    ├── vod_source_registry.dart # 配置源列表 + 内置 adapter 映射；vodSourceRegistryProvider
    ├── vod_source_adapter.dart  # VodSourceAdapter + 可选 VideoFeedSourceAdapter 能力
    ├── vod_source_preferences.dart   # selectedVodSourceProvider（持久化全局源）
    └── adapters/
        ├── mac_cms_v10_adapter.dart  # Mac CMS V10 解析实现
        ├── age_adapter.dart          # 动画 JSON 接口 API（age_v2）；剧集 URL 为 resolver 句柄
        ├── olevod_adapter.dart       # 签名 JSON API（olevod_v1）；_vv 签名 + 直链 HLS
        ├── syncnext_plugin_adapter.dart  # Syncnext JS 插件（syncnext_plugin）
        ├── syncnext_plugin_models.dart
        └── syncnext_plugin_runtime.dart  # flutter_js + $http/$next 桥

lib/features/
├── home/
│   └── paged_video_controller.dart          # 首页/单源分页（绑定 VodSource + VideoFeed）
├── search/
│   └── multi_source_search_controller.dart  # 已提交关键词的全来源搜索协调器
└── detail/
    ├── detail_source_controller.dart        # 详情页局部切源协调器
    └── detail_more_sources_sheet.dart       # 详情"更多来源"底部弹窗
```

### 3.2 Provider 结构

```text
vodSourceConfigProvider        FutureProvider<List<VodSource>>      缓存优先；无缓存时请求在线 JSON
vodSourceRegistryProvider      FutureProvider<VodSourceRegistry>    配置源 + 内置 adapter 映射（丢弃未注册 adapterType）
selectedVodSourceProvider      NotifierProvider<AsyncValue<VodSource>>  全局浏览源（持久化）
videoRepositoryProvider        Provider<VideoRepository>            统一访问入口
```

### 3.3 启动配置与离线入口

- `VodSourceConfig.load` 先读取最近成功缓存；命中后立即返回，并异步刷新远端缓存。新配置在下次启动生效，本次会话不替换来源注册表和 Adapter，避免中断搜索或播放请求。
- 无有效缓存才等待远端（超时 10 秒）；请求失败、无有效来源或整体 JSON 损坏不会覆盖成功缓存。每条来源独立解析，坏条目不会使正常邻居失效。
- 启动错误页“重试”使配置与注册表失效，重新执行配置加载；来源注册表错误透传到错误页，避免一直停留在启动画面。
- 错误页提供“查看离线下载”，通过独立路由进入下载管理，返回仍可重试。`downloadManagerProvider` 仅依赖本地缓存初始化；来源注册表与视频仓库延迟到在线地址刷新时读取。已保存播放地址/清单的离线选择与 `offlineOnly` 播放不依赖来源可用性。
- 后台刷新只持久化新配置，不强制切换用户选择；失败继续使用原缓存。首次安装且无缓存时仍需要在线配置才能进入浏览首页。

## 4. 分层职责

### 4.1 presentation

负责页面、组件和用户交互，只关心状态展示和事件触发。

页面不应直接出现以下代码：

```dart
http.get(...);
SharedPreferences.getInstance();
```

页面主要处理：

- 加载状态
- 成功状态
- 空数据状态
- 错误状态
- 用户点击、刷新、分页和重试

### 4.2 application

负责页面级业务状态和业务流程，例如：

- 首页分页
- 分类切换
- 搜索提交和分页
- 视频详情加载
- 当前剧集选择
- 播放器状态
- 最近观看列表刷新

### 4.3 domain

放置稳定的业务模型和 Repository 接口，不依赖 HTTP 客户端、Flutter Widget 或具体存储实现。

示例：

```dart
abstract interface class VideoRepository {
  Future<PagedResult<Video>> fetchLatest({required int page});

  Future<PagedResult<Video>> fetchByCategory({
    required int categoryId,
    required int page,
  });

  Future<PagedResult<Video>> search({
    required String keyword,
    required int page,
  });

  Future<VideoDetail> fetchDetail(String videoId);
}
```

### 4.4 data

负责 API、本地存储和数据转换：

- VOD API 请求
- DTO 解析
- `vod_play_url` 解析
- 字段缺失和异常格式兼容
- 本地观看记录读写
- DTO 到 Domain Model 的转换

Adapter 职责：

- 第三方字段到统一 `Video`/`VideoPage` 的映射。
- 分类层级和源分类 ID 解析。
- 多播放线路（`$$$` 分隔）和剧集分隔符解析。
- 源错误转换为统一 `VideoDataException`。
- 设置解析结果的 `sourceId`/`sourceVideoId`。
- 只过滤 HTTPS 播放地址。

建议至少区分：

```text
VodSource          VOD 源配置（id/name/baseUri/adapterType/...）
VodSourceAdapter   源协议解析实现（Mac CMS V10、age_v2、syncnext_plugin）
Video             App 业务模型
WatchRecord       本地观看记录模型
```

## 5. 状态管理方案

### 5.1 总体选择

使用 **Riverpod** 作为统一的状态管理和依赖注入方案。

推荐职责划分：

| 状态类型 | 处理方式 |
|---|---|
| 输入框文本 | `TextEditingController` |
| 菜单显示、局部动画 | `setState` |
| 首页视频列表 | `AsyncNotifier` |
| 分类和分页 | `AsyncNotifier` |
| 搜索结果 | `AsyncNotifier` |
| 视频详情 | `FutureProvider.family` |
| 当前剧集 | `Notifier` |
| 播放器状态 | 专用 `Notifier` / Controller |
| 最近观看 | Riverpod + Repository |
| 全局配置和主题 | `Provider` |

不建议为每个简单布尔值都创建全局 Provider。

### 5.2 Provider 命名建议

```text
homeControllerProvider
categoryControllerProvider(categoryId)
searchControllerProvider
videoDetailProvider(videoId)
playerControllerProvider(videoId, episodeId)
watchHistoryControllerProvider
```

### 5.3 搜索策略

搜索需要同时具备：

- 搜索按钮、键盘「搜索」、历史关键词和跨页搜索请求负责提交
- 取消上一次未完成请求
- 空关键词不发请求
- 新提交的关键词使用独立会话（generation 隔离）
- 支持清空、刷新、分页和重试

### 5.4 多源状态管理

全局浏览源、最近观看来源和页面当前来源分别保存：

- `selectedVodSourceProvider`：全局浏览源，持久化到 SharedPreferences，决定首页与分类，并提供普通搜索的默认来源。
- `recentPlaybackSourceProvider`：本机最近观看的来源 ID。主动播放和手动换源在连续在线播放约 5 秒后写入。
- 搜索页：`MultiSourceSearchController` 维护 `SearchSessionState`（关键词、当前来源、上次观看来源、每源状态与 generation）。普通搜索优先派发可用的上次观看来源，其余按现有顺序双并发查询。「综合」与「按来源」共享队列及结果。当前源复核入口先查指定来源，可手动补查。首轮显式搜索和综合刷新尝试各来源，自动分页继续遵守健康退避。各来源独立保存分页、加载、错误、总数和结果列表滚动位置。首次查询失败时隐藏 Tab，可在「更多」重试，成功后按原顺序插回。示例资源关键词搜索使用每页 10 条、最多 3 页的预算，并按完整关键词过滤标题。相同「关键词 + 来源 + 页码」的结果缓存约 7 分钟。
- 跨源：`CrossSourceSearchService` 接收不依赖 `VideoRef` 的 `VideoSearchTarget`，为首页策展未匹配卡片与详情页提供共享的最多 3 源检索、`VideoMatcher` 严格匹配和播放解析。`DetailSourceController` 维护 `activeVideo`、各源检测状态与独立切换/检测代次；点击来源后自动严格匹配并校验播放信息，原子切换且失败保留旧详情。批量检测最多 3 源并发，结果在全部来源弹窗逐行刷新，检测后未确认有资源的来源（未找到同片、缺集、匹配歧义、请求失败）按结果确认顺序实时移至末尾（200ms 合并，按压/滚动/切源时延后并保护可见行锚点）；未检测及检测中不改变分组，重试找到资源后恢复正常组。当前源固定顶部，普通组沿用个人排序；关闭/停止后不再派发，顶部来源栏保持有限手动入口。

## 6. 数据层设计

### 6.1 Repository 划分

```text
VideoRepository
├── fetchPage(source, {page, categoryId, keyword})
├── fetchCategories(source)
├── fetchDetail(source, ref)
└── resolvePlayback(source, ref)

VodSourceRegistry
├── allSources / enabledSources / searchableSources
├── findById(id)
└── adapterFor(source)

VodSourceAdapter
├── fetchPage / fetchCategories / fetchDetail / resolvePlayback

WatchHistoryRepository
├── getRecent()
├── saveProgress()
├── findRecord()
└── remove()
```

Repository 方法接收 `VodSource` 或 `VideoRef`，不依赖一个可变的全局 `baseUrl`；详情缓存键使用 `globalId`。

### 6.1.1 资源身份与跨源隔离

```text
VideoRef
├── sourceId
├── sourceVideoId
└── globalId = sourceId:sourceVideoId
```

- 所有资源键（缓存、收藏、历史、Widget Key）使用 `globalId`，不同源的相同 `vod_id` 互不覆盖。
- 旧本地数据缺少 `sourceId` 时，`Video.fromJson` 迁移为默认值 `legacy`。
- 收藏仍保存具体来源资源；详情页切源不会自动改变收藏。
- 观看历史记录实际播放的来源和资源 ID，继续播放时从该来源刷新地址。

### 6.1.2 本地修改与异步选集的一致性

- 收藏与追更修改在控制器内串行执行完整的读取、修改、保存事务，等待初始加载完成，保存成功后才发布新状态；一次保存失败不回滚其他操作，也不进入后续操作的保存快照。
- 详情页下载从打开选集弹层开始固定视频与剧集快照；解析地址、等待下载管理器和逐集入队均沿用该快照，期间切源不会改变已确认的下载内容。
- 历史续播先定位记录中的线路，再按剧集身份、名称查找；只有没有名称的旧记录才按位置 ID 兜底。原线路或原剧集消失时提示进入详情页重新选集，不能把其他剧集与旧进度拼接。已定位线路通过完整播放选择传给播放器，完播转下一集时从零开始。

- 下载任务换 HLS 清单版本时，先保存新版本引用，再回收同一内容下未被其他任务引用的旧下载版本。旧版本正在播放时撤销下载保护，保留播放引用，最后一个引用释放后删除。用户删除任务也回收同内容的遗留下载版本；当前版本正在播放时仍提示暂不可删除。不会全局删除任务索引中没有引用的所有下载，以免索引损坏导致误删。

### 6.1.3 内容源与播放线路分离

- `VodSource`：内容源（"示例资源 / 来源 A / 来源 B"）。
- `PlaybackLine`：同一资源 `vod_play_url` 中以 `$$$` 分隔的线路。解析模型保留全部有效线路，第一期界面只实现内容源切换。

### 6.2 播放地址接口

不要把所有能力集中到一个巨大的 `VodRepository` 中。

```dart
abstract interface class PlayerRepository {
  Future<PlaySource> resolvePlayUrl({
    required String videoId,
    required String episodeId,
    required String source,
  });
}
```

以后从第三方 API 切换到自建后端时，只替换 Data Source 或 Repository 实现，不影响页面和播放器业务层。

### 6.3 网络层

当前基于 `http` 包提供共享网络组件：`JsonHttpClient` 为自有后端 API 统一 URL、UTF-8 JSON 编解码、超时和可取消的流请求；`diagnostic_http_client.dart` 提供请求诊断与错误分类。VOD Adapter、播放代理和下载仍按业务管理客户端与超时，尚未全部统一。后续统一网络行为时应覆盖：

- HTTPS
- 连接、发送和接收超时
- 网络异常转换
- 请求取消
- 重试
- 日志
- 统一响应解析

建议初始超时配置：

```text
连接超时：10 秒
发送超时：10 秒
接收超时：15 秒
```

列表和搜索请求必须支持取消；播放地址请求支持手动重试。

## 7. 播放器设计

播放器必须作为独立 Feature，不直接耦合到详情页。

播放流程：

```text
详情页
  ↓ 点击剧集
PlayerRoute(videoId, episodeId)
  ↓
请求播放地址
  ↓
初始化播放器
  ↓
播放
  ↓
保存进度
  ↓
页面销毁
  ↓
暂停、保存进度、释放播放器资源
```

播放器状态建议包括：

```text
idle
loadingUrl
initializing
playing
paused
buffering
completed
error
disposed
```

必须处理：

- 播放地址请求失败和重试
- 播放地址过期后的重新获取
- `VideoPlayerController.dispose()`
- 横竖屏切换和页面方向恢复
- App 进入后台和返回前台
- 播放完成状态
- 无效格式或无播放地址

需要额外解析播放地址的来源，在用户点击播放时请求。MacCMS 的详情接口已经返回完整播放线路，因此详情模型保留已解析的 `playbackLines`，点击任意剧集时复用有效详情缓存，不增加媒体请求。展示 `episodes` 仍保留原有集名与顺序，播放时按身份、名称匹配有效线路中的剧集，禁止按位置兜底播放另一集。

详情缓存按源 ID、视频 ID、API 地址、协议与插件配置隔离，TTL 为两分钟，最多 32 条且估算总容量不超过 8 MiB；过期自动移除，超大条目只交给当前调用方，跳过缓存。缓存只保存一个详情模型，播放投影共享线路、剧集与字符串。显式重试强制刷新；MacCMS 起播期间可识别的解析页或 HLS 清单 HTTP 401/403/404/410 最多自动刷新一次。原生播放器没有提供结构化 HTTP 状态时不猜测地址是否过期。

前台在线播放最终失败后，`PlayerAutoRecovery` 将全部可用的备用来源按优先级排队，最多同时查询 3 个。查询或试播失败后继续补查，已确认同片同集的候选逐个试播，直到成功、队列耗尽或整轮达到 20 秒。搜索和详情均校验影片身份。自动和手动换源共享 `PlayerSourceSwitch`，候选播放位置自然推进后才提交身份和历史。自动换源不更新最近主动选择的来源。停止、手动接管、切集、后台化及退出会使本轮请求和起播回调失效。详见[自动换源需求](doc/player/AUTO_SOURCE_SWITCH_REQUIREMENTS.md)。

## 8. 最近观看设计

### 8.1 数据结构

```text
videoId
videoName
videoPic
episodeId
episodeName
source
positionSeconds
durationSeconds
updatedAt
```

### 8.2 存储建议

先抽象本地数据源：

```dart
abstract interface class WatchHistoryLocalDataSource {
  Future<List<WatchRecord>> getRecords();

  Future<void> upsert(WatchRecord record);

  Future<void> delete(String videoId, String episodeId);
}
```

MVP 可以使用 JSON 形式的本地存储，并限制最近记录数量；如果后续增加筛选、清理、统计或更复杂查询，再切换到 SQLite/Drift 等结构化存储。

播放进度不应每一帧写入本地，建议：

- 每 5～10 秒保存一次
- 暂停时保存
- 退出播放器时保存
- 播放完成时标记完成或清理进度

## 9. 路由设计

建议使用声明式路由，路由只传递业务 ID（当前未实施：页面跳转仍为命令式 `Navigator.push`，未引入 go_router）：

```text
/                         首页
/category/:categoryId     分类页
/search                   搜索页
/video/:videoId           视频详情页
/player/:videoId/:episodeId 播放页
/history                  最近观看页
```

详情页不要依赖上一个页面传入的完整对象，进入详情后根据 `videoId` 加载数据，避免数据过期并方便后续支持深链接。

## 10. 推荐依赖

```yaml
dependencies:
  flutter_riverpod:
  http:
  video_player:
  shared_preferences:
  cached_network_image:
  screen_brightness:
  crypto:
  path_provider:
  wakelock_plus:
  connectivity_plus:
  flutter_js:

dev_dependencies:
  flutter_lints:
```

依赖选择原则：

- `flutter_riverpod`：状态管理和依赖注入（手写 Provider，未引入 `riverpod_annotation` / `riverpod_generator`）
- `http`：网络请求，自有 API 复用 `JsonHttpClient`，VOD/播放/下载各自管理请求并复用诊断组件
- `video_player`：基础视频播放能力
- `cached_network_image`：封面缓存
- `shared_preferences`：简单本地配置或 MVP 观看记录
- `screen_brightness` / `wakelock_plus`：播放页亮度与常亮控制
- `crypto` / `path_provider`：缓存键散列与本地缓存目录
- `connectivity_plus`：网络状态监听
- `flutter_js`：Syncnext JS 插件运行时
- 未引入：`go_router`（路由仍为命令式 `Navigator.push`）、`freezed` / `json_serializable`（模型手写 `fromJson`/`toJson`）

不建议同时引入 Riverpod、BLoC、GetX、Provider 等多套状态管理方案。

## 11. 开发顺序

1. 验证真实详情接口和 `vod_play_url` 格式。
2. 验证 Android、iOS 真机播放 `.m3u8` 或其他实际格式。
3. 建立网络层、模型和 `VideoRepository`。
4. 完成详情页到播放器的完整闭环。
5. 实现首页、分类页和搜索分页。
6. 增加最近观看和播放进度。
7. 处理弱网、断网、空数据、接口异常和播放地址过期。
8. 验证横竖屏、后台切换、连续进入/退出播放页和资源释放。

## 12. 首要风险

开发初期必须优先确认：

- 视频源是否拥有明确合法授权。
- `vod_play_url` 的实际格式和分隔规则。
- 播放地址是否需要 Referer、Token 或特殊 Header。
- 播放地址是否存在过期时间。
- Android 和 iOS 是否都能播放实际返回的视频格式。
- 是否必须通过自建后端代理播放地址。

如果第三方 API 或播放地址不稳定，应尽早增加自建后端适配层，避免 Flutter 客户端直接依赖源站细节。
