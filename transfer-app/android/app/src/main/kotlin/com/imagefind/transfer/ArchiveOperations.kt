package com.imagefind.transfer

import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract as Docs
import android.util.AtomicFile
import java.io.File
import java.io.IOException
import java.nio.ByteBuffer
import java.security.MessageDigest
import me.zhanghai.android.libarchive.Archive as A
import me.zhanghai.android.libarchive.ArchiveEntry as E
import org.json.JSONObject

/** Native streaming archive IO. Passwords are supplied per call, never journaled. */
class ArchiveOperations(private val context: Context) {
    companion object { private val commitLock = Any() }
    private val resolver get() = context.contentResolver
    private val root get() = File(context.filesDir, "archives").apply { mkdirs() }
    private fun hex(bytes: ByteArray) = bytes.joinToString("") { "%02x".format(it) }
    private fun sha(file: File) = file.inputStream().use { input ->
        val hash = MessageDigest.getInstance("SHA-256"); val bytes = ByteArray(1024 * 1024)
        while (true) { val n = input.read(bytes); if (n < 0) break; hash.update(bytes, 0, n) }
        hex(hash.digest())
    }
    private fun checkedPath(raw: String) = ArchivePaths.checked(raw)
    private fun cancelled(check: () -> Boolean) { if (check()) throw IOException("操作已暂停") }
    private fun session(id: String): File {
        require(id.matches(Regex("[a-f0-9]{64}"))) { "无效压缩包会话" }
        return File(root, id).apply { mkdirs() }
    }
    fun clearCache(keep: Set<String>): List<String> {
        val removed = mutableListOf<String>()
        for (dir in root.listFiles().orEmpty()) {
            if (!dir.name.matches(Regex("[a-f0-9]{64}")) || dir.name in keep) continue
            require(dir.canonicalFile.parentFile == root.canonicalFile) { "无效缓存路径" }
            if (dir.deleteRecursively()) removed.add(dir.name)
        }
        return removed
    }
    private fun writeJson(file: File, value: JSONObject) {
        val atomic = AtomicFile(file); val stream = atomic.startWrite()
        try { stream.write(value.toString().toByteArray()); atomic.finishWrite(stream) }
        catch (e: Exception) { atomic.failWrite(stream); throw e }
    }
    private fun <T> read(file: File, password: String?, work: (Long) -> T): T {
        val archive = A.readNew()
        try {
            A.readSupportFilterAll(archive); A.readSupportFormatAll(archive)
            if (!password.isNullOrEmpty()) A.readAddPassphrase(archive, password.toByteArray())
            A.readOpenFileName(archive, file.absolutePath.toByteArray(), 1024 * 1024)
            return work(archive)
        } finally { A.readFree(archive) }
    }
    private fun entryPath(entry: Long): String {
        require(E.filetype(entry) == E.AE_IFREG || E.filetype(entry) == E.AE_IFDIR) { "不支持链接或特殊文件" }
        require(E.hardlink(entry) == null && E.symlink(entry) == null) { "不支持压缩包链接" }
        return checkedPath(E.pathnameUtf8(entry) ?: throw IOException("无法识别压缩包文件名"))
    }
    private fun data(archive: Long, expected: Long, check: () -> Boolean, consume: (ByteArray, Int) -> Unit): String {
        val hash = MessageDigest.getInstance("SHA-256"); val bytes = ByteArray(1024 * 1024)
        val buffer = ByteBuffer.wrap(bytes); var count = 0L
        while (true) {
            cancelled(check); buffer.clear(); A.readData(archive, buffer)
            val n = buffer.position(); if (n == 0) break
            count += n
            require(count <= expected && count <= 20L * 1024 * 1024 * 1024) { "解压输出超过声明大小或空间限制" }
            hash.update(bytes, 0, n); consume(bytes, n)
        }
        require(count == expected) { "压缩包条目长度校验失败" }
        return hex(hash.digest())
    }
    /** Stage compressed bytes only; directory browsing never expands all files. */
    fun open(args: Map<String, Any?>, check: () -> Boolean): Map<String, Any?> {
        require(!Regex("(?i)(\\.part[0-9]+\\.rar$|\\.(7z|zip)\\.[0-9]+$)").containsMatchIn(args["name"].toString())) { "首版不支持分卷压缩包" }
        val uri = Uri.parse(args["uri"].toString())
        val file = File.createTempFile("open-", ".archive", root)
        try {
            resolver.openInputStream(uri)!!.use { input -> file.outputStream().use { output ->
                val bytes = ByteArray(1024 * 1024)
                while (true) { cancelled(check); val n = input.read(bytes); if (n < 0) break
                    require(root.usableSpace > n + 32L * 1024 * 1024) { "手机空间不足，无法读取压缩包" }
                    output.write(bytes, 0, n)
                }
            } }
            val fingerprint = sha(file); val sessionId = hex(MessageDigest.getInstance("SHA-256").digest((uri.toString() + ":" + fingerprint).toByteArray())); val dir = session(sessionId); val snapshot = File(dir, "source")
            if (!snapshot.exists() && !file.renameTo(snapshot)) throw IOException("无法保存压缩包快照")
            val metadata = JSONObject().put("uri", uri.toString()).put("name", args["name"])
                .put("parent", args["parent"]).put("fingerprint", fingerprint)
            writeJson(File(dir, "source.json"), metadata)
            return list(args + mapOf("archive_id" to sessionId), check)
        } finally { file.delete() }
    }
    fun list(args: Map<String, Any?>, check: () -> Boolean): Map<String, Any?> {
        val id = args["archive_id"].toString(); val dir = session(id)
        require(!JSONObject(File(dir, "source.json").readText()).optBoolean("invalidated")) { "原压缩包已更新，请返回目录重新打开" }
        val prefix = args["path"]?.toString().orEmpty().let { if (it.isEmpty()) "" else checkedPath(it) + "/" }
        val rows = linkedMapOf<String, Map<String, Any?>>()
        val seen = hashSetOf<String>(); var encrypted = false; var format = 0; var count = 0; var total = 0L
        read(File(dir, "source"), args["password"] as? String) { archive ->
            while (true) {
                cancelled(check); val entry = A.readNextHeader(archive); if (entry == 0L) break
                val path = entryPath(entry)
                require(seen.add(path)) { "压缩包包含重名条目，无法安全操作" }
                require(++count <= 100000) { "压缩包超过 10 万个条目" }
                encrypted = encrypted || E.isEncrypted(entry); format = A.format(archive)
                val size = E.size(entry).coerceAtLeast(0); total += size
                require(total <= 20L * 1024 * 1024 * 1024) { "压缩包解压大小超过 20 GiB 限制，请分批处理" }
                if (path.startsWith(prefix) && path.length > prefix.length) {
                    val relative = path.removePrefix(prefix); val name = relative.substringBefore('/')
                    val folder = relative.contains('/') || E.filetype(entry) == E.AE_IFDIR
                    val child = prefix + name
                    if (!rows.containsKey(child) || folder) rows[child] = mapOf(
                        "name" to name, "archive_path" to child, "archive_id" to id,
                        "kind" to if (folder) "folder" else FileKinds.kind(name),
                        "size" to if (folder) 0 else size, "encrypted" to E.isEncrypted(entry)
                    )
                }
                A.readDataSkip(archive)
            }
        }
        require(total <= 1024L * 1024 * 1024 || total <= File(dir, "source").length() * 1000) { "压缩包膨胀比例异常" }
        val metadata = JSONObject(File(dir, "source.json").readText())
        val parent = metadata.optString("parent")
        val writable = !encrypted && ((format and A.FORMAT_BASE_MASK) in setOf(A.FORMAT_ZIP, A.FORMAT_7ZIP)) && parent.startsWith("content://") &&
            resolver.query(Uri.parse(metadata.getString("uri")), arrayOf(Docs.Document.COLUMN_FLAGS), null, null, null)?.use {
                it.moveToFirst() && it.getInt(0) and Docs.Document.FLAG_SUPPORTS_RENAME != 0
            } == true
        return mapOf("archive_id" to id, "can_move" to writable, "encrypted" to encrypted,
            "move_reason" to if (writable) "" else "RAR、加密包、只读来源或不能可靠替换的目录仅支持复制",
            "items" to rows.values.sortedWith(compareBy<Map<String, Any?>> { it["kind"] != "folder" }.thenBy { it["name"].toString() }))
    }
    /** Extract selected paths; ordinary files and empty directories are retained. */
    fun inspect(args: Map<String, Any?>, check: () -> Boolean): Map<String, Any?> {
        val dir = session(args["archive_id"].toString())
        val selected = (args["paths"] as List<*>).map { checkedPath(it.toString()) }
        var files = 0; var media = 0; var folders = 0; var bytes = 0L
        val skipped = mutableListOf<String>()
        read(File(dir, "source"), args["password"] as? String) { archive ->
            while (true) {
                cancelled(check); val entry = A.readNextHeader(archive); if (entry == 0L) break
                val path = entryPath(entry)
                if (selected.any { path == it || path.startsWith("$it/") }) {
                    if (E.filetype(entry) == E.AE_IFDIR) folders++ else {
                        files++; bytes += E.size(entry).coerceAtLeast(0)
                        if (FileKinds.isMedia(path)) media++ else if (skipped.size < 20) skipped.add(path)
                    }
                }
                A.readDataSkip(archive)
            }
        }
        return mapOf("files" to files, "media" to media, "folders" to folders,
            "size" to bytes, "skipped" to files - media, "skipped_names" to skipped)
    }

