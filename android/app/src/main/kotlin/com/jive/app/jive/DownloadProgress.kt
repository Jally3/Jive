package com.jive.app.jive

import android.app.Notification
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.text.format.Formatter
import android.view.View
import android.widget.RemoteViews
import androidx.core.app.NotificationCompat
import io.flutter.plugin.common.MethodCall

data class DownloadProgress(
    val running: Int,
    val completed: Int,
    val total: Int,
    val speed: Long,
    val percent: Int,
) {
    companion object {
        fun from(call: MethodCall) = DownloadProgress(
            call.argument<Int>("running")!!,
            call.argument<Int>("completed")!!,
            call.argument<Int>("total")!!,
            call.argument<Number>("speed")!!.toLong(),
            call.argument<Int>("percent")!!,
        )
    }

    fun notification(context: Context): Notification {
        val flags = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        val open = PendingIntent.getActivity(context, 0,
            Intent(context, MainActivity::class.java)
                .setAction(DownloadHost.OPEN)
                .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP), flags)
        val pause = PendingIntent.getBroadcast(context, DownloadHost.session,
            Intent(context, DownloadPauseReceiver::class.java)
                .putExtra("session", DownloadHost.session), flags)
        val title = if (running > 0) "正在下载 $running 集" else "正在准备下载"
        val queued = total - completed - running
        val subtitle = "已完成 $completed/$total 集" + if (queued > 0) " · 排队 $queued 集" else ""
        val rate = Formatter.formatShortFileSize(context, speed) + "/s"
        fun layout(expanded: Boolean) = RemoteViews(context.packageName, R.layout.download_progress).apply {
            setViewVisibility(R.id.download_detail, if (expanded) View.VISIBLE else View.GONE)
            setTextViewText(R.id.download_title, title)
            setTextViewText(R.id.download_detail, subtitle)
            setTextViewText(R.id.download_percent, "$percent%")
            setTextViewText(R.id.download_speed, rate)
            setProgressBar(R.id.download_progress, 100, percent, false)
        }
        return NotificationCompat.Builder(context, DownloadHost.CHANNEL)
            .setSmallIcon(R.drawable.ic_download)
            .setContentTitle(title)
            .setContentText("$rate · $subtitle")
            .setCustomContentView(layout(false))
            .setColor(0xFFF2B84B.toInt())
            .setStyle(NotificationCompat.DecoratedCustomViewStyle())
            .setCustomBigContentView(layout(true))
            .setContentIntent(open)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setShowWhen(false)
            .setCategory(NotificationCompat.CATEGORY_PROGRESS)
            .addAction(0, "全部暂停", pause)
            .addAction(0, "下载管理", open)
            .build()
    }
}
