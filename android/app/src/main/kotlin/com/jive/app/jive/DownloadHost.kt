package com.jive.app.jive

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.job.JobInfo
import android.app.job.JobScheduler
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/** Main-thread owner for the existing Flutter engine, never a second cache writer. */
object DownloadHost {
    const val CHANNEL = "offline_downloads"
    const val ID = 4021
    const val OPEN = "com.jive.app.jive.OPEN_DOWNLOADS"
    private val handler = Handler(Looper.getMainLooper())
    private var activity: MainActivity? = null
    private var engine: FlutterEngine? = null
    private var bridge: MethodChannel? = null
    private var ready = false
    private var openPending = false
    private var sequence = 0
    var session = 0
        private set
    var progress: DownloadProgress? = null
        private set
    var publisher: DownloadPublisher? = null
        private set
    val active get() = progress != null

    fun retainedEngine(): FlutterEngine? = if (activity == null) engine else null

    fun attach(host: MainActivity, flutter: FlutterEngine) {
        activity = host
        if (engine === flutter) return
        engine = flutter
        val context = host.applicationContext
        bridge = MethodChannel(flutter.dartExecutor.binaryMessenger, "jive/downloads").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "ready" -> {
                        ready = true
                        if (openPending) open()
                    }
                    "start" -> {
                        val accepted = start(context, DownloadProgress.from(call))
                        result.success(accepted)
                        return@setMethodCallHandler
                    }
                    "update" -> if (active) {
                        progress = DownloadProgress.from(call)
                        publisher?.publish(progress!!)
                    }
                    "stop" -> stop(context)
                    else -> {
                        result.notImplemented()
                        return@setMethodCallHandler
                    }
                }
                result.success(null)
            }
        }
    }

    fun open() {
        openPending = !ready
        if (ready) bridge?.invokeMethod("open", null)
    }

    fun pause(id: Int) {
        if (active && session == id) bridge?.invokeMethod("pause", null)
    }

    fun detach(host: MainActivity) {
        if (activity !== host) return
        activity = null
        if (!active) clearEngine()
    }

    private fun clearEngine() {
        bridge?.setMethodCallHandler(null)
        bridge = null
        ready = false
        engine = null
    }

    private fun start(context: Context, initial: DownloadProgress): Boolean {
        if (active) return true
        val host = activity ?: return false
        val id = ++sequence
        session = id
        progress = initial
        try {
            if (Build.VERSION.SDK_INT >= 26) {
                val channel = NotificationChannel(CHANNEL, "离线下载", NotificationManager.IMPORTANCE_LOW)
                channel.setShowBadge(false)
                context.getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
            }
            if (Build.VERSION.SDK_INT >= 34) {
                val extras = android.os.PersistableBundle().apply { putInt("session", id) }
                val job = JobInfo.Builder(ID, ComponentName(context, DownloadJob::class.java))
                    .setUserInitiated(true)
                    // A reachable LAN source may not pass Android's external
                    // validation probe. Dart still gates every task by transport.
                    .setRequiredNetwork(NetworkRequest.Builder()
                        .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                        .build())
                    .setExtras(extras)
                    .build()
                if (context.getSystemService(JobScheduler::class.java).schedule(job) != JobScheduler.RESULT_SUCCESS) {
                    progress = null
                    return false
                }
            } else {
                val intent = Intent(context, DownloadService::class.java).putExtra("session", id)
                if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(intent)
                else context.startService(intent)
            }
        } catch (e: RuntimeException) {
            Log.w("JiveDownload", "Background scheduling unavailable", e)
            progress = null
            return false
        }
        handler.postDelayed({
            if (active && session == id && publisher == null) {
                stop(context)
                bridge?.invokeMethod("interrupted", null)
            }
        }, 15000)
        // A denied notification permission must not block foreground downloads.
        if (Build.VERSION.SDK_INT >= 33 &&
            host.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            val prefs = context.getSharedPreferences(CHANNEL, Context.MODE_PRIVATE)
            if (!prefs.getBoolean("asked", false) && !host.isFinishing) {
                prefs.edit().putBoolean("asked", true).apply()
                host.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), ID)
            }
        }
        return true
    }

    fun connect(id: Int, owner: DownloadPublisher): Boolean {
        val current = progress ?: return false
        if (id != session) return false
        publisher = owner
        owner.publish(current)
        return true
    }

    fun interrupted(owner: DownloadPublisher) {
        if (publisher !== owner) return
        publisher = null
        progress = null
        bridge?.invokeMethod("interrupted", null)
        releaseIfDetached()
    }

    private fun stop(context: Context) {
        val current = publisher
        publisher = null
        progress = null
        if (current != null) current.finishDownload()
        else if (Build.VERSION.SDK_INT >= 34) context.getSystemService(JobScheduler::class.java).cancel(ID)
        releaseIfDetached()
    }

    private fun releaseIfDetached() {
        // Let pending file commits and platform messages drain before teardown.
        handler.postDelayed({
            if (activity == null && !active) {
                val flutter = engine
                clearEngine()
                flutter?.destroy()
            }
        }, 5000)
    }
}
