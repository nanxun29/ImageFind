package com.imagefind.transfer

import android.app.Activity
import android.view.View
import android.view.ViewGroup
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** A dedicated view owns transfer wakefulness, independent of the player. */
object TransferAwake {
    private var view: View? = null
    private var visible = false
    private var active = false
    private var enabled = false
    fun attach(activity: Activity, messenger: BinaryMessenger) {
        val prefs = activity.getSharedPreferences("transfer_display", 0)
        enabled = prefs.getBoolean("keep_awake", false)
        view = View(activity).also {
            (activity.window.decorView as ViewGroup).addView(it, ViewGroup.LayoutParams(1, 1))
        }
        MethodChannel(messenger, "imagefind/transfer_awake").setMethodCallHandler { call, result ->
            when (call.method) {
                "get" -> result.success(enabled)
                "set" -> {
                    enabled = call.arguments == true
                    prefs.edit().putBoolean("keep_awake", enabled).apply()
                    update(); result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        update()
    }
    fun active(value: Boolean) { active = value; update() }
    fun visible(value: Boolean) { visible = value; update() }
    fun close() { view?.keepScreenOn = false; view = null; visible = false }
    private fun update() { view?.keepScreenOn = enabled && visible && active }
}
