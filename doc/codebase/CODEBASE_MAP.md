# 代码文件地图

本文档是 `lib/` 下每个 Dart 文件的逐文件索引，回答「这个文件是什么、管什么」，用于快速定位代码。分层原则、依赖方向与子系统设计的权威说明见根目录 `ARCHITECTURE.md`，本文档不重复架构论述，只做文件级导览。生成于 2026-08，以当时磁盘上的真实结构为准。**新增、移动、删除文件时请同步更新本文档。**

## 入口与应用壳

```text
lib/
├── main.dart                          # 应用入口：设置状态栏样式，启动 ProviderScope/JiveApp
└── app/
    ├── app.dart                       # 根组件 JiveApp 与 AppShell：主题、启动闸门、三页导航、首页有效滚动距离转发、下载生命周期及追更前台检查
    ├── theme.dart                     # 「夜幕影院 / 暖昼」双主题：AppPalette 与 ThemeData
    └── widgets/
        ├── floating_nav_bar.dart      # 悬浮磨砂导航：三个 Tab、追更红点、无障碍实色背景和切换动效
        └── nav_tab_shatter.dart       # 导航抛球：飞行轨迹、彩色碎片、图标回弹时间轴和日夜配色绘制
```

## 共享组件（`lib/shared/`）

```text
lib/shared/
├── app_states.dart                    # 通用状态视图：AppLoadingView / AppEmptyView / AppErrorView
├── app_anchored_menu.dart             # 圆角锚点下拉菜单：默认居中/可选靠边、期望高度与安全区避让、下滑淡入动画和统一菜单项
├── app_update_dialog.dart             # Android 更新弹窗：站内进度、取消重试、校验后确认安装、授权引导与浏览器兜底
├── app_toast.dart                     # 全局居中 toast：挂 root Overlay，2 秒自消，同时只显示一条
├── episode_grid.dart                  # 两页共享自然宽度选集胶囊：Wrap 自然左对齐、8dp 固定间距、保留主题样式与选择回调
├── double_back_exit_scope.dart        # Android 根页面返回拦截：优先处理页面内返回，根页面 2 秒内双击退出
├── is_tv.dart                         # isTvProvider：经 jive/device 通道判断是否 Android TV（iOS/失败恒 false）
├── playback_scrubber.dart             # 播放进度滑杆：缓冲区间合并绘制、可拖动预览 seek
├── playback_loading_controller.dart   # Riverpod 起播进度：按页面会话隔离阶段/遮罩状态，自动释放；仅局部订阅
├── playback_loading_view.dart         # 起播等待视图：首次延迟文字、固定文案区域避免闪动；短屏大字体适配、无障碍播报及详情局部遮罩
├── screen_awake_controller.dart        # 屏幕常亮请求协调、前后台同步；AppPageObserver 跟踪栈顶页面及移除路由后的可见性
├── source_selector.dart               # 共享来源面板与选源弹层：首页临时来源切回与设为默认、选择/管理原地切换、分组筛选/定位、健康检测及不可用设置清理
├── source_health_dialog.dart          # 单源一键检测进度与历史明细、并排检测/关闭操作、更多菜单清除记录
├── source_personalization.dart        # 来源个人展示：名称解析、选择/管理行、快捷置顶、置底/编辑/恢复菜单及检测状态
├── skip_settings.dart                 # 响应式剧集工具栏、动态宽度预设菜单、独立自定义输入、当前位置标记、八秒设置撤销与连播开关
├── video_card.dart                    # 视频海报卡片 VideoCard：封面、标题、meta、TMDB 排名/评分徽标、观看进度条、TV 焦点描边
├── video_grid.dart                    # 自适应视频网格 VideoGrid：两列/四列 sliver 布局、动态卡片比例
└── format_utils.dart                  # 字节/速度/时长轻量格式化：详情页与下载管理页共用
```

## 领域模型（`lib/domain/`）

纯数据模型，不含 UI 与 IO，被 data/ 与 features/ 双向依赖。

```text
lib/domain/
├── device_status.dart                 # 设备状态值对象：网络类型、电量百分比与充电/低电量状态
├── app_update_info.dart               # APK 清单：版本、直链/固定蒲公英页模式、说明及可选 SHA-256/文件大小
├── recommendation.dart                # 后端推荐候选、模式、会话、分页、元数据与缓存模型
├── video.dart                         # 核心模型 Video / VideoRef / Episode / PlaybackLine / VideoCategory / VideoPage 和完整集名规范化
├── video_feed.dart                    # 首页栏目：综合 / 推荐 / 新片 / 热门 / 高分 / 豆瓣热门
├── home_discovery.dart                # 豆瓣发现 bundle、来源时间与本地可见投影（36h 旧数据、7d 隐藏）
├── tmdb_catalog.dart                  # TMDB Catalog 模型：条目、媒体类型、五种筛选范围与快照解析
├── video_search_target.dart           # 跨源搜索目标：脱离 VideoRef 统一承载标题/别名/年份/媒体类型/季数
├── search_identity.dart               # 片名季号解析、下载分季、搜索结果去重及自动换源的同片与版本校验
├── vod_settings.dart                  # 构建时提供的目录地址、兼容规则与来源策略
├── vod_source.dart                    # VOD 源模型 VodSource：JSON 解析、HTTPS 与启用状态校验
├── vod_source_customization.dart      # 来源个人设置：显示名/标签/备注、互斥的置顶与置底序列及版本化 JSON 容错
├── library.dart                       # 统一内容库记录 FavoriteRecord：收藏/追更状态、剧集版本、未读更新与兼容解析
├── watch_record.dart                  # 观看历史 WatchRecord：进度、完播标记、时间线/manifest 版本指纹
├── source_switch_failure.dart         # 结构化缺集/集号歧义原因，避免按错误文案判定无资源
├── player_exit_result.dart            # 播放器退出结果：已提交的实际影片来源与当前剧集，供详情页同步
├── playback_progress.dart             # 播放进度值对象 PlaybackProgress：归一化、完播阈值、续播位置
├── playback_selection.dart            # PlaybackSelection：源/视频/线路/剧集身份、跨源和跨线路分段匹配、续播和地址刷新
├── playback_source.dart               # 播放地址 PlaybackSource 与格式枚举 PlaybackFormat（HLS/MP4/DASH）
└── playback_status.dart               # 播放模式 PlaybackMode、降级原因 PlaybackFallbackReason、PlaybackStatus
```

