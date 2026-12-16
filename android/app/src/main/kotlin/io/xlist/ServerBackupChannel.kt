package io.xlist

import android.app.Activity
import android.content.Intent
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

class ServerBackupChannel(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "io.xlist/server_backup")
    private val executor = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var pending: MethodChannel.Result? = null
    private var content: String? = null
    private val requestCode = 4318

    init {
        channel.setMethodCallHandler { call, result ->
            if (call.method != "saveJson") {
                result.notImplemented()
            } else if (pending != null) {
                result.error("busy", "请先完成当前保存", null)
            } else {
                val text = call.argument<String>("content")
                if (text == null || text.toByteArray(Charsets.UTF_8).size > 2 * 1024 * 1024) {
                    result.error("invalid", "配置内容无效或过大", null)
                } else {
                    pending = result
                    content = text
                    try {
                        activity.startActivityForResult(Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "application/json"
                            putExtra(Intent.EXTRA_TITLE, call.argument<String>("fileName") ?: "xlist-servers.json")
                        }, requestCode)
                    } catch (_: Exception) {
                        pending = null
                        content = null
                        result.error("unavailable", "无法打开文件保存窗口", null)
                    }
                }
            }
        }
    }

    fun onResult(code: Int, resultCode: Int, data: Intent?): Boolean {
        if (code != requestCode) return false
        val result = pending ?: return true
        val text = content.orEmpty()
        pending = null
        content = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(false)
            return true
        }
        executor.execute {
            try {
                val output = activity.contentResolver.openOutputStream(uri, "wt")
                    ?: throw java.io.IOException("Cannot open output")
                output.use { it.write(text.toByteArray(Charsets.UTF_8)) }
                main.post { result.success(true) }
            } catch (_: Exception) {
                main.post { result.error("write_failed", "保存失败，请重试", null) }
            }
        }
        return true
    }

    fun close() {
        channel.setMethodCallHandler(null)
        pending?.error("closed", "保存已取消", null)
        pending = null
        content = null
        executor.shutdown()
    }
}
