package io.xlist.proxy

import android.app.Activity
import android.content.Intent
import android.net.VpnService
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.util.concurrent.Executors

class ProxyChannel(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "io.xlist/proxy")
    private val events = EventChannel(messenger, "io.xlist/proxy_events")
    private val storage = ProxyStore(activity)
    private val storageWorker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var pending: MethodChannel.Result? = null
    private var pendingNode: String? = null
    private var closed = false
    private val requestCode = 7613

    init {
        events.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(args: Any?, sink: EventChannel.EventSink) {
                ProxyRuntime.sink = sink
                sink.success(ProxyRuntime.snapshot())
            }
            override fun onCancel(args: Any?) { ProxyRuntime.sink = null }
        })
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "state" -> result.success(ProxyRuntime.snapshot())
                    "load" -> storageTask(result) { storage.load() }
                    "save" -> {
                        val value = call.argument<String>("value") ?: ""
                        storageTask(result) { storage.save(value); null }
                    }
                    "start" -> {
                        check(pending == null)
                        val node = call.argument<String>("node") ?: ""
                        ProxyConfig.validate(JSONObject(node))
                        val permission = VpnService.prepare(activity)
                        if (permission == null) { start(node); result.success(true) }
                        else {
                            pending = result; pendingNode = node
                            activity.startActivityForResult(permission, requestCode)
                        }
                    }
                    "stop" -> {
                        val token = ProxyRuntime.generation.incrementAndGet()
                        val stage = ProxyRuntime.snapshot()["stage"]
                        if (stage == "idle" || stage == "error") {
                            ProxyRuntime.update("stage" to "idle", "error" to "")
                        } else {
                            ProxyRuntime.update("stage" to "stopping", "error" to "")
                            activity.startService(Intent(activity, XlistVpnService::class.java)
                                .setAction(XlistVpnService.STOP).putExtra("generation", token))
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (_: Exception) {
                pending = null; pendingNode = null
                result.error("PROXY", "无法执行代理操作，请检查节点配置和 VPN 授权", null)
            }
        }
    }

    private fun storageTask(result: MethodChannel.Result, block: () -> Any?) {
        storageWorker.execute {
            try { val value = block(); main.post { if (!closed) result.success(value) } }
            catch (_: Exception) { main.post { if (!closed) result.error("STORE", "节点配置读写失败，请重试", null) } }
        }
    }

    private fun start(node: String) {
        val token = ProxyRuntime.generation.incrementAndGet()
        ProxyRuntime.update("stage" to "starting", "nodeId" to JSONObject(node).getString("id"), "error" to "",
            "uploaded" to 0L, "downloaded" to 0L, "uploadRate" to 0L, "downloadRate" to 0L)
        val intent = Intent(activity, XlistVpnService::class.java).setAction(XlistVpnService.START)
            .putExtra("node", node).putExtra("generation", token)
        try {
            if (Build.VERSION.SDK_INT >= 26) activity.startForegroundService(intent) else activity.startService(intent)
        } catch (error: Exception) {
            ProxyRuntime.update("stage" to "error", "error" to "无法启动代理后台服务")
            throw error
        }
    }

    fun onResult(code: Int, resultCode: Int, data: Intent?): Boolean {
        if (code != requestCode) return false
        val reply = pending; val node = pendingNode
        pending = null; pendingNode = null
        if (reply != null) {
            try {
                if (resultCode == Activity.RESULT_OK && node != null) { start(node); reply.success(true) }
                else reply.success(false)
            } catch (_: Exception) { reply.error("PROXY", "无法启动代理服务", null) }
        }
        return true
    }

    fun close() {
        closed = true
        pending?.error("CLOSED", "页面已关闭", null)
        pending = null; pendingNode = null
        ProxyRuntime.sink = null
        channel.setMethodCallHandler(null); events.setStreamHandler(null)
        storageWorker.shutdown()
    }
}