## 数据层根（`lib/data/`）

```text
lib/data/
├── catalog/
│   ├── home_discovery_repository.dart # 独立原子缓存、24h 条件验证、ETag 与单飞；失败保留缓存
│   └── tmdb_catalog_repository.dart # Catalog API、ETag、请求合并、退避及持久化/打包快照降级
├── recommendation/
│   ├── anonymous_subject_store.dart   # 后端签发匿名主体的本地持久化边界（待迁移安全存储）
│   ├── backend_recommendation_config.dart # Jive Backend Base URL 与 28 秒超时配置
│   ├── backend_recommendation_client.dart # 匿名主体、NDJSON 流式推荐/分页、事件、取消和结构化错误协议
│   ├── recommendation_client.dart     # 推荐客户端、流事件、分页能力与最小事件模型接口
│   ├── recommendation_request.dart    # 偏好裁剪、64 KiB 校验与 UUID 请求 ID
│   ├── recommendation_repository.dart # 偏好指纹、done 后候选缓存、流式/JSON 兼容、可播结果缓存与分页/事件门面
│   ├── ark_recommendation_config.dart # 仅保留的旧本地调试配置（非生产默认链路）
│   └── ark_recommendation_client.dart # 仅保留的旧方舟直连调试客户端
├── video_repository.dart              # 内容访问门面：列表/搜索/详情/播放请求合并、取消和超时归因、影片身份校验、MacCMS 详情复用与冲突缓存清理、源配置隔离与敏感内容过滤
├── library_repository.dart            # 内容库 v2 与旧收藏兼容迁移；收藏/追更修改串行保存后发布，分源检查与已读状态
├── history_repository.dart            # 观看历史持久化 HistoryRepository：串行写入、按更新时间排序读取、单条删除、watchHistoryProvider
├── offline_progress_repository.dart   # 最多 100 条离线进度，按来源、线路、影片与完整集名隔离，兼容旧进度键
├── theme_mode_preferences.dart         # 外观模式持久化：跟随系统/日间/夜间与 themeModeProvider
└── search_history_store.dart          # 搜索关键词本地历史：去重、最近优先、最多 20 条
```

## VOD 源接入（`lib/data/vod_source/`）

配置 → 注册表 → 偏好选择的单向装配；`adapters/` 实现 `vod_source_adapter.dart` 定义的接口，被 `video_repository.dart` 调用。

```text
lib/data/vod_source/
├── local_vod_sources.dart             # 文件预览、冲突分类、本地来源持久化及移除
├── vod_source_config.dart             # 源列表加载：缓存优先启动、后台刷新供下次启动；逐条隔离异常，无配置时允许重试/离线入口
├── vod_source_registry.dart           # 源注册表 VodSourceRegistry 与内置 Adapter 表、vodSourceRegistryProvider
├── vod_source_adapter.dart            # Adapter 接口；支持可取消的详情与播放解析、详情复用、Feed；getVodResponse 管理请求时限和响应流释放
├── video_detail_cache.dart            # 单模型详情缓存：两分钟自动到期、32 条 LRU、估算 8 MiB 容量限制与共享对象计量
├── home_vod_browse_repository.dart     # 首页首屏与分类的一小时缓存、有效条目校验、分源排队、可取消共享请求及补页快照
├── vod_source_preferences.dart        # 全局来源选择、手选事件、持久化、白名单与 HTTPS 校验
├── recent_playback_source.dart        # 上次成功在线播放来源：跨播放器与搜索页共享的本机偏好
├── vod_source_customization_store.dart # 本机来源个人设置存储：独立版本化 JSON、损坏记录/未来版本容错及保存失败反馈
├── vod_source_customization_provider.dart # 来源个人设置异步状态：初始化、串行编辑/置顶/置底/恢复及失败保留原值
├── vod_source_health_provider.dart    # 健康管理 Provider：共享服务兼容视图、检测队列去重/取消与失败未保存提示
├── vod_source_health_service.dart     # 分能力健康事件、连接/网络会话隔离、冷却与试探租约、样本去重/迁移/持久化
├── vod_source_access.dart             # 内置来源接入分组、能力备注、默认启用策略与本机手动开关
├── source_quick_probe.dart            # 首页选源弹窗的小样本列表探测、并发队列与逐源结果
├── source_diagnostic.dart             # 单源选片/搜索/详情/媒体入口检测、分阶段取消与超时、有界 HTTP 探测（不冒充实播）
├── vod_source_presentation.dart       # 组合原源与个人显示信息：置顶/普通/置底统一排序及个人内容标签筛选
└── adapters/
    ├── mac_cms_v10_adapter.dart       # MacCMS v10：详情保留播放线路，列表不保留线路，播放投影复用解析结果
    ├── age_adapter.dart               # 动画接口适配器（age_v2）：自研协议、线路优选与 m3u8 解析器
    ├── olevod_adapter.dart            # 签名接口适配器（olevod_v1）：HTML 抓取、带签名的详情/搜索请求
    ├── syncnext_plugin_adapter.dart   # Syncnext 适配器：共享 JS 会话、可取消加载、目录卡片校验、识别占位片名及分集播放
    ├── syncnext_plugin_models.dart    # 插件配置模型：SyncnextPluginConfig / 页面 / 端点的 JSON 解析
    └── syncnext_plugin_runtime.dart   # JS 插件运行时：可取消的脚本下载和串行调用、HTTP 与 Cookie 桥接
```

