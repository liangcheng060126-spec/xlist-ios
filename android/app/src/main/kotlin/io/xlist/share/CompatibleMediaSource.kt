package io.xlist.share

import android.content.Context
import com.arthenica.ffmpegkit.*
import org.json.JSONObject
import java.io.ByteArrayInputStream
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/** One cancellable conversion per share; only generated segments are served. */
class CompatibleMediaSource(context: Context, private val raw: LanMediaServer.Source, private val quickStart: Boolean = false) : LanMediaServer.Source {
    companion object {
        private var recovered = false
        @Synchronized private fun directory(context: Context): File {
            val root = File(context.cacheDir, "lan-share-convert")
            if (!recovered) {
                root.listFiles()?.filter { it.name.matches(Regex("[0-9a-f]{32}")) }?.forEach { it.deleteRecursively() }
                recovered = true
            }
            return File(root, UUID.randomUUID().toString().replace("-", "")).apply { mkdirs() }
        }
    }
    private val directory = directory(context)
    private val worker = Executors.newSingleThreadScheduledExecutor()
    private var prefix = ""
    private var input = ""
    private var session: Session? = null
    private var token = 0
    private var closed = false
    private var stage = "analyzing"
    private var mode = CompatibilityPlan.Mode.VIDEO
    private var duration = 0.0
    private var offset = 0.0
    private var error = ""
    private var generation = ""
    private var output: File? = null
    private var forcedVideo = false
    private var preparedAt = System.nanoTime()
    private var processed = 0.0
    private var lastSeekAt = 0L
    private var failure = ""
    private var probeExit = 0
    private var sequentialInput = false

