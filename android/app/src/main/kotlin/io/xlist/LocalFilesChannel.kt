package io.xlist

import android.app.Activity
import android.content.ClipData
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract as D
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.FileNotFoundException
import java.util.concurrent.Executors

class LocalFilesChannel(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "io.xlist/local_files")
    private val prefs = activity.getSharedPreferences("local_files", 0)
    private val executor = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var pending: MethodChannel.Result? = null
    private val requestCode = 4321
    private fun roots() = JSONArray(prefs.getString("roots", "[]"))
    private fun root(tree: Uri) = D.buildDocumentUriUsingTree(tree, D.getTreeDocumentId(tree))

    private fun document(value: String): Uri {
        val uri = Uri.parse(value)
        require(uri.scheme == "content" && D.isTreeUri(uri))
        val saved = roots()
        val tree = (0 until saved.length()).map { Uri.parse(saved.getJSONObject(it).getString("treeUri")) }
            .firstOrNull { it.authority == uri.authority && D.getTreeDocumentId(it) == D.getTreeDocumentId(uri) }
            ?: throw SecurityException("Folder not authorized")
        require(D.getDocumentId(uri) == D.getTreeDocumentId(tree) || D.isChildDocument(activity.contentResolver, root(tree), uri))
        return uri
    }

    private fun entry(uri: Uri): Map<String, Any?> {
        val projection = arrayOf(D.Document.COLUMN_DISPLAY_NAME, D.Document.COLUMN_MIME_TYPE,
            D.Document.COLUMN_SIZE, D.Document.COLUMN_LAST_MODIFIED)
        activity.contentResolver.query(uri, projection, null, null, null)?.use { c ->
            if (c.moveToFirst()) return mapOf("uri" to uri.toString(), "name" to c.getString(0),
                "mime" to c.getString(1), "isDirectory" to (c.getString(1) == D.Document.MIME_TYPE_DIR),
                "size" to if (c.isNull(2)) 0L else c.getLong(2),
                "modified" to if (c.isNull(3)) 0L else c.getLong(3), "accessible" to true)
        }
        throw FileNotFoundException()
    }

    private fun list(uri: Uri): List<Map<String, Any?>> {
        val children = D.buildChildDocumentsUriUsingTree(uri, D.getDocumentId(uri))
        val projection = arrayOf(D.Document.COLUMN_DOCUMENT_ID, D.Document.COLUMN_DISPLAY_NAME,
            D.Document.COLUMN_MIME_TYPE, D.Document.COLUMN_SIZE, D.Document.COLUMN_LAST_MODIFIED)
        val rows = mutableListOf<Map<String, Any?>>()
        val cursor = activity.contentResolver.query(children, projection, null, null, null)
            ?: throw FileNotFoundException()
        cursor.use { c ->
            while (c.moveToNext()) rows.add(mapOf(
                "uri" to D.buildDocumentUriUsingTree(uri, c.getString(0)).toString(),
                "name" to c.getString(1), "mime" to c.getString(2),
                "isDirectory" to (c.getString(2) == D.Document.MIME_TYPE_DIR),
                "size" to if (c.isNull(3)) 0L else c.getLong(3),
                "modified" to if (c.isNull(4)) 0L else c.getLong(4), "accessible" to true))
        }
        return rows
    }

    private fun work(result: MethodChannel.Result, block: () -> Any?) {
        executor.execute {
            try { val value = block(); main.post { result.success(value) } }
            catch (_: SecurityException) { main.post { result.error("PERMISSION", "文件夹授权已失效，请重新选择文件夹", null) } }
            catch (_: FileNotFoundException) { main.post { result.error("NOT_FOUND", "文件不存在或已移动，请刷新", null) } }
            catch (_: Exception) { main.post { result.error("LOCAL_FILES", "无法读取此文件，可尝试使用其他应用打开", null) } }
        }
    }

    private fun preview(uri: Uri, maxWidth: Int = 2048, maxHeight: Int = 2048): ByteArray {
        val resolver = activity.contentResolver
        val bitmap = if (Build.VERSION.SDK_INT >= 28) {
            ImageDecoder.decodeBitmap(ImageDecoder.createSource(resolver, uri)) { decoder, info, _ ->
                val scale = maxOf(1.0, info.size.width.toDouble() / maxWidth, info.size.height.toDouble() / maxHeight)
                decoder.setTargetSize(maxOf(1, (info.size.width / scale).toInt()), maxOf(1, (info.size.height / scale).toInt()))
                decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            }
        } else {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            resolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, bounds) }
            var sample = 1
            while (bounds.outWidth / sample > maxWidth || bounds.outHeight / sample > maxHeight) sample *= 2
            resolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null,
                BitmapFactory.Options().apply { inSampleSize = sample }) } ?: error("Invalid image")
        }
        try {
            val output = ByteArrayOutputStream()
            bitmap.compress(if (bitmap.hasAlpha()) Bitmap.CompressFormat.PNG else Bitmap.CompressFormat.JPEG, 90, output)
            require(output.size() <= 8 * 1024 * 1024)
            return output.toByteArray()
        } finally { bitmap.recycle() }
    }

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "chooseRoot" -> {
                    if (pending != null) result.error("BUSY", "请先完成当前文件夹选择", null)
                    else {
                        pending = result
                        try { activity.startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION), requestCode) }
                        catch (_: Exception) { pending = null; result.error("PICKER", "无法打开文件夹选择器", null) }
                    }
                }
                "roots" -> work(result) {
                    val saved = roots()
                    (0 until saved.length()).map { i ->
                        val item = saved.getJSONObject(i)
                        val tree = Uri.parse(item.getString("treeUri"))
                        val row = try { entry(root(tree)).toMutableMap() } catch (_: Exception) {
                            mutableMapOf<String, Any?>("uri" to root(tree).toString(), "name" to item.optString("name", "文件夹"),
                                "mime" to D.Document.MIME_TYPE_DIR, "isDirectory" to true, "accessible" to false)
                        }
                        row["treeUri"] = tree.toString()
                        row
                    }
                }
                "removeRoot" -> work(result) {
                    val tree = call.argument<String>("treeUri")
                    val saved = roots(); val next = JSONArray()
                    for (i in 0 until saved.length()) if (saved.getJSONObject(i).getString("treeUri") != tree) next.put(saved.getJSONObject(i))
                    prefs.edit().putString("roots", next.toString()).commit()
                    true
                }
                "list" -> work(result) { list(document(call.argument<String>("uri") ?: "")) }
                "image" -> work(result) { preview(document(call.argument<String>("uri") ?: ""),
                    (call.argument<Int>("maxWidth") ?: 2048).coerceIn(256, 2048),
                    (call.argument<Int>("maxHeight") ?: 2048).coerceIn(256, 8192)) }
                "text" -> work(result) {
                    val uri = document(call.argument<String>("uri") ?: "")
                    val output = ByteArrayOutputStream()
                    activity.contentResolver.openInputStream(uri)?.use { input ->
                        val buffer = ByteArray(8192)
                        while (true) {
                            val count = input.read(buffer)
                            if (count < 0) break
                            require(output.size() + count <= 2 * 1024 * 1024)
                            output.write(buffer, 0, count)
                        }
                    } ?: throw FileNotFoundException()
                    output.toByteArray()
                }
                "open" -> {
                    try {
                        val uri = document(call.argument<String>("uri") ?: "")
                        val intent = Intent(Intent.ACTION_VIEW).setDataAndType(uri, activity.contentResolver.getType(uri) ?: "application/octet-stream")
                            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION).apply { clipData = ClipData.newRawUri("file", uri) }
                        activity.startActivity(Intent.createChooser(intent, "打开本地文件"))
                        result.success(true)
                    } catch (_: Exception) { result.error("OPEN", "无法打开文件，请确认已安装对应的查看应用", null) }
                }
                else -> result.notImplemented()
            }
        }
    }

    fun onResult(request: Int, code: Int, intent: Intent?): Boolean {
        if (request != requestCode) return false
        val result = pending ?: return true
        pending = null
        val tree = intent?.data
        if (code != Activity.RESULT_OK || tree == null) { result.success(null); return true }
        work(result) {
            activity.contentResolver.takePersistableUriPermission(tree, Intent.FLAG_GRANT_READ_URI_PERMISSION)
            val row = entry(root(tree)).toMutableMap()
            require(row["isDirectory"] == true)
            val saved = roots(); val next = JSONArray()
            for (i in 0 until saved.length()) if (saved.getJSONObject(i).getString("treeUri") != tree.toString()) next.put(saved.getJSONObject(i))
            next.put(JSONObject().put("treeUri", tree.toString()).put("name", row["name"]))
            prefs.edit().putString("roots", next.toString()).commit()
            row["treeUri"] = tree.toString()
            row
        }
        return true
    }

    fun close() { channel.setMethodCallHandler(null); pending?.success(null); pending = null; executor.shutdown() }
}
