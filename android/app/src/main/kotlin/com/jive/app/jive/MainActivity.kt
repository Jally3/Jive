package com.jive.app.jive

import android.content.pm.ActivityInfo
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.os.Build
import android.os.Bundle
import android.os.StatFs
import android.os.storage.StorageManager
import android.util.Log
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterShellArgs
import io.flutter.plugins.videoplayer.VideoPlayerPlugin
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var pictureInPicture: PlayerPictureInPicture? = null
    private lateinit var playbackCompatibility: PlaybackCompatibility
    private var appUpdateInstaller: AppUpdateInstaller? = null
    private var pgyerPublicDownload: PgyerPublicDownloadBridge? = null

    override fun getFlutterShellArgs(): FlutterShellArgs {
        val args = super.getFlutterShellArgs()
        if (playbackCompatibility.active) {
            args.remove(FlutterShellArgs.ARG_ENABLE_IMPELLER)
            args.add(FlutterShellArgs.ARG_DISABLE_IMPELLER)
        }
        return args
    }
    private val isTelevision: Boolean
        get() =
            resources.configuration.uiMode and Configuration.UI_MODE_TYPE_MASK ==
                Configuration.UI_MODE_TYPE_TELEVISION

    override fun provideFlutterEngine(context: Context): FlutterEngine? =
        DownloadHost.retainedEngine()

    override fun shouldDestroyEngineWithHost(): Boolean = !DownloadHost.active

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (intent.action == DownloadHost.OPEN) DownloadHost.open()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        playbackCompatibility = PlaybackCompatibility(this)
        VideoPlayerPlugin.setSurfaceTextureCompatibilityEnabled(playbackCompatibility.active)
        Log.i("JivePlaybackCompatibility", "SurfaceTexture=${playbackCompatibility.active}")
        super.onCreate(savedInstanceState)
        if (intent.action == DownloadHost.OPEN && savedInstanceState == null) DownloadHost.open()
        // 电视无方向传感器且面板固定横屏，避免任何页面请求竖屏导致旋转黑边。
        if (isTelevision) {
            requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        DownloadHost.attach(this, flutterEngine)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !isTelevision) {
            pictureInPicture = PlayerPictureInPicture(this, flutterEngine.dartExecutor.binaryMessenger)
        }
        pgyerPublicDownload = PgyerPublicDownloadBridge(this)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "jive/pgyer_public_download")
            .setMethodCallHandler(pgyerPublicDownload!!::handle)
        appUpdateInstaller = AppUpdateInstaller(this)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "jive/app_update")
            .setMethodCallHandler(appUpdateInstaller!!::handle)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "jive/playback_compatibility")
            .setMethodCallHandler(playbackCompatibility::handle)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "jive/device")
            .setMethodCallHandler { call, result ->
                if (call.method == "isTelevision") {
                    result.success(isTelevision)
                } else {
                    result.notImplemented()
                }
            }
        registerDiskSpace(applicationContext, flutterEngine)
    }

    override fun onPictureInPictureModeChanged(active: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(active, newConfig)
        if (!active && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) pictureInPicture?.exit()
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            pictureInPicture?.dispose()
            pictureInPicture = null
        }
        DownloadHost.detach(this)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "jive/device")
            .setMethodCallHandler(null)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "jive/playback_compatibility")
            .setMethodCallHandler(null)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "jive/pgyer_public_download")
            .setMethodCallHandler(null)
        pgyerPublicDownload?.cancel()
        pgyerPublicDownload = null
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "jive/app_update")
            .setMethodCallHandler(null)
        appUpdateInstaller?.dispose()
        appUpdateInstaller = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    @Deprecated("Activity result bridge")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (pgyerPublicDownload?.onActivityResult(requestCode, resultCode, data) == true) return
        super.onActivityResult(requestCode, resultCode, data)
    }
}

private fun registerDiskSpace(context: Context, flutterEngine: FlutterEngine) {
    MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "jive/cache")
        .setMethodCallHandler { call, result ->
            when (call.method) {
                "totalCapacityBytes" -> {
                    try {
                        val stat = StatFs(context.filesDir.absolutePath)
                        result.success(stat.totalBytes)
                    } catch (e: Exception) {
                        result.success(null)
                    }
                }
                "availableBytes" -> {
                    try {
                        val stat = StatFs(context.filesDir.absolutePath)
                        result.success(stat.availableBytes)
                    } catch (e: Exception) {
                        result.success(0L)
                    }
                }
                "platformCacheLimitBytes" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        try {
                            val storageManager =
                                context.getSystemService(Context.STORAGE_SERVICE) as StorageManager
                            val uuid = storageManager.primaryStorageVolume
                                .uuid
                                ?.let { java.util.UUID.fromString(it) }
                            result.success(
                                if (uuid != null) {
                                    storageManager.getCacheQuotaBytes(uuid)
                                } else {
                                    null
                                },
                            )
                        } catch (e: Exception) {
                            result.success(null)
                        }
                    } else {
                        result.success(null)
                    }
                }
                else -> result.notImplemented()
            }
        }
}
