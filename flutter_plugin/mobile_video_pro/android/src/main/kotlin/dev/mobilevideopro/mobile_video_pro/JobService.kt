package dev.mobilevideopro.mobile_video_pro

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat

/**
 * The background-job foreground service (M4, AI Studio jobs):
 * while a long export runs as a "background job", this service
 * keeps the process alive with an ongoing notification, and
 * posts the completion notification when the job finishes —
 * "Your edit is ready" / "Your edit couldn't be finished"
 * (the toolbox job_tools.py notification titles).
 *
 * The service does no work itself: the export keeps running in
 * the app process exactly as a foreground export does. The
 * service is what lets Android keep that process alive when the
 * user switches apps or locks the phone. Closing the project
 * (or the app) still ends the job — the app says so honestly.
 *
 * Type: dataSync (the export is user-initiated data processing
 * producing a file), declared in the plugin manifest with the
 * FOREGROUND_SERVICE_DATA_SYNC permission.
 */
class JobService : Service() {

    companion object {
        const val CHANNEL_ONGOING = "vydra_jobs"
        const val CHANNEL_DONE = "vydra_jobs_done"
        const val NOTIF_ONGOING = 4711
        const val NOTIF_DONE = 4712
        const val ACTION_START = "dev.mobilevideopro.mobile_video_pro.JOB_START"
        const val ACTION_UPDATE = "dev.mobilevideopro.mobile_video_pro.JOB_UPDATE"
        const val ACTION_FINISH = "dev.mobilevideopro.mobile_video_pro.JOB_FINISH"
        const val EXTRA_TITLE = "title"
        const val EXTRA_TEXT = "text"
        const val EXTRA_PROGRESS = "progress"
        const val EXTRA_SUCCESS = "success"
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(
        intent: Intent?,
        flags: Int,
        startId: Int
    ): Int {
        when (intent?.action) {
            ACTION_START, ACTION_UPDATE -> {
                val title = intent.getStringExtra(EXTRA_TITLE)
                    ?: "Vydra"
                val text = intent.getStringExtra(EXTRA_TEXT)
                    ?: "Working…"
                val progress = intent.getIntExtra(EXTRA_PROGRESS, -1)
                ensureChannel(
                    CHANNEL_ONGOING,
                    "Background jobs",
                    NotificationManager.IMPORTANCE_LOW,
                    "Progress of edits running in the background"
                )
                val notification = buildOngoing(title, text, progress)
                if (Build.VERSION.SDK_INT >= 34) {
                    startForeground(
                        NOTIF_ONGOING,
                        notification,
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
                    )
                } else {
                    startForeground(NOTIF_ONGOING, notification)
                }
            }
            ACTION_FINISH -> {
                val success =
                    intent.getBooleanExtra(EXTRA_SUCCESS, false)
                val text = intent.getStringExtra(EXTRA_TEXT) ?: ""
                ensureChannel(
                    CHANNEL_DONE,
                    "Finished edits",
                    NotificationManager.IMPORTANCE_DEFAULT,
                    "An edit that ran in the background has finished"
                )
                val manager = getSystemService(
                    NotificationManager::class.java
                )
                manager?.notify(
                    NOTIF_DONE,
                    buildDone(
                        if (success) {
                            "Your edit is ready"
                        } else {
                            "Your edit couldn't be finished"
                        },
                        text
                    )
                )
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
            }
        }
        return START_NOT_STICKY
    }

    private fun ensureChannel(
        id: String,
        name: String,
        importance: Int,
        description: String
    ) {
        if (Build.VERSION.SDK_INT < 26) return
        val manager = getSystemService(NotificationManager::class.java)
            ?: return
        if (manager.getNotificationChannel(id) == null) {
            val channel = NotificationChannel(id, name, importance)
            channel.description = description
            manager.createNotificationChannel(channel)
        }
    }

    private fun contentIntent(): PendingIntent? {
        val launch = packageManager.getLaunchIntentForPackage(packageName)
            ?: return null
        return PendingIntent.getActivity(
            this,
            0,
            launch,
            PendingIntent.FLAG_UPDATE_CURRENT or
                PendingIntent.FLAG_IMMUTABLE
        )
    }

    private fun smallIcon(): Int {
        val icon = applicationInfo.icon
        return if (icon != 0) {
            icon
        } else {
            android.R.drawable.stat_sys_upload
        }
    }

    private fun buildOngoing(
        title: String,
        text: String,
        progress: Int
    ): Notification {
        val builder = NotificationCompat.Builder(this, CHANNEL_ONGOING)
            .setSmallIcon(smallIcon())
            .setContentTitle(title)
            .setContentText(text)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
        if (progress >= 0) {
            builder.setProgress(100, progress.coerceIn(0, 100), false)
        } else {
            builder.setProgress(0, 0, true)
        }
        contentIntent()?.let { builder.setContentIntent(it) }
        return builder.build()
    }

    private fun buildDone(title: String, text: String): Notification {
        val builder = NotificationCompat.Builder(this, CHANNEL_DONE)
            .setSmallIcon(smallIcon())
            .setContentTitle(title)
            .setContentText(text)
            .setAutoCancel(true)
            .setPriority(NotificationCompat.PRIORITY_DEFAULT)
        contentIntent()?.let { builder.setContentIntent(it) }
        return builder.build()
    }
}
