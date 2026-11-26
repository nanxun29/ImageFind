package com.imagefind.mobile

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.Intent
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/** Only completed, plaintext downloads inside our offline directory can leave the app. */
class OfflineOpenChannel(private val activity: Activity) : MethodChannel.MethodCallHandler {
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "open") { result.notImplemented(); return }
        try {
            val path = call.argument<String>("path").orEmpty()
            require(path.isNotBlank()) { "缓存文件已丢失，请重新下载" }
            val root = File(activity.getDir("flutter", 0), "offline").canonicalFile
            val file = File(path).canonicalFile
            require(file.path.startsWith(root.path + File.separator)) { "只能打开已下载的本机媒体" }
            if (!file.isFile || file.length() == 0L) {
                result.error("missing", "缓存文件已丢失或为空，请重新下载", null); return
            }
            val header = ByteArray(8)
            file.inputStream().use { it.read(header) }
            if (header.contentEquals(byteArrayOf(82, 67, 76, 79, 78, 69, 0, 0))) {
                result.error("encrypted", "此文件仍为加密内容，请重新下载完成后打开", null); return
            }
            val extension = file.extension.lowercase(java.util.Locale.ROOT)
            val videoExtensions = setOf("mp4", "m4v", "mkv", "mov", "avi", "webm", "wmv", "flv", "mpeg", "mpg", "ts", "mts", "m2ts", "3gp", "3g2", "ogv", "vob")
            val imageTypes = mapOf("jpg" to "image/jpeg", "jpeg" to "image/jpeg", "png" to "image/png", "webp" to "image/webp", "gif" to "image/gif", "bmp" to "image/bmp", "tif" to "image/tiff", "tiff" to "image/tiff", "heic" to "image/heic", "heif" to "image/heif")
            val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(extension)
                ?.takeIf { it.startsWith("video/") || it.startsWith("image/") }
                ?: imageTypes[extension] ?: if (extension in videoExtensions) "video/*" else null
            if (mime == null) {
                result.error("unsupported", "此文件不是可打开的已下载媒体", null); return
            }
            val name = call.argument<String>("name").orEmpty().substringAfterLast('/').substringAfterLast('\\')
                .replace('\n', ' ').replace('\r', ' ').take(200).ifBlank { file.name }
            val uri = FileProvider.getUriForFile(activity, activity.packageName + ".offlinefiles", file, name)
            val intent = Intent(Intent.ACTION_VIEW).setDataAndType(uri, mime)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            intent.clipData = ClipData.newRawUri("offline-media", uri)
            if (activity.packageManager.queryIntentActivities(intent, 0).isEmpty()) {
                result.error("no_handler", "未找到可打开此媒体的应用，请先安装播放器", null); return
            }
            activity.startActivity(Intent.createChooser(intent, "用其他应用打开"))
            result.success(null)
        } catch (_: ActivityNotFoundException) {
            result.error("no_handler", "未找到可打开此媒体的应用，请先安装播放器", null)
        } catch (error: Exception) {
            result.error("open_failed", error.message ?: "无法打开本机文件，请重新下载后重试", null)
        }
    }
}