## 应用更新（`lib/data/update/`）

```text
lib/data/update/
├── app_update_service.dart            # Android APK 检查：自动静默/手动反馈，浏览器兜底优先使用公开蒲公英页
├── app_update_download.dart           # 独立 APK 流式下载：进度、取消重试、长度/哈希/包检查编排与确认安装状态
├── pgyer_public_download.dart         # 可见蒲公英页寻址通道、临时下载上下文及跨域 Cookie 隔离
├── pgyer_api_download.dart            # 手机直调蒲公英安装 API：从清单读取 Key，固定版本寻址后直接下载，无网页
└── app_update_installer.dart          # Android 安装 MethodChannel：更新目录、包检查、安装授权和系统安装器结果
```

## 内容策略（`lib/data/content/`）

```text
lib/data/content/
├── category_nav.dart                  # 首页两级分类树构建：featured 过滤、空分类裁剪、可查询叶子 id 计算
├── category_blocklist.dart            # 敏感分类关键词黑名单与命中判断（按分类名子串匹配）
├── my_channels_store.dart             # 首页「我的频道」（tab 行根分类集合与顺序）按源持久化存取
├── content_filter_policy.dart         # 内容过滤总开关 contentFilterEnabledProvider：默认开启、选择持久化
├── video_matcher.dart                 # TMDB 评分匹配及 discovery 唯一精确标题匹配：允许缺年份/季号，拒绝明确冲突与歧义
└── cross_source_search_service.dart   # 首页与详情共用的跨源搜索、严格匹配与真实播放信息解析
```

## 播放链路（`lib/data/playback/`）

`playback_session` 是装配核心：依赖 cache/ 完成边下边播，代理与解析器只服务它；`prefetch_policy` 独立提供设置项。

```text
lib/data/playback/
├── playback_compatibility.dart         # Android 视频模式通道、错误候选、无媒体地址的一次性续播快照与启动弹窗协调
├── playback_session.dart              # 播放会话 PlaybackSession：解析 manifest、注册代理路由、挂缓存写穿与分片预取、产出降级状态
├── playback_startup_watchdog.dart      # 代理起播进展监控：有效媒体字节重置 8 秒空闲期限，保留 20 秒硬上限，支持取消
├── local_proxy.dart                   # 本地回环代理：按 token 转发 manifest/分片；Range 未命中直接流式返回；上报起播字节进展、真实回源字节证据与前三个资源耗时
├── playback_url_resolver.dart         # 未知格式播放地址解析 PlaybackUrlResolver：HTML/重定向解析，结果带 10 分钟缓存
├── hls_parser.dart                    # HLS manifest 解析与代理改写：HlsParser / HlsProxyPlan / HlsDecision 可缓存性判定
├── ad_filter.dart                     # 广告分片识别与剔除 AdFilter（adfilter-v3：夹心中插 + 节奏侏儒 + AdFilterReport）；TimelineMapping 负责源时间轴 ↔ 过滤后时间轴换算
├── content_type_sniffer.dart          # 播放格式嗅探：HEAD content-type 优先、魔数回退，带 TTL 缓存
├── prefetch_policy.dart               # 预取策略：Wi-Fi/蜂窝预取窗口时长，prefetchModeProvider 开关持久化
├── skip_policy.dart                   # 单影片跳过策略、全局 JSON 事务、字段版本撤销、时长校验与失败回滚
├── autoplay_preferences.dart          # 自动连播本机偏好（默认开启），串行保存成功后发布并对失败回滚
└── trace/                             # JIVE_PLAYBACK_TRACE 开关控制的启动计时与 JSON 汇总；包含 HLS 网络/解析/过滤/缓存子阶段及父阶段关系
```

## 缓存（`lib/data/cache/`）

`cache_manager` 是核心，`cache_index`/`cache_io`/`content_key`/`url_normalizer` 为其服务；`cache_controller`/`cache_repository`/`cache_providers` 面向 UI 与 Riverpod 装配。playback 与 download 都经由它读写分片。

