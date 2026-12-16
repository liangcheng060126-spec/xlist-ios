package io.xlist

import android.app.ActivityManager
import android.content.Context
import android.os.Build
import android.os.Process
import android.os.SystemClock
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** Own-process exit metadata only; never collect traces or other apps' logs. */
class DiagnosticChannel(context: Context, messenger: BinaryMessenger) {
    private val app = context.applicationContext
    private val channel = MethodChannel(messenger, "io.xlist/diagnostics")

    init {
        channel.setMethodCallHandler { call, result ->
            if (call.method != "processState") {
                result.notImplemented()
            } else {
                try {
                    val exits = if (Build.VERSION.SDK_INT >= 30) {
                        val manager = app.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
                        manager.getHistoricalProcessExitReasons(app.packageName, 0, 5)
                            .filter { it.processName == app.packageName }
                            .map { exit -> mapOf(
                                "timestamp_ms" to exit.timestamp,
                                "pid" to exit.pid,
                                "reason" to exit.reason,
                                "status" to exit.status,
                                "importance" to exit.importance,
                                "rss_kb" to exit.rss
                            ) }
                    } else emptyList()
                    result.success(mapOf(
                        "pid" to Process.myPid(),
                        "uptime_ms" to SystemClock.elapsedRealtime(),
                        "exits" to exits
                    ))
                } catch (_: Exception) {
                    result.success(mapOf("pid" to Process.myPid(), "exit_history_available" to false))
                }
            }
        }
    }

    fun close() = channel.setMethodCallHandler(null)
}
