package io.xlist.share

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import io.xlist.proxy.XlistVpnService
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.net.NetworkInterface

object LanShareRuntime {
    private var server: LanMediaServer? = null
    private var title = ""
    private var generation = 0
    @Volatile private var lastError = ""
    private var conversion: CompatibleMediaSource? = null
    private var browserDecode = true
    private var folderShare = false
    private fun compatibilityAvailable() = android.os.Build.SUPPORTED_ABIS.any { it == "arm64-v8a" || it == "x86_64" }

    private fun addresses(): List<String> = NetworkInterface.getNetworkInterfaces().toList()
        .filter { it.isUp && !it.isLoopback && it.name.matches(Regex("(wlan|wifi|eth|ap|swlan|br|rndis|p2p).*")) }
        .flatMap { it.inetAddresses.toList() }
        .filter { it is java.net.Inet4Address && (it.isSiteLocalAddress || it.isLinkLocalAddress) }
        .map { it.hostAddress!! }.distinct()

    @Synchronized fun state(): Map<String, Any> {
        val current = server
        return mapOf("running" to (current != null), "title" to title,
            "urls" to if (current == null) emptyList<String>() else addresses().map { "http://$it:${current.port()}${current.path()}" },
            "connections" to (current?.connections() ?: 0), "sent" to (current?.sent?.get() ?: 0L), "error" to lastError,
            "folder" to folderShare, "compatibilityAvailable" to compatibilityAvailable(), "conversion" to (conversion?.status()
                ?: if (current != null && folderShare) "{\"stage\":\"ready\",\"mode\":\"folder\"}" else if (current != null && browserDecode) "{\"stage\":\"ready\",\"mode\":\"browser\"}" else ""))
    }

