package io.xlist.share

import android.app.*
import android.content.Intent
import android.os.Build
import android.os.IBinder
import io.xlist.R

class LanShareService : Service() {
    companion object { const val STOP = "io.xlist.lan.STOP" }
    private var wifiLock: android.net.wifi.WifiManager.WifiLock? = null
    private var wakeLock: android.os.PowerManager.WakeLock? = null
    private var session = -1
    private var explicitStop = false
    private var restoring = false
    override fun onCreate() { super.onCreate(); RootShareKeepAlive.init(applicationContext) }
    override fun onBind(intent: Intent?): IBinder? = null
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action != STOP && LanLibraryRuntime.state()["running"] != true && RootShareKeepAlive.restorable()) {
            showNotification()
            if (!restoring) {
                restoring = true
                Thread {
                    try {
                        RootShareKeepAlive.restore(applicationContext)
                        RootShareKeepAlive.launch()
                        android.os.Handler(mainLooper).post { if (!explicitStop) showNotification() }
                    } catch (_: Exception) {
                        android.os.Handler(mainLooper).post { stopSelf(startId) }
                    } finally { restoring = false }
                }.start()
            }
            return START_STICKY
        }
        if (intent?.action == STOP || (LanShareRuntime.state()["running"] != true && LanLibraryRuntime.state()["running"] != true)) {
            explicitStop = true
            LanShareRuntime.stop(); LanLibraryRuntime.stop(intent?.action == STOP); stopForeground(true); stopSelf(); return START_NOT_STICKY
        }
        showNotification()
        RootShareKeepAlive.launch()
        return if (RootShareKeepAlive.enabled() && LanLibraryRuntime.state()["running"] == true) START_STICKY else START_NOT_STICKY
    }
    private fun showNotification() {
        val manager = getSystemService(NotificationManager::class.java)
        session = LanShareRuntime.session()
        val id = "xlist_lan_share"
        if (Build.VERSION.SDK_INT >= 26) manager.createNotificationChannel(NotificationChannel(id, "局域网分享", NotificationManager.IMPORTANCE_LOW))
        val pendingFlags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        val open = PendingIntent.getActivity(this, 31, packageManager.getLaunchIntentForPackage(packageName), pendingFlags)
        val stop = PendingIntent.getService(this, 32, Intent(this, LanShareService::class.java).setAction(STOP), pendingFlags)
        val notification = (if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, id) else Notification.Builder(this))
            .setSmallIcon(R.mipmap.ic_launcher).setContentTitle(if (LanLibraryRuntime.state()["running"] == true) "Xlist 网页端共享中" else if (LanShareRuntime.state()["folder"] == true) "Xlist 正在分享文件夹" else "Xlist 正在分享视频")
            .setContentText("同一局域网可通过分享链接访问").setOngoing(true).setContentIntent(open)
            .addAction(Notification.Action.Builder(null, "停止分享", stop).build()).build()
        startForeground(9014, notification)
        if (wifiLock == null) {
            val wifi = applicationContext.getSystemService(android.net.wifi.WifiManager::class.java)
            wifiLock = wifi.createWifiLock(android.net.wifi.WifiManager.WIFI_MODE_FULL_HIGH_PERF, "Xlist:lan").apply { setReferenceCounted(false); acquire() }
            val power = getSystemService(android.os.PowerManager::class.java)
            wakeLock = power.newWakeLock(android.os.PowerManager.PARTIAL_WAKE_LOCK, "Xlist:lan").apply { setReferenceCounted(false); acquire() }
        }
    }
    override fun onTaskRemoved(rootIntent: Intent?) {
        if (RootShareKeepAlive.enabled() && LanLibraryRuntime.state()["running"] == true) RootShareKeepAlive.launch()
        super.onTaskRemoved(rootIntent)
    }
    override fun onDestroy() {
        LanShareRuntime.stop(session)
        LanLibraryRuntime.stop(preserveRoot = !explicitStop && RootShareKeepAlive.restorable())
        if (wifiLock?.isHeld == true) wifiLock?.release()
        if (wakeLock?.isHeld == true) wakeLock?.release()
        super.onDestroy()
    }
}
