package io.xlist

import android.content.Context
import android.graphics.Bitmap
import android.net.Uri
import android.media.MediaMetadataRetriever
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.net.URI
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ConcurrentHashMap
import com.arthenica.ffmpegkit.FFmpegKit
import com.arthenica.ffmpegkit.ReturnCode
import io.xlist.share.LanMediaServer
import io.xlist.share.LanShareRuntime
import io.xlist.share.RemoteMediaSource
import io.xlist.share.ThumbnailSource

/** Fetch only video metadata/key frames; never start an audible player for covers. */
class VideoThumbnailChannel(private val context: Context, messenger: BinaryMessenger) {
    private val directory = File(context.cacheDir, "xlist_video_thumbnails").apply { mkdirs() }
    private val channel = MethodChannel(messenger, "io.xlist/video_thumbnail")
    private val main = Handler(Looper.getMainLooper())
    private val executor = ThreadPoolExecutor(2, 2, 30, TimeUnit.SECONDS, ArrayBlockingQueue<Runnable>(8))
    private val sessions = ConcurrentHashMap.newKeySet<Long>()
    private val relays = ConcurrentHashMap.newKeySet<LanMediaServer>()
    @Volatile private var closed = false

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "cacheDirectory" -> result.success(directory.absolutePath)
                "generate" -> {
                    val key = call.argument<String>("key") ?: ""
                    val url = call.argument<String>("url") ?: ""
                    val headers = call.argument<Map<String, String>>("headers") ?: emptyMap()
                    val format = call.argument<String>("format") ?: ""
                    val uri = try { URI(url) } catch (_: Exception) { null }
                    val remote = uri?.scheme in listOf("http", "https")
                    val local = uri?.scheme in listOf("file", "content")
                    if (closed || !key.matches(Regex("[a-f0-9]{64}")) || uri == null ||
                        (!remote && !local) || (remote && (uri.host.isNullOrEmpty() || uri.userInfo != null)) ||
                        (uri.scheme == "file" && !uri.host.isNullOrEmpty())) {
                        result.success(null)
                    } else {
                        try {
                            executor.execute {
                                val path = generate(key, url, headers, format)
                                main.post { if (!closed) result.success(path) }
                            }
                        } catch (_: Exception) { result.success(null) }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun generate(key: String, url: String, headers: Map<String, String>, format: String): String? {
        if (closed) return null
        val output = File(directory, "$key.jpg")
        if (output.isFile && output.length() > 0) return output.absolutePath
        val avi = format.equals("avi", true) || Uri.parse(url).path.orEmpty().endsWith(".avi", true)
        if (format.equals("iso", true)) return null
        // AVI codecs such as MPEG-4/MSMPEG4/MJPEG cannot depend on the system retriever.
        val compatible = Build.SUPPORTED_ABIS.any { it == "arm64-v8a" || it == "x86_64" }
        return if (avi && compatible) generateCompatible(key, url, headers) else
            generateSystem(key, url, headers) ?: generateCompatible(key, url, headers)
    }

    private fun generateCompatible(key: String, url: String, headers: Map<String, String>): String? {
        if (Build.SUPPORTED_ABIS.none { it == "arm64-v8a" || it == "x86_64" }) return null
        val output = File(directory, "$key.jpg")
        var relay: LanMediaServer? = null
        var temporary: File? = null
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(15)
        return try {
            val uri = Uri.parse(url)
            val raw = if (uri.scheme in listOf("http", "https"))
                RemoteMediaSource(url, headers, "video/x-msvideo") else
                LanShareRuntime.localSource(context, uri, "application/octet-stream")
            val budget = ThumbnailSource(raw, 16L * 1024 * 1024)
            val activeRelay = try { LanMediaServer(budget, { throw java.io.FileNotFoundException() },
                { it.inetAddress.isLoopbackAddress }, {}, "127.0.0.1", 0, false) }
            catch (error: Exception) { budget.close();throw error }
            relay = activeRelay
            relays.add(activeRelay);activeRelay.start()
            val input = "http://127.0.0.1:${activeRelay.port()}${activeRelay.path()}media"
            for (position in listOf("1", "0")) {
                if (closed || System.nanoTime() >= deadline) break
                temporary?.delete();temporary = File.createTempFile("frame-", ".tmp", directory)
                val args = arrayOf("-hide_banner", "-nostdin", "-loglevel", "error", "-y",
                    "-rw_timeout", "5000000", "-probesize", "1048576", "-analyzeduration", "2000000",
                    "-threads", "1", "-ss", position, "-i", input,
                    "-map", "0:v:0", "-an", "-sn", "-dn", "-frames:v", "1",
                    "-vf", "scale=w='min(320,iw)':h='min(320,ih)':force_original_aspect_ratio=decrease",
                    "-threads", "1", "-c:v", "mjpeg", "-q:v", "4", "-f", "image2", temporary.absolutePath)
                val done = CountDownLatch(1)
                val session = FFmpegKit.executeWithArgumentsAsync(args, { done.countDown() }, {}, {})
                sessions.add(session.sessionId)
                try {
                    val completed = done.await(maxOf(1L, deadline - System.nanoTime()), TimeUnit.NANOSECONDS)
                    if (!completed || closed) { FFmpegKit.cancel(session.sessionId);break }
                    if (ReturnCode.isSuccess(session.returnCode) && temporary.length() > 0) {
                        // Reject corrupt/empty outputs before adding them to the shared cache.
                        val dimensions = android.graphics.BitmapFactory.Options().apply { inJustDecodeBounds = true }
                        android.graphics.BitmapFactory.decodeFile(temporary.absolutePath, dimensions)
                        if (dimensions.outWidth > 0 && dimensions.outHeight > 0 && temporary.renameTo(output)) {
                            prune(output);return output.absolutePath
                        }
                    }
                } finally {
                    if (session.returnCode == null) FFmpegKit.cancel(session.sessionId)
                    sessions.remove(session.sessionId)
                }
            }
            null
        } catch (_: Exception) { null }
        catch (_: LinkageError) { null }
        finally {
            // Closing the loopback relay releases outstanding range reads. Original
            // credentials only go through RemoteMediaSource's same-origin policy.
            relay?.let { it.close();relays.remove(it) };temporary?.delete()
        }
    }

    private fun generateSystem(key: String, url: String, headers: Map<String, String>): String? {
        val output = File(directory, "$key.jpg")
        if (output.isFile && output.length() > 0) return output.absolutePath
        val retriever = MediaMetadataRetriever()
        var frame: Bitmap? = null
        var scaled: Bitmap? = null
        var temporary: File? = null
        return try {
            if (Uri.parse(url).scheme in listOf("content", "file")) retriever.setDataSource(context, Uri.parse(url))
            else retriever.setDataSource(url, headers)
            frame = if (Build.VERSION.SDK_INT >= 27) {
                retriever.getScaledFrameAtTime(1_000_000, MediaMetadataRetriever.OPTION_CLOSEST_SYNC, 320, 320)
                    ?: retriever.getScaledFrameAtTime(0, MediaMetadataRetriever.OPTION_CLOSEST_SYNC, 320, 320)
            } else {
                retriever.getFrameAtTime(1_000_000, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                    ?: retriever.getFrameAtTime(0, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
            }
            val image = frame ?: return null
            val ratio = minOf(1.0, 320.0 / maxOf(image.width, image.height))
            scaled = if (ratio < 1.0) Bitmap.createScaledBitmap(image,
                maxOf(1, (image.width * ratio).toInt()), maxOf(1, (image.height * ratio).toInt()), true) else image
            temporary = File.createTempFile("frame-", ".tmp", directory)
            val compressed = temporary.outputStream().use { scaled!!.compress(Bitmap.CompressFormat.JPEG, 80, it) }
            if (!compressed || !temporary.renameTo(output)) return null
            prune(output)
            output.absolutePath
        } catch (_: Exception) {
            null // Do not log private signed URLs, headers or directory passwords.
        } finally {
            temporary?.delete()
            if (scaled !== frame) scaled?.recycle()
            frame?.recycle()
            try { retriever.release() } catch (_: Exception) { }
        }
    }

    @Synchronized private fun prune(keep: File) {
        val files = directory.listFiles()?.filter { it.extension == "jpg" } ?: return
        var bytes = files.sumOf { it.length() }
        for (file in files.sortedBy { it.lastModified() }) {
            if (bytes <= 64L * 1024 * 1024) break
            if (file != keep) { val length = file.length(); if (file.delete()) bytes -= length }
        }
    }

    fun close() {
        closed = true
        channel.setMethodCallHandler(null)
        sessions.forEach { FFmpegKit.cancel(it) };relays.forEach { it.close() };relays.clear()
        executor.shutdownNow()
    }
}
