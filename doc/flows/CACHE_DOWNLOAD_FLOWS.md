# 缓存体系与下载任务生命周期

状态：持续生效（基于 v1.1.0+5）
相关文档：[PLAYBACK_PIPELINE.md](PLAYBACK_PIPELINE.md)、[../archive/cache/CACHE_MANAGEMENT_PLAN.md](../archive/cache/CACHE_MANAGEMENT_PLAN.md)（权威总纲）、[../archive/cache/DOWNLOAD_REQUIREMENTS_AND_TEST_PLAN.md](../archive/cache/DOWNLOAD_REQUIREMENTS_AND_TEST_PLAN.md)

## 1. 体系关系：边下边播与离线下载共用一套磁盘缓存

```text
                    ┌────────────────────────────┐
 在线播放链路 ──────►│  ResourceFetcher（边播边写） │
 (PLAYBACK_PIPELINE) │                            │
                    │   CacheManager 配额/引用/租约 │
                    │   CacheIndex  磁盘索引       │
                    │   CacheTtlPolicy 过期清理    │────► <AppSupport>/jive_cache/
                    │                            │        index.json
 离线下载链路 ──────►│  DownloadTaskManager        │        entries/<hash>/
 (显式下载)          │  (构建在缓存之上，逐资源     │          state.json
                    │   下载 + finalizeEntry 验收) │          resources/ (ts/m4s/mp4/key…)
                    └────────────────────────────┘          source_manifest.m3u8
                                                            proxy_manifest.m3u8
 播放器 ◄── LocalProxyServer(127.0.0.1) ◄── CacheRef 读缓存 / 回源     timeline.json
                                                        download_tasks.json
```

- 同一部剧「边下边播到一半」的缓存，可以被显式下载任务续用，反之亦然；入口都是同一个 `CacheManager`（`cache_manager.dart`）。
- 播放缓存根目录为 `getApplicationSupportDirectory()/jive_cache`（从临时目录迁移过，避开 Android 临时缓存配额清理）。

## 2. 缓存体系（lib/data/cache/）

### 2.1 配额

```text
安全余量 safety = 总容量 × 5%（钳制在 2GB–10GB）        # cache_manager.dart
播放缓存配额   = 磁盘可用空间 + 当前已占用 − safety
```

- 磁盘信息经 `DiskSpaceProvider`；平台通道 `jive/cache`（`platform_disk_space.dart`）提供 totalCapacity/available/platformCacheLimit。
- 写入需 `WriteLease`（写租约，不足时触发扩容判断/清理）；并发访问经 `single_flight.dart` 合并。
- `initialize`：先恢复下载保护并核对磁盘文件，再清扫孤儿目录、执行 `evictExpired`、刷新配额及索引。
- 启动时比对正式文件与已记录的字节数，密钥还须满足长度要求。已知截短的文件无法恢复为完整分片；删除失败时保留损坏标记和实际占用。合法 `.part` 续传文件继续保留。反向清扫仅为提交时已改名、尚未写入记录的正式文件补建记录。

### 2.2 磁盘布局（cache_index.dart）

| 内容 | 说明 |
| --- | --- |
| `index.json` | 总索引（条目元信息） |
| `entries/<hash>/state.json` | 单条目状态 |
| `entries/<hash>/resources/` | 分片资源，资源 ID 为 `sha256:…`，扩展名白名单（ts/m4s/mp4/key/…） |
| `entries/<hash>/source_manifest.m3u8` | 源清单（原始） |
| `entries/<hash>/download_origins.json` | 换签后按原资源 ID 保存的最新地址，随版本一起清理 |
| `entries/<hash>/proxy_manifest.m3u8` | 代理改写后清单（重放会话用） |
| `entries/<hash>/timeline.json` | 广告过滤前后时间轴映射 |
| `download_tasks.json` | 下载任务持久化 |

条目由 `ContentKeyBuilder` 生成的内容标识和清单版本共同确定。可兼容的地址换签沿用原版本，详见下方的暂停与续传说明。

