package com.jive.app.jive

import android.annotation.SuppressLint
import android.app.Activity
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.graphics.Color
import android.net.http.SslError
import android.os.Bundle
import android.util.Log
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.SslErrorHandler
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import java.lang.ref.WeakReference
import java.net.URI

class PgyerDownloadActivity : Activity() {
    private var web: WebView? = null
    private var completed = false
    private var requestId = ""

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        requestId = intent.getStringExtra("requestId") ?: ""
        val page = intent.getStringExtra("page") ?: ""
        if (!PgyerDownloadPolicy.isPage(page) || !session.isActive(requestId)) { finish(); return }
        current = WeakReference(this)
        setResult(RESULT_CANCELED)
        val layout = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.rgb(22, 22, 26))
            fitsSystemWindows = true
        }
        val bar = LinearLayout(this)
        val close = Button(this).apply { text = "关闭"; setOnClickListener { finish() } }
        bar.addView(close)
        val title = TextView(this).apply {
            text = "蒲公英下载"; textSize = 18f; setTextColor(Color.WHITE)
            setPadding(16, 16, 16, 16)
        }
        bar.addView(title)
        layout.addView(bar)
        val hint = TextView(this).apply {
            text = "请点击页面中的下载按钮"; textSize = 14f; setTextColor(Color.LTGRAY)
            setPadding(16, 8, 16, 16)
        }
        layout.addView(hint)
        try {
            val view = WebView(this)
            web = view
            view.settings.apply {
                javaScriptEnabled = true
                domStorageEnabled = true
                allowFileAccess = false
                allowContentAccess = false
                mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
                setSupportMultipleWindows(false)
            }
            if (applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0) {
                WebView.setWebContentsDebuggingEnabled(true)
            }
            CookieManager.getInstance().setAcceptThirdPartyCookies(view, true)
            view.webViewClient = object : WebViewClient() {
                override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                    if (!request.isForMainFrame) return false
                    val allowed = PgyerDownloadPolicy.isDownload(request.url.toString())
                    if (!allowed) hint.text = "请在当前页面下载，或关闭后使用浏览器"
                    return !allowed
                }
                override fun onReceivedSslError(view: WebView, handler: SslErrorHandler, error: SslError) {
                    handler.cancel()
                    hint.text = "安全连接失败，请关闭后重试"
                }
                override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
                    if (request.isForMainFrame) hint.text = "页面加载失败，请关闭后重试"
                }
            }
            view.setDownloadListener { url, agent, _, _, length ->
                if (completed || isFinishing || !PgyerDownloadPolicy.isDownload(url) ||
                    length > AppUpdatePolicy.MAX_APK_BYTES) {
                    hint.text = "下载地址暂不可用，请重试"
                    return@setDownloadListener
                }
                completed = true
                // Only retrieve cookies belonging to the actual download URL.
                val cookie = CookieManager.getInstance().getCookie(url)
                Log.i("JivePublicDownload", "resolved host=${URI(url).host} bytes=$length")
                setResult(RESULT_OK, Intent().putExtra("requestId", requestId)
                    .putExtra("url", url).putExtra("userAgent", agent)
                    .putExtra("referer", page).putExtra("cookie", cookie))
                finish()
            }
            layout.addView(view, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
            setContentView(layout)
            view.loadUrl(page)
        } catch (e: Exception) {
            hint.text = "当前设备无法打开下载页面，请关闭后使用浏览器"
            setContentView(layout)
        }
    }

    @Deprecated("Uses WebView navigation before closing")
    override fun onBackPressed() {
        if (web?.canGoBack() == true) web?.goBack() else super.onBackPressed()
    }

    override fun onDestroy() {
        web?.stopLoading()
        web?.setDownloadListener(null)
        (web?.parent as? ViewGroup)?.removeView(web)
        web?.destroy()
        web = null
        if (current?.get() === this) current = null
        super.onDestroy()
    }

    companion object {
        private val session = PgyerDownloadSession()
        private var current: WeakReference<PgyerDownloadActivity>? = null
        fun allow(id: String) { session.start(id) }
        fun cancel(id: String) {
            session.cancel(id)
            current?.get()?.let { activity -> if (activity.requestId == id) activity.finish() }
        }
    }
}
