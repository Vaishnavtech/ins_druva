package com.insdruva.app

import android.app.*
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.IBinder
import android.os.PowerManager

/** Keeps the user-started sensor session running while the screen is locked. */
class WalkService : Service() {
    private var lock: PowerManager.WakeLock? = null
    override fun onCreate() {
        super.onCreate()
        val channel = "active_walk"
        val notifications = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val builder = if (Build.VERSION.SDK_INT >= 26) {
            notifications.createNotificationChannel(NotificationChannel(channel, "Active walk", NotificationManager.IMPORTANCE_LOW))
            Notification.Builder(this, channel)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP), PendingIntent.FLAG_IMMUTABLE)
        startForeground(41, builder.setSmallIcon(android.R.drawable.ic_menu_directions)
            .setContentTitle("Druva walk in progress").setContentText("Open your route").setOngoing(true).setContentIntent(open).build())
        lock = (getSystemService(POWER_SERVICE) as PowerManager).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "druva:walk")
        lock?.acquire()
    }
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int) = START_NOT_STICKY
    override fun onBind(intent: Intent?): IBinder? = null
    override fun onDestroy() { lock?.release(); super.onDestroy() }
}
