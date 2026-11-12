# 蒲公英公开页下载与后端更新接口清理方案

> 2026-11-05 补充：用户现要求在公开清单提供 API Key，手机直接请求安装 API，无网页。现行补充见 [API 下载实施](PGYER_API_DOWNLOAD_IMPLEMENTATION.md)；本文保留原迁移与真机记录。

日期：2026-11-04。状态：已完成客户端、本地后端清理及真机下载验证；生产静态清单与后端部署尚未切换。

## 执行计划与记录

采用 `superpowers:executing-plans` 在当前工作区执行，不自动提交或推送，保留原有版本配置。

- [x] 模型/桥接/控制器：先写 RED，新增 `AppUpdateDownloadMode` 与 `PgyerPublicDownload`、`ResolvedApkDownload`；模式缺省 direct，pgyerPage 只接受固定版本公开页，下载事件按来源传递 Cookie/UA/Referer；等待页面与网络下载分开计时。
- [x] Android：新增 `PgyerDownloadActivity`、`PgyerPublicDownloadBridge` 与纯策略测试；MethodChannel `jive/pgyer_public_download` 的 open/cancel，结果为下载请求或 null；请求代次和生命周期释放保证取消后不继续执行。
- [x] 真机：用 integration_test 打开可见公开页，经正常点击捕获 DownloadListener，完整下载、校验同一个 APK；不点击系统安装确认。失败则保留生产后端并修复前端。
- [x] 后端本地清理：真机通过后删除本次新增更新模块/路由/配置；恢复部署静态清单说明，保留兼容直链和生产回滚材料。
- [x] 发布准备（本地）：生成同一 APK 的兼容文件及静态 JSON 校验工具，检查不再引用 resolver；本地双仓库回归、构建、独立审阅；生产修改待可审查产物完成后执行授权流程。

## 目标与证据

手机通过蒲公英公开页面触发下载，再由现有站内下载器完成进度、取消、校验与确认安装。
不向手机分发账户 API Key，不再由美国后端获取下载地址。

实测同一手机、同一 30123778 字节 APK：生产后端获得的 appmeme 链路约 13 KB/s；本机获取的 OSS 链路约 9 秒下载完成、3.3 MB/s。直接替换两种地址的域名返回 403，不能绕过签名。
这证明当前线路存在性能差异；平台是否按出口地域选线仍是推断，手机公开页也不能保证每次获得特定 CDN，必须真机验收。

当前工程没有 WebView 下载承接能力。已只读访问公开固定版本页 `https://www.pgyer.com/ae590d5a5f874224a196a751dce9e101`，页面 aKey 与指定版本一致；`/app/view/{buildKey}` 当前也能打开对应页。页面可访问不等于 WebView 下载拦截和完整安装已验证。

## 用户流程

1. 启动或点击版本号：读取现有 `/data/version.json`，判断是否更新，展示说明。
2. 点击“立即更新”：在 App 内打开可见的蒲公英固定版本页，显示关闭按钮和“请点击页面中的下载按钮”。
3. 用户在蒲公英页面点击下载；如有密码、验证或登录要求，在正常可见页面完成，不隐藏模拟点击或绕过验证。
4. Android WebView 收到下载事件后，将 URL、User-Agent 及必要的会话信息交给 App；关闭网页，进入原下载进度弹窗。
5. App 直接下载 CDN 文件；完整性和包名、版本、签名检查通过后，等待用户点击“立即安装”。
6. 网页关闭即取消寻址；地址过期或下载失败时，重试重新打开公开页，不长期复用临时签名地址。WebView 不可用时提供用户主动选择的系统浏览器兜底。

体验变化：更新弹窗点击一次后，还需在蒲公英公开页点击一次下载。保留这个动作以兼容平台的正常页面流程。

## 前端实现建议

### 两种承接方式

| 方式 | 优点 | 代价 | 建议 |
| --- | --- | --- | --- |
| Android 原生 WebView Activity + DownloadListener | 复用现有 Kotlin/MethodChannel，无新增 Flutter 依赖；APK 更新范围本来就是 Android | 新增一个小型原生页面，需验证生命周期和电视操作 | 推荐 |
| 引入具备下载回调的 Flutter WebView 插件 | 页面样式在 Flutter 中实现 | 新增平台依赖，需核对项目 SDK 和 Android 行为 | 可替代方案 |