    fun extract(args: Map<String, Any?>, check: () -> Boolean): List<Map<String, Any?>> {
        val dir = session(args["archive_id"].toString())
        val selected = (args["paths"] as List<*>).map { checkedPath(it.toString()) }
        val result = mutableListOf<Map<String, Any?>>()
        var total = 0L
        read(File(dir, "source"), args["password"] as? String) { archive ->
            val seen = hashSetOf<String>()
            while (true) {
                cancelled(check); val entry = A.readNextHeader(archive); if (entry == 0L) break
                val path = entryPath(entry); require(seen.add(path)) { "压缩包存在重名条目" }
                if (!selected.any { path == it || path.startsWith("$it/") }) { A.readDataSkip(archive); continue }
                val folder = E.filetype(entry) == E.AE_IFDIR
                if (args["media_only"] == true && (folder || FileKinds.kind(path) !in setOf("image", "video"))) { A.readDataSkip(archive); continue }
                val size = if (folder) 0 else E.size(entry)
                require(size >= 0 && total + size <= 20L * 1024 * 1024 * 1024 && dir.usableSpace > size + 32L * 1024 * 1024) { "手机解压空间不足或输出超过限制" }
                total += size
                val output = File(dir, "entries/${args["key"].toString().also { require(it.matches(Regex("[A-Za-z0-9_-]{1,128}"))) }}/" + hex(MessageDigest.getInstance("SHA-256").digest(path.toByteArray())))
                output.parentFile!!.mkdirs()
                val hash = if (folder) "" else output.outputStream().use { stream -> data(archive, size, check) { bytes, n -> stream.write(bytes, 0, n) } }
                result.add(mapOf("name" to path.substringAfterLast('/'), "archive_path" to path,
                    "uri" to output.absolutePath, "size" to size, "sha256" to hash,
                    "relativePath" to path.substringBeforeLast('/', ""), "kind" to if (folder) "folder" else FileKinds.kind(path)))
            }
        }
        return result
    }
    private fun find(parent: Uri, name: String): Uri? {
        val parentId = if (Docs.isDocumentUri(context, parent)) Docs.getDocumentId(parent) else Docs.getTreeDocumentId(parent)
        resolver.query(Docs.buildChildDocumentsUriUsingTree(parent, parentId), arrayOf(Docs.Document.COLUMN_DOCUMENT_ID, Docs.Document.COLUMN_DISPLAY_NAME), null, null, null)?.use { cursor ->
            while (cursor.moveToNext()) if (cursor.getString(1) == name) return Docs.buildDocumentUriUsingTree(parent, cursor.getString(0))
        }
        return null
    }
    /** Rebuild and validate before journaled SAF rename. Backup is retained for recovery. */
    fun commit(args: Map<String, Any?>, check: () -> Boolean): Map<String, Any?> = synchronized(commitLock) {
        commitLocked(args, check)
    }
    private fun commitLocked(args: Map<String, Any?>, check: () -> Boolean): Map<String, Any?> {
        val id = args["archive_id"].toString(); val dir = session(id)
        val key = args["key"].toString(); require(key.matches(Regex("[A-Za-z0-9_-]{1,128}")))
        val metadata = JSONObject(File(dir, "source.json").readText())
        val rawParent = Uri.parse(metadata.getString("parent"))
        val parentId = if (Docs.isDocumentUri(context, rawParent)) Docs.getDocumentId(rawParent) else Docs.getTreeDocumentId(rawParent)
        val parent = Docs.buildDocumentUriUsingTree(rawParent, parentId); val name = metadata.getString("name")
        val journalFile = File(dir, "commit-$key.json")
        if (journalFile.isFile) {
            val journal = JSONObject(journalFile.readText())
            if (journal.optBoolean("committed")) {
                metadata.put("invalidated", true); writeJson(File(dir, "source.json"), metadata)
                return mapOf("committed" to true)
            }
            val backup = find(parent, journal.getString("backup_name"))
            if (backup != null && find(parent, name) == null) {
                require(Docs.renameDocument(resolver, backup, name) != null) { "请恢复压缩包备份后重试" }
            } else if (backup != null && find(parent, name) != null) {
                // Commit may have finished immediately before process death. Verify it.
                val candidate = File(dir, "verify-recovery")
                resolver.openInputStream(find(parent, name)!!)!!.use { input -> candidate.outputStream().use { input.copyTo(it) } }
                val matches = sha(candidate) == journal.optString("replacement_hash"); candidate.delete()
                require(matches) { "原压缩包已变化，备份保留，请人工确认" }
                journal.put("committed", true); writeJson(journalFile, journal)
                metadata.put("invalidated", true); writeJson(File(dir, "source.json"), metadata)
                return mapOf("committed" to true)
            }
        }
        require(list(args + mapOf("path" to ""), check)["can_move"] == true) { "此压缩包不能安全回写，仅支持复制" }
        val removed = (args["paths"] as List<*>).map { checkedPath(it.toString()) }.toSet()
        require(removed.isNotEmpty()) { "没有已校验的待移除条目" }
        val source = File(dir, "source"); val replacement = File(dir, "replacement")
        val expected = linkedMapOf<String, Pair<Long, String>>()
        val writer = A.writeNew()
        try {
            read(source, args["password"] as? String) { archive ->
                var opened = false
                while (true) {
                    cancelled(check); val entry = A.readNextHeader(archive); if (entry == 0L) break
                    if (!opened) {
                        val format = A.format(archive) and A.FORMAT_BASE_MASK
                        if (format == A.FORMAT_ZIP) A.writeSetFormatZip(writer) else A.writeSetFormat7zip(writer)
                        A.writeOpenFileName(writer, replacement.absolutePath.toByteArray()); opened = true
                    }
                    val path = entryPath(entry)
                    // Removal is exact: skipped descendants are never removed with a folder prefix.
                    if (path in removed) { A.readDataSkip(archive); continue }
                    A.writeHeader(writer, entry)
                    val size = if (E.filetype(entry) == E.AE_IFDIR) 0 else E.size(entry)
                    val hash = data(archive, size, check) { bytes, n ->
                        val buffer = ByteBuffer.wrap(bytes, 0, n)
                        while (buffer.hasRemaining()) { val before = buffer.position(); A.writeData(writer, buffer); require(buffer.position() > before) }
                    }
                    expected[path] = size to hash; A.writeFinishEntry(writer)
                }
                require(opened) { "空压缩包无需剪切" }
            }
            A.writeClose(writer)
        } finally { A.writeFree(writer) }
        val actual = linkedMapOf<String, Pair<Long, String>>()
        read(replacement, null) { archive ->
            while (true) { val entry = A.readNextHeader(archive); if (entry == 0L) break
                val path = entryPath(entry); val size = if (E.filetype(entry) == E.AE_IFDIR) 0 else E.size(entry)
                actual[path] = size to data(archive, size, check) { _, _ -> }
            }
        }
        require(expected == actual) { "新压缩包内容校验失败，原包已保留" }
        for (proof in (args["target_proofs"] as? List<*>).orEmpty()) {
            val value = proof as Map<*, *>
            val hash = MessageDigest.getInstance("SHA-256")
            resolver.openInputStream(Uri.parse(value["uri"].toString()))!!.use { input ->
                val bytes = ByteArray(1024 * 1024)
                while (true) { cancelled(check); val n = input.read(bytes); if (n < 0) break; hash.update(bytes, 0, n) }
            }
            require(hex(hash.digest()) == value["sha256"]) { "目标副本已变化，原压缩包保留" }
        }
        val original = find(parent, name) ?: throw IOException("原压缩包不存在")
        val current = File(dir, "current")
        resolver.openInputStream(original)!!.use { input -> current.outputStream().use { input.copyTo(it) } }
        val unchanged = sha(current) == metadata.getString("fingerprint"); current.delete()
        require(unchanged) { "原压缩包已被修改，请重新打开" }
        cancelled(check)
        val backupName = ".imagefind-backup-$key-$name"; val pendingName = ".imagefind-pending-$key-$name"
        val candidate = find(parent, pendingName) ?: Docs.createDocument(resolver, parent, "application/octet-stream", pendingName) ?: throw IOException("无法创建新压缩包")
        resolver.openOutputStream(candidate, "wt")!!.use { output -> replacement.inputStream().use { it.copyTo(output) } }
        val copy = File(dir, "written")
        resolver.openInputStream(candidate)!!.use { input -> copy.outputStream().use { input.copyTo(it) } }
        require(sha(copy) == sha(replacement)) { "目标新压缩包校验失败" }; copy.delete()
        val journal = JSONObject().put("backup_name", backupName).put("pending_name", pendingName).put("replacement_hash", sha(replacement))
        writeJson(journalFile, journal)
        // No cancellation inside the short rename transaction; interrupted commits recover above.
        val backup = Docs.renameDocument(resolver, original, backupName) ?: throw IOException("无法备份原压缩包")
        try { require(Docs.renameDocument(resolver, candidate, name) != null) { "无法替换压缩包" } }
        catch (e: Exception) { Docs.renameDocument(resolver, backup, name); throw e }
        journal.put("committed", true); writeJson(journalFile, journal)
        metadata.put("invalidated", true); writeJson(File(dir, "source.json"), metadata)
        return mapOf("committed" to true, "backup_name" to backupName)
    }
}
