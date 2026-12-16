package io.xlist.share

import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.UUID
import java.util.concurrent.Executors

/** Native DVD stream for the existing IJK player; only a loopback capability URL is returned. */
class DiscMediaChannel(private val context: Context, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "io.xlist/disc_media")
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val sessions = linkedMapOf<String, LanMediaServer>()
    @Volatile private var closed = false
    init { channel.setMethodCallHandler { call, result ->
        if (call.method !in listOf("open", "close")) { result.notImplemented();return@setMethodCallHandler }
        worker.execute {
            var dvd: DvdIsoSource? = null
            try {
                check(!closed)
                if (call.method == "close") {
                    sessions.remove(call.argument<String>("session"))?.close()
                    main.post { if (!closed) result.success(null) }
                } else {
                    val value = call.argument<String>("url") ?: ""
                    val uri = Uri.parse(value)
                    val raw = when (uri.scheme) {
                        "http", "https" -> RemoteMediaSource(value, call.argument<Map<String, String>>("headers") ?: emptyMap(), "application/octet-stream")
                        "content", "file" -> LanShareRuntime.localSource(context, uri, "application/octet-stream")
                        else -> throw IllegalArgumentException("不支持此 ISO 来源")
                    }
                    dvd = DvdIsoSource(raw, call.argument<Boolean>("allowPartial") == true);dvd.prepare()
                    val missing = dvd.missingBytes()
                    val next = LanMediaServer(dvd, { throw java.io.FileNotFoundException() }, { it.inetAddress.isLoopbackAddress }, {}, "127.0.0.1", 0, false)
                    dvd = null
                    if (closed) { next.close();return@execute }
                    val id = UUID.randomUUID().toString()
                    if (sessions.size >= 2) sessions.remove(sessions.keys.first())?.close()
                    sessions[id] = next;next.start()
                    val response = mapOf("session" to id, "url" to "http://127.0.0.1:${next.port()}${next.path()}media",
                        "partial" to (missing > 0), "missingBytes" to missing)
                    main.post { if (!closed) result.success(response) }
                }
            } catch (error: Exception) {
                dvd?.close()
                val message = if (error is java.io.IOException) error.message else "无法解析 DVD ISO，请检查镜像及服务器链接"
                val code = if (error is DvdIsoSource.IncompleteException) "DVD_ISO_INCOMPLETE" else "DVD_ISO"
                main.post { if (!closed) result.error(code, message, null) }
            }
        }
    } }
    fun close() {
        closed = true;channel.setMethodCallHandler(null)
        worker.execute { sessions.values.forEach { it.close() };sessions.clear() }
        worker.shutdown()
    }
}
