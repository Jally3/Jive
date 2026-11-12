# APK 下载模式配置与发布部署指南

更新日期：2026-11-05。本文按当前工作区实现整理，供日后发布时查阅；示例版本和配置不表示已经上线。适用于 Android APK 更新。

后续「只输入更新文案与下载模式」的自动构建、蒲公英优先/服务器备用及后台统一管理见[后台与自动发布修订方案](APP_UPDATE_ADMIN_AND_RELEASE_DESIGN.md)；该方案尚未实现，本文仍描述当前手动发布方式。

## 1. 快速选择下载方式

App 固定读取 `https://hey-rickytse.com/data/version.json` 检查更新，通过 **`downloadMode`** 字段选择下载方式，字段名不是 `mode`。

| 目标 | `downloadMode` | 其他配置 | 新客户端行为 |
| --- | --- | --- | --- |
| 自有服务器或对象存储直链下载 | `direct`，也可省略 | `apkUrl` 为永久 HTTPS APK 地址 | App 直接下载 APK |
| 蒲公英可见页面下载 | `pgyerPage` | 固定版本 `downloadPageUrl`，省略 `_api_key` | App 内打开网页，用户点击下载后交给 App 下载 |
| 蒲公英 API 下载，无网页，兼容页面版客户端 | `pgyerPage` | 固定版本 `downloadPageUrl` 和 `_api_key` | 新客户端直接请求蒲公英 API，再下载临时 CDN 地址 |
| 显式使用蒲公英 API 下载 | `pgyerApi` | 固定版本 `downloadPageUrl` 和 `_api_key`，两者必填 | 同上，但只认识页面模式的旧客户端会拒绝该模式 |

过渡期间，蒲公英无网页下载采用 **`pgyerPage` + `_api_key`**。模式值区分大小写，未知模式会使清单解析失败。

版本清单始终由自己的服务器提供；APK 可以由自己的服务器或蒲公英提供。两种方式都复用 App 内下载进度、取消、校验与用户确认安装流程，不需要 Jive Node 后端解析下载地址。

## 2. 清单字段与更新条件

| 字段 | 用途与要求 |
| --- | --- |
| `latestVersionName` | 必填，例如 `1.1.8`；必须与最终 APK 的版本名称一致。兼容旧字段 `versionName` |
| `downloadMode` | 可选，缺省为 `direct` |
| `apkUrl` | 所有模式必填，HTTPS APK 地址；蒲公英模式中保留给旧客户端使用 |
| `downloadPageUrl` | 蒲公英模式必填；同时是失败后用户选择浏览器下载时优先打开的地址 |
| `_api_key` | 蒲公英账户 API Key，API 下载时使用；不使用 User Key。不需要 API 模式时省略，不要填空字符串或 null |
| `apkSizeBytes` | 可选，最终 APK 的正整数字节数，推荐填写 |
| `apkSha256` | 可选，最终 APK 的 64 位十六进制 SHA-256，推荐填写 |
| `updatePromptEnabled` | 是否提示更新；发布时明确设置 `true`，关闭提示时设置 `false` |
| `releaseNotes` | 更新说明字符串数组，最多展示 8 条 |
| `schemaVersion`、`platform` | 示例保留的清单描述字段；当前客户端不据此选择下载方式 |

只有远端版本名称高于已安装版本，且更新提示启用，才会提示更新。仅增加 `+buildNumber` 不会触发更新提醒。设置 `updatePromptEnabled: false` 也会使手动检查不返回这个更新。

所有下载都必须通过校验：包名与当前应用一致、APK 版本名称与清单一致、versionCode 不低于已安装版本、签名集合与当前安装包一致；有大小和哈希时还必须匹配。下载完成后等待用户点击“立即安装”，再由系统确认安装。

## 3. 发布前准备最终 APK

以下命令在 Jive 仓库根目录执行：

1. 将 `pubspec.yaml` 的版本名称设置为本次正式版本，建议同时递增构建号；使用与已安装版本相同的签名。
2. 构建最终 APK：

   ```bash
   fvm flutter build apk --release
   ```

3. 最终文件位于 `build/app/outputs/flutter-apk/app-release.apk`。计算元数据：

   ```bash
   wc -c < build/app/outputs/flutter-apk/app-release.apk
   shasum -a 256 build/app/outputs/flutter-apk/app-release.apk
   ```

此后各处上传、计算大小和哈希都使用同一个文件。重新构建后必须重新计算，不能混用两个同版本但内容不同的 APK。

## 4. 方案 A：自有服务器下载

### 4.1 准备 version.json

以 `1.1.8` 为例，最小可用清单如下：

```json
{
  "schemaVersion": 1,
  "platform": "android",
  "latestVersionName": "1.1.8",
  "downloadMode": "direct",
  "apkUrl": "https://hey-rickytse.com/downloads/jive/jive-1.1.8.apk",
  "updatePromptEnabled": true,
  "releaseNotes": [
    "优化应用更新下载"
  ]
}
```

