package com.example.avifone

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat

/** What the download notification shows; [percent] is null while verifying or unpacking. */
data class DownloadNotice(val modelNames: String, val percent: Int?)

/**
 * Foreground service that runs while a model is being downloaded or unpacked. It does none of
 * the work itself: it keeps the process in the foreground, because Android cuts the network
 * connections of a background app a few seconds after the user leaves it or the screen turns
 * off. Without it, large models only download while the app stays open.
 */
class ModelDownloadService : Service() {

    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // Every startForegroundService() must be answered, even if the download is already over.
        try {
            ServiceCompat.startForeground(
                this,
                NOTIFICATION_ID,
                buildNotification(this, notice ?: DownloadNotice("", null)),
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC else 0,
            )
        } catch (e: Exception) {
            // The download itself goes on, as long as the app stays open.
            Log.w(TAG, "Could not enter foreground", e)
            stopSelf()
            return START_NOT_STICKY
        }
        running = this
        if (notice == null) {
            stopSelf()
        } else if (wakeLock == null) {
            wakeLock = getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "AviFone:download")
                .apply {
                    setReferenceCounted(false)
                    acquire(WAKE_LOCK_TIMEOUT_MS)
                }
        }
        return START_NOT_STICKY
    }

    /** Android allows this service type six hours a day; the part file resumes on the next tap. */
    override fun onTimeout(startId: Int, fgsType: Int) = stopSelf()

    override fun onDestroy() {
        if (running === this) running = null
        wakeLock?.takeIf { it.isHeld }?.release()
        wakeLock = null
        super.onDestroy()
    }

    companion object {
        private const val TAG = "ModelDownloadService"
        private const val CHANNEL_ID = "downloads"
        private const val NOTIFICATION_ID = 2
        private const val WAKE_LOCK_TIMEOUT_MS = 6 * 60 * 60 * 1000L

        // Main thread only.
        private var notice: DownloadNotice? = null
        private var running: ModelDownloadService? = null

        /** Starts the service, refreshes its notification, or (null) stops it. Main thread only. */
        fun show(context: Context, next: DownloadNotice?) {
            val wasActive = notice != null
            notice = next
            val service = running
            when {
                // If it's still starting, onStartCommand sees the null and stops.
                next == null -> service?.stopSelf()
                service != null && wasActive -> context.getSystemService(NotificationManager::class.java)
                    .notify(NOTIFICATION_ID, buildNotification(context, next))
                !wasActive -> try {
                    ContextCompat.startForegroundService(context, Intent(context, ModelDownloadService::class.java))
                } catch (e: IllegalStateException) {
                    // ForegroundServiceStartNotAllowedException: the app isn't visible.
                    Log.w(TAG, "Could not start", e)
                }
            }
        }

        private fun buildNotification(context: Context, notice: DownloadNotice): Notification {
            context.getSystemService(NotificationManager::class.java).createNotificationChannel(
                NotificationChannel(
                    CHANNEL_ID,
                    context.getString(R.string.download_channel),
                    NotificationManager.IMPORTANCE_LOW,
                )
            )
            val openApp = PendingIntent.getActivity(
                context, 0,
                Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_IMMUTABLE,
            )
            val percent = notice.percent
            return NotificationCompat.Builder(context, CHANNEL_ID)
                .setSmallIcon(R.drawable.ic_notification)
                .setContentTitle(context.getString(R.string.download_title, notice.modelNames))
                .setContentText(
                    if (percent == null) context.getString(R.string.download_installing) else "$percent %"
                )
                .setProgress(100, percent ?: 0, percent == null)
                .setContentIntent(openApp)
                .setOngoing(true)
                .setSilent(true)
                .setCategory(NotificationCompat.CATEGORY_PROGRESS)
                .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
                .build()
        }
    }
}
