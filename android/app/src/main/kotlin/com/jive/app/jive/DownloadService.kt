package com.jive.app.jive

import android.annotation.TargetApi
import android.app.Service
import android.app.job.JobParameters
import android.app.job.JobService
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import androidx.core.app.NotificationCompat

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

/** Android start IDs cover all requests to this service, including expired download sessions. */
internal class DownloadServiceStarts(
    private val sdk: Int,
    private val promote: (DownloadProgress?) -> Unit,
    private val stopSelfResult: (Int) -> Boolean,
    private val removeForeground: () -> Unit,
) {
    private var latestStartId = 0

    fun received(startId: Int, publishing: Boolean, current: DownloadProgress?) {
        latestStartId = maxOf(latestStartId, startId)
        if (publishing) return

        // Even an expired startForegroundService request must enter foreground.
        // A newer batch may be waiting for its own onStartCommand.
        if (sdk in 26..33) promote(current)
        if (current == null) stop(startId)
    }

    fun finish() = stop(latestStartId)

    private fun stop(startId: Int) {
        if (stopSelfResult(startId)) removeForeground()
    }
}

/** API 24–33. The CPU lock does not turn on the display. */
class DownloadService : Service(), DownloadPublisher {
    private var wakeLock: PowerManager.WakeLock? = null
    private val starts = DownloadServiceStarts(
        sdk = Build.VERSION.SDK_INT,
        promote = ::promote,
        stopSelfResult = ::stopSelfResult,
        removeForeground = { stopForeground(STOP_FOREGROUND_REMOVE) },
    )

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val connected = DownloadHost.connect(intent?.getIntExtra("session", -1) ?: -1, this)
        starts.received(startId, DownloadHost.publisher === this, DownloadHost.progress)
        if (connected && wakeLock == null) {
            wakeLock = getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Jive:Downloads")
                .apply { acquire(6 * 60 * 60 * 1000L) }
        }
        return START_NOT_STICKY
    }

    override fun publish(progress: DownloadProgress) = promote(progress)

    private fun promote(current: DownloadProgress?) {
        val notification = current?.notification(this)
            ?: NotificationCompat.Builder(this, DownloadHost.CHANNEL)
                .setSmallIcon(R.drawable.ic_download)
                .setContentTitle("离线下载")
                .setSilent(true)
                .build()
        startForeground(DownloadHost.ID, notification)
    }

    override fun finishDownload() = starts.finish()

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
