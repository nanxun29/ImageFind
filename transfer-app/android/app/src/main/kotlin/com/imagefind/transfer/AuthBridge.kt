package com.imagefind.transfer

import android.app.Activity
import android.content.Intent
import android.net.Uri
import io.flutter.plugin.common.MethodChannel

/** Serializes credential rotation across the UI and transfer Flutter engines. */
object AuthRefreshLock {
    private var owner: MethodChannel? = null
    private val waiting = ArrayDeque<Pair<MethodChannel, MethodChannel.Result>>()
    private fun advance() {
        val next = waiting.removeFirstOrNull()
        owner = next?.first
        next?.second?.success(null)
    }
    fun attach(channel: MethodChannel) {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "acquire" -> if (owner != null) waiting.addLast(channel to result) else { owner = channel; result.success(null) }
                "release" -> { if (owner === channel) advance(); result.success(null) }
                else -> result.notImplemented()
            }
        }
    }
    // A destroyed UI engine must not strand the background engine's refresh.
    fun detach(channel: MethodChannel) {
        waiting.removeAll { it.first === channel }
        if (owner === channel) advance()
        channel.setMethodCallHandler(null)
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
        if (uri.scheme == "com.imagefind.transfer" && uri.path == "/oauth2redirect" &&
            uri.getQueryParameter("code")?.matches(Regex("[A-Za-z0-9_-]{32,128}")) == true) {
            preferences.edit().putString("pending", uri.toString()).commit()
        }
    }
}
