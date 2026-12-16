package io.xlist.proxy

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel
import java.util.concurrent.atomic.AtomicInteger

object ProxyRuntime {
    val generation = AtomicInteger()
    private val main = Handler(Looper.getMainLooper())
    @Volatile var sink: EventChannel.EventSink? = null
    @Volatile private var value: Map<String, Any> = mapOf("stage" to "idle", "nodeId" to "", "error" to "",
        "uploadRate" to 0L, "downloadRate" to 0L, "uploaded" to 0L, "downloaded" to 0L)
    fun snapshot(): Map<String, Any> = value
    @Synchronized fun update(vararg fields: Pair<String, Any>) {
        value = value + fields
        val snapshot = value
        main.post { sink?.success(snapshot) }
    }
}
