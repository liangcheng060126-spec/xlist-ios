package io.xlist

import android.app.Activity
import android.content.pm.ActivityInfo
import android.os.Build
import android.view.View
import android.view.WindowManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** Sensor rotation belongs to the reader, including when system rotation is locked. */
@Suppress("DEPRECATION")
class ReaderDisplayChannel(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "io.xlist/reader_display")
    private val readers = mutableSetOf<String>()
    private var previousOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
    private var previousUi = 0
    private var previousCutout = 0

    init {
        channel.setMethodCallHandler { call, result ->
            val id = call.argument<String>("id")
            if (id.isNullOrEmpty()) {
                result.error("ARGUMENT", "Missing reader id", null)
            } else when (call.method) {
                "enter" -> {
                    if (readers.isEmpty()) {
                        previousOrientation = activity.requestedOrientation
                        previousUi = activity.window.decorView.systemUiVisibility
                        if (Build.VERSION.SDK_INT >= 28) previousCutout = activity.window.attributes.layoutInDisplayCutoutMode
                    }
                    readers.add(id)
                    activity.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_FULL_SENSOR
                    if (Build.VERSION.SDK_INT >= 28) {
                        activity.window.attributes = activity.window.attributes.apply {
                            layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
                        }
                    }
                    activity.window.decorView.systemUiVisibility = previousUi or
                        View.SYSTEM_UI_FLAG_FULLSCREEN or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION or
                        View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION or
                        View.SYSTEM_UI_FLAG_LAYOUT_STABLE or View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
                    result.success(null)
                }
                "leave" -> {
                    if (readers.remove(id) && readers.isEmpty()) restore()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun restore() {
        activity.requestedOrientation = previousOrientation
        activity.window.decorView.systemUiVisibility = previousUi
        if (Build.VERSION.SDK_INT >= 28) {
            activity.window.attributes = activity.window.attributes.apply { layoutInDisplayCutoutMode = previousCutout }
        }
    }

    fun close() {
        channel.setMethodCallHandler(null)
        if (readers.isNotEmpty()) restore()
        readers.clear()
    }
}