```text
lib/data/cache/
├── cache_manager.dart                 # CacheManager：启动核对分片、校验共享版本、下载保护和旧版本延迟回收、磁盘配额、LRU/TTL、CacheRef 与 WriteLease
├── cache_models.dart                  # 缓存记录模型：CacheEntry/RevisionState/CacheResourceRecord、片名与集名校验、统计视图与 JSON 序列化
├── cache_index.dart                   # 磁盘布局与 CacheIndexStore：index/state/manifest 文件 IO、state.json 探测、目录常量（re-export cache_models）
├── cache_io.dart                      # 资源抓取器 ResourceFetcher：读穿/写穿缓存、SingleFlight 合并、响应头白名单、取消清理、完整性校验及可选启动期 I/O 细分诊断
├── content_key.dart                   # ContentKey 构建：源+视频+线路+剧集身份编码后的 sha256 寻址
├── url_normalizer.dart                # URL 归一化：剔除时效签名参数，保证缓存寻址稳定
├── single_flight.dart                 # 并发原语：AsyncMutex 串行锁与 SingleFlight 在飞请求去重
├── cache_ttl_policy.dart              # 缓存 TTL 选项 cacheTtlProvider：不自动清理 / 退出清理 / 1 小时 / 5 小时 / 1/3/7 天
├── cache_providers.dart               # 缓存装配：持久目录（含旧临时目录迁移）、diskSpaceProvider、cacheManagerProvider
├── cache_repository.dart              # CacheManager 的薄封装 CacheRepository，供 UI 层依赖
└── cache_controller.dart              # 缓存页状态 cacheControllerProvider：统计刷新、单条删除、批量清理播放缓存
```

## 网络（`lib/data/network/`）

```text
lib/data/network/
├── connectivity_provider.dart          # 共享网络状态：首次/恢复前台读取、防旧快照覆盖新事件；最后一个消费者退出后释放监听
├── diagnostic_http_client.dart         # JIVE_PLAYBACK_TRACE 可选网络/播放器诊断：域名、状态码、耗时、流错误与已知异常特征；不记录完整 URL/请求头/正文
└── json_http_client.dart               # Jive 自有 API 传输：JSON 缓冲请求及可取消的原始流响应
```

## 设备状态（`lib/data/device/`）

```text
lib/data/device/
└── device_status_provider.dart        # 前后台、分钟时钟、电池/充电事件/30秒轮询、网络映射；自动释放，iOS 快照恢复监控开关
```

## 下载（`lib/data/download/`）

下载复用 playback 的解析能力与 cache 的存储配额，任务产物即缓存条目。

```text
lib/data/download/
├── android_download.dart              # 连接 Android 系统作业与下载队列，汇总匿名进度、通知操作和调度失败降级
├── download_manager.dart              # 边下边播分片预取器 SegmentPrefetcher：并发抓取、指数退避、窗口随播放位置重锚定
├── download_network_policy.dart       # 离线下载网络策略：蜂窝网络开关持久化与当前网络准入判定
├── download_screen_awake_preferences.dart # 下载页常亮偏好：默认关闭、SharedPreferences 持久化
├── download_task.dart                 # 下载任务模型：DownloadTask、影片/剧集/进度匹配、冲突标记、自动恢复与暂停条件、失败原因、JSON 解析
├── download_permit_pool.dart          # 分片并发许可池 DownloadPermitPool：限制同时抓取的网络分片数
├── download_task_store.dart           # 下载任务索引轻量读取：在缓存清理前恢复旧版离线条目保护集
├── download_task_manager.dart         # 显式下载引擎 DownloadTaskManager：逐集校验与批量持久化、切换版本或删除时仅回收同集旧下载、网络准入、暂停/恢复/断点续传与进度发布
├── download_resume.dart               # 恢复时核对原清单和缓存所属剧集、匹配换签资源、比对 AES 密钥并保存最新下载地址
├── download_providers.dart            # 下载装配 downloadManagerProvider：本地初始化不等待来源；换签核对原片、线路和完整集名，传递网络取消信号
└── platform_disk_space.dart           # 磁盘空间通道 PlatformDiskSpaceProvider：MethodChannel(jive/cache) 读容量/可用空间
```

## 功能页（`lib/features/`）

每页一个子目录；页面只经 Riverpod provider 或控制器访问 data/，不直接碰 IO。

