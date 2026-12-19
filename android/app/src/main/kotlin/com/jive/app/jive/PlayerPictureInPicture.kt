package com.jive.app.jive

import android.app.Activity
import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.app.RemoteAction
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.graphics.drawable.Icon
import android.os.Build
import android.util.Rational
import androidx.annotation.RequiresApi
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import kotlin.math.roundToInt

@RequiresApi(Build.VERSION_CODES.O)
class PlayerPictureInPicture(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "jive/picture_in_picture")
    private val toggle = "${activity.packageName}.PIP_TOGGLE"
    private var active = false
    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (active && intent.action == toggle) channel.invokeMethod("toggle", null)
        }
    }

    init {
        ContextCompat.registerReceiver(
            activity, receiver, IntentFilter(toggle), ContextCompat.RECEIVER_NOT_EXPORTED,
        )
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "enter" -> {
                    val ratio = call.argument<Double>("ratio") ?: 16.0 / 9
                    val playing = call.argument<Boolean>("playing") == true
                    active = runCatching {
                        activity.packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE) &&
                            activity.enterPictureInPictureMode(
                                params(playing)
                                    .setAspectRatio(Rational((ratio.coerceIn(0.42, 2.38) * 1000).roundToInt(), 1000))
                                    .build(),
                            )
                    }.getOrDefault(false)
                    result.success(active)
                }
                "playing" -> {
                    if (active) runCatching {
                        activity.setPictureInPictureParams(params(call.arguments == true).build())
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun params(playing: Boolean): PictureInPictureParams.Builder {
        val icon = if (playing) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play
        val title = if (playing) "暂停" else "播放"
        val intent = PendingIntent.getBroadcast(
            activity, 0, Intent(toggle).setPackage(activity.packageName), PendingIntent.FLAG_IMMUTABLE,
        )
        val action = RemoteAction(Icon.createWithResource(activity, icon), title, title, intent)
        return PictureInPictureParams.Builder().setActions(listOf(action))
    }

    fun exit() {
        if (!active) return
        active = false
        channel.invokeMethod("exit", null)
    }

    fun dispose() {
        exit()
        activity.unregisterReceiver(receiver)
        channel.setMethodCallHandler(null)
    }
}
