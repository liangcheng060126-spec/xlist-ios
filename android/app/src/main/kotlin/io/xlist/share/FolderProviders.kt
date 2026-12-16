package io.xlist.share

import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract as D
import android.webkit.MimeTypeMap
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.ConcurrentHashMap

/** Credentials and provider paths are a snapshot kept only inside the phone. */
internal class RemoteFolderProvider(private val row: JSONObject) : FolderShareSource.Provider {
    private val server = URL(row.getString("url").trimEnd('/') + "/")
    private val root = row.getString("path")
    private val requests = ConcurrentHashMap.newKeySet<HttpURLConnection>()
    @Volatile private var closed = false
    @Volatile private var sessionToken = row.optString("token")
    private var loginAttempted = false
    init {
        require(server.protocol in listOf("http", "https") && server.host.isNotEmpty() && server.userInfo == null)
        require(root.startsWith('/') && root.split('/').none { it == "." || it == ".." || it.contains('\\') || it.contains('\u0000') })
    }
    private fun scoped(path: String) {
        require(path == root || path.startsWith(if (root == "/") "/" else "$root/"))
        require(path.split('/').none { it == "." || it == ".." || it.contains('\\') || it.contains('\u0000') })
    }
    private fun request(endpoint: String, body: JSONObject, token: String = ""): JSONObject {
        if (closed) throw IOException("Share stopped")
        val connection = URL(server, endpoint).openConnection() as HttpURLConnection
        requests.add(connection)
        try {
            if (closed) throw IOException("Share stopped")
            connection.instanceFollowRedirects = false
            connection.connectTimeout = 12000; connection.readTimeout = 20000
            connection.requestMethod = "POST"; connection.doOutput = true
            connection.setRequestProperty("Content-Type", "application/json")
            connection.setRequestProperty("Accept-Encoding", "identity")
            val headers = row.optJSONObject("headers") ?: JSONObject()
            for (key in headers.keys()) {
                if (key.equals("User-Agent", true) || key.equals("Accept-Language", true)) connection.setRequestProperty(key, headers.getString(key))
            }
            if (token.isNotEmpty()) connection.setRequestProperty("Authorization", token)
            val bytes = body.toString().toByteArray()
            connection.setFixedLengthStreamingMode(bytes.size)
            connection.outputStream.use { it.write(bytes) }
            if (connection.responseCode != 200) throw IOException("Directory request failed")
            val output = java.io.ByteArrayOutputStream()
            connection.inputStream.use { input ->
                val buffer = ByteArray(16384)
                while (true) {
                    val count = input.read(buffer); if (count < 0) break
                    if (output.size() + count > 4 * 1024 * 1024) throw IOException("Directory response too large")
                    output.write(buffer, 0, count)
                }
            }
            return JSONObject(output.toString("UTF-8"))
        } finally { requests.remove(connection); connection.disconnect() }
    }
    @Synchronized private fun login() {
        if (loginAttempted || ((row.optString("username").isEmpty() || row.optString("username") == "guest") && row.optString("loginPassword").isEmpty())) return
        loginAttempted = true
        val result = request("api/auth/login", JSONObject().put("username", row.optString("username")).put("password", row.optString("loginPassword")))
        if (result.optInt("code") != 200) throw IOException("Login unavailable; connect this server on phone and refresh library")
        sessionToken = result.getJSONObject("data").getString("token")
    }
    private fun password(path: String): String {
        val saved = row.optJSONObject("passwords") ?: return row.optString("password")
        var current = path
        while (true) {
            if (saved.has(current)) return saved.getString(current)
            if (current == "/") return ""
            current = current.substringBeforeLast('/', "").ifEmpty { "/" }
        }
    }
    private fun api(endpoint: String, path: String, page: Int = 1): JSONObject {
        scoped(path)
        if (sessionToken.isEmpty()) login()
        val body = JSONObject().put("path", path).put("password", password(path))
            .put("page", page).put("per_page", FolderShareSource.PAGE_SIZE).put("refresh", false)
        var result = request("api/fs/$endpoint", body, sessionToken)
        if (result.optInt("code") == 401 && !loginAttempted) {
            login();result = request("api/fs/$endpoint", body, sessionToken)
        }
        if (result.optInt("code") != 200) throw IOException("Directory unavailable; check login or folder password")
        return result.getJSONObject("data")
    }
    override fun list(directory: FolderShareSource.Entry, page: Int): FolderShareSource.Listing {
        val data = api("list", directory.key, page)
        val content = data.optJSONArray("content") ?: JSONArray()
        if (content.length() > FolderShareSource.PAGE_SIZE) throw IOException("Server ignored pagination")
        val entries = (0 until content.length()).map { index ->
            val item = content.getJSONObject(index); val name = item.getString("name")
            require(name.isNotEmpty() && name != "." && name != ".." && !name.contains('/') && !name.contains('\\') && !name.contains('\u0000'))
            val path = directory.key.trimEnd('/') + "/" + name; scoped(path)
            FolderShareSource.Entry(path, name, item.optBoolean("is_dir"), item.optLong("size"))
        }
        val more = if (data.has("total")) page.toLong() * FolderShareSource.PAGE_SIZE < data.optLong("total") else content.length() == FolderShareSource.PAGE_SIZE
        return FolderShareSource.Listing(entries, more)
    }
    override fun file(entry: FolderShareSource.Entry): LanMediaServer.Source {
        val data = api("get", entry.key)
        if (data.optBoolean("is_dir")) throw IOException("Not a file")
        val raw = data.optString("raw_url")
        val url = if (raw.isNotEmpty()) URL(server, raw) else {
            val encoded = entry.key.split('/').joinToString("/") { Uri.encode(it) }
            URL(server.toString().trimEnd('/') + "/d" + encoded + if (data.optString("sign").isEmpty()) "" else "?sign=" + Uri.encode(data.getString("sign")))
        }
        val provider = data.optString("provider")
        val headers = linkedMapOf<String, String>()
        val defaults = row.optJSONObject("headers") ?: JSONObject()
        for (key in defaults.keys()) if (key.equals("User-Agent", true) || key.equals("Accept-Language", true)) headers[key] = defaults.getString(key)
        val host = url.host.lowercase()
        if (provider.startsWith("Aliyundrive", true) || host == "aliyundrive.net" || host.endsWith(".aliyundrive.net") || host == "alipan.com" || host.endsWith(".alipan.com")) headers["Referer"] = "https://www.aliyundrive.com/"
        if (provider.startsWith("Baidu", true) || host == "baidupcs.com" || host.endsWith(".baidupcs.com")) headers["User-Agent"] = "pan.baidu.com"
        val sameOrigin = url.protocol == server.protocol && url.host.equals(server.host, true) && url.port == server.port
        if (sameOrigin) {
            if (sessionToken.isNotEmpty()) headers["Authorization"] = sessionToken
            headers.putIfAbsent("Referer", server.toString())
        }
        val type = MimeTypeMap.getSingleton().getMimeTypeFromExtension(entry.name.substringAfterLast('.', "").lowercase()) ?: "application/octet-stream"
        return RemoteMediaSource(url.toString(), headers, type)
    }
    override fun close() { closed = true; requests.forEach { it.disconnect() }; requests.clear() }
}

