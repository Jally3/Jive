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
- **多 VOD 源架构**：`VodSourceRegistry` + `VodSourceAdapter`（Mac CMS V10、AGE JSON、Syncnext 插件）按源发起请求，源列表优先使用本地成功缓存启动，后台刷新缓存供下次启动使用
- **全局内容源切换**：首页标题区可切换全局浏览源，切换后首页分类与列表重建。全局浏览源也是普通搜索的默认回退
- **来源选择与管理**　按 2026-11-22 晚间内地直连复测分为 14 个内地可用、13 个网络受限和 9 个部分可用来源。首页选源将当前来源放在列表首行，其余已开启来源按可用状态分组。点面板顶部「管理来源」可展开分组、开启或探测来源，也可从「我的 → 播放源」进入管理页。网络受限和部分可用来源默认关闭，管理页可手动开启、导入本地来源、检测已开启来源，以及编辑备注和调整组内置顶。搜索页选源作用于当前查询，详情和播放器共用按影片匹配的来源面板。
- **全来源搜索**：点击搜索按钮或按键盘「搜索」后，双并发查询全部已启用且支持搜索的来源。「综合」和「按来源」共享查询，逐步显示结果。零结果保留 Tab，首次查询失败的来源可在「更多」中重试。暴风资源关键词搜索最多查 3 页，每页 10 条，并按完整标题关键词筛选。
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
  --pages 10 \
  --proxy http://127.0.0.1:1087
```

本地测试可把 TMDB Read Access Token 单独写入项目根目录 `.tmdb-token`（已被 `.gitignore` 排除）；定时任务则使用 `TMDB_READ_ACCESS_TOKEN` 环境变量。
不需要代理时可省略 `--proxy`，也可使用 `HTTPS_PROXY` 环境变量。

正式版直接请求 `https://hey-rickytse.com/api/tmdb/v1/catalog?feed=...`，按 Feed 保存响应、ETag 与最近验证时间；首次安装或远端不可用时回退 `assets/tmdb/v1/` 中的打包快照。客户端不包含 TMDB Token，Token 只能放在后端 Secret 中。

## VOD 源配置

应用启动时优先使用本地有效 VOD 源配置，后台请求在线 JSON 更新缓存；新配置在下次启动生效，本次会话使用稳定快照。无有效缓存时才等待在线配置。`config/vod_sources.json` 不再声明为 Flutter asset，因此干净 checkout、CI 或新工作树即使没有该文件也可以正常构建。在线配置和缓存都不可用时，启动页会显示“没有可用的来源”，用户可检查网络后重试（重新请求配置），或点击“查看离线下载”进入下载管理并播放已完成的下载。下载任务加载不依赖在线来源服务。

**本地追加**：在「来源管理 → 导入 JSON」选择同格式文件（最多 1 MB）。预览只读取文件，不访问来源；确认后立即追加，不切换当前来源。可连续导入多个文件，保存后不再依赖原文件。默认来源仍按原策略刷新，远端不可用时可使用已导入来源；首次启动无可用来源时也能从错误页导入。

同 ID 的默认来源不可覆盖（以后远端新增同 ID 也以默认来源为准）。同 ID 的本地来源若地址相同则跳过，地址不同须逐条勾选，仅更新地址。管理列表中带「本地导入」的来源可从更多菜单单独移除，不删除记录、备注或下载。本地文件支持 HTTPS 的 `mac_cms_v10`、`age_v2`、`olevod_v1`；不会从用户导入的文件加载远程 JS 插件。

在线配置使用以下字段格式：

```json
{
  "sources": [
    {
      "id": "storm",
      "name": "暴风资源",
      "baseUri": "https://bfzyapi.com/api.php/provide/vod",
      "adapterType": "mac_cms_v10",
      "search": true,
      "enabled": true,
      "priority": 1
    },
    {
      "id": "age",
      "name": "新 AGE",
      "baseUri": "https://ageapi.omwjhz.com:18888",
      "adapterType": "age_v2",
      "search": true,
      "enabled": true,
      "priority": 31,
      "notification": "AGE 动漫；部分网络可能拦截 18888 端口"
    },
    {
      "id": "dbku",
      "name": "独播库",
      "baseUri": "https://www.dbku.tv",
      "adapterType": "syncnext_plugin",
      "pluginConfigUri": "https://raw.githubusercontent.com/qoli/syncnextPlugin/main/plugin_dbku/config.json",
      "search": true,
      "enabled": true,
      "priority": 38,
      "notification": "dbku.tv 线上看"
    }
  ]
}
```

`age_v2` 为 AGE 动漫 JSON 源。`olevod_v1` 为欧乐 JSON 源（`_vv` 签名直链，官方阻挡中国 IP）。`syncnext_plugin` 加载官方 Syncnext 插件 `config.json` + `files`，在设备上跑 JS（`$http` / `$next`）。AGE 与插件源暂不支持下载。`Syncnext://MDD`（埋堆堆）无公开契约，不会接入。单条格式错误会被跳过，保留同批有效来源；空配置或请求失败不会覆盖成功缓存。未知 `adapterType` 会被忽略，不会让整张源列表失效。插件脚本默认从 GitHub raw 拉取，网络不可达时该源会加载失败。

> 来源目录要求有效的 HTTPS 地址。目录保留 `enabled: false` 的来源，供管理页展示。已下线的豆瓣和快播会从旧配置缓存中跳过。用户开关独立保存在本机，优先于来源默认值。检测更新健康记录，既有选择、历史和置顶不会开启来源。

> 第三方 VOD 内容和播放源在正式发布前必须完成授权与平台合规确认。

## 文档

产品、设计与方案文档见 [`doc/README.md`](doc/README.md)。架构见 [`ARCHITECTURE.md`](ARCHITECTURE.md)。