实际发布时，加入按第 3 节计算的 `apkSizeBytes` 和 `apkSha256`。这里省略它们，以免把占位值当成真实校验数据。

自有服务器模式省略 `downloadPageUrl` 和 `_api_key`；这样用户选择“浏览器下载”时也会打开 `apkUrl`。

### 4.2 上传文件

按现有静态部署约定，服务器文件与公网 URL 对应如下：

| 服务器文件 | 公网 URL |
| --- | --- |
| `/var/www/jive-updates/version.json` | `https://hey-rickytse.com/data/version.json` |
| `/var/www/jive-updates/jive-1.1.8.apk` | `https://hey-rickytse.com/downloads/jive/jive-1.1.8.apk` |

使用日常 SSH/SCP 或部署工具，将 APK 和清单先上传服务器临时目录。服务器上按顺序操作：

1. 创建 `/var/www/jive-updates`，确保 Nginx 能读取目录和文件。
2. 安装最终 APK 为 `jive-1.1.8.apk`。保留旧版本；同名文件已存在时先比较哈希，避免用不同构建覆盖缓存中的同名包。
3. 完整 GET 下载公网 APK，核对下载文件的大小和 SHA-256。
4. 将清单安装为 `/var/www/jive-updates/version.json.next`，再在同目录重命名为 `version.json`，原子发布。

**先 APK，后清单**，避免用户已经收到更新提示，APK 却还没有上传完成。

### 4.3 首次配置 Nginx

以下配置来自相邻后端仓库的静态模板，应放入现有 HTTPS `server` 块：

```nginx
location = /data/version.json {
    alias /var/www/jive-updates/version.json;
    default_type application/json;
    add_header Cache-Control "no-store" always;
}

location ^~ /downloads/jive/ {
    alias /var/www/jive-updates/;
    autoindex off;
    default_type application/octet-stream;
    types { application/vnd.android.package-archive apk; }
    add_header Cache-Control "public, max-age=3600";
}
```

如果还存在 `/data/version.json` 的旧代理，先替换该配置，避免同一路径重复声明。迁移旧 `/api/updates/v1/` 代理前，必须先确认现有清单与旧客户端的兼容下载已经就绪。

修改配置后，在服务器执行 `nginx -t`，成功才执行 `systemctl reload nginx`（按服务器权限使用 sudo）。静态映射配置正常后，日后每次发布只替换 APK 和清单，无需修改 Nginx 或重启 Node。

如果域名经过 Cloudflare 等 CDN，还需要清理 `/data/version.json` 的缓存，并确认没有缓存规则覆盖清单的 `no-store` 行为。

## 5. 方案 B：蒲公英下载

### 5.1 上传同一个最终 APK

1. 将第 3 节的最终 APK 上传蒲公英，记录该版本的 **32 位十六进制 buildKey**。
2. 准备固定版本页面：`https://www.pgyer.com/{buildKey}`，也支持 `https://www.pgyer.com/app/view/{buildKey}`。
3. 将同一个最终 APK 上传自有服务器，提供 `apkUrl` 的永久兼容下载。

不能使用指向“最新版”的应用短链接；固定版本页不能带查询参数或 fragment。版本页、清单版本、大小和哈希必须对应同一个 APK。

### 5.2 API 下载，无网页

过渡期清单示例（buildKey 和 Key 都必须替换为实际值）：

```json
{
  "schemaVersion": 1,
  "platform": "android",
  "latestVersionName": "1.1.8",
  "downloadMode": "pgyerPage",
  "downloadPageUrl": "https://www.pgyer.com/REPLACE_WITH_ACTUAL_32_HEX_BUILD_KEY",
  "_api_key": "REPLACE_WITH_ACTUAL_API_KEY",
  "apkUrl": "https://hey-rickytse.com/downloads/jive/jive-1.1.8.apk",
  "updatePromptEnabled": true,
  "releaseNotes": [
    "优化应用更新下载"
  ]
}
```

新版 App 在手机调用固定蒲公英 `/apiv2/app/install`，从页面取 buildKey，获取临时 CDN 地址后直接下载。临时 CDN 地址不写入 version.json，也不由 Jive 服务器获取。

按当前已确认设计，API Key 会随公开清单下发，不能把它视为仅后端可见的秘密；真实值不提交 Git。无需在 Jive Node 服务中配置此 Key。

### 5.3 使用现有准备工具

工具需要 Python 3.11+ 和 Android SDK 的 `aapt`。在本机工具进程环境中设置 `PGYER_API_KEY` 后执行：

```bash
python3 tool/prepare_pgyer_release.py \
  --apk build/app/outputs/flutter-apk/app-release.apk \
  --version 1.1.8 \
  --build-key REPLACE_WITH_ACTUAL_32_HEX_BUILD_KEY \
  --apk-url https://hey-rickytse.com/downloads/jive/jive-1.1.8.apk \
  --api-key-env PGYER_API_KEY \
  --output build/pgyer-static-1.1.8 \
  --enable-prompt \
  --note '优化应用更新下载'
```