由开发方建议采用第一种。仅靠网页导航 URL 的 `.apk` 后缀判断不足以识别下载；使用真正的下载事件和最终文件校验。

### 主要改动

| 位置 | 计划改动 |
| --- | --- |
| `lib/domain/app_update_info.dart` | 新增可选 `downloadMode`，缺省 `direct`；支持 `pgyerPage`，校验 HTTPS 固定版本公开页 |
| `lib/data/update/pgyer_public_download.dart`（新增） | MethodChannel 包装与一次性下载请求数据：URL、User-Agent、必要 Referer/Cookie |
| `lib/data/update/app_update_download.dart` | `pgyerPage` 模式先寻址，再复用下载/校验；直链模式保留；Cookie 按目标来源附加，跨域跳转不能照搬全部会话 Cookie |
| `lib/shared/app_update_dialog.dart` | 增加寻址状态，处理页面取消、失效重试，网页期间不显示虚假的下载百分比 |
| Android 原生页面、桥接与 Manifest | 新增不可导出的 WebView Activity；DownloadListener 接管下载，正常渲染页面，不添加向第三方网页暴露的 JavaScriptInterface |
| 相关测试及 CODEBASE_MAP | 覆盖模式兼容、页面返回、下载事件、请求头、失效重试与安装确认 |

会话与签名 URL 仅保留在内存，不写历史或公开日志；不申请外部存储权限。遇到 HTTPS 证书错误终止访问。页面子资源和验证码按正常 WebView 流程加载，不因初始页面域名限制误拦平台依赖。

网页寻址有独立状态，不能把用户等待验证的时间计入网络下载空闲超时。页面关闭、Activity/Flutter 销毁或旧回调迟到后不得继续下载或安装。

## 版本信息与后端清理的两个范围

| 范围 | 版本信息来源 | 可清理内容 | 代价 |
| --- | --- | --- | --- |
| A：保留自动查询 | 后端继续读取蒲公英 app/view | 删除下载解析接口、CDN 白名单和重复 latest 别名，保留版本服务及 API Key | 发布后自动获取版本；后端仍承担元数据集成 |
| B：恢复静态清单 | Nginx 提供原 `/data/version.json` | 删除本次新增的整套 Node 更新模块与蒲公英凭据配置 | 发布 APK 后需同步更新一次清单 |

**推荐 B**：回到原有静态清单，便于完整清理此次为下载寻址增加的后端逻辑。版本号、说明、大小和可选 SHA-256 由发布流程维护；不从网页 HTML 抓取版本元数据。

### 推荐范围 B 的接口处理

| 接口 | 处理 | 说明 |
| --- | --- | --- |
| `/data/version.json` | 保留 URL，改回 Nginx 静态返回 | 当前 App 的检查入口继续可用，Node 不再提供此路由 |
| `/api/updates/v1/latest` | 删除 | App 当前不调用，属于重复查询入口 |
| `/api/updates/v1/download/{buildKey}` | 在新客户端与兼容清单验证后删除 | 不再由服务器获取 CDN 地址；不能提前删除正在被旧清单引用的入口 |
| Catalog、推荐、健康检查、监控和管理接口 | 保留 | 与此次下载问题无关，未证明无用；旧版 Catalog JSON 等兼容路径不凭当前 App 无调用就删除 |

### 推荐范围 B 的文件与配置清理

