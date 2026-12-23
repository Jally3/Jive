# Jive

Flutter Android/iOS 视频点播 MVP。无需后端：列表、搜索和详情直连需求文档中的 VOD API；首页始终保留一个 Flutter 官方演示视频，确保核心播放链路可以独立验收。

## 已实现

- 夜幕影院深色主题、首页双列视频卡片和底部四栏导航
- 首页分类入口、下拉刷新和去重分页加载
- VOD 分类、搜索、详情与 `vod_play_url` 剧集解析
- 搜索防抖和旧请求隔离，统一加载、空数据、错误及重试状态
- 详情页简介、状态、更新时间、剧集选择和播放前地址刷新
- HLS/MP4 播放、暂停、进度拖动、全屏、横竖屏和失效地址重试
- 本地保存最近观看、当前剧集和播放进度，支持继续播放
- 封面图片缓存和两分钟详情请求缓存
- 第三方接口不可用时自动回退到官方演示视频
- **多 VOD 源架构**：`VodSourceRegistry` + `VodSourceAdapter`按源发起请求，优先使用在线目录，失败后回退缓存和本地文件
- **全局内容源切换**：首页标题区可切换全局浏览源，切换后首页分类与列表重建，新搜索默认使用新源
- **搜索页局部切源**：1 个当前源 + 最多 3 个备用源自动探测，来源标签展示准确数量/估算数量/失败状态，"更多"按需请求
- **详情页局部切源**：默认只请求当前源，点击"检测其他来源"才探测最多 3 个备用源；跨源候选确认后原子切换，保留当前选集
- **资源身份**：`Video` 带 `sourceId`/`sourceVideoId`，`globalId = sourceId:sourceVideoId`；收藏、历史和播放器重试均按源绑定，不同源的相同 `vod_id` 互不冲突
- **多播放线路**：`PlaybackLine` 解析模型保留多条线路，不丢弃后续有效线路

## 运行

```bash
flutter pub get
flutter run
```

Android 调试包输出：`build/app/outputs/flutter-apk/app-debug.apk`。

## VOD 源配置

### 构建配置

从 [配置示例](assets/vod/example.json) 复制一份到 `assets/vod/local.json`，填入获授权的 HTTPS 目录地址 `catalogUrl`，根据需要设置解析、图片、插件迁移和来源策略。删除不适用的示例字段。更换工作树或在 CI 打包时，需在构建前单独提供此文件。缺少文件时不请求在线目录。

`local.json` 已由 Git 忽略，但会随应用打包。此目录仅存放构建所需的公开客户端参数，切勿放入密钥、令牌或其他私密文件。更新已有应用时应保留原有的 `legacyId` 和来源 ID，确保历史记录和收藏仍能匹配。

TV 构建还需准备已忽略的 `config/vod_sources.json` 作为离线回退。仅使用在线目录时可填入 `{"sources":[]}`。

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

每个来源需使用 HTTPS。脚本插件还需配置 HTTPS 地址 `pluginConfigUri`，脚本不可达时该来源会加载失败。

> 第三方 VOD 内容和播放源在正式发布前必须完成授权与平台合规确认。

## 文档

产品、设计与方案文档见 [`doc/README.md`](doc/README.md)。架构见 [`ARCHITECTURE.md`](ARCHITECTURE.md)。
