package com.jive.app.jive

import java.net.URI
import java.net.URLDecoder

/** Revocation also covers a queued Activity that has not reached onCreate yet. */
class PgyerDownloadSession {
    private var active: String? = null
    fun start(id: String) { active = id }
    fun isActive(id: String): Boolean = active == id
    fun cancel(id: String) { if (active == id) active = null }
}

/** Request codes are never reused during this process, including bridge recreation. */
class PgyerDownloadResults {
    private var active: Int? = null
    fun start(): Int {
        check(nextCode <= 0xffff) { "Download page request limit reached" }
        return (nextCode++).also { active = it }
    }
    fun finish(code: Int): Boolean {
        if (active != code) return false
        active = null
        return true
    }
    fun cancel() { active = null }
    companion object { private var nextCode = 0x4a56 }
}

object PgyerDownloadPolicy {
    fun isPage(url: String): Boolean = runCatching {
        val uri = URI(url)
        uri.scheme == "https" && uri.host == "www.pgyer.com" && uri.userInfo == null &&
            uri.port in listOf(-1, 443) && uri.rawQuery == null && uri.rawFragment == null &&
            Regex("/(?:app/view/)?[a-fA-F0-9]{32}").matches(uri.rawPath)
    }.getOrDefault(false)

    fun isDownload(url: String): Boolean = runCatching {
        val uri = URI(url)
        val host = uri.host?.lowercase() ?: ""
        uri.scheme == "https" && uri.userInfo == null && uri.port in listOf(-1, 443) &&
            uri.rawFragment == null && (host.endsWith(".pgyer.com") || host == "pgyer-apps-cfw.appmeme.com") &&
            uri.rawQuery.orEmpty().split('&').none {
                Regex("(?:_?api_?key|user_?key|buildpassword)", RegexOption.IGNORE_CASE)
                    .matches(URLDecoder.decode(it.substringBefore('='), "UTF-8"))
            }
    }.getOrDefault(false)
}
