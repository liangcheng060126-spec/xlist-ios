package io.xlist.proxy

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.VpnService
import android.os.Build
import android.os.ParcelFileDescriptor
import io.xlist.R
import libv2ray.CoreCallbackHandler
import libv2ray.CoreController
import libv2ray.Libv2ray
import org.json.JSONObject
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit

class XlistVpnService : VpnService() {
    private val worker = Executors.newSingleThreadScheduledExecutor()
    private var core: CoreController? = null
    private var tun: ParcelFileDescriptor? = null
    private var transport: ProtectedTransport? = null
    private var timer: ScheduledFuture<*>? = null
    private var uploaded = 0L
    private var downloaded = 0L
    private var lastSample = 0L
    private var session = -1
    companion object {
        const val START = "io.xlist.proxy.START"
        const val STOP = "io.xlist.proxy.STOP"
        @Volatile private var active: XlistVpnService? = null
        // Only accepted LAN-sharing responses bypass TUN. Upstream video requests
        // still use the application's normal proxy routes.
        fun protectLanClient(socket: java.net.Socket): Boolean = active?.protect(socket) ?: true
    }

    override fun onCreate() { super.onCreate(); active = this }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        latestStartId = startId
        if (intent == null) { stopSelfResult(startId); return START_NOT_STICKY }
        val token = if (intent.action == STOP && !intent.hasExtra("generation")) {
            ProxyRuntime.generation.incrementAndGet().also { ProxyRuntime.update("stage" to "stopping") }
        } else intent.getIntExtra("generation", -1)
        if (intent.action == STOP) {
            io.xlist.share.RootShareKeepAlive.proxyChanged(applicationContext, false)
            worker.execute { finish(token, startId, "") }
            return START_NOT_STICKY
        }
        if (intent.action != START) { stopSelfResult(startId); return START_NOT_STICKY }
        io.xlist.share.RootShareKeepAlive.proxyChanged(applicationContext, true)
        showNotification()
        val nodeString = intent.getStringExtra("node") ?: ""
        worker.execute {
            if (token != ProxyRuntime.generation.get()) return@execute
            cleanup()
            session = token
            try {
                val node = JSONObject(nodeString)
                ProxyConfig.validate(node)
                val connectivity = getSystemService(ConnectivityManager::class.java)
                val physical = connectivity.allNetworks.filter { network ->
                    connectivity.getNetworkCapabilities(network)?.let {
                        it.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
                            it.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
                    } == true
                }.sortedByDescending { network ->
                    connectivity.getNetworkCapabilities(network)?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true
                }.firstOrNull() ?: error("No underlying network")
                // Bootstrap the node on the underlying network, before installing our default route.
                val endpoint = physical.getAllByName(node.getString("address")).firstOrNull()
                    ?: error("Node DNS failed")
                if (token != ProxyRuntime.generation.get()) return@execute
                transport = ProtectedTransport(this, endpoint, node.getInt("port")) {
                    if (session == ProxyRuntime.generation.get() && ProxyRuntime.snapshot()["error"] != "节点连接失败，请检查节点或网络") {
                        ProxyRuntime.update("error" to "节点连接失败，请检查节点或网络")
                    }
                }
                val builder = Builder().setSession("Xlist · 仅本软件")
                    .setMtu(1500).addAddress("172.30.255.1", 30).addAddress("fdfe:dcba:9876::1", 126)
                    .addRoute("0.0.0.0", 0).addRoute("::", 0)
                    .addDnsServer(node.optString("dns", "1.1.1.1"))
                    .addAllowedApplication(packageName)
                if (Build.VERSION.SDK_INT >= 29) builder.setMetered(false)
                tun = builder.establish() ?: error("VPN permission missing")
                Libv2ray.initCoreEnv(filesDir.absolutePath, "")
                core = Libv2ray.newCoreController(object : CoreCallbackHandler {
                    override fun startup(): Long = 0
                    override fun shutdown(): Long = 0
                    override fun onEmitStatus(code: Long, message: String?): Long = 0
                })
                val bridge = transport!!
                core!!.startLoop(ProxyConfig.build(node, endpoint.hostAddress!!, bridge.port, bridge.password), tun!!.fd)
                check(core!!.isRunning)
                if (token != ProxyRuntime.generation.get()) { cleanup(); return@execute }
                uploaded = 0; downloaded = 0; lastSample = System.nanoTime()
                ProxyRuntime.update("stage" to "running", "error" to "", "coreVersion" to Libv2ray.checkVersionX())
                timer = worker.scheduleWithFixedDelay({ sample(token) }, 1, 1, TimeUnit.SECONDS)
            } catch (_: Exception) {
                finish(token, startId, "代理启动失败，请检查节点配置、VPN 授权或网络")
            }
        }
        return START_NOT_STICKY
    }

    private fun sample(token: Int) {
        if (token != ProxyRuntime.generation.get()) return
        try {
            val now = System.nanoTime()
            val seconds = (now - lastSample) / 1_000_000_000.0
            lastSample = now
            var down = 0L; var up = 0L
            for (entry in (core?.queryAllOutboundTrafficStats() ?: "").split(';')) {
                val parts = entry.split(',')
                if (parts.size != 3 || parts[0] != "proxy") continue
                val bytes = parts[2].toLongOrNull()?.coerceAtLeast(0) ?: continue
                if (parts[1] == "downlink") down += bytes
                if (parts[1] == "uplink") up += bytes
            }
            uploaded += up; downloaded += down
            ProxyRuntime.update("uploadRate" to (up / seconds).toLong(), "downloadRate" to (down / seconds).toLong(),
                "uploaded" to uploaded, "downloaded" to downloaded)
        } catch (_: Exception) { /* A failed sample must not tear down an otherwise usable tunnel. */ }
    }

    private fun cleanup() {
        timer?.cancel(false); timer = null
        transport?.close(); transport = null
        try { core?.stopLoop() } catch (_: Exception) {}
        core = null
        try { tun?.close() } catch (_: Exception) {}
        tun = null
    }

    private fun finish(token: Int, startId: Int, error: String) {
        if (token < session) return
        cleanup()
        if (token != ProxyRuntime.generation.get()) return
        ProxyRuntime.update("stage" to if (error.isEmpty()) "idle" else "error", "error" to error,
            "uploadRate" to 0L, "downloadRate" to 0L)
        stopForeground(true)
        stopSelfResult(startId)
    }

    override fun onRevoke() {
        val token = ProxyRuntime.generation.incrementAndGet()
        worker.execute { finish(token, latestStartId, "VPN 已被系统或其他 VPN 应用断开") }
        super.onRevoke()
    }
    private var latestStartId = 0

    override fun onDestroy() {
        if (active === this) active = null
        worker.execute {
            cleanup()
            if (session == ProxyRuntime.generation.get() && ProxyRuntime.snapshot()["stage"] in listOf("starting", "running", "stopping")) {
                ProxyRuntime.update("stage" to "error", "error" to "代理服务已停止，请重新开启",
                    "uploadRate" to 0L, "downloadRate" to 0L)
            }
        }
        worker.shutdown()
        super.onDestroy()
    }

    private fun showNotification() {
        val manager = getSystemService(NotificationManager::class.java)
        val channelId = "xlist_proxy"
        if (Build.VERSION.SDK_INT >= 26) manager.createNotificationChannel(
            NotificationChannel(channelId, "Xlist 内置代理", NotificationManager.IMPORTANCE_LOW))
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        val open = PendingIntent.getActivity(this, 19, packageManager.getLaunchIntentForPackage(packageName), flags)
        val stop = PendingIntent.getService(this, 20, Intent(this, XlistVpnService::class.java).setAction(STOP), flags)
        val notification = (if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, channelId) else Notification.Builder(this))
            .setSmallIcon(R.mipmap.ic_launcher).setContentTitle("Xlist 内置代理")
            .setContentText("仅代理本软件（包含局域网连接）").setOngoing(true).setContentIntent(open)
            .addAction(Notification.Action.Builder(null, "断开", stop).build()).build()
        startForeground(9013, notification)
    }
}
