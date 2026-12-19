# Jive

Flutter Android/iOS 视频点播 MVP。列表、搜索和详情直连配置的 VOD API，策展榜单读取 Jive Catalog 后端；首页始终保留一个 Flutter 官方演示视频，确保核心播放链路可以独立验收。

## 已实现

- 夜幕影院深色主题、首页双列视频卡片和底部三栏导航
- 首页分类入口、下拉刷新和去重分页加载
- **TMDB 策展榜单**：首页“默认 / 最新 / 最热 / 高分”；“默认”使用当前 VOD 源排序，其余榜单在当前源严格匹配后展示，未命中自动补位
- VOD 分类、搜索、详情与 `vod_play_url` 剧集解析
- 搜索防抖和旧请求隔离，统一加载、空数据、错误及重试状态
- 详情页简介、状态、更新时间、剧集选择；MacCMS 复用详情中的播放线路，失效或手动重试时刷新地址
- HLS/MP4 播放、暂停、进度拖动、全屏、横竖屏和失效地址重试
- macOS 播放器快捷键：空格暂停或继续，← 后退 15 秒，短按 → 前进 15 秒。播放时按住 → 0.4 秒临时切到 2 倍速，松开恢复原倍速，不额外跳转。
- 播放器沉浸顶栏显示时间、网络类型和电量/充电状态，支持安全区和窄屏双行布局；状态变化通过 Riverpod 局部刷新
- 起播等待显示获取播放信息、准备视频、加载画面阶段；续播、跳片头、地址刷新和异常重连显示对应提示
- 本地保存最近观看、当前剧集和播放进度，支持继续播放
- 封面图片缓存和两分钟详情请求缓存（最多 32 条、估算 8 MiB，LRU 与到期自动淘汰）
- 第三方接口不可用时自动回退到官方演示视频
- **多 VOD 源架构**：`VodSourceRegistry` + `VodSourceAdapter`（Mac CMS V10、AGE JSON、Syncnext 插件）按源发起请求，源列表优先使用本地成功缓存启动，后台刷新缓存供下次启动使用
- **全局内容源切换**：首页标题区可切换全局浏览源，切换后首页分类与列表重建，新搜索默认使用新源
- **来源个性化**：首页选择来源时可在每行直接置顶和编辑备注。管理模式支持置底、显示名、内容标签与健康检测。个性化设置保存在本机，搜索和详情的来源列表同步排序及别名。
- **搜索页局部切源**：「综合」默认查当前源和最多 3 个备用源。「按来源」查询排序后的前 10 个可搜索源。零结果保留 Tab，首次查询失败的来源可在「更多」中重试。暴风资源关键词搜索最多查 3 页，每页 10 条，并按完整标题关键词筛选。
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

> 仅加载已启用且 host 有效的 HTTPS 源；HTTP 源会被过滤，不进入来源列表。

> 第三方 VOD 内容和播放源在正式发布前必须完成授权与平台合规确认。

## 文档

产品、设计与方案文档见 [`doc/README.md`](doc/README.md)。架构见 [`ARCHITECTURE.md`](ARCHITECTURE.md)。