    override fun setBasePath(path: String) { prefix = path; raw.setBasePath(path) }
    fun start(port: Int) {
        input = "http://127.0.0.1:$port${prefix}original"
        FFmpegKitConfig.setLogLevel(Level.AV_LOG_ERROR)
        FFmpegKitConfig.setSessionHistorySize(2)
        FFmpegKitConfig.setAsyncConcurrencyLimit(4)
        FFmpegKitConfig.enableLogCallback { /* Source URLs and headers never go to logcat. */ }
        analyze()
        worker.scheduleWithFixedDelay({ monitor() }, 1, 1, TimeUnit.SECONDS)
    }
    @Synchronized private fun analyze(expanded: Boolean = false) {
        if (closed) return
        val identity = ++token
        stage = "analyzing"; error = ""; failure = ""
        if (!expanded) preparedAt = System.nanoTime()
        val args = mutableListOf("-v", "error", "-rw_timeout", if (expanded) "25000000" else "15000000", "-probesize", if (expanded) "8388608" else "2097152", "-analyzeduration", if (expanded) "10000000" else "3000000")
        if (expanded) args.addAll(listOf("-seekable", "0"))
        args.addAll(listOf("-show_entries", "stream=codec_type,codec_name,pix_fmt,width,height,bit_rate:format=format_name,duration,bit_rate", "-of", "json", input))
        session = FFprobeKit.executeWithArgumentsAsync(args.toTypedArray(), { result ->
            synchronized(this) {
                if (closed || identity != token) return@synchronized
                val output = result.output ?: ""
                probeExit = result.returnCode?.value ?: -1
                try {
                    if (!ReturnCode.isSuccess(result.returnCode)) {
                        failure = ProbeOutput.failure(output)
                        throw IllegalStateException("probe_exit")
                    }
                    failure = "probe_json_invalid"
                    val info = JSONObject(ProbeOutput.json(output))
                    val format = info.optJSONObject("format") ?: JSONObject()
                    duration = format.optString("duration").toDoubleOrNull()?.takeIf { it.isFinite() && it > 0 } ?: 0.0
                    val streams = info.getJSONArray("streams")
                    var video = JSONObject(); var audio = ""
                    for (i in 0 until streams.length()) {
                        val stream = streams.getJSONObject(i)
                        if (stream.optString("codec_type") == "video" && video.length() == 0) video = stream
                        if (stream.optString("codec_type") == "audio" && audio.isEmpty()) audio = stream.optString("codec_name")
                    }
                    failure = "no_video_stream"
                    check(video.length() > 0)
                    if (!expanded && video.optString("pix_fmt").isEmpty()) { analyze(true); return@synchronized }
                    sequentialInput = expanded && format.optString("format_name").contains("matroska")
                    failure = ""
                    android.util.Log.i("XlistLanShare", "probe.ready expanded=$expanded")
                    mode = CompatibilityPlan.choose(format.optString("format_name"), video.optString("codec_name"), audio,
                        video.optString("pix_fmt"), video.optInt("width"), video.optInt("height"), format.optString("bit_rate").toLongOrNull() ?: 0)
                    if (mode == CompatibilityPlan.Mode.ORIGINAL) { stage = "ready"; generation = "original" }
                    else launch(0.0, false)
                } catch (_: Exception) {
                    android.util.Log.w("XlistLanShare", "probe.failed category=$failure exit=$probeExit expanded=$expanded bytes=${output.length}")
                    if (!expanded && failure in listOf("source_timeout", "source_eof", "source_unavailable", "probe_json_invalid")) {
                        analyze(true)
                    } else {
                        stage = "error"
                        error = when (failure) {
                            "source_timeout" -> "读取视频源超时，请检查服务器连接后重试"
                            "source_eof" -> "视频源读取提前中断，请重试或检查服务器文件"
                            "source_unavailable" -> "视频源暂时无法访问，请检查服务器连接后重试"
                            "invalid_media", "no_video_stream" -> "未识别到可播放的视频轨道，请检查源文件"
                            else -> "无法读取视频信息，请重试分享"
                        }
                    }
                }
            }
        }, { /* Retain only FFprobe's bounded session output, no logcat. */ })
    }
    @Synchronized private fun launch(position: Double, force: Boolean) {
        if (closed) return
        token++; val identity = token
        session?.let { FFmpegKit.cancel(it.sessionId) }
        val previous = output
        offset = position; processed = 0.0; forcedVideo = force
        if (force) mode = CompatibilityPlan.Mode.VIDEO
        generation = UUID.randomUUID().toString().replace("-", "").take(12)
        val target = File(directory, generation).apply { mkdirs() }; output = target
        stage = "preparing"; error = ""; preparedAt = System.nanoTime()
        val args = CompatibilityPlan.arguments(input, target.absolutePath, mode, position, sequentialInput).toMutableList()
        if (quickStart) {
            for (key in listOf("-g", "-keyint_min")) {
                val index = args.indexOf(key);if (index >= 0) args[index + 1] = "30"
            }
            args[args.indexOf("-hls_time") + 1] = "1"
        }
        session = FFmpegKit.executeWithArgumentsAsync(args.toTypedArray(), { result ->
            synchronized(this) {
                if (closed || identity != token) { target.deleteRecursively(); return@synchronized }
                if (!ReturnCode.isSuccess(result.returnCode)) {
                    if (!forcedVideo && mode != CompatibilityPlan.Mode.VIDEO) launch(offset, true)
                    else { stage = "error"; error = "兼容转换失败，请重试或使用原流模式" }
                } else if (File(target, "index.m3u8").isFile) stage = "ready"
                else { stage = "error"; error = "视频未生成可播放分片" }
            }
        }, {}, { stats -> synchronized(this) { if (identity == token) processed = stats.time / 1000.0 } })
        // Old sessions delete their own output after their completion callback.
        if (previous != null) worker.schedule({ if (previous != output) previous.deleteRecursively() }, 3, TimeUnit.SECONDS)
    }
    @Synchronized private fun monitor() {
        if (closed) return
        val index = output?.let { File(it, "index.m3u8") }
        if (stage == "preparing" && index?.isFile == true) {
            val manifest = index.readText()
            // Native HLS players need a usable initial window, not a lone segment.
            if (manifest.contains("#EXT-X-ENDLIST") || manifest.lineSequence().count { it.startsWith("#EXTINF:") } >= (if (quickStart) 2 else 3)) stage = "ready"
        }
        if (stage in listOf("analyzing", "preparing") && (System.nanoTime() - preparedAt) > 45_000_000_000L) {
            stage = "error"; error = "视频准备超时，请重试或检查网络"; token++; session?.let { FFmpegKit.cancel(it.sessionId) }
        }
        val size = directory.walkTopDown().filter { it.isFile }.sumOf { it.length() }
        if (size > 192L * 1024 * 1024) {
            stage = "error"; error = "临时缓冲达到上限，请重新分享"; token++; session?.let { FFmpegKit.cancel(it.sessionId) }
        }
    }
    @Synchronized override fun status(): String = JSONObject().put("stage", stage).put("mode", mode.name.lowercase())
        .put("generation", generation).put("duration", duration).put("offset", offset).put("processed", processed).put("error", error)
        .put("failure", failure).put("probeExit", probeExit).put("canConvert", true).toString()
    @Synchronized override fun forceVideo(seconds: Double): Boolean {
        if (closed || stage == "analyzing" || mode == CompatibilityPlan.Mode.VIDEO || !seconds.isFinite() || seconds < 0 || (duration > 0 && seconds >= duration)) return false
        android.util.Log.i("XlistLanShare", "player.codec_fallback mode=${mode.name.lowercase()}")
        launch(seconds, true)
        return true
    }
    @Synchronized override fun seek(seconds: Double): Boolean {
        if (closed || !seconds.isFinite() || seconds < 0 || (duration > 0 && seconds >= duration) || mode == CompatibilityPlan.Mode.ORIGINAL) return false
        if (stage == "analyzing") return false
        val now = System.nanoTime()
        if (now - lastSeekAt < 1_000_000_000L) return false
        lastSeekAt = now
        if (stage == "error" && duration <= 0) analyze() else launch(seconds, forcedVideo)
        return true
    }
    override fun open(resource: String, range: String?, head: Boolean): LanMediaServer.Reply {
        if (resource == "original" || resource.startsWith("r/")) return raw.open(if (resource == "original") "media" else resource, range, head)
        val state: Pair<File?, CompatibilityPlan.Mode> = synchronized(this) { output to mode }
        if (resource == "media" && state.second == CompatibilityPlan.Mode.ORIGINAL) return raw.open(resource, range, head)
        val target: File
        if (resource == "media" || resource.matches(Regex("h/[0-9a-f]{12}/index\\.m3u8"))) {
            target = if (resource == "media") File(state.first ?: return empty(503), "index.m3u8") else File(directory, resource.removePrefix("h/"))
            if (!target.isFile) return empty(503)
            val root = "${prefix}h/${target.parentFile!!.name}/"
            val text = target.readText().lineSequence().joinToString("\n") { if (it.startsWith("seg-") && it.endsWith(".ts")) root + it else it } + "\n"
            val data = text.toByteArray(Charsets.UTF_8)
            return LanMediaServer.Reply(200, "application/vnd.apple.mpegurl", data.size.toLong(), null, false, if (head) null else ByteArrayInputStream(data), null)
        }
        if (!resource.matches(Regex("h/[0-9a-f]{12}/seg-[0-9]+\\.ts"))) return empty(404)
        target = File(directory, resource.removePrefix("h/"))
        if (!target.isFile) return empty(404)
        val selected = try { LanMediaServer.range(range, target.length()) } catch (_: Exception) { return empty(416) }
        val body = if (head) null else target.inputStream().apply { skip(selected[0]) }
        return LanMediaServer.Reply(if (range == null) 200 else 206, "video/mp2t", selected[1],
            if (range == null) null else "bytes ${selected[0]}-${selected[0] + selected[1] - 1}/${target.length()}", true, body, null)
    }
    private fun empty(code: Int) = LanMediaServer.Reply(code, "text/plain", 0, null, false, null, null)
    @Synchronized override fun close() {
        if (closed) return
        closed = true; token++; session?.let { FFmpegKit.cancel(it.sessionId) }; raw.close()
        worker.shutdownNow()
        Thread({
            // Cancellation is asynchronous; avoid deleting files while native I/O is active.
            val deadline = System.nanoTime() + 15_000_000_000L
            while (session?.state == SessionState.RUNNING && System.nanoTime() < deadline) Thread.sleep(100)
            directory.deleteRecursively()
        }, "Xlist-conversion-cleanup").start()
    }
}
