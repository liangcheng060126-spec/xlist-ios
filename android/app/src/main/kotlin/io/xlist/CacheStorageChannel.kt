package io.xlist

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract as D
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors

class CacheStorageChannel(private val activity: Activity, messenger: BinaryMessenger) {
    private val prefs = activity.getSharedPreferences("thumbnail_storage", 0)
    private val channel = MethodChannel(messenger, "io.xlist/cache_storage")
    private val executor = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val internal = File(activity.cacheDir, "xlist_video_thumbnails").apply { mkdirs() }
    private var pending: MethodChannel.Result? = null
    private var operation = ""
    private data class Entry(val name: String, val uri: Uri?, val file: File?, val time: Long, val size: Long)
    private fun key(name: String) = name.matches(Regex("[a-f0-9]{64}\\.jpg"))
    private fun date(time: Long) = SimpleDateFormat("yyyy-MM-dd", Locale.US).format(Date(time))
    private fun custom(): Uri? = prefs.getString("tree", null)?.let { Uri.parse(it) }
    private fun root(tree: Uri) = D.buildDocumentUriUsingTree(tree, D.getTreeDocumentId(tree))
    private fun children(parent: Uri): List<Pair<Uri, String>> {
        val out = mutableListOf<Pair<Uri,String>>()
        val uri = D.buildChildDocumentsUriUsingTree(parent, D.getDocumentId(parent))
        activity.contentResolver.query(uri, arrayOf(D.Document.COLUMN_DOCUMENT_ID, D.Document.COLUMN_DISPLAY_NAME), null, null, null)?.use { c ->
            while (c.moveToNext()) out.add(D.buildDocumentUriUsingTree(parent, c.getString(0)) to c.getString(1))
        }
        return out
    }
    private fun directory(parent: Uri, name: String): Uri = children(parent).firstOrNull { it.second == name }?.first
        ?: D.createDocument(activity.contentResolver, parent, D.Document.MIME_TYPE_DIR, name) ?: error("无法创建目录")
    private fun records(tree: Uri): List<Entry> {
        val managed = children(root(tree)).firstOrNull { it.second == "Xlist-thumbnails" }?.first ?: return emptyList()
        val out = mutableListOf<Entry>()
        for ((folder, day) in children(managed)) {
            if (!day.matches(Regex("\\d{4}-\\d{2}-\\d{2}"))) continue
            val fallback = SimpleDateFormat("yyyy-MM-dd", Locale.US).parse(day)?.time ?: 0
            for ((uri, name) in children(folder)) {
                if (!key(name)) continue
                activity.contentResolver.query(uri, arrayOf(D.Document.COLUMN_LAST_MODIFIED, D.Document.COLUMN_SIZE), null, null, null)?.use { c ->
                    if (c.moveToFirst()) out.add(Entry(name, uri, null, fallback, c.getLong(1)))
                }
            }
        }
        return out
    }
    private fun local() = internal.listFiles()?.filter { key(it.name) }?.map { Entry(it.name, null, it, it.lastModified(), it.length()) } ?: emptyList()
    private fun read(e: Entry) = if (e.file != null) e.file.inputStream() else activity.contentResolver.openInputStream(e.uri!!) ?: error("无法读取缓存")
    private fun copy(e: Entry, tree: Uri,
        folders: MutableMap<String,Uri> = mutableMapOf(),
        known: MutableMap<String,MutableSet<String>> = mutableMapOf()): Boolean {
        val managed = folders.getOrPut("root") { directory(root(tree), "Xlist-thumbnails") }
        val day = date(e.time)
        val folder = folders.getOrPut(day) { directory(managed, day) }
        val names = known.getOrPut(day) { children(folder).map { it.second }.toMutableSet() }
        if (names.contains(e.name)) return false
        val target = D.createDocument(activity.contentResolver, folder, "image/jpeg", e.name) ?: error("无法创建缓存文件")
        try {
            read(e).use { input -> activity.contentResolver.openOutputStream(target, "w")!!.use { input.copyTo(it) } }
        } catch (e: Exception) { try { D.deleteDocument(activity.contentResolver, target) } catch (_: Exception) {} ; throw e }
        names.add(e.name)
        return true
    }
    private fun work(result: MethodChannel.Result, block: () -> Any?) {
        executor.execute { try { val value=block(); main.post { result.success(value) } }
            catch (_: Exception) { main.post { result.error("CACHE_STORAGE", "目录不可访问，请重新选择或检查写入权限", null) } } }
    }
    init {
        channel.setMethodCallHandler { call, result ->
            when(call.method) {
                "status" -> result.success(mapOf("custom" to prefs.getBoolean("custom", false), "directory" to (custom()?.toString() ?: "")))
                "chooseCustom", "export" -> {
                    if (pending != null) result.error("BUSY", "请完成当前文件夹选择", null)
                    else {
                        pending=result; operation=call.method
                        try { activity.startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION), 6814) }
                        catch (_: Exception) { pending=null; result.error("PICKER", "无法打开文件夹选择器", null) }
                    }
                }
                "internal" -> { prefs.edit().putBoolean("custom",false).apply(); result.success(true) }
                "list" -> work(result) {
                    val entries=if(prefs.getBoolean("custom",false)) records(custom() ?: error("目录未配置")) else local()
                    entries.sortedByDescending { it.time }.map { mapOf("name" to it.name, "date" to date(it.time), "size" to it.size) }
                }
                "restore" -> work(result) {
                    val k=call.argument<String>("key") ?: ""
                    if (!key("$k.jpg") || !prefs.getBoolean("custom",false)) null else {
                        val found=records(custom() ?: error("目录未配置")).firstOrNull { it.name == "$k.jpg" }
                        if(found == null) null else {
                            val file=File(internal,"$k.jpg")
                            val bytes=read(found).use { input ->
                                val output=java.io.ByteArrayOutputStream()
                                val buffer=ByteArray(8192)
                                while(true) {
                                    val count=input.read(buffer)
                                    if(count < 0) break
                                    require(output.size() + count <= 512*1024)
                                    output.write(buffer,0,count)
                                }
                                output.toByteArray()
                            }
                            require(bytes.size <= 512*1024 && bytes.size >= 4 && (bytes[0].toInt() and 255) == 255 && (bytes[1].toInt() and 255) == 216)
                            file.writeBytes(bytes); file.setLastModified(found.time); file.absolutePath
                        }
                    }
                }
                "save" -> work(result) {
                    val name=call.argument<String>("name") ?: ""
                    if (!key(name) || !prefs.getBoolean("custom",false)) false else {
                        val file=File(internal,name)
                        if (!file.isFile) false else copy(Entry(name,null,file,file.lastModified(),file.length()),custom() ?: error("目录未配置"))
                    }
                }
                else -> result.notImplemented()
            }
        }
    }
    fun onResult(request: Int, code: Int, intent: Intent?): Boolean {
        if(request != 6814) return false
        val result=pending ?: return true; pending=null
        val tree=intent?.data
        if(code != Activity.RESULT_OK || tree == null) { result.success(null); return true }
        val op=operation
        work(result) {
            val flags=(intent!!.flags and (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION))
            activity.contentResolver.takePersistableUriPermission(tree, flags)
            directory(root(tree),"Xlist-thumbnails")
            val entries=(local() + (custom()?.let { try { records(it) } catch (_:Exception) { emptyList<Entry>() } } ?: emptyList())).distinctBy { it.name }
            var count=0
            val folders=mutableMapOf<String,Uri>()
            val names=mutableMapOf<String,MutableSet<String>>()
            for(entry in entries) if(copy(entry,tree,folders,names)) count++
            if(op == "chooseCustom") prefs.edit().putString("tree",tree.toString()).putBoolean("custom",true).apply()
            mapOf("copied" to count, "directory" to tree.toString())
        }
        return true
    }
    fun close() { channel.setMethodCallHandler(null); pending?.success(null); pending=null; executor.shutdown() }
}
