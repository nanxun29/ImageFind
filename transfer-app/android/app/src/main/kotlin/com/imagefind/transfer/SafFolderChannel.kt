package com.imagefind.transfer

import android.app.Activity
import android.content.Intent
import android.content.Context
import android.os.ParcelFileDescriptor
import android.system.Os
import android.system.OsConstants
import android.provider.OpenableColumns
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
 * Durable, seekable documents are opened directly for Dart file reads. Other
 * providers use native staging so payload bytes never cross the method channel.
 */
class SafFolderChannel(context: Context, private val activity: Activity? = context as? Activity) : MethodChannel.MethodCallHandler {

    companion object {
        const val CHANNEL = "imagefind/saf"
        const val PICK_TREE_REQUEST = 0x1F01
        const val PICK_FILES_REQUEST = 0x1F02
        const val SAVE_FILE_REQUEST = 0x1F03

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
    private var exportSource: File? = null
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

    private val handles = ConcurrentHashMap<String, ParcelFileDescriptor>()
    private val hashes = UploadHashSessions()

    fun close() {
        hashes.close()
        pendingResult?.error("activity-closed", "文件选择已关闭，请重试", null)
        pendingResult = null
        exportSource = null
        io.execute { handles.values.forEach { it.close() }; handles.clear() }
        io.shutdown()
    }

    /** Owns the staging directory used by the Dart side. */
    fun interface DocumentStagerFactory {
        fun stagingRoot(): File
    }

    fun attachStagingRoot(factory: DocumentStagerFactory) {
        stager = factory
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "uploadHashStart" -> background(result) { reply ->
                try {
                    val path = requireNotNull(call.argument<String>("path"))
                    val key = requireNotNull(call.argument<String>("key"))
                    val size = requireNotNull(call.argument<Number>("size")).toLong()
                    reply.success(hashes.start(key, size) {
                        if (path.startsWith("content://"))
                            context.contentResolver.openInputStream(Uri.parse(path)) ?: throw IOException("无法读取文件")
                        else java.io.FileInputStream(path)
                    })
                } catch (error: Exception) {
                    reply.error(if (error is IOException || error is SecurityException) "hash-read" else "hash-internal", error.message, null)
                }
            }
            "uploadHashStatus" -> result.success(hashes.status(call.argument<String>("key") ?: ""))
            "uploadHashPause" -> { hashes.pause(call.argument<String>("key") ?: ""); result.success(null) }
            "uploadHashDispose" -> { hashes.dispose(call.argument<String>("key") ?: ""); result.success(null) }
            "uploadHashForget" -> { hashes.forget(call.argument<String>("key") ?: ""); result.success(null) }
            "isSupported" -> result.success(true)
            "pickDirectory" -> pickDirectory(result)
            "pickVideos" -> pickVideos(result)
            "pickVideoFiles" -> pickVideos(result, fromFiles = true)
            "saveDocument" -> saveDocument(call, result)
            "openDocument" -> background(result) { openDocument(call.argument<String>("uri"), it) }
            "closeDocument" -> background(result) {
                handles.remove(call.argument<String>("handle"))?.close()
                it.success(null)
            }
            "directoryName" -> background(result) { reply ->
                val tree = Uri.parse(call.argument<String>("treeUri"))
                val doc = DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
                val name = context.contentResolver.query(doc, arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME), null, null, null)?.use { cursor ->
                    if (cursor.moveToFirst()) cursor.getString(0) else null
                }
                reply.success(name ?: "导入视频")
            }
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

    private fun pickVideos(result: MethodChannel.Result, fromFiles: Boolean = false) {
        val host = activity ?: run { result.error("no-activity", "请在应用中选择文件", null); return }
        if (pendingResult != null) { result.error("busy", "已有文件选择正在进行", null); return }
        pendingResult = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            // Browsing all documents exposes storage folders even on OEM
            // pickers that route video/* straight into the media gallery.
            type = if (fromFiles) "*/*" else "video/*"
            putExtra(Intent.EXTRA_TITLE, if (fromFiles) "选择视频文件（可多选）" else "选择视频（可多选）")
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
        }
        try { host.startActivityForResult(intent, PICK_FILES_REQUEST) }
        catch (error: Exception) { pendingResult = null; result.error("picker-failed", error.message, null) }
    }