```text
lib/features/
├── splash/
│   └── splash_page.dart               # 冷启动品牌页：居中 Logo + 「Jive」词标、底部轻量加载；最短展示常量 splashMinHold
├── home/
│   ├── home_page.dart                 # 首页壳：控制器装配、首屏恢复时机与临时来源、Feed/分类选择、跨源查找和频道管理
│   ├── category_channels_page.dart    # 「全部频道」全屏页：我的频道自适应网格（手机 4 列、平板 5–8 列）、编辑模式增删与拖拽排序、全部分类分组
│   ├── widgets/
│   │   ├── home_hot_banners.dart       # 热门循环轮播：图片磁盘缓存与相邻预解码、最多双并发预加载、图片就绪后自动切换、手动后 10 秒恢复及生命周期暂停
│   │   ├── home_immersive_header.dart  # 手机和 iPad 首页沉浸封面：顶部安全区、透明状态栏与滚动折叠
│   │   ├── home_discovery_body.dart    # 豆瓣元数据网格、来源/时间/评分及侧栏让位；不批量匹配 VOD
│   │   ├── discovery_video_card.dart   # 豆瓣发现海报卡片：4:5 海报/完整缺图占位、独立豆瓣评分与点击入口
│   │   ├── home_category_header.dart   # 固定分类栏：内嵌筛选侧栏入口、横滑筛选项、按需展开的子分类行与钉住 HeaderDelegate
│   │   ├── home_recommended_body.dart  # 推荐流 body：状态视图、匹配进度横幅、加载更多控制与不可用候选列表
│   │   ├── home_curated_body.dart      # 策展榜单 body：状态视图、匹配摘要、失败重试与继续加载
│   │   ├── home_source_progress.dart   # 首页全屏遮罩、同源复核/补页、分批探测进度和取消按钮
│   │   ├── home_state_scroll_view.dart # 各 Feed 状态容器、首页重试/找源/查看全部与离线下载入口
│   │   ├── home_back_to_top_button.dart # 返回顶部悬浮按钮：毛玻璃质感、滚动超阈值淡入
│   │   ├── home_unavailable_dialog.dart # 不可用条目统一确认对话框：去搜索页或继续查找备用源
│   │   ├── continue_watching_row.dart       # 首页续播条：只展示最近一条（剧集完播仍挂、电影过 2/3 不挂）；关闭或点其他影片后本进程隐藏
│   │   ├── curated_video_grid.dart          # 策展专用自适应 Sliver 网格：保持 Catalog 卡位并承载页头、统计和显式加载操作
│   │   ├── curated_video_card.dart          # 策展专用卡片：Catalog 海报/排名/评分即时展示及七种来源匹配状态
│   │   └── recommendation_unavailable_section.dart # 推荐未匹配/歧义折叠区：默认海报、状态摘要与手动确认入口
│   ├── controllers/
│   │   ├── discovery_feed_controller.dart # 独立发现加载、分类及本地过期时钟，不依赖 VOD 源
│   │   ├── paged_video_controller.dart      # 首屏状态、安装恢复页、保留刷新前内容和真实分页位置
│   │   ├── home_source_recovery.dart        # 单轮同源复核与补页、候选排序、每批三个并发、首个有效结果与取消
│   │   ├── curated_feed_controller.dart     # TMDB 策展 Feed：固定排名 Slot、逐项流式匹配、确定性去重、分页与可恢复会话
│   │   ├── recommended_feed_controller.dart # NDJSON 候选边收边匹配/临时展示，done 提交与失败回滚；Tab/切源保留 Session，按来源重建匹配
│   │   └── vod_feed_controller_base.dart    # 推荐/策展控制器公共基类：来源与查询池接线、来源指纹、池租约获取与检索证据记录
│   └── support/
│       ├── discovery_item_opener.dart     # 点击时严格身份搜索、同源在途去重与 generation 取消
│       ├── curated_vod_search_pool.dart     # Home 生命周期 VOD 查询池：同步 ready 读取、SingleFlight、来源隔离、TTL/LRU 与清理/取消
│       └── home_scroll_memory.dart          # Feed 滚动记忆 FeedScrollMemory：按 key 保存/恢复滚动位置、滚动过渡与返回顶部可见性
├── search/
│   ├── search_page.dart               # 搜索页：草稿与显式提交、最近搜索、上次观看来源标记和版本顺序
│   ├── search_sources_sheet.dart      # 搜索来源弹窗：状态筛选、当前查看标记、多选补查与统一提交
│   ├── search_compact_bar.dart        # 结果滚动时的单行摘要：模式/来源、结果数量、加载和来源操作
│   ├── multi_source_search_controller.dart  # 多源搜索编排：上次观看来源优先、两槽请求、分页退避、刷新与聚合
│   ├── search_group.dart              # 会话分组索引：稳定成员、来源计数与来源刷新投影
│   ├── search_mode_preferences.dart   # 综合/按来源模式偏好：本机保存、默认综合、失败保留会话选择
│   └── search_launch_request.dart      # 跨页面搜索请求与内存健康重试关键词：起始来源、当前源审阅模式、不落盘上下文
├── detail/
│   ├── detail_page.dart               # 详情页壳 VideoDetailPage：详情加载/播放、追更收藏装配、固定选集快照创建下载与响应式动作行
│   ├── detail_layout.dart             # 详情页宽屏布局指标 DetailPageLayout：断点、封面宽度、内容与主按钮宽度上限
│   ├── detail_source_controller.dart  # 手动切源协调、并发检测与逐源进度，播放器自动换源的唯一同片检索及详情复核
│   ├── detail_more_sources_sheet.dart # 「全部来源」底栏：逐行状态、检测后非资源结果实时置底、触摸/滚动/切源延后与可见行锚点
│   ├── detail_source_order.dart       # 局部来源排序：当前源顶部、正常源个人顺序、非资源结果按确认顺序追加
│   └── widgets/
│       ├── detail_download_sheet.dart   # 选择下载剧集弹层：剧集勾选、既有任务状态展示与确认下载
│       ├── detail_source_section.dart   # 播放来源区块：当前源/置顶源与有限手动入口，单击切源及局部切换状态
│       ├── detail_episodes_section.dart # 剧集区块：排序切换、百集分组折叠、共享自然宽胶囊与显示/原始索引映射
│       └── detail_relationship_button.dart # 追更/收藏按钮：锚点菜单（追更/收藏/取消）与 favoriteController 持久化
├── player/
│   ├── player_page.dart               # 播放器主页壳 PlayerPage：页面参数、生命周期装配与 UI 组装；状态基类与职责 mixin 见下方 part 文件
│   ├── compatibility_resume.dart      # 重启后严格匹配来源、影片、线路和分段；插件按唯一集名、离线还须匹配下载任务 ID
│   ├── playback_compatibility_restore.dart # 消费一次性快照、重新解析地址并恢复源时间轴位置；独立管理加载弹窗
│   ├── parts/player_state.dart              # 播放页共享状态基类 PlayerStateBase：全部可变字段（含启动追踪）与跨职责接缝的抽象声明
│   ├── parts/player_session_lifecycle.dart  # 会话建立与降级 mixin：缓存优先→代理 HLS→直链回退、控制器安装、切集/重试释放、状态总泵与启动分段追踪
│   ├── parts/player_windows.dart            # 播放页与小窗的同帧交接、浮窗拖动与控制、系统画中画通道及退出恢复
│   ├── parts/player_persistence.dart        # 进度与生命周期 mixin：定时保存观看/离线进度、前后台暂停恢复、播放器常亮请求同步
│   ├── parts/player_controls_state.dart     # 控制栏与全屏 mixin：控制条显隐、屏幕锁、TV 遥控器、macOS 快捷键、全屏方向与系统 UI
│   ├── parts/player_episodes.dart           # 剧集切换 mixin：选集/上下集、线路降级重解析、动画接口 会话头绑定、下载键同步
│   ├── parts/player_playback_commands.dart  # 播放命令 mixin：播放/暂停/静音/倍速、当前集下载、片头片尾跳过策略执行
│   ├── parts/player_gestures.dart           # 屏幕手势 mixin：横滑快进、纵滑亮度/音量、双侧长按 2 倍速（含缓冲回退重试）
│   ├── parts/player_seek.dart               # 拖动快进状态机 mixin：seek 开始/预览/提交/取消、绝对位置跳转与时长记忆
│   ├── parts/player_skip_actions.dart       # 当前点标记、独立设置/片头撤销、五秒片尾事务、后台恢复与会话回看屏蔽
│   ├── parts/player_source_health.dart      # 在线播放推进、故障采集及上次观看来源确认，隔离离线缓存和搜索健康
│   ├── parts/player_source_switch.dart      # 自动及手动换源共用同集准备、起播确认、取消恢复、来源策略订阅与进度锚点
│   ├── parts/player_auto_recovery.dart      # 在线播放最终失败后的候选排序、限时并发查找、顺序试播、停止与手动接管
│   ├── source_switch_episode.dart           # 导出播放域的跨源同集匹配三态（找到/缺失/不明确），计算五秒回退
│   ├── playback_seek_clock.dart       # 拖动/seek 稳定时钟：记住可播时长、冻结尺子、判断 native 落点是否被断点吸附
│   └── widgets/
│       ├── player_controls_bar.dart       # 底部控制条：进度、播放/暂停、上下集、下载、倍速、选集、全屏
│       ├── player_top_bar.dart            # 沉浸式顶栏：返回、标题、设备状态；屏幕安全区 + 8px 留白，窄屏/大字体双行布局
│       ├── player_device_status.dart      # 设备状态区：时间/网络/电量分别消费 Riverpod 局部刷新；Wi-Fi 仅图标
│       ├── player_gesture_layer.dart      # 手势层：单击/双击/横滑 seek/长按倍速/纵滑亮度音量的事件分发
│       ├── player_overlays.dart           # 悬浮层：暂停态中央大播放按钮等
│       ├── player_indicators.dart         # 指示器：缓冲菊花等播放中状态
│       ├── player_error_view.dart         # 播放失败视图：在线「切换来源」主操作与当前源刷新重试，离线隐藏联网换源
│       ├── playback_status_indicator.dart # 播放链路状态圆点：颜色区分边下边播/缓存/代理/直连，长按看详情
│       └── player_info_panel.dart         # 竖屏播放器下方信息面板：跳过片头/片尾、简介与共享胶囊分组选集
├── profile/
│   └── profile_page.dart              # 「我的」页：追更与收藏/历史双 tab，更新置顶/已读；下载快捷入口含状态进度动画
├── watch_history/
│   └── resume_watch.dart              # 按 WatchRecord 严格匹配线路/剧集续播（离线优先、失效提示重选）与历史删除确认
├── cache/
│   └── cache_management_page.dart     # 缓存管理页：用量统计、配额展示、单条删除与清空确认
├── download/
│   ├── download_management_page.dart  # 下载管理：分季展开与批量操作、筛选、蜂窝继续确认、离线播放入口及常亮请求
│   └── widgets/
│       ├── download_task_card.dart      # 视频分组卡片与单任务卡片：进度、离线观看进度状态文案、主操作按钮
│       └── download_summary_header.dart # 顶部汇总卡片：当前速度/已下载统计与全部暂停/继续快捷操作
└── settings/
    ├── local_source_import.dart       # 系统文件选择、追加预览与逐条地址更新确认
    ├── source_management_page.dart    # 来源管理页：局部主题、宽屏限宽，复用 SourcePanel 的分组列表与导入/检测操作栏
    ├── source_edit_sheet.dart         # 来源本机编辑弹层：显示名、内容标签、备注、取消与保存失败重试
    ├── more_settings_page.dart        # 更多设置：缓存 TTL、预加载/下载常亮、缓存管理、点击版本号检查更新；诊断开关开启时显示耗时分析入口
    ├── playback_compatibility_tile.dart # Android 自动/兼容/标准模式选择、重启确认与暂停下载
    └── playback_trace/                # 临时播放耗时分析页：导入 JSON/JSONL、阶段排行柱状图与原始日志查看
```