- 删除 `Jive-Backend/src/app-updates.ts`，移除 `main.ts` 的服务组装与 `http-server.ts` 的更新路由、相关路由统计和日志特例。
- 移除 `config.ts` 的 `AppUpdateConfig/appUpdates` 与配置读取；删除 `.env.example` 和生产环境中仅供本功能使用的 `APP_UPDATE_ENABLED`、`PGYER_API_KEY`、`PGYER_APP_KEY`、`APP_UPDATE_PUBLIC_BASE_URL`。不影响其他模块凭据或蒲公英账号本身。
- 删除纯服务端蒲公英 API/下载路由测试；保留或补充与静态清单发布、客户端兼容有关的验证。
- 更新 OpenAPI、README、PROJECT_MAP 与部署文档，撤销 `/api/updates/v1/` 的 Nginx proxy location，恢复 `/data/version.json` 静态映射。
- 旧候选包 r1/r2 留作本次迁移回滚材料，稳定后再清理，不把删除产物与删除源接口混为一步。

## 静态清单与旧客户端兼容

清单保留原字段，并新增模式字段，例如：

```json
{
  "schemaVersion": 1,
  "platform": "android",
  "latestVersionName": "1.1.7",
  "downloadMode": "pgyerPage",
  "downloadPageUrl": "https://www.pgyer.com/ae590d5a5f874224a196a751dce9e101",
  "apkUrl": "https://hey-rickytse.com/jive-1.1.7.apk",
  "apkSizeBytes": 30123778,
  "updatePromptEnabled": true,
  "releaseNotes": []
}
```

这是迁移示例，不是当前线上配置。`apkUrl` 留给不认识 `downloadMode` 的旧客户端，必须提供与蒲公英完全相同的最终 APK；不能继续引用大小或哈希不同的旧构建，也不能填公开 HTML 页面。

新客户端使用 `pgyerPage` 和固定版本页；旧客户端忽略新字段继续直链。旧客户端的 CDN 问题不会因新代码自动消失，必要时用户先通过蒲公英公开页手动安装一次新 APK。

发布时使用同一最终 APK：上传蒲公英取得 buildKey → 准备同文件旧客户端直链 → 计算大小/哈希 → 原子更新静态清单。公开页绑定 buildKey，防止用户查看说明后短链接“最新版”变化；下载后仍核对清单中的实际版本。

## 实施与上线顺序

1. 先做最小真机验证：在 App 内 WebView 打开固定版本页，用户点击下载，捕获事件并复用必要会话，完整下载并校验同一个 APK；此时保留生产后端。
2. 验证 Wi-Fi 实际下载，并以自动化覆盖取消返回、重复点击和迟到结果；手机热点、验证码、WebView 缺失及系统安装确认另列待验收。记录实际耗时与域名，不预设必定是 OSS。
3. 真机通过后实现正式状态与回归测试，生成新 APK。若公开页无法可靠交接下载事件，停止后端删除，保留现有可回滚方案。
4. 准备静态清单及同 APK 的旧客户端兼容直链，在生产切换 Nginx；清除版本清单 CDN 缓存，确认公网不再返回旧 resolver 地址。
5. 再删除 Node 更新模块和旧下载路由、部署清理后的后端，移除仅本功能使用的环境配置；验证 Catalog/推荐/健康接口仍工作。
6. 验证新老客户端与真实下载后保留观察期；回滚时恢复旧后端、Nginx 与配套版本清单，不只恢复其中一项。

## 验收标准与待确认

- 手机自己触发蒲公英公开页流程，App 和静态清单不包含账户 API Key。
- 下载事件能交给原站内下载器，完整 APK 的大小/摘要与最终发布产物相符；页面关闭后不继续下载。
- 版本不符、签名不符、网页或错误内容不能进入“立即安装”。
- 所有清单引用与旧客户端兼容就绪后才清理接口，生产不得出现 APK 地址 404。
- 推荐选择范围 B；其明确取舍是以后每次发布维护一份静态 JSON。若必须继续自动同步蒲公英版本，则选择 A，只清理下载寻址部分。

