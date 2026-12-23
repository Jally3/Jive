# Jive

Flutter Android/iOS 视频点播 MVP。列表、搜索和详情直连配置的 VOD API，策展榜单读取 Jive Catalog 后端；首页始终保留一个 Flutter 官方演示视频，确保核心播放链路可以独立验收。

## 已实现

- 夜幕影院深色主题、首页双列视频卡片和底部三栏导航
- 首页分类入口、下拉刷新和去重分页加载
- **TMDB 策展榜单**：首页“默认 / 最新 / 最热 / 高分”；“默认”使用当前 VOD 源排序，其余榜单在当前源严格匹配后展示，未命中自动补位
- VOD 分类、搜索、详情与 `vod_play_url` 剧集解析
- 提交关键词后搜索和旧请求隔离，统一加载、空数据、错误及重试状态
- 详情页简介、状态、更新时间、剧集选择；MacCMS 复用详情中的播放线路，失效或手动重试时刷新地址
- HLS/MP4 播放、暂停、进度拖动、全屏、横竖屏和失效地址重试
- [小窗播放](doc/player/PLAYER_WINDOWS.md) 支持在播放器顶栏选择应用内小窗或系统画中画。应用内可拖动、暂停、继续、还原和关闭，跨应用播放需系统支持并允许画中画。
- **播放失败自动换源**：前台在线播放明确失败后，最多同时查询 3 个备用来源，失败后继续补查。确认同片同集后逐个试播，尝试回退 5 秒续播，直到成功、可用来源耗尽或整轮达到 20 秒。可随时停止或手动选源，离线播放不触发。
- macOS 播放器快捷键：空格暂停或继续，← 后退 15 秒，短按 → 前进 15 秒。播放时按住 → 0.4 秒临时切到 2 倍速，松开恢复原倍速，不额外跳转。
- 播放器沉浸顶栏显示时间、网络类型和电量/充电状态，支持安全区和窄屏双行布局；状态变化通过 Riverpod 局部刷新
- 起播等待显示获取播放信息、准备视频、加载画面阶段；续播、跳片头、地址刷新和异常重连显示对应提示
- **Android 后台下载**：支持的 HLS 剧集可整批加入下载。系统允许时，切换应用或锁屏后继续下载，通知栏可查看进度、全部暂停或进入下载管理。默认仅 Wi-Fi 和有线网络，系统中断后回到应用时按网络策略续传。
- **iOS 后台下载（验证中）** 支持在 Wi-Fi 或有线网络下将已准备好的 HTTPS 分片交给系统。蜂窝和不兼容来源仍需保持前台。Debug、Profile 默认启用，Release 默认使用前台下载。详见 [iOS P0 验证范围](doc/flows/IOS_BACKGROUND_DOWNLOAD_REQUIREMENTS.md)。
- 本地保存最近观看、当前剧集和播放进度，支持继续播放
- 封面图片缓存和两分钟详情请求缓存（最多 32 条、估算 8 MiB，LRU 与到期自动淘汰）
- 第三方接口不可用时自动回退到官方演示视频
- **多 VOD 源架构**　`VodSourceRegistry` 管理来源，`VodSourceAdapter` 处理不同接口的请求和响应。
- **全局内容源切换**：首页标题区可切换全局浏览源，切换后首页分类与列表重建。全局浏览源也是普通搜索的默认回退
- **来源选择与管理**　首页选源面板优先显示当前来源，其余已开启来源按可用状态分组。在面板顶部点「管理来源」，或从「我的 → 播放源」进入管理页，可导入、启用、检测来源，编辑备注和调整组内置顶。搜索页选源仅作用于当前查询，详情页和播放器共用按影片匹配的来源面板。
- **全来源搜索**　提交关键词后，同时查询最多两个已启用且支持搜索的来源，直到查完全部来源。「综合」和「按来源」共享查询结果并逐步展示。首次查询失败的来源可在「更多」中重试。
- **上次观看来源优先**：主动播放或手动换源并连续在线播放约 5 秒后，本机记住该来源。下次普通搜索优先查询它，「按来源」将其列在首位，「综合」将它的同片版本优先展示。
- **详情页局部切源**：默认只请求当前源，点击"检测其他来源"才探测最多 3 个备用源；跨源候选确认后原子切换，保留当前选集
- **资源身份**：`Video` 带 `sourceId`/`sourceVideoId`，`globalId = sourceId:sourceVideoId`；收藏、历史和播放器重试均按源绑定，不同源的相同 `vod_id` 互不冲突
- **多播放线路**：`PlaybackLine` 解析模型保留多条线路，不丢弃后续有效线路

## 运行

项目使用 FVM 锁定 Flutter 3.41.3。首次拉取或 `.fvmrc` 变更后先执行
`fvm use`，后续统一通过 FVM 调用 Flutter，避免本机默认 SDK 污染生成配置。