来源可能复用影片或剧集标识。离线查找、下载绑定和启动对账还要核对记录中的片名和完整集名，旧记录缺少相应字段时保留兼容性。版本键相同但名称冲突时，在线播放回退直连，下载停止并提示重新确认，已有缓存不被新请求改写。上下集共用同一编号时，新的播放选择把规范化的分段名称加入剧集标识。

### 2.3 TTL 自动清理（cache_ttl_policy.dart）

| 选项 | 行为 |
| --- | --- |
| never | 不自动清理 |
| onExit | 退出播放器时立即删本条目（兜底 1 天，覆盖进程被杀/中途切集） |
| hours1 / hours5 / days1 / days3 / days7 | 按最后访问时间过期清扫 |

存储 key `cache_ttl_option`（含旧值迁移）。管理页（CacheManagementPage）可看统计、单删条目（播放中的条目拒绝删除并 toast）、清空全部播放缓存。

## 3. 下载任务生命周期（download_task_manager.dart）

### 3.1 状态机

```text
            enqueue(身份稳定，HLS 或入队后再探测的未知格式)
                │
                ▼
             queued ──► downloading ──► completed(经 finalizeEntry 验收
                │            │ ▲           offlinePlayable)
                │            │ │            │
                │            ▼ │            ▼
                │          paused ◄──── 对账不一致(cacheWriteFailed)
                │            │
                ├────────────┼──────► failed(带失败原因)
                │            └──────► cancelled
                ▼
  启动恢复：读 download_tasks.json，与缓存索引对账
    ├─ 身份冲突 ────► failed + invalidSelection，重新确认前禁用旧地址
    ├─ 已完成且完整 ► 保持 completed
    ├─ 已完成但缺片 ► paused + cacheWriteFailed
    └─ 其他任务 ────► 按实际进度、暂停意图和网络策略恢复
```

- 管线：解析 → HlsParser + AdFilter（与在线播放同一套，广告分片不下载）→ 逐资源下载 → `finalizeEntry` 验收完整性。
- 下载管理页按来源和影片 ID 分组。片名明确标季时，按保留季号和版本的规范化片名分组，展开、长按选中和整组删除均限于当前组在筛选结果中的任务。无季号的普通改名沿用原分组。下载中的组自动展开，可手动折叠。
- Android 和已启用后台下载的 iOS 在 `enqueueBatchWithResult` 中逐集校验身份，缺少稳定标识或与旧任务冲突的剧集单独拒绝。其余新任务一次性写入成功后，详情页反馈新增、已有和无法加入的数量。已有任务保持当前状态，写入失败不提示成功。前台逐集下载也会跳过冲突项并继续处理后续选集。
- 失败原因枚举（`DownloadFailureReason`）涵盖：选区无效、配额不足、网络不可用/蜂窝受限、完整性校验失败、缓存写入失败等，映射到任务卡上的中文文案。

### 3.2 网络策略（download_network_policy.dart）

```text
download_allow_cellular（默认 false，仅 Wi-Fi）
    ├─ Wi-Fi / 有线 ────────► allowed，正常下载
    ├─ 蜂窝 + 未允许开关 ───► cellularBlocked（任务显示受限，可手动开启开关）
    └─ 无网络 ──────────────► unavailable
```

### 3.3 暂停与续传

