# Android 站内更新 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** 在站内下载 APK、显示进度，校验后由用户确认打开系统安装器。

**Architecture:** 保留更新检查与浏览器兜底。独立 ChangeNotifier 控制器管理下载与 UI 状态，Android MethodChannel 负责私有目录、包检查、授权和安装入口。

**Tech Stack:** Flutter/FVM 3.41.3、http、crypto、Kotlin、AndroidX FileProvider。

**Spec:** `doc/hot-update/IN_APP_APK_UPDATE_DESIGN.md`（用户已于 2026-11-02 确认实施）。

## Global Constraints

- HTTPS，最多 5 次重定向，下载上限 512 MiB；首响应与流空闲超时各 30 秒。
- 旧清单兼容，新增可选 apkSha256 / apkSizeBytes；非法值不允许下载。
- versionCode 不小于当前值，签名集合相同；安装必须再次由用户点击。
- 前台单任务，不做跨进程续传；关闭弹窗取消并清理半成品。
- 保留用户原有 pubspec.yaml 版本改动；当前功能分支内实施，不自动提交或推送。

## Review Focus

- 取消后迟到响应不得覆盖重试状态或留下半成品。
- 安装授权返回不自动启动安装器，安装取消仍可重试。
- 非 HTTPS 重定向、HTML 伪包、大小不符或签名不符不得进入可安装状态。
- 缺少总长仍显示已下载大小；旧清单缺哈希不应导致流程不可用。
- 弹窗销毁、快速重复操作、安装入口文件被替换须安全失败。

### Task 1: 清单与下载控制器

**Files:** 修改 `lib/domain/app_update_info.dart`；新增 `lib/data/update/app_update_download.dart`、`lib/data/update/app_update_installer.dart`；新增 `test/data/update/app_update_download_test.dart`，扩展 `test/domain/app_update_info_test.dart`。

**Interfaces:** `AppUpdateInstaller.prepareDirectory/validate/install/openSettings`；`AppUpdateDownload.start/cancel/install/openSettings`，只暴露阶段、字节和错误，不自动安装。

- [x] 写清单元数据、成功/失败/取消/重试/安装确认测试并观察 RED。
- [x] 流式写 .part，检查长度/hash，包检查后原子改名；取消及超时可打断等待。
- [x] 运行 domain/update 测试观察 GREEN。

### Task 2: Android 包验证与安装通道

**Files:** 新增 `AppUpdatePolicy.kt`、`AppUpdateInstaller.kt`、`UpdateFileProvider.kt`、`AppUpdatePolicyTest.kt`、`res/xml/update_file_paths.xml`；修改 MainActivity/Manifest。

**Interfaces:** `jive/app_update` 的 prepareDirectory、validate、install、openSettings；install 返回 opened/permissionRequired。

- [x] 写包名/版本/签名/目录边界策略测试，先验证失败。
- [x] 原生异步包检查、安装前重新验证、FileProvider 只读授权；主线程返回通道结果。
- [x] 运行 `:app:testDebugUnitTest` 验证策略。

### Task 3: 站内更新弹窗

**Files:** 修改 `lib/shared/app_update_dialog.dart`、`test/shared/app_update_dialog_test.dart`。

**Interfaces:** 默认创建下载控制器，测试可传入真实控制器及可控网络/安装边界；沿用 AppUpdateGateway 的外部下载作为失败兜底。

- [x] 更新点击不再退出、进度/取消/失败重试/确认安装/授权返回测试先 RED。
- [x] 实现有状态弹窗、可聚焦按钮、取消和销毁清理，避免生命周期内 Provider 写入。
- [x] Widget 与数据层回归 GREEN。

### Task 4: 文档与最终验证

**Files:** 更新现行需求、文档索引、CODEBASE_MAP、tool/version.example.json（只使用合法示例，不发布线上文件）。

- [x] 格式化改动 Dart；`fvm flutter analyze --no-pub`。
- [x] 运行全套测试（已知下载测试单独设时限，报告既有失败），原生测试。
- [x] 串行构建 release APK，避免 Flutter 测试插件注册文件竞争。
- [x] 按 executing-plans 要求进行一次独立只读审阅；修复重要问题并回归。
- [x] 记录结果与真机验收边界，不声称安装实机已通过。

## 执行记录

- 2026-11-02：用户明确要求实施，在当前工作区直接执行，无需再次询问执行方式。
- Pre-flight：Task 1/2 共用 installer 通道，Task 3 只依赖下载控制器；签名和路径策略仅在 Android 层实现，下载流与哈希在 Dart 层实现。
- Task 1–3：更新相关测试 36 项通过；Android app 原生测试 5 项通过。缺失接口的 RED 输出分别保存在 `/tmp/jive-update-red.log`、`/tmp/jive-update-native-red.log`、`/tmp/jive-update-widget-red.log`，GREEN 结果见 `/tmp/jive-update-focused.log`、`/tmp/jive-update-native-green.log`。
- 静态分析无问题，SDK 一致性检查通过；`fvm dart format lib test` 已执行，未修改其他功能文件。
- Ruling：保留 `tool/version.example.json` 的旧格式可用示例，在需求中提供生成真实哈希与大小的发布命令，避免把伪造占位哈希误发布；线上配置不变。
- Ruling：用户要求当前工作区直接实施，保留当前功能分支和已有版本修改，不创建额外工作树、不自动提交或推送；最终审阅以当前 HEAD 对比工作区与新文件。
- 独立审阅发现安装准备期间的取消竞态：关闭弹窗未撤销原生排队中的安装器启动。已增加 Dart/native 安装代次与 `cancelInstall` 通道，关闭前等待原生失效确认；新增回归先 RED 后 GREEN，复查通过。
- 修复后更新相关 Flutter 测试 **37 通过**，Android app 原生 **5 通过**（新增策略 3、原有兼容策略 2）。安装授权与安装器系统交互仍需真机验收。
- 全套未过滤运行复现原有下载管理用例停住，手动中断。排除 `waiting Wi-Fi asks before a one-time cellular resume` 后：**1046 通过 / 3 跳过 / 1 既有失败**。唯一失败为 `test/features/home/nav_overlay_test.dart` 的 `collapsed root row shows a transparent primary feed label`，期望 40.5、实际 52.5；与基线记录相同。
- 最终静态分析无问题，SDK 一致性检查通过；全量测试与 APK 构建串行运行。
- 最终 `fvm flutter build apk --release --no-pub` 成功（36.4 秒，APK 30.1 MB），输出 `build/app/outputs/flutter-apk/app-release.apk`；合并 Manifest 已确认安装权限、私有 FileProvider 与 authority 正确。
- 当前无 adb 设备；未实机验证来源授权、系统安装取消与同签名覆盖安装。所有改动保留在工作区，未提交或推送，未修改远程发布文件。