```bash
fvm use
fvm flutter pub get
./tool/check_flutter_sdk.sh
fvm flutter run
```

Android 调试包输出：`build/app/outputs/flutter-apk/app-debug.apk`。

VS Code 已通过 `.vscode/settings.json` 指向 `.fvm/flutter_sdk`。Android Studio /
IntelliJ 也应将 Flutter SDK 设为项目下的 `.fvm/flutter_sdk`，不要指向
`~/fvm/default` 或具体的全局版本目录。

### 打包无签名 iOS IPA

在已配置 Xcode 和 FVM 的 macOS 上运行 `./tool/build_unsigned_ipa.sh`。
输出文件为 `build/ios/ipa/Jive-unsigned.ipa`，需另行签名后才能安装到真机。

### 生成 TMDB 在线榜单

App 不直连 TMDB，也不包含 TMDB Token。定时任务使用本地生成器产出 `manifest.json` 和三份 Feed JSON：

```bash
fvm dart run tool/generate_tmdb_catalog.dart \
  --output assets/tmdb/v1 \
  --pages 10
```

本地测试可把 TMDB Read Access Token 单独写入项目根目录的 `.tmdb-token`（已由 `.gitignore` 排除）。定时任务使用 `TMDB_READ_ACCESS_TOKEN` 环境变量。需要代理时，可通过 `--proxy` 参数或 `HTTPS_PROXY` 环境变量指定。

正式版从榜单服务获取数据，按 Feed 缓存响应、ETag 和最近验证时间。首次安装或远端不可用时，客户端回退到 `assets/tmdb/v1/` 中的打包快照。

## VOD 源配置

### 构建配置

从 [配置示例](assets/vod/example.json) 复制一份到 `assets/vod/local.json`，填入获授权的 HTTPS 目录地址 `catalogUrl`，根据需要设置解析、图片、插件迁移和来源策略。删除不适用的示例字段。更换工作树或在 CI 打包时，需在构建前单独提供此文件。缺少文件时不请求在线目录。

`local.json` 已由 Git 忽略，但会随应用打包。此目录仅存放构建所需的公开客户端参数，切勿放入密钥、令牌或其他私密文件。更新已有应用时应保留原有的 `legacyId` 和来源 ID，确保历史记录和收藏仍能匹配。

### JSON 示例

以下名称、ID 和地址均为占位示例，`example.invalid` 不提供实际服务。使用前请替换为已获授权的 HTTPS 接口，并选择与接口匹配的适配器。请勿在公开文档中填写真实来源或访问凭据。

```json
{
  "sources": [
    {
      "id": "demo_source",
      "name": "示例来源",
      "baseUri": "https://example.invalid/api/vod",
      "adapterType": "mac_cms_v10",
      "search": true,
      "enabled": true,
      "priority": 1,
      "notification": "仅用于演示配置格式"
    }
  ]
}
```

| 字段 | 说明 |
| --- | --- |
| `id`、`name` | 唯一且稳定的来源标识和界面显示名称。收藏、历史及播放记录依赖来源标识。 |
| `baseUri`、`adapterType` | HTTPS 接口地址和对应的适配器类型。示例使用通用的 Mac CMS V10 接口格式。 |
| `search`、`enabled` | 是否参与搜索、是否默认启用。用户在本机设置的开关优先。 |
| `priority` | 在线目录按数值从小到大排序，相同时按 `id` 排序。 |
| `notification` | 可选的来源提示文字。 |

### 在线配置

启动时优先使用有效缓存，后台刷新成功后，下次启动再应用新配置。没有有效缓存时，应用会等待在线配置。单条格式错误不影响其他有效来源。请求失败或配置为空时保留原缓存。

在线目录保留 `enabled: false` 的条目，供用户在管理页开启。脚本插件还需配置 HTTPS 地址 `pluginConfigUri`。部分适配器不支持下载。

构建时无需提供 `config/vod_sources.json`。如果启动时没有可用来源，可以重试、导入本地配置，或点「查看离线下载」播放已完成的下载。

### 本地导入

在「来源管理 → 导入 JSON」选择同格式文件（最大 1 MB）。预览只读取文件，不访问来源。确认后立即追加，不切换当前来源，保存后不再依赖原文件。

- 仅导入已启用且本地支持的 HTTPS 来源，不加载远程脚本插件。
- 默认来源不可覆盖。文件内重复的 ID 会被跳过。与已有本地来源同 ID、同适配器时，地址相同则跳过，地址不同须逐条确认后才更新地址。
- 移除本地来源不会删除观看记录、备注或下载。

> 第三方 VOD 内容和播放源在正式发布前必须完成授权与平台合规确认。

## 文档

产品、设计与方案文档见 [`doc/README.md`](doc/README.md)。架构见 [`ARCHITECTURE.md`](ARCHITECTURE.md)。