工具校验 APK 包名和版本，输出：

```text
build/pgyer-static-1.1.8/
├── jive-1.1.8.apk
├── version.json
└── SHA256SUMS
```

清单自动包含大小和哈希，模式保留 `pgyerPage`。工具不会上传、部署或验证蒲公英 buildKey 是否确实对应此 APK，需要发布者核对。输出目录必须不存在；不加 `--enable-prompt` 会关闭更新提示。

将输出上传服务器临时目录，执行 `sha256sum -c SHA256SUMS` 校验，再按第 4 节顺序安装 APK 与清单。`SHA256SUMS` 可留在部署临时目录用于核对，无需公开提供。

该工具目前专用于蒲公英清单，不提供 direct 模式参数；纯自有服务器发布按第 4 节准备 JSON。

### 5.4 改为可见页面下载

保持 `downloadMode: pgyerPage`，删除 `_api_key`，其余版本、地址和校验信息保持与最终 APK 一致。工具生成时省略 `--api-key-env PGYER_API_KEY` 即可。

用户点击“立即更新”后，App 内打开可见蒲公英版本页；用户在页面点击下载，App 接管下载。关闭页面即取消寻址。

## 6. 兼容、失败兜底与模式切换

| 客户端代际 | `pgyerPage` + `_api_key` | 显式 `pgyerApi` |
| --- | --- | --- |
| 只支持原直链的版本 | 忽略新字段，继续下载 `apkUrl` | 忽略新字段，继续下载 `apkUrl` |
| 支持公开页、尚不支持 API 的版本 | 打开公开页 | 未知模式，清单解析失败 |
| 包含当前 API 实现的版本 | API 寻址后下载，无网页 | API 寻址后下载，无网页 |

仅修改 JSON 无法让旧 App 获得新实现，所以保留永久 `apkUrl`，且它必须与蒲公英提供的 APK 一致。

已有新客户端时，切换方式只需更新清单：

- 自有服务器：设为 `direct`，确认 `apkUrl` 有效，删除不需要的页面与 Key 字段。
- 蒲公英 API：设为 `pgyerPage`，配置固定版本页和有效 `_api_key`。
- 蒲公英网页：设为 `pgyerPage`，保留固定版本页，删除 `_api_key`。

失败后可以重新下载，蒲公英模式会重新获取链接。App **不会自动从蒲公英切换到自有服务器下载**。用户主动点击“浏览器下载”时，优先打开 `downloadPageUrl`，没有该字段才打开 `apkUrl`。

切换模式不等于强制重新提示：如果目标版本与已安装版本相同，仍不会提示更新。

## 7. 发布验收与回滚

每次发布按以下顺序核对：

1. 最终 APK 使用原包名和签名，版本名称高于目标用户已安装版本，versionCode 不降低。
2. APK 上传完成；自有服务器与蒲公英如同时使用，必须是同一文件。
3. 清单的版本、模式、地址、大小和哈希匹配，正式清单启用更新提示。
4. 先验证公网 APK 完整下载，再原子发布清单，清理清单缓存。
5. 手机手动检查更新，验证实际下载、校验、用户确认安装与覆盖安装；构建或单元测试通过不能替代该步骤。

公网检查示例：

```bash
# API 模式清单包含 Key；不要把此命令的输出贴到日志或公开讨论。
curl -fsS https://hey-rickytse.com/data/version.json
curl -fL https://hey-rickytse.com/downloads/jive/jive-1.1.8.apk \
  -o /tmp/jive-1.1.8-check.apk
shasum -a 256 /tmp/jive-1.1.8-check.apk
```

发布前在静态目录之外备份旧清单，保留旧 APK。需要停止推送时可发布 `updatePromptEnabled: false` 的清单，或恢复上一份配套清单并清除缓存；这不会卸载或降级用户已经安装的版本。

若仍在迁移旧后端 resolver，必须先保证静态清单和兼容 APK 已可用，再清理旧下载接口；不能让清单继续引用已经删除的 `/api/updates/v1/download/...`。

## 8. 相关实现与文档

- [现行更新需求](APK_UPDATE_REMINDER_REQUIREMENTS.md)
- [蒲公英 API 实施记录](PGYER_API_DOWNLOAD_IMPLEMENTATION.md)
- [公开页与旧后端迁移记录](PGYER_PUBLIC_PAGE_MIGRATION_PLAN.md)
- [清单模型与模式判定](../../lib/domain/app_update_info.dart)
- [版本检查与浏览器兜底](../../lib/data/update/app_update_service.dart)
- [站内下载与校验编排](../../lib/data/update/app_update_download.dart)
- [蒲公英发布准备工具](../../tool/prepare_pgyer_release.py)

相邻 `Jive-Backend` 仓库的 `docs/APP_UPDATES.md` 和 `deploy/nginx-app-updates-static.conf` 提供静态部署及旧后端清理细节。本文记录配置与操作方式，不记录真实 Key，也不表示生产状态已经切换。