- 离开下载管理页或短暂失焦（`inactive`）时继续下载。Android 创建系统任务后，锁屏或切后台仍可继续下载和调度下一集。系统拒绝或中断调度时，后台暂停，回到前台后按网络策略恢复。手动暂停的任务保持暂停。
- [iOS P0](IOS_BACKGROUND_DOWNLOAD_REQUIREMENTS.md) 在 Debug、Profile 默认启用。已交给系统的 HTTPS 媒体分片独立于页面生命周期传输。原生暂存文件和回执，Dart 重新关联并经同一 `ResourceFetcher` 验收后才写缓存。未交给系统的任务进入后台时暂停，返回前台按网络策略恢复。发布版默认仍为前台下载。
- iOS 原生恢复暂时失败时，已完成内容仍可在本地打开；需要核对的任务等回前台或手动重试后再关联。托管期间会核对播放侧写入的同版本分片。导入时释放暂存文件后重新计算配额，复制空间不足时停止原生传输，保留原计划和未导入的分片供手动重试。
- Android 对未知地址在进入队列并获得网络许可后再探测。下载期间只保留一个 Flutter 下载管理器。通知按集等权汇总进度，完成校验前最高显示 99%。详见[后台下载实施和验证](BACKGROUND_DOWNLOAD_REQUIREMENTS.md)。
- 撤销网络授权时立即取消受限任务的请求，换签也遵循相同的准入条件。等待网络或前台自动恢复的任务可手动继续，也可通过单集暂停、选中暂停或「全部暂停」阻止自动恢复。批量继续先记录各集的暂停状态；等待原生恢复或蜂窝确认期间，后续手动暂停的剧集会从该次恢复操作中排除。
- 恢复时校验本地清单，优先使用已保存的新签名并跳过已完成的资源。地址记录损坏或与原资源不匹配时回退到原始清单。地址失效时自动刷新一次，成功提交新资源且已完成数量超过上次刷新时的数量，才会允许下一次自动刷新。
- 刷新地址时核对来源、影片 ID、已保存的片名和线路，按唯一完整集名区分分段，保留原任务的内容键。列表重排后不能用顺序编号替代原集，目标缺失或有歧义时停止，并持久化 `requiresSelection`。重新确认成功前，重启或重试均不得使用旧地址。仅在没有身份冲突、未取得新地址且清单服务临时不可用时，才允许按已验版本限次补缺，涉及密钥时仍需检查一致性。
- 刷新后，仅当剧集身份一致、地址只变更已知时效参数、资源能一一对应且替换资源 ID 后的代理清单完全相同时，才沿用原缓存目录和资源 ID。与任务片名或集名冲突的旧清单不能参与换签。
- 版本变化时先保存新版本引用。删除任务或回收旧版本时，只处理与本集相符且没有其他任务引用的版本。即使旧索引指向另一季正在播放的文件，也可以删除冲突任务，原文件在播放结束后仍保留。
- AES-128 下载先校验密钥，再并发下载分片。换签时比对已缓存密钥与新密钥的实际内容。密钥变化时切换到新版本下载，若清单版本完全相同且密钥不同则停止并报密钥异常，防止混用。密钥和加密分片均拒绝明确的 HTML、JSON 错误响应。
- 已下载字节数只统计校验并提交的资源。在途数据用于计算速度，中断时未完成的分片会重新请求。

## 4. 离线进度与播放

- 离线集进度：`offline_episode_progress_v1`，上限 100 条（`offline_progress_repository.dart`），与在线历史分开存。新记录的 `v2:` 键包含来源、影片 ID、线路、剧集 ID、规范化片名与完整集名。即使四个 ID 都被复用，另一季或预告片的进度也会分别保存、读取和删除。
- 旧版四项 ID 键没有片名和集名。缺少新键时，只有记录时间不早于任务最近更新时间才回退读取；删除任务时也按此条件清理旧键。重新下载或重试后，过早的旧进度不参与续播。
- 离线续播：`resume_watch.dart` 优先找完整离线缓存，`offlineOnly` 模式下缓存不完整直接报「请重新下载」（见 PLAYBACK_PIPELINE 第 2 节）。
- 点下载管理里「已完成」任务 → `PlayerPage(offlineOnly: true)`。连播列表只包含同来源、同片名、同线路的完成任务。显示或写入离线进度时，在线历史还要与下载的影片和剧集相符。兼容模式重启时保留分段标识，离线还需匹配原任务 ID。

## 5. 改版观察（供规划参考）

1. **下载准入仅限 HLS**：已知 MP4 不支持下载。未知地址在网络准入后探测，最终只下载 HLS 点播。
2. **配额无用户可见设置**：2–10GB 自动钳制，用户既看不到当前配额，也不能手动调；管理页只有「用量摘要」。
3. **paused + cacheWriteFailed 的对账恢复**依赖启动时对账，播放中途写缓存失败的条目要等下次启动才修正状态。
4. **下载与播放缓存共享配额**：显式下载受保护，TTL 清理跳过这些条目。空间不足时，需要用户主动删除下载释放空间。
5. **蜂窝受限**的任务可在下载管理页单独确认本次允许，也可选择以后允许。单次许可不跨进程保存。