## 开发工具（`tool/`）

```text
tool/
├── app_icon_source.png                # 应用图标母图，也是闪屏 Logo 的素材来源
├── build_unsigned_ipa.sh              # 构建 iOS 真机 Release 包，输出无签名 IPA
├── check_flutter_sdk.sh               # 校验生成配置引用的 Flutter SDK 与 .fvmrc 一致
├── restore_fvm.sh                     # 恢复其他 Flutter 发行版命令运行后受影响的 FVM 生成配置
├── prepare_pgyer_release.py           # 从同一最终 APK 校验包名/版本，生成静态清单、兼容 APK 与摘要文件
├── run_public_page_acceptance.sh      # 仅允许专用模拟器执行公开页集成测试，避免 Flutter 测试结束卸载真机 App
├── playback_trace_report.html         # 离线静态报告：阶段排行/对比，并展示代理清单与前三个启动资源的缓存、TTFB、下载和下游耗时
├── run_with_playback_trace.sh          # 开启启动耗时诊断运行 App，并把追踪行实时写入 logs/playback_trace.log
└── run_top10_playback_trace.sh         # 集成测试自动播放首页前 10 个不同视频，汇总写入 playback_trace_top10.log
```

`logs/` 是本地诊断输出目录，已加入 `.gitignore`，不会提交播放信息。

