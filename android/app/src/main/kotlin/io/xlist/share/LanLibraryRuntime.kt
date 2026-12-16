package io.xlist.share

import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract as D
import io.xlist.proxy.XlistVpnService
import org.json.JSONArray
import org.json.JSONObject
import java.net.Inet4Address
import java.net.NetworkInterface

/** Independent fixed-port library. Single-file/folder sharing can run alongside it. */
object LanLibraryRuntime {
    private var server: LanMediaServer? = null
    private var host = "0.0.0.0"
    private var error = ""
    private var stoppedByUser = false
    private fun addresses(): List<String> = NetworkInterface.getNetworkInterfaces().toList()
        .filter { it.isUp && !it.isLoopback && it.name.matches(Regex("(wlan|wifi|eth|ap|swlan|br|rndis|p2p).*")) }
        .flatMap { it.inetAddresses.toList() }
        .filter { it is Inet4Address && (it.isSiteLocalAddress || it.isLinkLocalAddress) }
        .map { it.hostAddress!! }.distinct()

    @Synchronized fun state(): Map<String, Any> {
        val active = server
        val available = addresses()
        val addresses = available.filter { host == "0.0.0.0" || it == host }
        return mapOf("running" to (active != null), "error" to error, "stoppedByUser" to stoppedByUser,
            "availableAddresses" to available,
            "urls" to if (active == null) emptyList<String>() else addresses.map { "http://$it:${active.port()}/" },
            "connections" to (active?.connections() ?: 0), "sent" to (active?.sent?.get() ?: 0L))
    }

    fun validateAddress(address: String, port: Int) {
        require(port in 1024..65535) { "端口范围为 1024–65535" }
        val available = addresses()
        require(address == "0.0.0.0" || address in available) {
            "填写的 IP 未分配给本手机。请点选下方当前 IP 或使用自动识别；固定新 IP 需在 Wi-Fi 或路由器中设置。"
        }
    }

    @Synchronized fun start(context: Context, config: JSONObject) {
        val available = addresses()
        require(available.isNotEmpty()) { "请连接 Wi-Fi 或开启手机热点后再共享" }
        val address = config.optString("host", "0.0.0.0")
        val port = config.optInt("port", 5244)
        validateAddress(address, port)
        val rows = config.optJSONArray("mounts") ?: JSONArray()
        require(rows.length() <= 2000) { "共享入口过多，请减少收藏后重试" }
        val mounts = mutableListOf<LibraryFolderProvider.Mount>()
        for (index in 0 until rows.length()) {
            val row = rows.getJSONObject(index)
            require(row.optString("group") in listOf("servers", "favorites"))
            val uri = Uri.parse(row.getString("url"))
            require(uri.scheme in listOf("http", "https") && !uri.host.isNullOrEmpty())
            val root = FolderShareSource.Entry(row.getString("path"), row.getString("title").take(200), row.optBoolean("isDirectory", true), row.optLong("size"))
            mounts.add(LibraryFolderProvider.Mount(row.getString("group"), root) { AsfAwareProvider(context, RemoteFolderProvider(row)) })
        }
        // Read only the roots already granted in the phone application. Open lazily.
        val roots = JSONArray(context.getSharedPreferences("local_files", Context.MODE_PRIVATE).getString("roots", "[]"))
        for (index in 0 until roots.length()) {
            val row = roots.getJSONObject(index); val tree = Uri.parse(row.getString("treeUri"))
            val uri = D.buildDocumentUriUsingTree(tree, D.getTreeDocumentId(tree)).toString()
            mounts.add(LibraryFolderProvider.Mount("local", FolderShareSource.Entry(uri, row.optString("name", "本地文件夹"), true, 0)) { AsfAwareProvider(context, LocalFolderProvider(context, uri)) })
        }
        val player = context.assets.open("lan_share/browser-player.html").use { it.bufferedReader().readText() }
        val library = LibraryFolderProvider(mounts)
        val source = FolderShareSource(FolderShareSource.Entry("home", "Xlist", true, 0), library, player)
        source.setCompatibilityTemplate(asfCompatibilityPage(context, player))
        val session = if (config.optBoolean("restoreCapabilities")) config.getString("librarySession") else java.util.UUID.randomUUID().toString()
        config.put("librarySession", session)
        if (config.optBoolean("restoreCapabilities")) {
            RootShareKeepAlive.capabilities(session).forEach { node ->
                library.restoreEntry(node.entry); source.restoreNode(node)
            }
        }
        source.setSnapshotListener { nodes -> RootShareKeepAlive.saveCapabilities(session, nodes) }
        val allowed = context.assets.open("lan_share/player-assets.json").use { JSONArray(it.bufferedReader().readText()) }
            .let { json -> (0 until json.length()).map { json.getString(it) }.toSet() }
        // Rebinding an unchanged fixed port requires closing the previous listener.
        if (server?.port() == port) { server?.close(); server = null }
        try {
            val next = LanMediaServer(source, { asset ->
                when {
                    asset == "index.html" -> context.assets.open("lan_share/library.html").use { it.readBytes() }
                    asset in listOf("hls.min.js", "browser-player.js", "seek-bar.js", "playback-gestures.js", "player-list.js", "browser-ui.css", "folder.js", "library.js", "preview.js") || asset in allowed -> context.assets.open("lan_share/$asset").use { it.readBytes() }
                    else -> throw java.io.FileNotFoundException()
                }
            }, { socket ->
                (address == "0.0.0.0" || socket.localAddress.isLoopbackAddress || socket.localAddress.hostAddress == address) &&
                    XlistVpnService.protectLanClient(socket)
            }, { _ -> }, "0.0.0.0", port, true)
            server?.close(); server = next; host = address; error = ""; stoppedByUser = false; next.start()
            RootShareKeepAlive.remember(context, config)
        } catch (failure: Exception) {
            source.close();error = "启动失败，请检查端口是否被占用"
            throw IllegalArgumentException(error, failure)
        }
    }
    @Synchronized fun stop(user: Boolean = false, preserveRoot: Boolean = false) {
        if (!preserveRoot) RootShareKeepAlive.stopActive()
        server?.close();server = null;error = "";if (user) stoppedByUser = true
    }
}
