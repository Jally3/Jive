# 播放器小窗实现方案

## 使用方式

手机和平板起播后，点击竖屏或全屏顶栏的「小窗播放」。普通返回仍退出播放器，全屏返回仍优先退出全屏。Android TV 不显示小窗入口。

| 选择 | 行为 | 如何结束 |
| --- | --- | --- |
| 应用内小窗 | 回到上一个页面，边看边浏览。拖动调整位置，单击显示或隐藏按钮。横向视频使用 16∶9 窗口，竖向视频使用 9∶16，画面等比居中。 | 点击还原回到播放页，点击关闭保存进度。另行点播时先暂停并关闭旧小窗。 |
| 系统画中画 | 用户主动开启后，可切到桌面或其他应用，播放和窗口操作交给系统。 | 用系统控件还原或关闭。设备不支持、权限被关闭或启动超时会恢复播放页并提示。 |

直接按 Home 不会自动进入画中画。应用内小窗和普通播放器一样，退到后台时会暂停，即使视频仍在缓冲。两种小窗都不触发片尾跳过倒计时。应用内小窗自然完播后按用户设置连播，系统画中画只播放当前集，暂停自动换源和自动连播。播放失败时可还原后重试。

## 实现

1. **统一入口**　详情、观看记录、离线下载、兼容模式重启恢复都使用 `PlayerPage.open(context)`。同一个 Navigator 最多保留一个悬浮播放会话。缩小时把当前来源和剧集通过 `PlayerExitResult` 返回给发起页。异步点播完成时，若发起页已被还原的播放器或其他页面覆盖，则忽略结果。观看记录仅移除本次续播的加载路由。
2. **保留播放会话**　`player_windows.dart` 用带 GlobalKey 的子树在 `_PlayerRoute` 和 Navigator 的 `OverlayEntry` 间同帧交接。先让旧路由移除子树，避免菜单退场时重复挂载。保留控制器、播放速度、进度、HLS 代理和缓存引用。退出全屏后再缩小并重置应用亮度。拖动位置按安全区、键盘和屏幕尺寸限制。还原在当前浏览页上方打开播放器。
3. **生命周期**　直连、代理和降级重试都关闭 video_player 的独立后台暂停监听，由 `PlayerProgressPersistence` 统一决策。进入系统画中画前保存进度并切换界面，避免先到达的失焦回调打断播放。Android 允许可见的 inactive 状态，隐藏时仍暂停。iOS 画中画允许 paused 状态。失败和退出时重新应用最近的生命周期及播放意愿。关闭应用内小窗继续走原有 dispose、历史保存和缓存清理流程。
4. **原生通道**　两端共用 `jive/picture_in_picture`。Flutter 调用 `enter`，携带视频比例、播放状态和播放器的逻辑坐标。原生返回是否成功，退出时通知 `exit`。不跨通道传输播放地址、凭据或视频数据。

### Android

使用 [Android 系统画中画](https://developer.android.com/develop/ui/views/picture-in-picture)，要求 Android 8.0 及以上且设备声明支持。沿用 MainActivity 和 Flutter 纹理，画中画内仅绘制视频。通过非导出的动态广播接收器将系统播放按钮转发为 `toggle`，Flutter 通过 `playing` 同步操作结果与完播状态。无需悬浮窗权限。

### iOS

使用 [AVKit 自定义播放器画中画](https://developer.apple.com/documentation/avkit/adopting-picture-in-picture-in-a-custom-player) 和 [媒体后台模式](https://developer.apple.com/documentation/avfoundation/configuring-your-app-for-media-playback)。保留 video_player 的播放音频会话，在 Info.plist 启用 audio 后台模式。Flutter 可通过 `stop` 请求还原。

当前锁定的 video_player_avfoundation 2.8.9 会将一个 AVPlayerLayer 挂到 Flutter 根视图。仅存在唯一就绪图层时才复用它，临时设置视频区域，待 AVKit 允许后启动，失败或退出时还原原始尺寸。升级插件时需要复查图层挂载方式。多图层、无可用图层或系统拒绝均回退到原播放页。

用户可在播放器暂停后通过 AVKit 继续播放或跳转。退出画中画时通过 `VideoPlayerController.position` 读取原生位置，再同步进度条和观看记录。读取失败或超过一秒则保留上次有效进度。还原并继续播放时重新启动进度轮询。

## 验收

- 自动化回归覆盖播放中缩小、跨路由拖动与还原、暂停状态保持、关闭释放、另播替换、系统拒绝、Android 播放控制与完播、iOS 后台和关闭。
- 检查缓冲中切后台、点播解析期间还原小窗、续播加载框清理、竖向视频在窄横屏的控制条、小窗隐藏控件后自然连播，以及 iOS 暂停后通过系统控件播放再关闭或还原的进度。
- 真机验收需覆盖线上 MP4、代理 HLS 及离线下载，检查切换后画面、声音和进度连续，确认无重复请求或并行出声。
- 检查从全屏缩小后方向及亮度恢复、搜索键盘避让、普通后台暂停、系统关闭与还原、锁屏解锁、画中画权限关闭、断网后手动重试和下载通知跳转。

### 本次验证记录

| 环境 | 结果 |
| --- | --- |
| Android 15，API 35，只读模拟器 | 使用 Flutter 示例 MP4 验证应用内小窗、拖动、还原、切集、桌面画中画、系统暂停和继续、完播后按钮更新。Android 窗口状态为 pinned。 |
| iPhone 17，iOS 26.3 模拟器 | 使用同一视频验证应用内缩小与还原复用原控制器。匹配到唯一就绪图层，AVKit 返回不支持画中画，验证了提示和继续播放。实际进入及跨应用还原仍待支持该能力的真机验收。 |
| Flutter 3.41.3 | `fvm flutter analyze --no-pub`、`fvm flutter test --no-pub`，以及使用 `lib/main.dart` 的 Android Debug 和 iOS Simulator 构建。 |
