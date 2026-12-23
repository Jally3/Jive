# Android 真机来源与播放失败排查

当前正式适配：`HUAWEI / JAD-AL50 / API 31` 在普通启动时自动使用 SurfaceTexture + GL，
无需调试参数。更多设置中的「视频播放模式」可选择自动/兼容/标准；相关海思初始化失败会在
错误页提供「尝试兼容模式」，用户确认后保存设置、暂停下载并完整重启进程，同集恢复源时间轴进度。
原先的 `jive-force-gl-textures` 调试入口已移除。实现与验证见
[兼容实施记录](ANDROID_PLAYBACK_COMPATIBILITY_PLAN.md)。

用于“同一 Wi-Fi，另一台手机正常，当前手机大量源检测/播放失败”的对照。
诊断默认关闭，通过现有编译开关开启，不改变请求头、超时、证书验证或播放回退策略。

## 启动与抓取

连接 USB、允许 USB 调试，在仓库根目录执行：

```bash
fvm flutter devices
fvm flutter run -d <设备ID> --dart-define=JIVE_PLAYBACK_TRACE=true 2>&1 | tee /tmp/jive-device-flutter.log
```

另开终端采集原生日志，保留 Media3/ExoPlayer、TLS 与解码器的异常链：

```bash
adb -s <设备ID> logcat -v threadtime > /tmp/jive-device-logcat.txt
```

若 adb 不在 PATH，macOS 默认 Android SDK 路径为
`$HOME/Library/Android/sdk/platform-tools/adb`。
结束复现后按 Ctrl+C 停止采集。无需清空设备已有日志。

记录设备型号、Android/EMUI 版本、APK 版本、网络、源名称、影片/集数和失败时间。
使用同一个调试 APK，分别在原 Wi-Fi 和手机热点下复现同一集；切换网络前后不要同时改 DNS、VPN 或其他设置。

## 日志含义

| 标记 | 用途 |
| --- | --- |
| `JIVE_NETWORK_TRACE` | Dart HTTP 请求编号、用途、请求/最终响应域名、协议/端口、状态码、响应头耗时、首个非空数据块耗时、总读取字节及结束/取消/流错误 |
| `JIVE_SOURCE_ERROR` | 来源 ID、列表/搜索/详情/解析能力、网络会话、是否离线、超时上限及失败原因 |
| `JIVE_PLAYER_ERROR` | 播放追踪 ID、来源 ID、代理初始化/直连/回退/播放中断阶段、已知原生错误特征 |
| `JIVE_PLAYBACK_TRACE_*` | 原有起播阶段、代理与首批资源耗时汇总 |

HTTP 成功请求仅记录每个 client 的前 40 次，HTTP 4xx/5xx、传输及流错误始终记录。
`start` 后没有 `headers` 表示尚未取得响应头；结合来源超时事件与 logcat 判断。
`headers` 成功而 `bodyError` 失败，表示响应体读取阶段失败。
`cancelled` 也可能是媒体探测主动只读取前若干字节，并不必然是故障。

错误分类 `dns`、`tls`、`timeout`、`connection`、`http`、`decoder`、`format`、`cleartext`
用于初筛，不代替原生异常链。若原生插件仅返回 `Source error`，分类可能为 `unknown`，
需查看同一时刻的 logcat，或在 IDE/DevTools 中启用“所有异常时暂停（包括已捕获异常）”。
原生播放器直连的媒体请求不经过 Dart HTTP client，必须结合 logcat。

应用新增日志不记录 URL 的路径、查询参数、用户信息、请求/响应头、响应正文或原始异常消息。
异常只提取已知特征和数值状态码，避免签名和凭据混入日志。logcat 是系统与第三方组件的原始输出，
分享前仍需遮盖其中可能出现的完整播放链接、Token 和 Cookie。

## 华为 ImageReader 缓冲区错误对照（此前调试验证，历史记录）

以下命令是已完成的旧版调试对照，当前请使用上文的正式模式入口。
若日志包含 `OMX.hisi.video.decoder.avc`、`setBufferCount(6) returned Invalid argument`
及 `ImageReader`，仅关闭 Impeller 可能仍失败：Flutter 3.41.3 在 API 29+ 上默认
使用 ImageReader，选择条件独立于 Impeller。可使用仅在可调试 APK 生效的启动参数，
强制切换 SurfaceTexture；该参数同时关闭 Impeller，避免在 Vulkan 上使用 GL 纹理。

