package com.imagefind.transfer

import android.app.Activity
import android.view.View
import android.view.ViewGroup
import androidx.core.view.WindowCompat
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** A dedicated view owns transfer wakefulness, independent of the player. */
object TransferAwake {
    private var view: View? = null
    private var visible = false
    private var active = false
    private var enabled = false
    private var protectionEnabled = false
    private var activity: Activity? = null
    private var originalBrightness: Float? = null
    private var statusVisible = true
    private var navigationVisible = true
    private var barsBehavior = 0
    fun attach(activity: Activity, messenger: BinaryMessenger) {
        this.activity = activity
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
                "enterProtection" -> {
                    protectionEnabled = true
                    update(); result.success(null)
                }
                "exitProtection" -> {
                    protectionEnabled = false
                    update(); result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        update()
    }
    fun active(value: Boolean) { active = value; update() }
    fun visible(value: Boolean) { visible = value; update() }
    fun close() {
        restoreDisplay(clear = !protectionEnabled)
        view?.keepScreenOn = false
        (view?.parent as? ViewGroup)?.removeView(view)
        view = null; activity = null; visible = false
        // Keep the temporary mode across Activity recreation with a cached engine.
    }
    private fun restoreDisplay(clear: Boolean = true) {
        val host = activity ?: return
        val saved = originalBrightness ?: return
        host.window.attributes = host.window.attributes.apply { screenBrightness = saved }
        val controller = WindowCompat.getInsetsController(host.window, host.window.decorView)
        controller.systemBarsBehavior = barsBehavior
        if (statusVisible) controller.show(WindowInsetsCompat.Type.statusBars())
        else controller.hide(WindowInsetsCompat.Type.statusBars())
        if (navigationVisible) controller.show(WindowInsetsCompat.Type.navigationBars())
        else controller.hide(WindowInsetsCompat.Type.navigationBars())
        if (clear) originalBrightness = null
    }
    private fun update() {
        view?.keepScreenOn = visible && (protectionEnabled || (enabled && active))
        val host = activity ?: return
        if (!protectionEnabled || !visible) {
            // The whole session owns one original state. Resampling hidden or
            // transient bars after resume would lose the user's original UI.
            restoreDisplay(clear = !protectionEnabled)
            return
        }
        if (originalBrightness == null) {
            originalBrightness = host.window.attributes.screenBrightness
            val insets = ViewCompat.getRootWindowInsets(host.window.decorView)
            statusVisible = insets?.isVisible(WindowInsetsCompat.Type.statusBars()) ?: true
            navigationVisible = insets?.isVisible(WindowInsetsCompat.Type.navigationBars()) ?: true
            barsBehavior = WindowCompat.getInsetsController(host.window, host.window.decorView).systemBarsBehavior
        }
        host.window.attributes = host.window.attributes.apply { screenBrightness = 0f }
        WindowCompat.getInsetsController(host.window, host.window.decorView).apply {
            systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            hide(WindowInsetsCompat.Type.systemBars())
        }
    }
}
