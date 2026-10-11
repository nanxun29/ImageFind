package com.imagefind.mobile

import android.app.Activity
import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors

class ThumbnailChannel(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private val executor = Executors.newSingleThreadExecutor()
    fun close() { executor.shutdown() }
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "extract") { result.notImplemented(); return }
        val path = call.argument<String>("path") ?: run { result.success(null); return }
        executor.execute {
            var bytes: ByteArray? = null
            val retriever = MediaMetadataRetriever()
            try {
                if (path.startsWith("content://")) retriever.setDataSource(activity, Uri.parse(path))
                else retriever.setDataSource(path)
                val frame = if (Build.VERSION.SDK_INT >= 27)
                    retriever.getScaledFrameAtTime(0, MediaMetadataRetriever.OPTION_CLOSEST_SYNC, 320, 180)
                else retriever.getFrameAtTime(0, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                if (frame != null) {
                    val scale = minOf(1.0, 320.0 / maxOf(frame.width, frame.height))
                    val small = Bitmap.createScaledBitmap(frame, maxOf(1, (frame.width * scale).toInt()), maxOf(1, (frame.height * scale).toInt()), true)
                    val output = ByteArrayOutputStream()
                    small.compress(Bitmap.CompressFormat.JPEG, 75, output)
                    bytes = output.toByteArray()
                    if (small !== frame) small.recycle()
                    frame.recycle()
                }
            } catch (_: Exception) { /* Unsupported video: keep a labelled placeholder. */ }
            finally { retriever.release() }
            activity.runOnUiThread { result.success(bytes) }
        }
    }
}