    private fun saveDocument(call: MethodCall, result: MethodChannel.Result) {
        val host = activity ?: run { result.error("no-activity", "请在应用中保存备份", null); return }
        if (pendingResult != null) { result.error("busy", "已有文件选择正在进行", null); return }
        val source = call.argument<String>("path")?.let { File(it).canonicalFile }
        if (source == null || !source.isFile || !source.path.startsWith(context.cacheDir.canonicalPath + File.separator)) {
            result.error("bad-file", "备份临时文件不可用", null); return
        }
        pendingResult = result
        exportSource = source
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = call.argument<String>("mime") ?: "video/mp4"
            putExtra(Intent.EXTRA_TITLE, call.argument<String>("filename") ?: source.name)
        }
        try { host.startActivityForResult(intent, SAVE_FILE_REQUEST) }
        catch (error: Exception) { pendingResult = null; exportSource = null; result.error("picker-failed", error.message, null) }
    }

    fun handleActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != PICK_TREE_REQUEST && requestCode != PICK_FILES_REQUEST && requestCode != SAVE_FILE_REQUEST) return false
        val result = pendingResult ?: return true
        pendingResult = null
        val source = exportSource
        exportSource = null
        if (resultCode != Activity.RESULT_OK || data == null) { result.success(null); return true }
        if (requestCode == SAVE_FILE_REQUEST) {
            val uri = data.data
            background(result) { reply ->
                try {
                    requireNotNull(source) { "备份临时文件不可用" }
                    requireNotNull(uri) { "未选择保存位置" }
                    val output = context.contentResolver.openOutputStream(uri, "wt") ?: throw IOException("无法写入保存位置")
                    output.use { sink -> source.inputStream().use { it.copyTo(sink, 1024 * 1024) } }
                    reply.success(uri.toString())
                } catch (error: Exception) {
                    if (uri != null) try { DocumentsContract.deleteDocument(context.contentResolver, uri) } catch (_: Exception) {}
                    reply.error("save-failed", error.message ?: "保存备份失败，请重试", null)
                }
            }
            return true
        }
        val uris = linkedSetOf<Uri>()
        data.data?.let { uris.add(it) }
        data.clipData?.let { clip -> for (i in 0 until clip.itemCount) uris.add(clip.getItemAt(i).uri) }
        uris.forEach { uri ->
            try { context.contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION) }
            catch (_: SecurityException) { /* A temporary grant will use the staging fallback. */ }
        }
        if (requestCode == PICK_TREE_REQUEST) result.success(uris.firstOrNull()?.toString())
        else background(result) { reply ->
            try {
                reply.success(uris.map { uri ->
                    var name = "video.mp4"
                    var size = 0L
                    context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use {
                        if (it.moveToFirst()) { name = it.getString(0) ?: name; if (!it.isNull(1)) size = it.getLong(1) }
                    }
                    if (!isVideo(name) && context.contentResolver.getType(uri)?.startsWith("video/") != true) {
                        throw IOException("请选择视频文件：$name 不是支持的视频")
                    }
                    mapOf("uri" to uri.toString(), "name" to name, "size" to size, "relativePath" to "")
                })
            } catch (error: Exception) { reply.error("read-failed", error.message, null) }
        }
        return true
    }

    private fun openDocument(raw: String?, result: MethodChannel.Result) {
        var descriptor: ParcelFileDescriptor? = null
        try {
            val uri = Uri.parse(requireNotNull(raw))
            val durable = context.contentResolver.persistedUriPermissions.any { grant ->
                grant.isReadPermission && (grant.uri == uri ||
                    (DocumentsContract.isTreeUri(grant.uri) && DocumentsContract.isTreeUri(uri) &&
                        grant.uri.authority == uri.authority &&
                        DocumentsContract.getTreeDocumentId(grant.uri) == DocumentsContract.getTreeDocumentId(uri)))
            }
            if (!durable) { result.success(null); return }
            descriptor = context.contentResolver.openFileDescriptor(uri, "r") ?: throw IOException("无法读取原文件")
            Os.lseek(descriptor.fileDescriptor, 0, OsConstants.SEEK_SET)
            val size = descriptor.statSize
            if (size <= 0) { descriptor.close(); result.success(null); return }
            val path = "/proc/self/fd/${descriptor.fd}"
            // Confirm Dart's file reader can reopen the descriptor before opting into direct access.
            java.io.FileInputStream(path).use { it.channel.position(0) }
            val handle = java.util.UUID.randomUUID().toString()
            handles[handle] = descriptor
            val stat = Os.fstat(descriptor.fileDescriptor)
            result.success(mapOf("handle" to handle, "path" to path, "size" to size,
                "identity" to "$uri:${stat.st_dev}:${stat.st_ino}:${stat.st_mtime}:${stat.st_ctime}"))
        } catch (_: Exception) {
            descriptor?.close()
            result.success(null)
        }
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
