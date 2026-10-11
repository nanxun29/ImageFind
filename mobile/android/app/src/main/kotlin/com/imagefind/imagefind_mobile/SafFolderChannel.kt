package com.imagefind.mobile

import android.app.Activity
import android.content.Intent
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.net.Uri
import android.provider.DocumentsContract
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.util.concurrent.Executors
import java.util.concurrent.ConcurrentHashMap

/**
 * Storage Access Framework bridge for whole-folder uploads.
 *
 * A tree picked with `ACTION_OPEN_DOCUMENT_TREE` is readable without any
 * storage permission, which is why folder upload uses SAF instead of walking a
 * POSIX path: on modern Android the app cannot list shared storage directly.
 * Selected documents are copied into the app's private staging directory from
 * native code, so a multi-GB file never travels through the method channel.
 */
class SafFolderChannel(context: Context, private val activity: Activity? = context as? Activity) : MethodChannel.MethodCallHandler {

    companion object {
        const val CHANNEL = "imagefind/saf"
        const val PICK_TREE_REQUEST = 0x1F01

        private val VIDEO_EXTENSIONS = setOf(
            "3gp", "asf", "avi", "flv", "m2ts", "m4v", "mkv", "mov", "mp4", "mpeg",
            "mpg", "mts", "ogv", "ts", "vob", "webm", "wmv",
        )

        private fun isVideo(name: String): Boolean =
            name.substringAfterLast('.', "").lowercase() in VIDEO_EXTENSIONS
    }

    private val context = context.applicationContext
    private val main = Handler(Looper.getMainLooper())
    private var pendingResult: MethodChannel.Result? = null
    private var stager: DocumentStagerFactory? = null
    private val io = Executors.newSingleThreadExecutor()
    private val cancelled = ConcurrentHashMap.newKeySet<String>()

    private fun background(result: MethodChannel.Result, work: (MethodChannel.Result) -> Unit) {
        val reply = object : MethodChannel.Result {
            override fun success(value: Any?) { main.post { result.success(value) } }
            override fun error(code: String, message: String?, details: Any?) {
                main.post { result.error(code, message, details) }
            }
            override fun notImplemented() { main.post { result.notImplemented() } }
        }
        io.execute { work(reply) }
    }

    fun close() { io.shutdown() }

    /** Owns the staging directory used by the Dart side. */
    fun interface DocumentStagerFactory {
        fun stagingRoot(): File
    }

