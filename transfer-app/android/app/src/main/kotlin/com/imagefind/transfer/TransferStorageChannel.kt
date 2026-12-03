package com.imagefind.transfer

import android.content.Context
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** Storage queries work before Dart starts in either Flutter engine. */
object TransferStorageChannel {
    fun attach(context: Context, messenger: BinaryMessenger, notifications: (() -> Unit)? = null) {
        val app = context.applicationContext
        FileThumbnailChannel.attach(app, messenger)
        MethodChannel(messenger, "imagefind/transfer_permissions").setMethodCallHandler { call, result ->
            when (call.method) {
                "freeBytes" -> try { result.success(app.filesDir.usableSpace) }
                    catch (error: Exception) { result.error("storage-unavailable", "无法查询手机可用空间，请重试", null) }
                "notifications" -> if (notifications != null) { notifications(); result.success(null) } else result.notImplemented()
                else -> result.notImplemented()
            }
        }
    }
}
