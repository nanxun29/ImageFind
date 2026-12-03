package com.imagefind.transfer

import android.content.Context
import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Size
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors

/** Separate from the SAF pool: a decoder may read a Dart-backed loopback URL. */
object FileThumbnailChannel {
    private val executor = Executors.newFixedThreadPool(2)
    fun attach(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        MethodChannel(messenger, "imagefind/file_thumbnails").setMethodCallHandler { call, result ->
            if (call.method != "extract") { result.notImplemented(); return@setMethodCallHandler }
            val path = call.argument<String>("path") ?: ""
            val image = call.argument<Boolean>("image") == true
            executor.execute {
                var frame: Bitmap? = null
                var bytes: ByteArray? = null
                try {
                    val uri = Uri.parse(path)
                    require(uri.scheme == "content" || uri.scheme == "file" || uri.scheme == null ||
                        (uri.scheme == "http" && uri.host == "127.0.0.1"))
                    if (image && Build.VERSION.SDK_INT >= 28) {
                        val source = if (uri.scheme == "content") ImageDecoder.createSource(app.contentResolver, uri)
                            else ImageDecoder.createSource(java.io.File(if (uri.scheme == "file") uri.path!! else path))
                        frame = ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
                            val scale = minOf(1.0, 320.0 / maxOf(info.size.width, info.size.height))
                            decoder.setTargetSize(maxOf(1, (info.size.width * scale).toInt()), maxOf(1, (info.size.height * scale).toInt()))
                        }
                    } else if (uri.scheme == "content" && Build.VERSION.SDK_INT >= 29) {
                        frame = app.contentResolver.loadThumbnail(uri, Size(320, 180), null)
                    } else {
                        val retriever = MediaMetadataRetriever()
                        try {
                            when (uri.scheme) {
                                "content" -> retriever.setDataSource(app, uri)
                                "http" -> retriever.setDataSource(path, emptyMap<String,String>())
                                "file" -> retriever.setDataSource(uri.path)
                                else -> retriever.setDataSource(path)
                            }
                            frame = if (Build.VERSION.SDK_INT >= 27) retriever.getScaledFrameAtTime(0, MediaMetadataRetriever.OPTION_CLOSEST_SYNC, 320, 180)
                                else retriever.getFrameAtTime(0, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                        } finally { retriever.release() }
                    }
                    frame?.let { original ->
                        val scale = minOf(1.0, 320.0 / maxOf(original.width, original.height))
                        val small = Bitmap.createScaledBitmap(original, maxOf(1, (original.width * scale).toInt()), maxOf(1, (original.height * scale).toInt()), true)
                        val output = ByteArrayOutputStream()
                        small.compress(Bitmap.CompressFormat.JPEG, 75, output)
                        bytes = output.toByteArray()
                        if (small !== original) small.recycle()
                    }
                } catch (_: Exception) { /* Fall back to the file type icon. */ }
                finally { frame?.recycle() }
                Handler(Looper.getMainLooper()).post { result.success(bytes) }
            }
        }
    }
}
