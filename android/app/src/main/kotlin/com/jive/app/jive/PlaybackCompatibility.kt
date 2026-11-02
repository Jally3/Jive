package com.jive.app.jive

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.os.Build
import io.flutter.plugin.common.MethodChannel

/** Persists only explicit mode and a one-shot, URL-free Dart resume snapshot. */
class PlaybackCompatibility(private val activity: Activity) {
    private val preferences = activity.getSharedPreferences("jive_playback_compat", Context.MODE_PRIVATE)
    val active: Boolean = PlaybackCompatibilityPolicy.enabled(
        mode, Build.MANUFACTURER, Build.MODEL, Build.VERSION.SDK_INT,
    )
    private val mode: String get() = preferences.getString("mode", "automatic") ?: "automatic"

    fun handle(call: io.flutter.plugin.common.MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "state" -> result.success(mapOf(
                "supported" to true, "active" to active, "mode" to mode,
                "model" to Build.MODEL, "sdk" to Build.VERSION.SDK_INT,
            ))
            "applyMode" -> {
                val next = call.argument<String>("mode")
                val resume = call.argument<String>("resume")
                if (next !in listOf("automatic", "compatible", "standard") ||
                    (resume != null && resume.length > 32768)) {
                    result.error("invalid_mode", "无法保存兼容设置", null)
                    return
                }
                val editor = preferences.edit().putString("mode", next)
                if (resume == null) editor.remove("resume") else editor.putString("resume", resume)
                if (editor.commit()) result.success(true)
                else result.error("save_failed", "兼容设置保存失败，请重试", null)
            }
            "takeResume" -> {
                val resume = preferences.getString("resume", null)
                // Consume before returning; a failed restore must never create a boot loop.
                if (preferences.edit().remove("resume").commit()) result.success(resume)
                else result.error("save_failed", "播放恢复记录暂不可读", null)
            }
            "restart" -> {
                result.success(true)
                activity.startActivity(Intent(activity, PlaybackRestartActivity::class.java)
                    .putExtra("previousPid", android.os.Process.myPid()))
            }
            else -> result.notImplemented()
        }
    }
}
