package com.jive.app.jive

import android.app.Activity
import android.content.Intent
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.UUID

class PgyerPublicDownloadBridge(private val activity: Activity) {
    private var pending: MethodChannel.Result? = null
    private var requestId: String? = null
    private val results = PgyerDownloadResults()

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "open" -> {
                val url = call.argument<String>("url")
                if (url == null || !PgyerDownloadPolicy.isPage(url)) {
                    result.error("invalid_page", "蒲公英版本页面无效", null)
                    return
                }
                if (pending != null) {
                    result.error("page_busy", "下载页面已经打开", null)
                    return
                }
                val id = UUID.randomUUID().toString()
                pending = result
                requestId = id
                PgyerDownloadActivity.allow(id)
                try {
                    val code = results.start()
                    @Suppress("DEPRECATION")
                    activity.startActivityForResult(Intent(activity, PgyerDownloadActivity::class.java)
                        .putExtra("page", url).putExtra("requestId", id), code)
                } catch (e: Exception) {
                    PgyerDownloadActivity.cancel(id)
                    results.cancel()
                    pending = null
                    requestId = null
                    result.error("page_unavailable", "无法打开下载页面，请使用浏览器下载", null)
                }
            }
            "cancel" -> { cancel(); result.success(null) }
            else -> result.notImplemented()
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (!results.finish(requestCode)) return false
        val result = pending ?: return true
        val expected = requestId
        if (expected != null) PgyerDownloadActivity.cancel(expected)
        pending = null
        requestId = null
        if (resultCode != Activity.RESULT_OK || data == null || data.getStringExtra("requestId") != expected) {
            result.success(null)
        } else {
            val url = data.getStringExtra("url")
            if (url == null || !PgyerDownloadPolicy.isDownload(url)) {
                result.error("invalid_download", "下载地址无效，请重新获取", null)
            } else result.success(mapOf("url" to url,
                "userAgent" to data.getStringExtra("userAgent"),
                "referer" to data.getStringExtra("referer"),
                "cookie" to data.getStringExtra("cookie")))
        }
        return true
    }

    fun cancel() {
        results.cancel()
        val id = requestId
        requestId = null
        val result = pending
        pending = null
        if (id != null) PgyerDownloadActivity.cancel(id)
        result?.success(null)
    }

}
