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
        private val SHARE_LOCK = Any()
        const val PICK_TREE_REQUEST = 0x1F01
        const val PICK_FILES_REQUEST = 0x1F02
        const val SAVE_FILE_REQUEST = 0x1F03

        private val VIDEO_EXTENSIONS = setOf(
            "3gp", "asf", "avi", "flv", "m2ts", "m4v", "mkv", "mov", "mp4", "mpeg",
            "mpg", "mts", "ogv", "ts", "vob", "webm", "wmv",
        )

        private fun isVideo(name: String): Boolean =
            FileKinds.isMedia(name)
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
    private val videoScans = HashMap<String, VideoScan>()
    private val shareFile get() = File(context.filesDir,"shared_imports/pending.json")
    private fun shareBatches(): org.json.JSONArray = if(shareFile.isFile) org.json.JSONArray(shareFile.readText()) else org.json.JSONArray()
    private fun saveShares(batches: org.json.JSONArray) {
        shareFile.parentFile?.mkdirs()
        val atomic=android.util.AtomicFile(shareFile)
        val stream=atomic.startWrite()
        try { stream.write(batches.toString().toByteArray(Charsets.UTF_8)); atomic.finishWrite(stream) }
        catch(error: Exception) { atomic.failWrite(stream); throw error }
    }
    private fun enqueueShare(rows: List<Map<String,Any?>>) = synchronized(SHARE_LOCK) {
        val batches=shareBatches(); batches.put(org.json.JSONArray(rows)); saveShares(batches)
    }
    private fun peekShare(): List<Map<String,Any?>>? = synchronized(SHARE_LOCK) {
        val batches=shareBatches()
        if(batches.length()==0) return@synchronized null
        val batch=batches.getJSONArray(0)
        (0 until batch.length()).map { index ->
            val row=batch.getJSONObject(index)
            row.keys().asSequence().associateWith { key -> row.opt(key).let { if(it==org.json.JSONObject.NULL) null else it } }
        }
    }
    private fun acknowledgeShare() = synchronized(SHARE_LOCK) {
        val batches=shareBatches(); if(batches.length()>0) batches.remove(0); saveShares(batches)
    }

    fun close() {
        hashes.close()
        pendingResult?.error("activity-closed", "文件选择已关闭，请重试", null)
        pendingResult = null
        exportSource = null
        io.execute { handles.values.forEach { it.close() }; handles.clear(); videoScans.values.forEach { it.close() }; videoScans.clear() }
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
            "forgetFileOperation" -> background(result) { reply ->
                try { DocumentOperations(context).forget(requireNotNull(call.argument<String>("key"))); reply.success(null) }
                catch(error: Exception) { reply.error("cleanup-failed",error.message,null) }
            }
            "browseDirectory", "copyVideo", "exportVideo" -> background(result) { reply ->
                try {
                    val ops = DocumentOperations(context)
                    if (call.method == "browseDirectory") reply.success(ops.browse(requireNotNull(call.argument<String>("uri"))))
                    else {
                        val key = call.argument<String>("key") ?: ""
                        try { reply.success(ops.copy(call.arguments as Map<String, Any?>) { cancelled.contains(key) }) }
                        finally { cancelled.remove(key) }
                    }
                } catch (error: Exception) { reply.error("file-operation", error.message ?: "文件操作失败，请重新授权后重试", null) }
            }
            "archiveClearCache" -> background(result) { reply ->
                try { reply.success(ArchiveOperations(context).clearCache(call.argument<List<String>>("keep").orEmpty().toSet())) }
                catch(error: Exception) { reply.error("archive-cache", error.message, null) }
            }
            "imagePreview" -> background(result) { reply ->
                try { reply.success(MediaPreview(context).image(requireNotNull(call.argument<String>("uri")))) }
                catch(error: Exception) { reply.error("image-preview", error.message, null) }
            }
            "mediaOpen" -> {
                try {
                    val raw = requireNotNull(call.argument<String>("uri"))
                    val name = requireNotNull(call.argument<String>("name"))

                    val uri = if (raw.startsWith("content://")) Uri.parse(raw) else {
                        val file = File(raw).canonicalFile
                        require(file.path.startsWith(File(context.filesDir, "archives").canonicalPath + File.separator) || file.path.startsWith(File(context.cacheDir, "file_previews").canonicalPath + File.separator))
                        androidx.core.content.FileProvider.getUriForFile(context, context.packageName + ".archivefiles", file)
                    }
                    val mime = android.webkit.MimeTypeMap.getSingleton().getMimeTypeFromExtension(name.substringAfterLast('.', "").lowercase()) ?: "application/octet-stream"
                    val intent = Intent(Intent.ACTION_VIEW).setDataAndType(uri, mime).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    (activity ?: throw IOException("请在应用前台打开预览")).startActivity(if(call.argument<Boolean>("chooser")==true) Intent.createChooser(intent,"打开方式") else intent)
                    result.success(null)
                } catch(error: Exception) { result.error("media-preview", error.message, null) }
            }
            "archiveOpen", "archiveList", "archiveInspect", "archiveExtract", "archiveCommit" -> background(result) { reply ->
                val key = call.argument<String>("key").orEmpty()
                try {
                    val ops = ArchiveOperations(context)
                    @Suppress("UNCHECKED_CAST") val args = call.arguments as Map<String, Any?>
                    val check = { cancelled.contains(key) }
                    reply.success(when(call.method) {
                        "archiveOpen" -> ops.open(args, check)
                        "archiveList" -> ops.list(args, check)
                        "archiveInspect" -> ops.inspect(args, check)
                        "archiveExtract" -> ops.extract(args, check)
                        else -> ops.commit(args, check)
                    })
                } catch(error: Exception) { reply.error("archive-operation", error.message ?: "压缩包操作失败", null) }
                finally { cancelled.remove(key) }
            }
            "isSupported" -> result.success(true)
            "storageSpace" -> result.success(android.os.StatFs(context.filesDir.path).availableBytes)
            "documentParent" -> background(result) { reply ->
                try {
                    val uri = Uri.parse(call.argument<String>("uri"))
                    val rootId = DocumentsContract.getTreeDocumentId(uri)
                    val currentId = if (DocumentsContract.isDocumentUri(context, uri)) DocumentsContract.getDocumentId(uri) else rootId
                    if (rootId == currentId) {
                        reply.success(null)
                    } else if (android.os.Build.VERSION.SDK_INT >= 26) {
                        val path = DocumentsContract.findDocumentPath(context.contentResolver, uri)?.path
                            ?: throw IllegalStateException("无法读取上级目录，请重新授权")
                        val rootIndex = path.indexOf(rootId)
                        if (rootIndex < 0 || path.size - 1 <= rootIndex)
                            throw IllegalStateException("目录不在授权范围内")
                        reply.success(DocumentsContract.buildDocumentUriUsingTree(uri, path[path.size - 2]).toString())
                    } else {
                        throw IllegalStateException("无法读取上级目录，请重新选择目录")
                    }
                } catch (error: Exception) { reply.error("document-parent", error.message, null) }
            }
            "documentStat", "documentCreate", "documentRename", "documentDelete", "documentWrite" -> background(result) { reply ->
                try {
                    val ops=DocumentOperations(context); val uri=call.argument<String>("uri").orEmpty()
                    reply.success(when(call.method) {
                        "documentStat" -> ops.stat(uri)
                        "documentCreate" -> ops.create(uri,call.argument<String>("name").orEmpty(),call.argument<Boolean>("folder")==true)
                        "documentRename" -> ops.rename(uri,call.argument<String>("name").orEmpty())
                        "documentDelete" -> { ops.delete(uri); null }
                        else -> { ops.write(uri,call.argument<String>("source").orEmpty()) { cancelled.contains(call.argument<String>("key").orEmpty()) }; null }
                    })
                } catch(error: Exception) { reply.error("document-operation",error.message,null) }
            }
            "smbCancel" -> { NativeSmb.cancel(call.argument<String>("key").orEmpty()); result.success(null) }
            "smb" -> background(result) { reply ->
                try { @Suppress("UNCHECKED_CAST") val args = call.arguments as Map<String, Any?>
                    reply.success(NativeSmb.execute(args))
                } catch(error: Exception) { reply.error("smb-operation", error.message, null) }
            }
            "createLocalDirectory" -> background(result) { reply ->
                try { reply.success(DocumentOperations(context).directory(requireNotNull(call.argument<String>("target")), call.argument<String>("path").orEmpty())) }
                catch(error: Exception) { reply.error("directory-operation", error.message, null) }
            }
            "pickDirectory" -> pickDirectory(result)
            "pickVideos" -> pickVideos(result)
            "pickGalleryVideos" -> pickVideos(result, gallery = true)
            "pickCompatibleVideos" -> pickVideos(result, compatible = true)
            "takeSharedVideos" -> result.success(peekShare())
            "ackSharedVideos" -> { acknowledgeShare(); result.success(null) }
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
            "listVideoBatch" -> background(result) { reply ->
                val requested = call.argument<String>("scanId")
                val id = requested ?: java.util.UUID.randomUUID().toString()
                try {
                    val scan = if (requested == null) {
                        videoScans.values.forEach { it.close() }; videoScans.clear()
                        VideoScan(Uri.parse(requireNotNull(call.argument<String>("treeUri")))).also { videoScans[id] = it }
                    } else requireNotNull(videoScans[id]) { "目录读取已结束，请重新选择" }
                    val items = scan.next()
                    val done = scan.finished
                    if (done) { scan.close(); videoScans.remove(id) }
                    reply.success(mapOf("scanId" to id, "items" to items, "done" to done))
                } catch (error: Exception) {
                    videoScans.remove(id)?.close()
                    reply.error("list-failed", error.message, null)
                }
            }
            "closeVideoScan" -> background(result) { reply ->
                videoScans.remove(call.argument<String>("scanId"))?.close()
                reply.success(null)
            }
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
                Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PREFIX_URI_PERMISSION,
            )
        }
        pickerActivity.startActivityForResult(intent, PICK_TREE_REQUEST)
    }

    private fun pickVideos(result: MethodChannel.Result, fromFiles: Boolean = false, gallery: Boolean = false, compatible: Boolean = false) {
        val host = activity ?: run { result.error("no-activity", "请在应用中选择文件", null); return }
        if (pendingResult != null) { result.error("busy", "已有文件选择正在进行", null); return }
        pendingResult = result
        val intent = Intent(when {
            compatible -> Intent.ACTION_GET_CONTENT
            gallery && android.os.Build.VERSION.SDK_INT >= 33 -> android.provider.MediaStore.ACTION_PICK_IMAGES
            gallery -> Intent.ACTION_GET_CONTENT
            else -> Intent.ACTION_OPEN_DOCUMENT
        }).apply {
            if (!gallery) addCategory(Intent.CATEGORY_OPENABLE)
            // Browsing all documents exposes storage folders even on OEM
            // pickers that route video/* straight into the media gallery.
            type = "*/*"
            putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("video/*", "image/*"))
            putExtra(Intent.EXTRA_TITLE, if (fromFiles) "选择图片和视频（可多选）" else "选择图片和视频（可多选）")
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
            if (gallery && android.os.Build.VERSION.SDK_INT >= 33)
                putExtra(android.provider.MediaStore.EXTRA_PICK_IMAGES_MAX, android.provider.MediaStore.getPickImagesMaxLimit())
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
            type = call.argument<String>("mime") ?: "application/octet-stream"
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
            try { context.contentResolver.takePersistableUriPermission(uri, data.flags and (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)) }
            catch (_: Exception) { /* Temporary grants are staged before leaving the picker. */ }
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
                    val readable = durableOrStage(uri, name)
                    mapOf("uri" to readable, "name" to name, "size" to if(readable.startsWith("/")) File(readable).length() else size, "relativePath" to "")
                })
            } catch (error: Exception) { reply.error("read-failed", error.message, null) }
        }
        return true
    }

    private fun durableOrStage(uri: Uri, name: String): String {
        if (context.contentResolver.persistedUriPermissions.any { it.isReadPermission && it.uri == uri }) return uri.toString()
        val root = File(context.filesDir, "shared_imports").apply { mkdirs() }
        val dir = File(root, java.util.UUID.randomUUID().toString()).apply { mkdirs() }
        val output = File(dir, File(name).name)
        try {
            (context.contentResolver.openInputStream(uri) ?: throw IOException("无法读取所选视频，请重新授权")).use { input ->
                output.outputStream().use { input.copyTo(it, 1024 * 1024) }
            }
        } catch (error: Exception) { output.delete(); dir.delete(); throw error }
        return output.absolutePath
    }

    @Suppress("DEPRECATION")
    fun receiveShare(intent: Intent?) {
        if (intent?.action !in setOf(Intent.ACTION_SEND, Intent.ACTION_SEND_MULTIPLE)) return
        val uris = linkedSetOf<Uri>()
        if(intent?.action==Intent.ACTION_SEND) intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)?.let { uris.add(it) }
        if(intent?.action==Intent.ACTION_SEND_MULTIPLE) intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)?.let { uris.addAll(it) }
        intent?.clipData?.let { clip -> for (i in 0 until clip.itemCount) uris.add(clip.getItemAt(i).uri) }
        intent?.action = Intent.ACTION_MAIN
        intent?.removeExtra(Intent.EXTRA_STREAM)
        intent?.clipData = null
        io.execute {
            try {
                val rows = uris.filter { it.scheme == "content" }.map { uri ->
                    var name = "video.mp4"
                    context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
                        if (it.moveToFirst()) name = it.getString(0) ?: name
                    }
                    if (!isVideo(name) && context.contentResolver.getType(uri)?.startsWith("video/") != true)
                        throw IOException("分享内容不是支持的图片或视频")
                    val path = durableOrStage(uri, name)
                    mapOf<String, Any?>("uri" to path, "name" to name, "size" to File(path).length(), "relativePath" to "")
                }
                if (rows.isNotEmpty()) enqueueShare(rows)
            } catch (_: Exception) { enqueueShare(listOf(mapOf("error" to "无法读取分享的视频，请从相册重新分享或改用文件选择"))) }
        }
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

    private inner class VideoScan(tree: Uri) {
        private val pending = java.util.ArrayDeque<Triple<Uri, String, Int>>()
        private var cursor: android.database.Cursor? = null
        private var current: Triple<Uri, String, Int>? = null
        var finished = false
            private set
        init { pending.add(Triple(tree, "", 0)) }
        fun next(): List<Map<String, Any?>> {
            val out = ArrayList<Map<String, Any?>>(200)
            var examined = 0
            while (out.size < 200 && examined < 1000) {
                if (cursor == null) {
                    if (pending.isEmpty()) { finished = true; break }
                    current = pending.removeFirst()
                    val (uri, _, _) = current!!
                    val children = DocumentsContract.buildChildDocumentsUriUsingTree(uri,
                        if (DocumentsContract.isDocumentUri(context, uri)) DocumentsContract.getDocumentId(uri) else DocumentsContract.getTreeDocumentId(uri))
                    cursor = context.contentResolver.query(children, arrayOf(
                        DocumentsContract.Document.COLUMN_DOCUMENT_ID, DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                        DocumentsContract.Document.COLUMN_MIME_TYPE, DocumentsContract.Document.COLUMN_SIZE), null, null, null)
                    if (cursor == null) throw IOException("无法读取所选目录")
                }
                val c = cursor!!
                if (!c.moveToNext()) { c.close(); cursor = null; continue }
                examined++
                val (uri, prefix, depth) = current!!
                val documentId = c.getString(0) ?: continue
                val name = c.getString(1) ?: continue
                val document = DocumentsContract.buildDocumentUriUsingTree(uri, documentId)
                if (c.getString(2) == DocumentsContract.Document.MIME_TYPE_DIR) {
                    if (depth < 12) pending.add(Triple(document, if (prefix.isEmpty()) name else "$prefix/$name", depth + 1))
                } else if (isVideo(name)) {
                    out.add(mapOf("uri" to document.toString(), "name" to name,
                        "size" to if(c.isNull(3)) 0L else c.getLong(3), "relativePath" to prefix))
                }
            }
            return out
        }
        fun close() { cursor?.close(); cursor = null; pending.clear(); finished = true }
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
            if (DocumentsContract.isDocumentUri(context, treeUri)) DocumentsContract.getDocumentId(treeUri) else DocumentsContract.getTreeDocumentId(treeUri),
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
        var partial: File? = null
        try {
            val destinationPath = call.argument<String>("destinationPath")
            val target = if (destinationPath == null) File(File(root, key), sanitize(filename))
                else File(destinationPath).canonicalFile.also {
                    require(it.path.startsWith(context.filesDir.canonicalPath + File.separator)) { "仅允许应用内暂存文件" }
                }
            val directory = target.parentFile ?: throw IOException("暂存目录不可用")
            if (!directory.exists() && !directory.mkdirs()) {
                throw IOException("无法创建暂存目录")
            }
            val temporary = File(directory, target.name + ".part")
            partial = temporary
            // Incremental folder imports may restart after dying before Dart
            // recorded the staged path. Reclaim that attempt before checking space.
            val requiredSpace = call.argument<Number>("requiredSpace")?.toLong()
            if (requiredSpace != null) {
                require(!temporary.exists() || temporary.delete()) { "无法清理未完成的暂存文件" }
                require(!target.exists() || target.delete()) { "无法清理未完成的暂存文件" }
                require(directory.usableSpace >= requiredSpace) { "暂存空间不足，无法准备当前文件；来源保留" }
            }
            (if (uriString.startsWith("/")) File(uriString).inputStream() else context.contentResolver.openInputStream(Uri.parse(uriString))).use { input ->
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
            partial?.delete()
            cancelled.remove(key)
        }
    }

    private fun sanitize(name: String): String {
        val cleaned = name.replace(Regex("[/\\\\\\u0000]"), "_").trim()
        val trimmed = cleaned.trimEnd('.', ' ')
        return (if (trimmed.isEmpty()) "upload.bin" else trimmed).takeLast(120)
    }
}