```bash
fvm flutter build apk --debug --dart-define=JIVE_PLAYBACK_TRACE=true
adb -s T9Y0221910001175 install -r -t build/app/outputs/flutter-apk/app-debug.apk
adb -s T9Y0221910001175 shell am force-stop com.jive.app.jive
adb -s T9Y0221910001175 shell am start -n com.jive.app.jive/.MainActivity --ez jive-force-gl-textures true --ez enable-impeller false
```

启动时应有 `JiveSurfaceProbe: SurfaceTexture forced; Impeller disabled`，再进入同一集。
需要 Flutter 调试器时，另开终端执行 `fvm flutter attach -d T9Y0221910001175`。
这个对照使用 Flutter 的调试 API，不是生产修复；普通启动与不可调试 APK 不启用它。
恢复默认路径：force-stop 后重新执行普通 `fvm flutter run`，或 `am start` 时不传该参数。

### JAD-AL50 / API 31 对照结果（2026-10-30）

- 原路径及仅关闭 Impeller：同一海思 AVC 解码器配置 ImageReader 输出时失败，
  `setBufferCount(6) returned Invalid argument`；代理与直连均失败。媒体请求已有 HTTP 200 和数据返回。
- 本次安装调试 APK、启用 SurfaceTexture 对照后，示例影库 `demo15` 来源
  《玉簟秋》第 04 集（资源 84806）起播成功，画面截图已确认。
- 起播 trace `pb-1793366989315829`：`result=success`，总耗时 3946.029 ms，
  HLS 代理模式 `streamingAndCaching`、`usedProxy=true`。
- 仍使用 `OMX.hisi.video.decoder.avc` 和异步 MediaCodec；输出成功分配 6 个缓冲区，
  后续输出尺寸变化时成功分配 12 个缓冲区。因此无需先关闭异步模式来解释这次恢复。
- 证据位于本机 `/tmp/jive-huawei-surface-live.log`、
  `/tmp/jive-huawei-surface-success.png` 及 `/tmp/jive-huawei-surface-progress.png`。
- `fvm flutter build apk --debug --dart-define=JIVE_PLAYBACK_TRACE=true` 构建成功，
  USB 安装成功。当前入口仅用于验证，不是 release 自动兼容策略。

Flutter 3.41.3 的
[SurfaceProducer 选择逻辑](https://github.com/flutter/flutter/blob/3.41.3/engine/src/flutter/shell/platform/android/io/flutter/embedding/engine/renderer/FlutterRenderer.java#L184)
只按 API 级别和 GL 纹理调试开关选择 ImageReader；仅关闭 Impeller 不会自动改为 SurfaceTexture。
正式修复还需采用可维护的设备兼容策略，并覆盖横竖屏、后台恢复和连续切集，不能直接把调试 API 全局启用于 release。

## 本次自动化验证（2026-10-30）

- `fvm flutter analyze`：通过。
- `./tool/check_flutter_sdk.sh`：通过，SDK 为 3.41.3。
- 新增 HTTP 诊断测试：8 项通过，覆盖脱敏、传输/流错误、重定向、取消、关闭日志与日志写入失败。
- 开启 `JIVE_PLAYBACK_TRACE=true`，运行诊断客户端、源健康服务和播放器页面测试：115 项通过。
- 全量 `fvm flutter test`：904 项通过、3 项跳过、3 项失败，不能视为全绿。失败如下，未在本次日志任务中修改相关功能：

| 文件 | 失败测试 | 现象 |
| --- | --- | --- |
| `test/features/home/nav_overlay_test.dart` | `collapsed root row shows a transparent primary feed label` | 布局期望 40.5，实际 52.5 |
| `test/features/detail/detail_page_test.dart` | `returning from the player expands the group of the played episode` | Finder 找不到元素，`Bad state: No element` |
| `test/features/download/download_management_page_test.dart` | `waiting Wi-Fi asks before a one-time cellular resume` | 10 分钟超时 |

尚未连接故障手机，以上测试不代表已确认或解决设备故障。
