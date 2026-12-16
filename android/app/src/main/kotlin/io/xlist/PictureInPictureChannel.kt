package io.xlist

import android.app.Activity
import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.app.RemoteAction
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.graphics.Rect
import android.graphics.drawable.Icon
import android.os.Build
import android.util.Rational
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import kotlin.math.roundToInt

/** System PiP only: no overlay permission, second player, or copied media URL. */
class PictureInPictureChannel(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "io.xlist/picture_in_picture")
    private val actionName = activity.packageName + ".PIP_CONTROL"
    private var session = ""
    private var ready = false
    private var playing = false
    private var width = 16
    private var height = 9
    private var source: Rect? = null
    private var inPip = false
    private var wasInPip = false
    private var registered = false
    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action != actionName || !inPip || session.isEmpty() ||
                intent.getStringExtra("session") != session) return
            val command = intent.getStringExtra("command")
            if (command == "play" || command == "pause") {
                channel.invokeMethod("control", mapOf("id" to session, "command" to command))
            }
        }
    }

    init {
        if (supported()) {
            if (Build.VERSION.SDK_INT >= 33) activity.registerReceiver(receiver, IntentFilter(actionName), Context.RECEIVER_NOT_EXPORTED)
            else activity.registerReceiver(receiver, IntentFilter(actionName))
            registered = true
        }
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "supported" -> result.success(supported())
                "update" -> {
                    session = call.argument<String>("id") ?: ""
                    ready = call.argument<Boolean>("ready") == true
                    playing = call.argument<Boolean>("playing") == true
                    width = (call.argument<Number>("width")?.toInt() ?: 16).coerceAtLeast(1)
                    height = (call.argument<Number>("height")?.toInt() ?: 9).coerceAtLeast(1)
                    if (Build.VERSION.SDK_INT >= 26 && inPip) activity.setPictureInPictureParams(parameters())
                    result.success(null)
                }
                "enter" -> {
                    if (!supported()) result.error("PIP_UNSUPPORTED", "当前设备不支持系统小窗播放", null)
                    else if (!ready || call.argument<String>("id") != session) result.error("PIP_NOT_READY", "请等待视频加载完成后重试", null)
                    else if (Build.VERSION.SDK_INT >= 26) {
                        try {
                            val rect = call.argument<List<Number>>("rect")
                            val decor = activity.window.decorView
                            source = if (rect?.size == 4) Rect(rect[0].toInt(), rect[1].toInt(), rect[2].toInt(), rect[3].toInt())
                                .takeIf { it.width() > 0 && it.height() > 0 && it.left >= 0 && it.top >= 0 && it.right <= decor.width && it.bottom <= decor.height } else null
                            result.success(activity.enterPictureInPictureMode(parameters()))
                        } catch (_: Exception) {
                            result.error("PIP_UNAVAILABLE", "无法进入小窗，请检查系统是否允许 Xlist 使用画中画", null)
                        }
                    }
                }
                "detach" -> {
                    if (call.argument<String>("id") == session) {
                        session = ""; ready = false
                        if (Build.VERSION.SDK_INT >= 26) activity.setPictureInPictureParams(PictureInPictureParams.Builder().setActions(emptyList()).build())
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun supported() = Build.VERSION.SDK_INT >= 26 &&
        activity.packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)

    @android.annotation.TargetApi(26)
    private fun parameters(): PictureInPictureParams {
        // Leave rounding headroom inside Android's [1/2.39, 2.39] limits.
        val ratio = (width.toDouble() / height).coerceIn(0.42, 2.38)
        val builder = PictureInPictureParams.Builder().setAspectRatio(Rational((ratio * 10000).roundToInt(), 10000))
        val command = if (playing) "pause" else "play"
        val title = if (playing) "暂停" else "播放"
        val intent = Intent(actionName).setPackage(activity.packageName).putExtra("session", session).putExtra("command", command)
        val pending = PendingIntent.getBroadcast(activity, if (playing) 701 else 702, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val icon = Icon.createWithResource(activity, if (playing) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play)
        builder.setActions(if (ready) listOf(RemoteAction(icon, title, title, pending)) else emptyList())
        source?.let { builder.setSourceRectHint(it) }
        if (Build.VERSION.SDK_INT >= 31) builder.setAutoEnterEnabled(false).setSeamlessResizeEnabled(true)
        return builder.build()
    }

    fun modeChanged(active: Boolean) {
        inPip = active
        if (active) wasInPip = true
        if (session.isNotEmpty()) channel.invokeMethod("state", mapOf("id" to session, "active" to active))
    }

    fun stopped() {
        // Closing or dismissing the system window must also stop its audio.
        if (wasInPip && session.isNotEmpty()) {
            channel.invokeMethod("closed", mapOf("id" to session))
            inPip = false
            wasInPip = false
        }
    }

    fun resumed() {
        if (Build.VERSION.SDK_INT >= 26 && !activity.isInPictureInPictureMode) wasInPip = false
    }

    fun close() {
        if (registered) activity.unregisterReceiver(receiver)
        registered = false; session = ""; ready = false
        channel.setMethodCallHandler(null)
    }
}
