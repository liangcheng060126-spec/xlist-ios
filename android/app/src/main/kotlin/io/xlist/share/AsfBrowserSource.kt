package io.xlist.share

import android.content.Context
import org.json.JSONObject
import java.io.ByteArrayInputStream
import java.io.IOException
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit

/** Per-file WMV compatibility, requested only by its browser page. Downloads stay original. */
internal class AsfBrowserSource(private val context: Context,
    private val downloadFactory: (() -> LanMediaServer.Source)? = null,
    private val factory: () -> LanMediaServer.Source) : LanMediaServer.Source {
    companion object { private val active = mutableSetOf<AsfBrowserSource>() }
    private var converter: CompatibleMediaSource? = null
    private var prepareFailure: Exception? = null
    private var idle: ScheduledExecutorService? = null
    private var prefix = ""
    private var port = 0
    private var closed = false
    private var touched = System.nanoTime()
    override fun setBasePath(path: String) { prefix = path }
    override fun setServerPort(value: Int) { port = value }

    @Synchronized private fun current(): CompatibleMediaSource {
        check(!closed) { "共享已停止" }
        touched = System.nanoTime()
        prepareFailure?.let { throw it }
        converter?.let { return it }
        require(port > 0) { "分享服务尚未就绪" }
        check(android.os.Build.SUPPORTED_ABIS.any { it == "arm64-v8a" || it == "x86_64" }) { "此设备暂不支持兼容播放，请下载后播放" }
        synchronized(active) {
            if (active.size >= 2) throw IOException("同时最多两路兼容播放，请先关闭其他兼容播放页面稍后重试")
            active.add(this)
        }
        var raw: LanMediaServer.Source? = null
        try {
            raw = factory()
            val next = CompatibleMediaSource(context, raw, quickStart = true)
            next.setBasePath(prefix)
            converter = next
            next.start(port)
            idle = Executors.newSingleThreadScheduledExecutor().apply {
                scheduleWithFixedDelay({ synchronized(this@AsfBrowserSource) {
                    if (System.nanoTime() - touched > 30_000_000_000L) release()
                } }, 10, 10, TimeUnit.SECONDS)
            }
            return next
        } catch (error: Exception) {
            prepareFailure = error
            converter?.close();converter = null;raw?.close()
            synchronized(active) { active.remove(this) }
            throw error
        }
    }
    private fun release() {
        converter?.close();converter = null
        idle?.shutdownNow();idle = null
        synchronized(active) { active.remove(this) }
    }
    @Synchronized override fun status(): String = try { current().status() } catch (error: Exception) {
        JSONObject().put("stage", "error").put("mode", "video").put("canConvert", false)
            .put("error", if (error is IOException || error is IllegalStateException) error.message else "WMV 兼容播放无法启动，请重试").toString()
    }
    override fun open(resource: String, range: String?, head: Boolean): LanMediaServer.Reply {
        if (resource == "status") {
            val bytes = status().toByteArray()
            return LanMediaServer.Reply(200, "application/json; charset=utf-8", bytes.size.toLong(), null, false,
                if (head) null else ByteArrayInputStream(bytes), null)
        }
        if (resource == "media") {
            // An explicit download never starts a conversion or changes its bytes.
            val raw = (downloadFactory ?: factory)();raw.setBasePath(prefix)
            try {
                val reply = raw.open("media", range, head)
                return LanMediaServer.Reply(reply.status, reply.type, reply.length, reply.contentRange, reply.seekable, reply.body,
                    java.io.Closeable { try { reply.close() } finally { raw.close() } })
            } catch (error: Exception) { raw.close();throw error }
        }
        return current().open(resource, range, head)
    }
    @Synchronized override fun seek(seconds: Double): Boolean {
        converter?.let { touched = System.nanoTime();return it.seek(seconds) }
        // An invalid disc must not be reparsed by every two-second status poll.
        // Only an explicit reconnect at the start retries failed preparation.
        if (prepareFailure == null || seconds != 0.0 || closed) return false
        prepareFailure = null
        return try { current();true } catch (_: Exception) { false }
    }
    @Synchronized override fun forceVideo(seconds: Double): Boolean = converter?.forceVideo(seconds) ?: false
    @Synchronized override fun close() { closed = true;prepareFailure = null;release() }
}

internal class AsfAwareProvider(private val context: Context, private val delegate: FolderShareSource.Provider) : FolderShareSource.Provider {
    override fun list(directory: FolderShareSource.Entry, page: Int) = delegate.list(directory, page)
    override fun file(entry: FolderShareSource.Entry): LanMediaServer.Source = when {
        entry.name.endsWith(".iso", true) -> AsfBrowserSource(context, downloadFactory = { delegate.file(entry) }) {
            val dvd = DvdIsoSource(delegate.file(entry))
            try { dvd.prepare();dvd } catch (error: Exception) { dvd.close();throw error }
        }
        FolderShareSource.needsCompatibility(entry.name) -> AsfBrowserSource(context) { delegate.file(entry) }
        else -> delegate.file(entry)
    }
    override fun close() = delegate.close()
}

internal fun asfCompatibilityPage(context: Context, player: String): String {
    val panel = player.substringAfter("<!--PLAYLIST_START-->").substringBefore("<!--PLAYLIST_END-->")
    return context.assets.open("lan_share/index.html").use { it.bufferedReader().readText() }
        .replace("手机正在分享", "自动兼容播放")
        .replace("<footer>", "$panel<footer>")
        .replace("</body>", "<script src=\"player-list.js\"></script></body>")
}