## 测试（`test/`）

`test/data/vod_source/local_vod_sources_test.dart` 覆盖追加、冲突、持久化与注册表更新；`test/features/settings/local_source_import_test.dart` 覆盖逐条确认和取消。

`test/` 镜像 `lib/` 结构，不逐文件列出：

```text
test/
├── widget_test.dart                   # 应用启动冒烟测试
├── domain/                            # 领域模型单测（进度、选集、状态、源模型）
├── data/                              # 数据层单测，按子域分目录：
│   ├── vod_source/                    #   源配置/注册表/Adapter、个人排序偏好及共享健康检测；首页浏览缓存覆盖重启、到期、刷新和限流
│   ├── content/                       #   分类导航、黑名单、过滤开关
│   ├── device/                        #   设备时钟、电量、前后台与平台快照生命周期
│   ├── network/                       #   网络监听生命周期；HTTP 诊断脱敏、重定向、取消、流错误与日志故障隔离
│   ├── playback/                      #   会话、代理、HLS 解析、广告过滤、嗅探、预取
│   ├── cache/                         #   缓存管理器/索引/IO/TTL/ContentKey 等
│   ├── download/                      #   预取器、任务管理器、磁盘空间
│   └── *.dart                         #   三个仓储的测试在 data/ 根部
├── features/                          # 页面与控制器测试，目录与 features/ 同名对应
└── shared/                            # 共享组件测试（toast、进度滑杆、选源弹层、选集网格边界/字号/窄屏/长名称）；playback_loading_controller_test.dart 覆盖会话隔离/自动释放；playback_loading_view_test.dart 覆盖局部刷新/布局稳定/大字体/退出清理
```

`test/data/download/download_providers_test.dart` 验证来源未就绪时仍能加载本地任务，以及 MacCMS 插入预告片或移除原集时的换签与离线查找。

`test/data/download/download_resume_test.dart` 覆盖换签后重启、连续过期、错误页拦截、已验清单回退、撤销网络授权、密钥轮换和并发下载次序。

续播回归测试：`test/features/watch_history/resume_watch_test.dart` 覆盖剧集重排、名称/身份匹配、失效拒绝、历史线路保留、下载页连播列表和进度隔离、完播续集。

## 系统画中画

- `android/app/src/main/kotlin/com/jive/app/jive/PlayerPictureInPicture.kt` 处理 Android 系统能力检测、画中画比例和播放按钮，由 `MainActivity.kt` 转发退出事件。
- `ios/Runner/PlayerPictureInPicture.swift` 使用 AVKit 接管当前播放器图层，在退出、超时或失败时复原图层。由 `AppDelegate.swift` 注册。
- `test/features/player/player_page_test.dart` 覆盖小窗会话复用、跨页还原、关闭、替换播放、画中画会话冲突、缓冲中暂停和页面可见性。

## iOS 后台下载 P0

- `ios/Runner/BackgroundDownloads.swift` 通过后台 URLSession 分批传输、估算在途资源余量、接收临时文件、持久化本轮计划与回执，恢复期间可按任务和版本撤销。AppDelegate 转交后台会话回调。
- `lib/data/download/ios_download.dart` 管理构建开关、平台通道与暂存文件读取。该文件中的客户端只读取本地文件。
- `lib/data/download/ios_transfer.dart` 是 DownloadTaskManager 的一部分，负责重连、定向取消、提交缺片、核对共享缓存、校验暂存文件和空间不足时暂停导入。
- `test/data/download/ios_download_test.dart` 覆盖交接、离线对账、恢复异常、配额重试、主动暂停与版本隔离。范围与开放条件见 [iOS 后台下载需求](../flows/IOS_BACKGROUND_DOWNLOAD_REQUIREMENTS.md)。