参考：[Android DownloadListener](https://developer.android.com/reference/android/webkit/DownloadListener)、[CookieManager](https://developer.android.com/reference/android/webkit/CookieManager)。

## 执行结果（2026-11-04 至 11-05）

- 模型与解析、Cookie 来源隔离、控制器和原生策略先观察缺失实现的 RED，再实现 GREEN。页面等待不受 HTTP 空闲超时限制，页面关闭不发 HTTP，重试重新寻址，保留直链模式。
- 独立审阅发现旧 Activity 结果会误取消重试页面。已为每次启动分配进程内不复用的 requestCode，在接触当前 pending 前检查；补充迟到结果与桥接重建回归，先 RED 再 GREEN。取消同时撤销尚未创建的 Activity。审阅其余项无重要问题，文档“待确认”标记已修正。
- 小米 22021211RC 真机通过公开页正常点击，DownloadListener 返回 oss.pgyer.com。下载 30123778 字节从 23:58:07 至 23:58:18，约 11 秒；23:58:19 完成原生包验证并进入 ready。包含公开页等待共约 29 秒；没有触发系统安装。实际 SHA-256 为 cf72937b48428e7f20f72724600de0135b3c13aa088f3ce3449f6aa2966c513d。
- 真机测试事故：首次使用 flutter test integration_test 时手机锁定，超时后 Flutter 工具自动卸载了同包名应用；未事先备份应用数据，无法保证数据恢复。已向用户明确更正。后续在用户解锁并同意继续后，仅用 adb install -r 覆盖测试/恢复，未再次使用该自动卸载流程。最终安装 APK 的 SHA-256 与原备份一致；手机临时常亮设置恢复原值。原 APK 备份放在仓库外，不提交。
- 新增 tool/run_public_page_acceptance.sh，仅接受专用 Android 模拟器；直接在私人手机执行 flutter test integration_test 会卸载 App 和数据，禁止使用该方式。人工真机验证使用先备份、adb 覆盖安装、启动和查看结果、再覆盖恢复的流程。模拟器曾因未点击页面超时，不作为下载成功证据。
- 本地后端已撤回此前未提交的蒲公英服务/路由/配置/OpenAPI 变更，删除专属模块与测试。新增 HTTP 回归确认三个更新路径均为 Node 404，同时 Catalog/健康仍正常。Nginx 模板独立提供静态清单和 /downloads/jive/ 兼容文件；生产尚未修改。
- tool/prepare_pgyer_release.py 生成同一 APK 的兼容文件、静态清单与 SHA256SUMS。已验证包名/版本不符、旧 resolver 地址、覆盖目录会被拒绝，生成文件的大小/哈希一致。build/pgyer-static-1.1.7 是实际旧包的验收样本，默认关闭提示，不是新客户端发布清单。
- Ruling：按用户要求保留当前分支及原 pubspec.yaml 1.1.6+5，不创建额外工作树、不自动提交/推送或发布。正式上线需先提高正式版本并上传包含本次新代码的 APK，再生成该版本静态清单；否则线上仍是旧客户端。
- Ruling：本地清理已通过真机下载闸门；生产必须先部署并验证兼容 APK/静态清单，再部署已清理后端。远程配置未自动修改，旧生产 resolver 保留到切换，不把本地候选包当成已上线。
- 热点、电视遥控器、验证码和来源授权/系统安装确认仍待专项真机验收；本次成功只证明这台手机当前 Wi-Fi 的完整下载、校验与不自动安装。

### 最终本地验证

- 更新相关 Flutter 测试 50 通过；Android 原生测试 10 通过；静态分析无问题，FVM SDK 3.41.3 一致性通过，305 个 Dart 文件格式化无额外改动。
- 排除已知 `waiting Wi-Fi asks before a one-time cellular resume` 挂起用例后，全量 1063 通过 / 3 跳过 / 1 既有失败：`nav_overlay_test.dart` 的 collapsed root row，期望 40.5，实际 52.5。
- 最终 Release APK 构建通过（30.1 MB）。未修改原版本配置、未提交或推送。
- 后端 Node 24：lint/typecheck/format/build 通过，42 测试通过，三个更新路径 404 及 Catalog/健康兼容回归通过。候选包 `Jive-Backend/artifacts/jive-static-update-candidate-2026-11-05.tar.gz` 不含旧蒲公英服务或 env，配套 SHA-256 已生成。
- APK 原文件恢复已核对实际安装包 SHA-256：d273b7f214c05134b7445f21cb63227165d93ebf58abe854fa0d8d13e2bc1a36；这只证明 APK 恢复，不证明原应用数据恢复。
