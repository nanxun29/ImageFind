package com.imagefind.mobile

import android.app.Activity
import android.content.Intent
import android.net.Uri
import io.flutter.plugin.common.MethodChannel

/** Serializes credential rotation across the UI and transfer Flutter engines. */
object AuthRefreshLock {
    private var held = false
    private val waiting = ArrayDeque<MethodChannel.Result>()
    fun attach(channel: MethodChannel) {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "acquire" -> if (held) waiting.addLast(result) else { held = true; result.success(null) }
                "release" -> { if (waiting.isEmpty()) held = false else waiting.removeFirst().success(null); result.success(null) }
                else -> result.notImplemented()
            }
        }
    }
}

class OAuthBridge(private val activity: Activity, channel: MethodChannel) {
    private val preferences = activity.getSharedPreferences("oidc_callback", 0)
    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "launch" -> {
                    val uri = Uri.parse(call.arguments as String)
                    if (uri.scheme !in listOf("http", "https")) result.error("invalid-url", "认证地址无效", null)
                    else try { activity.startActivity(Intent(Intent.ACTION_VIEW, uri)); result.success(null) }
                    catch (_: Exception) { result.error("browser-unavailable", "无法打开系统浏览器", null) }
                }
                "pending" -> result.success(preferences.getString("pending", null))
                "clear" -> { preferences.edit().remove("pending").commit(); result.success(null) }
                else -> result.notImplemented()
            }
        }
    }
    fun receive(intent: Intent?) {
        val uri = intent?.data ?: return
        if (uri.scheme == "com.imagefind.mobile" && uri.path == "/oauth2redirect" &&
            uri.getQueryParameter("code")?.matches(Regex("[A-Za-z0-9_-]{32,128}")) == true) {
            preferences.edit().putString("pending", uri.toString()).commit()
        }
    }
}