internal class LocalFolderProvider(private val context: Context, rootValue: String) : FolderShareSource.Provider {
    private val resolver = context.contentResolver
    private val selected = Uri.parse(rootValue)
    init {
        require(selected.scheme == "content" && D.isTreeUri(selected))
        val roots = JSONArray(context.getSharedPreferences("local_files", Context.MODE_PRIVATE).getString("roots", "[]"))
        val allowed = (0 until roots.length()).any {
            val saved = Uri.parse(roots.getJSONObject(it).getString("treeUri"))
            saved.authority == selected.authority && D.getTreeDocumentId(saved) == D.getTreeDocumentId(selected)
        }
        require(allowed) { "请先在本地文件中授权此文件夹" }
        val treeRoot = D.buildDocumentUriUsingTree(selected, D.getTreeDocumentId(selected))
        require(D.getDocumentId(selected) == D.getTreeDocumentId(selected) || D.isChildDocument(resolver, treeRoot, selected))
        resolver.query(selected, arrayOf(D.Document.COLUMN_MIME_TYPE), null, null, null)?.use {
            require(it.moveToFirst() && it.getString(0) == D.Document.MIME_TYPE_DIR)
        } ?: throw IOException("Folder unavailable")
    }
    private fun document(key: String): Uri {
        val uri = Uri.parse(key)
        require(uri.scheme == "content" && uri.authority == selected.authority && D.isTreeUri(uri) && D.getTreeDocumentId(uri) == D.getTreeDocumentId(selected))
        require(D.getDocumentId(uri) == D.getDocumentId(selected) || D.isChildDocument(resolver, selected, uri))
        return uri
    }
    override fun list(directory: FolderShareSource.Entry, page: Int): FolderShareSource.Listing {
        val uri = document(directory.key)
        val children = D.buildChildDocumentsUriUsingTree(uri, D.getDocumentId(uri))
        val projection = arrayOf(D.Document.COLUMN_DOCUMENT_ID, D.Document.COLUMN_DISPLAY_NAME, D.Document.COLUMN_MIME_TYPE, D.Document.COLUMN_SIZE)
        val entries = mutableListOf<FolderShareSource.Entry>(); var more = false
        resolver.query(children, projection, null, null, null)?.use { cursor ->
            cursor.moveToPosition((page - 1) * FolderShareSource.PAGE_SIZE - 1)
            while (cursor.moveToNext()) {
                if (entries.size == FolderShareSource.PAGE_SIZE) { more = true; break }
                val child = D.buildDocumentUriUsingTree(uri, cursor.getString(0)); document(child.toString())
                entries.add(FolderShareSource.Entry(child.toString(), cursor.getString(1), cursor.getString(2) == D.Document.MIME_TYPE_DIR, if (cursor.isNull(3)) 0 else cursor.getLong(3)))
            }
        } ?: throw IOException("Folder unavailable")
        return FolderShareSource.Listing(entries, more)
    }
    override fun file(entry: FolderShareSource.Entry): LanMediaServer.Source {
        val uri = document(entry.key)
        val type = resolver.getType(uri) ?: "application/octet-stream"
        return LanShareRuntime.localSource(context, uri, type)
    }
}