    fun attachStagingRoot(factory: DocumentStagerFactory) {
        stager = factory
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "isSupported" -> result.success(true)
            "pickDirectory" -> pickDirectory(result)
            "listVideos" -> background(result) { listVideos(call.argument<String>("treeUri"), it) }
            "stageDocument" -> background(result) { stageDocument(call, it) }
            "cancelStage" -> { call.argument<String>("key")?.let { cancelled.add(it) }; result.success(null) }
            else -> result.notImplemented()
        }
    }

    private fun pickDirectory(result: MethodChannel.Result) {
        val pickerActivity = activity ?: run {
            result.error("no-activity", "请在应用中选择目录", null)
            return
        }
        if (pendingResult != null) {
            result.error("busy", "已有目录选择正在进行", null)
            return
        }
        pendingResult = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PREFIX_URI_PERMISSION,
            )
        }
        pickerActivity.startActivityForResult(intent, PICK_TREE_REQUEST)
    }

    /** Returns the picked tree uri, or null when the user cancelled. */
    fun handleActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != PICK_TREE_REQUEST) return false
        val result = pendingResult ?: return true
        pendingResult = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(null)
            return true
        }
        try {
            // Keep the grant across restarts so a queued folder can still be
            // staged after the app was killed.
            context.contentResolver.takePersistableUriPermission(
                uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION,
            )
        } catch (_: SecurityException) {
            // A non-persistable grant still works for this process.
        }
        result.success(uri.toString())
        return true
    }

    private fun listVideos(treeUri: String?, result: MethodChannel.Result) {
        if (treeUri.isNullOrEmpty()) {
            result.error("bad-uri", "缺少目录 URI", null)
            return
        }
        try {
            val rows = ArrayList<Map<String, Any?>>()
            walk(Uri.parse(treeUri), "", rows, 0)
            result.success(rows)
        } catch (error: Exception) {
            result.error("list-failed", error.message ?: "无法读取该目录", null)
        }
    }

    private fun walk(
        treeUri: Uri,
        prefix: String,
        out: MutableList<Map<String, Any?>>,
        depth: Int,
    ) {
        if (depth > 12) return // A pathological tree must not hang the UI isolate.
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(
            treeUri,
            DocumentsContract.getTreeDocumentId(treeUri),
        )
        // Collect first, recurse after the cursor is closed: querying a provider
        // while iterating its own cursor breaks on several Android 8-10 builds
        // (shared CursorWindow / re-entrancy).
        val directories = ArrayList<Pair<Uri, String>>()
        context.contentResolver.query(
            childrenUri,
            arrayOf(
                DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                DocumentsContract.Document.COLUMN_MIME_TYPE,
                DocumentsContract.Document.COLUMN_SIZE,
            ),
            null,
            null,
            null,
        )?.use { cursor ->
            while (cursor.moveToNext()) {
                val documentId = cursor.getString(0) ?: continue
                val name = cursor.getString(1) ?: continue
                val mime = cursor.getString(2) ?: ""
                val size = if (cursor.isNull(3)) 0L else cursor.getLong(3)
                val documentUri = DocumentsContract.buildDocumentUriUsingTree(
                    treeUri,
                    documentId,
                )
                if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                    directories.add(
                        documentUri to (if (prefix.isEmpty()) name else "$prefix/$name"),
                    )
                } else if (isVideo(name)) {
                    out.add(
                        mapOf(
                            "uri" to documentUri.toString(),
                            "name" to name,
                            "size" to size,
                            "relativePath" to prefix,
                        ),
                    )
                }
            }
        }
        for ((uri, childPrefix) in directories) {
            walk(uri, childPrefix, out, depth + 1)
        }
    }

    private fun stageDocument(call: MethodCall, result: MethodChannel.Result) {
        val key = call.argument<String>("key")
        val uriString = call.argument<String>("uri")
        val filename = call.argument<String>("filename")
        if (key.isNullOrEmpty() || uriString.isNullOrEmpty() || filename.isNullOrEmpty()) {
            result.error("bad-args", "缺少暂存参数", null)
            return
        }
        val root = stager?.stagingRoot()
        if (root == null) {
            result.error("no-staging", "暂存目录不可用", null)
            return
        }
        try {
            val directory = File(root, key)
            if (!directory.exists() && !directory.mkdirs()) {
                throw IOException("无法创建暂存目录")
            }
            val target = File(directory, sanitize(filename))
            val temporary = File(directory, sanitize(filename) + ".part")
            context.contentResolver.openInputStream(Uri.parse(uriString)).use { input ->
                if (input == null) throw IOException("无法打开所选文件")
                temporary.outputStream().use { output ->
                    val buffer = ByteArray(256 * 1024)
                    while (true) {
                        if (cancelled.contains(key)) throw IOException("复制已暂停")
                        val count = input.read(buffer)
                        if (count < 0) break
                        output.write(buffer, 0, count)
                    }
                    output.flush()
                    output.fd.sync()
                }
            }
            if (cancelled.contains(key)) throw IOException("复制已暂停")
            if (!temporary.renameTo(target)) throw IOException("无法提交暂存文件")
            result.success(target.absolutePath)
        } catch (error: Exception) {
            result.error("stage-failed", error.message ?: "无法复制所选文件", null)
        } finally {
            cancelled.remove(key)
        }
    }

    private fun sanitize(name: String): String {
        val cleaned = name.replace(Regex("[/\\\\\\u0000]"), "_").trim()
        val trimmed = cleaned.trimEnd('.', ' ')
        return (if (trimmed.isEmpty()) "upload.bin" else trimmed).takeLast(120)
    }
}