## iOS 后台下载 P1

- `lib/data/download/ios_download_presentation.dart` 从任务队列汇总同一时段的下载，恢复批次、同步进度并接收通知点击。`detail_page.dart` 在新增下载后请求通知权限，`app.dart` 负责生命周期和下载管理路由。
- `ios/Runner/DownloadPresentation.swift` 保存批次和待发汇总、重试通知授权与投递、记录实时活动的启动与结束。`AppDelegate.swift` 注册通道及通知代理。
- `ios/Runner/PrivacyInfo.xcprivacy` 是 Runner 的应用级隐私清单，声明应用偏好、磁盘空间与应用容器文件时间戳的使用原因。
- `ios/DownloadActivity/DownloadAttributes.swift` 定义主应用和 WidgetKit 扩展共用的匿名进度数据。`DownloadWidget.swift` 显示锁屏与灵动岛视图，`Info.plist` 声明扩展类型。
- `test/data/download/ios_download_presentation_test.dart` 覆盖汇总、校验、暂停、重启、旧缓存失效和平台通道。

## Android 后台下载

- `android/app/src/main/kotlin/com/jive/app/jive/DownloadHost.kt` 管理系统任务、原有 Flutter 引擎与 `jive/downloads` 通道。`MainActivity.kt` 处理通知入口，使用应用上下文注册磁盘查询。
- 同目录 `DownloadService.kt` 包含 Android 14 起的 DownloadJob、低版本前台服务和暂停广播接收器。`DownloadProgress.kt` 组装汇总通知，使用 `res/layout/download_progress.xml` 与 `res/drawable/ic_download.xml`。
- `android/app/src/test/kotlin/com/jive/app/jive/DownloadServiceStartsTest.kt` 验证旧版服务在快速取消、迟到启动和新旧批次交错时的前台通知与停服顺序。
- `test/data/download/android_download_test.dart` 覆盖队列与通知同步、后台中断和拒绝调度。`download_task_manager_test.dart` 覆盖批量保存、去重、网络门控与单集失败隔离。

## Android 视频输出兼容

- `android/app/src/main/kotlin/com/jive/app/jive/PlaybackCompatibilityPolicy.kt`：精确设备/API 匹配和 automatic/compatible/standard 策略。
- `android/app/src/main/kotlin/com/jive/app/jive/PlaybackCompatibility.kt`：原生偏好、当前启动模式、一次性续播快照、保存与重启通道。
- `android/app/src/main/kotlin/com/jive/app/jive/PlaybackRestartActivity.kt`：私有独立进程的应用重启入口，确保引擎渲染后端重新初始化。
- `third_party/video_player_android/`：固定 2.9.5 的 Android 实现；改动清单见 `JIVE_PATCH.md`。新增 `LegacySurfaceProducer.java` 使用公开 SurfaceTexture 接口；`SurfaceCompatibilityFailure.java` 识别可供用户尝试兼容路径的海思初始化失败。

公开页集成验收入口：`integration_test/pgyer_public_download_test.dart` 验证可见页面下载交接、完整 APK 和包校验，不确认安装。仅通过 `bash tool/run_public_page_acceptance.sh` 在专用模拟器运行；Flutter 集成测试结束会卸载 App，不可直接用于私人手机。

### 首页首屏恢复回归

- `test/data/vod_source/home_vod_browse_repository_test.dart`：快照有效期、身份检查、空刷新保留分页及限流冷却。
- `test/features/home/home_source_recovery_test.dart`：候选资格、并发与超时、取消排队、共享订阅、迟到响应与补页快照。
- `test/features/home/home_source_recovery_widget_test.dart`：全屏遮罩、系统返回、离线/前后台切换、过滤变更、临时来源和手选保护。

### 首页发现新增回归

- `test/fixtures/home_discovery_fixture.dart`：原子 bundle 测试样本。
- `test/domain/home_discovery_test.dart`：nullable、结构校验、来源去重与本地失效。
- `test/data/catalog/home_discovery_repository_test.dart`：缓存优先、ETag/304、24h 验证、单飞与失败保留。
- `test/features/home/discovery_feed_controller_test.dart`：独立分类与本地定时过期通知。
- `test/data/content/discovery_video_matcher_test.dart`：缺失身份下唯一标题、常见来源类型、年份消歧、季度冲突与多候选回归。
- `test/features/home/discovery_item_opener_test.dart`：缺失年份/季号的真实点击链路、季度冲突、无搜索来源与切源取消。
- `test/features/home/home_discovery_body_test.dart`：首页集成、手机和 iPad 沉浸封面、iPad 窄窗回退与吸顶；无搜索来源浏览、缺图双列布局、侧栏让位与大字体重排。
- `test/features/home/home_hot_banners_test.dart`：0/1 条、自动/手动切换、减少动态效果、后台/视口/路由暂停。

## 首页独立轮播增量（2026-11-17）

`home_discovery.dart` 解析可选bannerFeed和独立TMDB季度身份；discovery_feed_controller维护统计期的陈旧/过期定时；
HomeHotBanners展示原生横图、来源日期和陈旧提示；旧DTO和豆瓣浏览仍兼容。实际切榜及8条启用由后端审核输入控制。