### 追加：点击版本号主动检查更新

- “更多设置 → 关于 → 版本号”在 Android 点击后显示检查状态；重复点击被拦截，有更新复用下载/安装弹窗，没有可用更新和请求失败分别显示提示。
- 服务增加可选 `reportErrors`，手动检查可区分失败；自动启动检查仍默认静默失败。离开设置页后不迟到显示结果。
- 检查完成即停止设置页加载动画，弹窗打开期间继续拦截再次检查；同一 Navigator 内自动/手动同时返回时共享一个弹窗，关闭后允许再次展示。
- 新增 UI/服务/并发弹窗回归已先观察 RED，再实现 GREEN；原自动启动检查测试签名同步，默认行为不变。未新增 Dart 文件。
- 最终相关测试 **57 通过**，静态分析通过；排除已知 Wi-Fi 挂起用例后，全量 **1052 通过 / 3 跳过 / 1 既有首页导航失败**，与前述基线同一失败。
- 追加功能后的 Release APK 构建通过（30.1 MB）。测试后直接 `--no-pub` 构建曾因生成注册文件残留 IntegrationTestPlugin 失败，改用完整 `fvm flutter build apk --release` 自动重生成后通过；未修改生成文件或依赖版本。后续测试后打包应运行完整构建命令。

### 追加：蒲公英 APK 下载来源（2026-11-04）

- 相邻 `Jive-Backend` 增加可选蒲公英分发：保留 `/data/version.json` 兼容入口，清单返回固定 `buildKey` 的本站 resolver；下载仅 302 跳转到蒲公英 CDN，APK 不经过本站。账户 API Key 仅由服务端环境配置，不写 App、清单或仓库，User Key 未使用。
- App 兼容可选 `downloadPageUrl`：站内继续使用 APK 地址，用户主动选择浏览器兜底时打开蒲公英公开页。原版本比较、进度、取消、大小/包身份校验和确认安装保留。
- 已真实核对蒲公英包：Jive 1.1.7、包名 `com.jive.app.jive`、大小 30123778；真实接口返回无账户 Key 的 `oss.pgyer.com` HTTPS 地址，1 MiB 范围样本读取约 292 ms（本机测量，不代表所有网络）。
- 客户端相关 **60 测试通过**，静态分析及 Release APK 构建通过。全量排除已知下载管理挂起用例后 **1055 通过 / 3 跳过 / 1 既有首页导航失败**，与原基线相同。
- 后端使用 Node 24 验证：**46 测试通过**，lint/typecheck/format/build 通过。独立审阅指出共享代理来源会使额外 10/min 限制变成全站限制；已移除该固定上限，保留原可配置公共限流，连续 11 次下载回归先 RED 后 GREEN，复查通过。
- 后端部署与回滚见 `Jive-Backend/docs/APP_UPDATES.md`，候选包 `Jive-Backend/artifacts/jive-pgyer-candidate-2026-11-04.tar.gz`。生产 Nginx 与服务端配置尚未修改；线上切换需部署并验收，不能将本地接入完成当作线上已生效。
- 生产诊断补充：服务已由用户部署，版本接口正常；蒲公英安装接口 385 ms 返回 302 到 `pgyer-apps-cfw.appmeme.com`，被初版仅接受 `*.pgyer.com` 的校验误拦截为 503。已精确加入该备用域名，保留 HTTPS/凭据泄漏与仿冒域名拒绝检查；回归先 RED 后 GREEN。后端 **47 测试通过**，lint/typecheck/build 通过，修复候选包为 `jive-pgyer-candidate-2026-11-04-r2.tar.gz`；生产只需更新 app-updates.js 及对应 map 并重启服务，Nginx 与环境变量无需再次变动。

### 追加：手机公开页寻址与静态清单（2026-11-05）

此前服务端蒲公英解析方案已被用户确认的新方案替代，现行实现和迁移步骤见 [公开页迁移记录](PGYER_PUBLIC_PAGE_MIGRATION_PLAN.md)。App 新增 pgyerPage 模式及私有原生 WebView 下载承接；后端本地已移除该更新模块，生产尚未切换。真机在当前 Wi-Fi 完整下载 30123778 字节约 11 秒并通过包校验，未确认系统安装。旧记录仅保留为实施历史。

### 追加：手机直接请求安装 API（2026-11-05）

用户要求在静态 version.json 提供 `_api_key`，新版直接在手机获得临时 CDN 地址并下载，无需页面。保留页面模式兼容、校验和二次安装确认；后端不新增接口。详见 [API 下载实施](PGYER_API_DOWNLOAD_IMPLEMENTATION.md)。真实密钥不写源码或测试。
