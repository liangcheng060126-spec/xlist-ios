package io.xlist.share

import android.content.Context
import android.util.AtomicFile
import org.json.JSONObject
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/** Opt-in, package-scoped root helper. The HTTP server remains under the app UID. */
object RootShareKeepAlive {
    private var context: Context? = null
    private val worker = Executors.newSingleThreadExecutor()
    private val snapshotLock = Any()
    private fun prefs() = context!!.getSharedPreferences("lan_root_keepalive", Context.MODE_PRIVATE)
    private fun file(name: String) = File(context!!.filesDir, "lan-root-$name")
    fun init(value: Context) { context = value.applicationContext }
    fun enabled() = context != null && prefs().getBoolean("enabled", false)
    fun restorable() = enabled() && file("run").isFile && file("snapshot").isFile
    fun state(): Map<String, Any> {
        if (context == null) return mapOf("enabled" to false, "active" to false)
        val heartbeat = file("heartbeat")
        val active = restorable() && heartbeat.isFile && System.currentTimeMillis() - heartbeat.lastModified() < 35000
        val failure = prefs().getString("error", "").orEmpty()
        val inactive = enabled() && file("snapshot").isFile && !file("run").isFile
        return mapOf("enabled" to enabled(), "active" to active,
            "error" to if (failure.isNotEmpty()) failure else if (inactive) "保活已停止，点击刷新共享内容可重新启动" else "")
    }
    private fun quote(value: String) = "'" + value.replace("'", "'\\''") + "'"
    private fun root(command: String): String {
        val process = ProcessBuilder("su", "-c", command).redirectErrorStream(true).start()
        val output = StringBuilder()
        val reader = Thread { process.inputStream.bufferedReader().useLines { lines -> lines.forEach { if (output.length < 65536) output.append(it).append('\n') } } }.apply { isDaemon = true; start() }
        if (!process.waitFor(45, TimeUnit.SECONDS)) { process.destroyForcibly(); throw IllegalStateException("Root 授权超时，请在 Root 管理器允许 Xlist 后重试") }
        reader.join(1000)
        if (process.exitValue() != 0) throw IllegalStateException("Root 操作未获允许，请在 Root 管理器授权 Xlist")
        return output.toString()
    }
    fun remember(value: Context, row: JSONObject) {
        init(value)
        val saved = JSONObject(row.toString()).put("restoreProxy", io.xlist.proxy.ProxyRuntime.snapshot()["stage"] in listOf("running", "starting"))
        synchronized(snapshotLock) { saveSnapshot(saved) }
        val portFile = file("port.new");portFile.writeText(row.getInt("port").toString());check(portFile.renameTo(file("port")))
    }
    private fun saveSnapshot(row: JSONObject) {
        val atomic = AtomicFile(file("snapshot")); val output = atomic.startWrite()
        try { output.write(row.toString().toByteArray());atomic.finishWrite(output) }
        catch (error: Exception) { atomic.failWrite(output);throw error }
    }
    fun saveCapabilities(session: String, nodes: List<FolderShareSource.SavedNode>) {
        synchronized(snapshotLock) {
            if (!file("snapshot").isFile) return
            try {
                if (JSONObject(file("snapshot").readText()).optString("librarySession") != session) return
                val rows = org.json.JSONArray()
                nodes.forEach { node -> rows.put(JSONObject().put("id", node.id).put("parent", node.parent).put("key", node.entry.key)
                    .put("name", node.entry.name).put("directory", node.entry.directory).put("size", node.entry.size)) }
                val bytes = JSONObject().put("session", session).put("nodes", rows).toString().toByteArray()
                if (bytes.size > 16 * 1024 * 1024) return
                val atomic = AtomicFile(file("caps"));val stream = atomic.startWrite()
                try { stream.write(bytes);atomic.finishWrite(stream) } catch (e: Exception) { atomic.failWrite(stream) }
            } catch (_: Exception) { /* Failed persistence must not fail a live directory request. */ }
        }
    }
    fun capabilities(session: String): List<FolderShareSource.SavedNode> = synchronized(snapshotLock) {
        try {
            val saved = file("caps")
            if (!saved.isFile || saved.length() > 16 * 1024 * 1024) return@synchronized emptyList()
            val row = JSONObject(saved.readText())
            if (row.optString("session") != session) return@synchronized emptyList()
            val nodes = row.getJSONArray("nodes")
            require(nodes.length() <= 20000)
            (0 until nodes.length()).map {
                val n = nodes.getJSONObject(it)
                FolderShareSource.SavedNode(n.getString("id"),n.getString("parent"),
                    FolderShareSource.Entry(n.getString("key"),n.getString("name"),n.getBoolean("directory"),n.getLong("size")))
            }
        } catch (_: Exception) { emptyList() }
    }
    fun proxyChanged(value: Context, enable: Boolean) {
        init(value)
        synchronized(snapshotLock) {
            if (file("snapshot").isFile) {
                try { saveSnapshot(JSONObject(file("snapshot").readText()).put("restoreProxy", enable)) } catch (_: Exception) {}
            }
        }
    }
    fun restore(value: Context) {
        init(value)
        require(restorable()) { "共享恢复已取消" }
        val row = synchronized(snapshotLock) { JSONObject(file("snapshot").readText()) }
        if (row.optBoolean("restoreProxy") && io.xlist.proxy.ProxyRuntime.snapshot()["stage"] != "running") {
            require(android.net.VpnService.prepare(value) == null) { "请打开 Xlist 重新授权原代理，再恢复共享" }
            val stored = JSONObject(io.xlist.proxy.ProxyStore(value).load())
            val nodes = stored.getJSONArray("nodes")
            val node = (0 until nodes.length()).map { nodes.getJSONObject(it) }.firstOrNull { it.optString("id") == stored.optString("selectedId") }
                ?: throw IllegalStateException("原代理节点不可用，请在 Xlist 中重新选择")
            val generation = io.xlist.proxy.ProxyRuntime.generation.incrementAndGet()
            io.xlist.proxy.ProxyRuntime.update("stage" to "starting", "nodeId" to node.getString("id"), "error" to "")
            val intent = android.content.Intent(value, io.xlist.proxy.XlistVpnService::class.java)
                .setAction(io.xlist.proxy.XlistVpnService.START).putExtra("node", node.toString()).putExtra("generation", generation)
            if (android.os.Build.VERSION.SDK_INT >= 26) value.startForegroundService(intent) else value.startService(intent)
            for (attempt in 0 until 30) {
                if (io.xlist.proxy.ProxyRuntime.snapshot()["stage"] != "starting") break
                Thread.sleep(500)
            }
            check(io.xlist.proxy.ProxyRuntime.snapshot()["stage"] == "running") { "原代理尚未恢复，请打开 Xlist 检查节点" }
        }
        require(restorable()) { "共享恢复已取消" }
        LanLibraryRuntime.start(value, row.put("restoreCapabilities", true))
    }
    fun setEnabled(value: Context, enable: Boolean): Map<String, Any> {
        init(value)
        if (enable) {
            require(root("id -u").trim() == "0") { "Xlist 尚未获得 Root 授权" }
            val packageName = value.packageName
            if (!prefs().getBoolean("enabled", false)) {
                val existing = root("cmd deviceidle whitelist").lineSequence().any { it.split(',').contains(packageName) }
                prefs().edit().putBoolean("addedWhitelist", !existing).commit()
                if (!existing) root("cmd deviceidle whitelist +$packageName")
            }
            prefs().edit().putBoolean("enabled", true).putString("error", "").commit()
            if (LanLibraryRuntime.state()["running"] == true) launch()
        } else {
            prefs().edit().putBoolean("enabled", false).commit()
            stopActive(false)
            try {
                if (prefs().getBoolean("addedWhitelist", false)) root("cmd deviceidle whitelist -${value.packageName}")
                prefs().edit().putBoolean("addedWhitelist", false).putString("error", "").commit()
            } catch (failure: Exception) {
                prefs().edit().putString("error", "保活已关闭；电池白名单未能撤销，请恢复 Root 授权后重试关闭").commit()
                throw failure
            }
        }
        return state()
    }
    fun launch() {
        if (!enabled() || !file("snapshot").isFile) return
        worker.execute {
            try {
                if (!enabled() || !file("snapshot").isFile) return@execute
                // An existing healthy helper already follows updated snapshots.
                if (state()["active"] == true) return@execute
                val ctx = context!!; val directory = ctx.filesDir.canonicalPath
                file("guard.sh").writeText(ctx.assets.open("lan_share/root-guard.sh").use { it.bufferedReader().readText() })
                file("run").writeText("enabled")
                val uid = ctx.applicationInfo.uid
                root("setsid sh ${quote(file("guard.sh").path)} ${quote(directory)} ${quote(ctx.packageName)} $uid ${uid / 100000} </dev/null >/dev/null 2>&1 &")
                prefs().edit().putString("error", "").commit()
            } catch (failure: Exception) {
                file("run").delete()
                prefs().edit().putString("error", "Root 保活启动失败，请检查 Xlist 的 Root 授权").commit()
            }
        }
    }
    fun stopActive(forget: Boolean = true) {
        if (context == null) return
        file("run").delete();file("heartbeat").delete()
        if (forget) { file("snapshot").delete();file("caps").delete() }
        // The helper checks this marker every 10 seconds and restores OOM state.
    }
}