    @Synchronized fun start(context: Context, row: JSONObject) {
        require(addresses().isNotEmpty()) { "请连接 Wi-Fi 或开启手机热点后再分享" }
        val name = row.getString("title").take(200)
        val value = row.getString("url")
        val uri = Uri.parse(value)
        val ext = name.substringAfterLast('.', "").lowercase()
        val type = MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext) ?: "video/mp4"
        val folder = row.optString("kind") == "folder"
        val original: LanMediaServer.Source? = if (folder) null else when (uri.scheme) {
            "http", "https" -> {
                val json = row.optJSONObject("headers") ?: JSONObject()
                val headers = json.keys().asSequence().associateWith { json.getString(it) }
                RemoteMediaSource(value, headers, type)
            }
            "content", "file" -> localSource(context, uri, type)
            else -> throw IllegalArgumentException("暂不支持分享此视频来源")
        }
        val iso = !folder && name.endsWith(".iso", true)
        val raw = if (iso) DvdIsoSource(original!!, row.optBoolean("allowPartialIso", false)).apply {
            try { prepare() } catch (error: Exception) { close();throw error }
        } else original
        val asf = !folder && FolderShareSource.needsCompatibility(name)
        val direct = !asf && (folder || row.optBoolean("browserDecode", true))
        val compatible = asf || (!folder && !direct && row.optBoolean("compatible", true))
        require(!compatible || compatibilityAvailable()) { "当前设备暂不支持自动兼容，请关闭开关使用原流模式" }
        val converter = if (compatible) CompatibleMediaSource(context, raw!!, quickStart = asf) else null
        val directory = row.optJSONObject("directory")
        val playerTemplate = context.assets.open("lan_share/browser-player.html").use { it.bufferedReader().readText() }
        val listing = if (folder) folderSource(context, row, name, playerTemplate, true)
            else if (directory != null) folderSource(context, directory, directory.optString("title", "同目录文件"), playerTemplate, false) else null
        val primary: LanMediaServer.Source = if (folder) listing!! else if (direct) BrowserMediaSource(raw!!) else converter ?: raw!!
        val source: LanMediaServer.Source = if (!folder && listing != null) PlaylistMediaSource(primary, listing) else primary
        val page = if (folder) "folder.html" else if (direct) "browser-player.html" else "index.html"
        var text = context.assets.open("lan_share/$page").use { it.readBytes() }.toString(Charsets.UTF_8)
        if (!folder && !direct && listing != null) {
            val panel = playerTemplate.substringAfter("<!--PLAYLIST_START-->").substringBefore("<!--PLAYLIST_END-->")
            text = text.replace("</head>", "<link rel=\"stylesheet\" href=\"browser-ui.css\"></head>")
                .replace("<footer>", "$panel<footer>")
                .replace("</body>", "<script src=\"player-list.js\"></script></body>")
        }
        if (asf) text = text.replace("手机正在分享", if (iso) "DVD ISO 兼容播放" else "WMV 自动兼容")
        if (iso && raw is DvdIsoSource && raw.missingBytes() > 0) {
            text = text.replace("<!--DIRECTORY_LINK-->", "<p role=\"note\" style=\"color:#ffd180\">正在播放可读取部分，镜像不完整；播到现有内容末尾即停止。</p>")
        }
        val html = text.replace("__TITLE__", escape(name)).replace("__EXT__", if (ext.matches(Regex("[a-z0-9]{1,8}"))) ext else "")
            .replace("__DIRECTORY__", if (!folder && listing != null) "root" else "").replace("__CURRENT__", "")
            .toByteArray(Charsets.UTF_8)
        val allowed = context.assets.open("lan_share/player-assets.json").use { it.bufferedReader().readText() }
            .let { org.json.JSONArray(it) }.let { json -> (0 until json.length()).map { json.getString(it) }.toSet() }
        val next = LanMediaServer(source, { asset ->
            when {
                asset == "index.html" -> html
                asset in listOf("hls.min.js", "browser-player.js", "seek-bar.js", "playback-gestures.js", "player-list.js", "browser-ui.css", "folder.js", "preview.js") || asset in allowed -> context.assets.open("lan_share/$asset").use { it.readBytes() }
                else -> throw java.io.FileNotFoundException("Unknown player asset")
            }
        },
            { socket -> XlistVpnService.protectLanClient(socket) }, { _ -> lastError = "部分连接中断，可在浏览器刷新重试" })
        server?.close()
        server = next; conversion = converter; browserDecode = direct; folderShare = folder; title = name; lastError = ""; generation++
        next.start()
        try { converter?.start(next.port()) } catch (error: Throwable) {
            next.close(); server = null; conversion = null
            throw IllegalStateException("自动兼容组件不可用", error)
        }
    }

    private fun folderSource(context: Context, row: JSONObject, name: String, player: String, children: Boolean): FolderShareSource {
        val value = row.getString("url"); val uri = Uri.parse(value)
        val provider: FolderShareSource.Provider = when (uri.scheme) {
            "http", "https" -> RemoteFolderProvider(row)
            "content" -> LocalFolderProvider(context, value)
            else -> throw IllegalArgumentException("请从服务器或已授权的本地文件夹开启分享")
        }
        val root = FolderShareSource.Entry(if (uri.scheme == "content") value else row.getString("path"), name, true, 0)
        return FolderShareSource(root, AsfAwareProvider(context, provider), player, children).apply { setCompatibilityTemplate(asfCompatibilityPage(context, player)) }
    }

    internal fun localSource(context: Context, uri: Uri, type: String): LanMediaServer.Source {
        // Only the current file is reachable; HTTP paths never accept filesystem paths.
        val file = if (uri.scheme == "file") File(uri.path ?: "").canonicalFile else null
        val size = if (file != null) {
            require(file.isFile && file.canRead()) { "本地视频无法读取" }; file.length()
        } else context.contentResolver.openAssetFileDescriptor(uri, "r")?.use { it.length }
            ?: throw IOException("Cannot open local video")
        return LanMediaServer.Source { resource, range, head ->
            if (resource != "media") LanMediaServer.Reply(404, "text/plain", 0, null, false, null, null)
            else {
                val selected = try { LanMediaServer.range(range, size) } catch (_: IOException) { null }
                if (selected == null) LanMediaServer.Reply(416, type, 0, "bytes */${if (size >= 0) size else "*"}", false, null, null)
                else {
                    val start = selected[0]; val count = selected[1]
                    val contentRange = if (range == null) null else "bytes $start-${start + count - 1}/$size"
                    val input = if (head) null else if (file != null) file.inputStream() else
                        context.contentResolver.openAssetFileDescriptor(uri, "r")?.createInputStream() ?: throw IOException("Cannot open local video")
                    try {
                        if (input != null) {
                            var remaining = start
                            while (remaining > 0) {
                                val skipped = input.skip(remaining)
                                if (skipped > 0) remaining -= skipped else if (input.read() < 0) throw IOException("Unexpected EOF") else remaining--
                            }
                        }
                        LanMediaServer.Reply(if (range == null) 200 else 206, type, count, contentRange, size >= 0, input, null)
                    } catch (error: Exception) { input?.close(); throw error }
                }
            }
        }
    }
    private fun escape(value: String) = value.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace("\"", "&quot;").replace("'", "&#39;")
    @Synchronized fun session(): Int = generation
    @Synchronized fun stop(expected: Int? = null) {
        if (expected != null && expected != generation) return
        server?.close(); server = null; conversion = null; folderShare = false; title = ""; lastError = ""; generation++
    }
}
