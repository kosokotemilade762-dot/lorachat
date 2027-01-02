package io.github.kosokotemilade762.lorachat

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.util.Log

/**
 * Keeps the app's process running with the screen off, so its Bluetooth link
 * and timers go on (DECISIONS #117). It does nothing itself. The Dart side
 * (BackgroundKeeper) starts it and says what the notification reads.
 */
class BoardLinkService : Service() {
    private var awake: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val note = notification(this, intent?.getStringExtra(TEXT) ?: "")
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(ID, note, ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
            } else {
                startForeground(ID, note)
            }
        } catch (e: RuntimeException) {
            // The app left the screen just now, or lost its Bluetooth permission.
            Log.w("LoRaChat", "background service refused", e)
            stopSelf()
            return START_NOT_STICKY
        }
        running = true
        if (awake == null) {
            // Retries, SOS repeats and live positions run on timers, which
            // stop when the processor sleeps.
            awake = getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "lorachat:board")
                .apply {
                    setReferenceCounted(false)
                    acquire()
                }
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        running = false
        awake?.release()
        awake = null
        super.onDestroy()
    }

    companion object {
        private const val ID = 4271
        private const val CHANNEL = "board_link_v1"
        private const val TEXT = "text"

        @Volatile
        private var running = false

        /** False if Android doesn't allow it right now. */
        fun show(context: Context, text: String): Boolean {
            // Android 14 stops an app that starts this without the permission.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                context.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) !=
                PackageManager.PERMISSION_GRANTED
            ) {
                return false
            }
            if (running) {
                context.getSystemService(NotificationManager::class.java)
                    .notify(ID, notification(context, text))
                return true
            }
            return try {
                // Not startForegroundService: Android kills the app if that one is
                // then refused. This one only works while the app is on screen.
                context.startService(Intent(context, BoardLinkService::class.java).putExtra(TEXT, text)) != null
            } catch (e: RuntimeException) {
                Log.w("LoRaChat", "background service not started", e)
                false
            }
        }

        fun hide(context: Context) {
            context.stopService(Intent(context, BoardLinkService::class.java))
        }

        private fun notification(context: Context, text: String): Notification {
            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.getSystemService(NotificationManager::class.java).createNotificationChannel(
                    NotificationChannel(CHANNEL, "Board connection", NotificationManager.IMPORTANCE_LOW).apply {
                        description = "Shows while LoRaChat keeps your board connected"
                        setShowBadge(false)
                    },
                )
                Notification.Builder(context, CHANNEL)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context).setPriority(Notification.PRIORITY_LOW)
            }
            val open = PendingIntent.getActivity(
                context,
                0,
                Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            return builder
                .setSmallIcon(R.mipmap.ic_launcher)
                .setContentTitle(text)
                .setContentIntent(open)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setShowWhen(false)
                .build()
        }
    }
}
