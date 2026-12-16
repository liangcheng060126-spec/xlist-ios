package io.xlist.share

import android.app.Activity
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.util.concurrent.Executors

class LanShareChannel(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "io.xlist/lan_share")
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    @Volatile private var closed = false
    init {
        RootShareKeepAlive.init(activity.applicationContext)
        channel.setMethodCallHandler { call, result ->
            if (call.method == "rootState") { result.success(RootShareKeepAlive.state()); return@setMethodCallHandler }
            if (call.method == "setRootKeepAlive") {
                val enable = call.argument<Boolean>("enabled") == true
                worker.execute {
                    try {
                        val value = RootShareKeepAlive.setEnabled(activity.applicationContext, enable)
                        main.post { if (!closed) result.success(value) }
                    } catch (error: Exception) {
                        main.post { if (!closed) result.error("ROOT_KEEPALIVE", error.message ?: "Root 保活设置失败", null) }
                    }
                }
                return@setMethodCallHandler
            }
            if (call.method == "state") { result.success(LanShareRuntime.state()); return@setMethodCallHandler }
            if (call.method == "libraryState") { result.success(LanLibraryRuntime.state()); return@setMethodCallHandler }
            if (call.method == "validateLibraryAddress") {
                try {
                    LanLibraryRuntime.validateAddress(call.argument<String>("host") ?: "0.0.0.0", call.argument<Int>("port") ?: 5244)
                    result.success(LanLibraryRuntime.state())
                } catch (error: Exception) { result.error("LAN_SHARE", error.message, null) }
                return@setMethodCallHandler
            }
            if (call.method !in listOf("start", "stop", "startLibrary", "stopLibrary")) { result.notImplemented(); return@setMethodCallHandler }
            val raw = call.argument<String>("source") ?: ""
            worker.execute {
                try {
                    if (call.method == "stop" || call.method == "stopLibrary") {
                        if (call.method == "stopLibrary") LanLibraryRuntime.stop() else LanShareRuntime.stop()
                        if (LanShareRuntime.state()["running"] != true && LanLibraryRuntime.state()["running"] != true)
                            activity.stopService(Intent(activity, LanShareService::class.java))
                        else activity.startService(Intent(activity, LanShareService::class.java))
                    } else {
                        require(raw.length <= if (call.method == "startLibrary") 1024 * 1024 else 65536)
                        if (call.method == "startLibrary") LanLibraryRuntime.start(activity.applicationContext, JSONObject(raw))
                        else LanShareRuntime.start(activity.applicationContext, JSONObject(raw))
                        try {
                            val intent = Intent(activity, LanShareService::class.java)
                            if (Build.VERSION.SDK_INT >= 26) activity.startForegroundService(intent) else activity.startService(intent)
                        } catch (error: Exception) {
                            if (call.method == "startLibrary") LanLibraryRuntime.stop() else LanShareRuntime.stop()
                            throw error
                        }
                    }
                    val state = if (call.method.endsWith("Library")) LanLibraryRuntime.state() else LanShareRuntime.state()
                    main.post { if (!closed) result.success(state) }
                } catch (error: Exception) {
                    // Structural diagnostics only: never source URLs, headers or file names.
                    android.util.Log.e("XlistLanShare", "${error.javaClass.simpleName}/${error.cause?.javaClass?.simpleName}: ${error.stackTrace.firstOrNull { it.className.startsWith("io.xlist.share") }}")
                    val message = if (error is IllegalArgumentException) error.message else "无法开启分享，请检查网络及视频来源"
                    main.post { if (!closed) result.error("LAN_SHARE", message, null) }
                }
            }
        }
    }
    fun close() { closed = true; channel.setMethodCallHandler(null); worker.shutdown() }
}
