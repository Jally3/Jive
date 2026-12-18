package com.jive.app.jive

import android.annotation.TargetApi
import android.app.Service
import android.app.job.JobParameters
import android.app.job.JobService
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.IBinder
import android.os.PowerManager

interface DownloadPublisher {
    fun publish(progress: DownloadProgress)
    fun finishDownload()
}

@TargetApi(34)
class DownloadJob : JobService(), DownloadPublisher {
    private var params: JobParameters? = null

    override fun onStartJob(parameters: JobParameters): Boolean {
        params = parameters
        return DownloadHost.connect(parameters.extras.getInt("session"), this)
    }

    override fun publish(progress: DownloadProgress) {
        val job = params ?: return
        setNotification(job, DownloadHost.ID, progress.notification(this), JOB_END_NOTIFICATION_POLICY_REMOVE)
    }

    override fun onStopJob(parameters: JobParameters): Boolean {
        if (params?.extras?.getInt("session") == parameters.extras.getInt("session")) {
            params = null
            DownloadHost.interrupted(this)
        }
        // A new visible user session reconciles interrupted tasks from disk.
        return false
    }

    override fun finishDownload() {
        params?.let { jobFinished(it, false) }
        params = null
    }
}

/** API 24–33. The CPU lock does not turn on the display. */
class DownloadService : Service(), DownloadPublisher {
    private var wakeLock: PowerManager.WakeLock? = null
    private var start = 0
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        start = startId
        if (!DownloadHost.connect(intent?.getIntExtra("session", -1) ?: -1, this)) {
            stopSelf(startId)
        } else if (wakeLock == null) {
            wakeLock = getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Jive:Downloads")
                .apply { acquire(6 * 60 * 60 * 1000L) }
        }
        return START_NOT_STICKY
    }

    override fun publish(progress: DownloadProgress) {
        startForeground(DownloadHost.ID, progress.notification(this))
    }

    override fun finishDownload() {
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf(start)
    }

    override fun onDestroy() {
        wakeLock?.let { if (it.isHeld) it.release() }
        DownloadHost.interrupted(this)
        super.onDestroy()
    }
}

class DownloadPauseReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        DownloadHost.pause(intent.getIntExtra("session", -1))
    }
}
