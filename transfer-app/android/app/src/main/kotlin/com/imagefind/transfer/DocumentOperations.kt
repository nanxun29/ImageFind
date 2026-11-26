package com.imagefind.transfer

import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract as Docs
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.security.MessageDigest
import org.json.JSONObject

class DocumentOperations(private val context: Context) {
    fun stat(raw: String): Map<String, Any?>? {
        val uri=Uri.parse(raw)
        return resolver.query(uri,arrayOf(Docs.Document.COLUMN_DISPLAY_NAME,Docs.Document.COLUMN_SIZE,
            Docs.Document.COLUMN_LAST_MODIFIED,Docs.Document.COLUMN_MIME_TYPE),null,null,null)?.use { c ->
            if(!c.moveToFirst()) null else mapOf("uri" to raw,"name" to c.getString(0),
                "size" to if(c.isNull(1)) 0L else c.getLong(1),"modified" to if(c.isNull(2)) 0L else c.getLong(2),
                "kind" to if(c.getString(3)==Docs.Document.MIME_TYPE_DIR) "folder" else FileKinds.kind(c.getString(0)))
        }
    }
    fun create(raw: String, name: String, folder: Boolean): String {
        clean(name)
        val mime=if(folder) Docs.Document.MIME_TYPE_DIR else android.webkit.MimeTypeMap.getSingleton().getMimeTypeFromExtension(name.substringAfterLast('.', "").lowercase()) ?: "application/octet-stream"
        return (Docs.createDocument(resolver,document(Uri.parse(raw)),mime,name) ?: throw IOException("目录不可写，请重新授权")).toString()
    }
    fun rename(raw: String, name: String): String {
        clean(name)
        val uri = Uri.parse(raw)
        if (android.os.Build.VERSION.SDK_INT >= 26) {
            val path = Docs.findDocumentPath(resolver, uri)?.path
                ?: throw IOException("无法确定父目录，请重新授权后重试")
            require(path.size >= 2) { "不支持重命名授权根目录" }
            val parent = Docs.buildDocumentUriUsingTree(uri, path[path.size - 2])
            val existing = child(parent, name)
            require(existing == null || existing == uri) { "目标名称已存在，请换一个名称" }
        }
        return (Docs.renameDocument(resolver,uri,name) ?: throw IOException("重命名失败")).toString()
    }
    fun delete(raw: String) { if(!Docs.deleteDocument(resolver,Uri.parse(raw))) throw IOException("删除失败，请检查目录授权") }
    fun write(raw: String, source: String, cancelled: () -> Boolean = { false }) {
        val file=File(source).canonicalFile
        require(file.path.startsWith(File(context.applicationInfo.dataDir).canonicalPath+File.separator)) { "仅允许应用内暂存文件" }
        file.inputStream().use { from -> (resolver.openOutputStream(Uri.parse(raw),"wt") ?: throw IOException("目标不可写")).use { to ->
            val bytes=ByteArray(1024*1024)
            while(true) { if(cancelled()) throw IOException("操作已暂停"); val n=from.read(bytes); if(n<0) break; to.write(bytes,0,n) }
        } }
    }
    private val resolver get() = context.contentResolver
    private val extensions = setOf("mp4","mkv","mov","avi","webm","m4v","3gp","mpeg","mpg","ts","mts","m2ts","wmv","flv","vob","ogv","asf")
    private fun id(uri: Uri) = if (Docs.isDocumentUri(context, uri)) Docs.getDocumentId(uri) else Docs.getTreeDocumentId(uri)
    private fun document(uri: Uri) = Docs.buildDocumentUriUsingTree(uri, id(uri))
    fun browse(raw: String): List<Map<String, Any?>> {
        val tree = Uri.parse(raw)
        val children = Docs.buildChildDocumentsUriUsingTree(tree, id(tree))
        val rows = mutableListOf<Map<String, Any?>>()
        val cursor = resolver.query(children, arrayOf(Docs.Document.COLUMN_DOCUMENT_ID, Docs.Document.COLUMN_DISPLAY_NAME,
            Docs.Document.COLUMN_MIME_TYPE, Docs.Document.COLUMN_SIZE, Docs.Document.COLUMN_LAST_MODIFIED), null, null, null)
            ?: throw IOException("无法读取目录，请重新授权或改用相册选择")
        cursor.use { c -> while(c.moveToNext()) {
            val name = c.getString(1) ?: continue
            val folder = c.getString(2) == Docs.Document.MIME_TYPE_DIR
            rows.add(mapOf("uri" to Docs.buildDocumentUriUsingTree(tree,c.getString(0)).toString(), "name" to name,
                "kind" to if(folder) "folder" else FileKinds.kind(name), "size" to if(c.isNull(3)) 0L else c.getLong(3), "modified" to if(c.isNull(4)) 0L else c.getLong(4)))
        } }
        return rows.sortedWith(compareBy<Map<String, Any?>> { it["kind"] != "folder" }.thenBy { it["name"].toString().lowercase() })
    }
    private fun child(parent: Uri, name: String): Uri? {
        val uri = Docs.buildChildDocumentsUriUsingTree(parent,id(parent))
        resolver.query(uri,arrayOf(Docs.Document.COLUMN_DOCUMENT_ID,Docs.Document.COLUMN_DISPLAY_NAME),null,null,null)?.use { c ->
            while(c.moveToNext()) if(c.getString(1) == name) return Docs.buildDocumentUriUsingTree(parent,c.getString(0))
        }
        return null
    }
    private fun clean(name: String): String {
        require(name.isNotBlank() && name !in setOf(".","..") && !name.contains('/') && !name.contains('\\') && !name.contains('\u0000')) { "无效文件名" }
        return name
    }
    fun directory(target: String, relative: String): String {
        var parent = document(Uri.parse(target))
        for (part in relative.split('/').filter { it.isNotEmpty() }) {
            clean(part)
            parent = child(parent, part) ?: Docs.createDocument(resolver, parent, Docs.Document.MIME_TYPE_DIR, part)
                ?: throw IOException("无法创建目标目录")
            val mime = resolver.getType(parent)
            require(mime == Docs.Document.MIME_TYPE_DIR) { "目标存在同名文件，无法创建目录" }
        }
        return parent.toString()
    }
    private fun input(raw: String): InputStream {
        if (raw.startsWith("content://")) return resolver.openInputStream(Uri.parse(raw)) ?: throw IOException("无法读取视频，请重新授权")
        val file = File(raw).canonicalFile
        require(file.path.startsWith(context.filesDir.canonicalPath + File.separator) || file.path.startsWith(context.cacheDir.canonicalPath + File.separator) || file.path.startsWith(File(context.applicationInfo.dataDir,"app_flutter").canonicalPath + File.separator)) { "只允许导出应用内文件" }
        return file.inputStream()
    }
    private fun digest(raw: String, cancelled: () -> Boolean): Pair<String,Long> {
        val md = MessageDigest.getInstance("SHA-256"); var size = 0L
        input(raw).use { source -> val buffer=ByteArray(1024*1024)
            while(true) { if(cancelled()) throw IOException("操作已暂停"); val n=source.read(buffer); if(n<0) break; md.update(buffer,0,n); size+=n }
        }
        return md.digest().joinToString("") { "%02x".format(it) } to size
    }
    fun forget(key: String) {
        require(key.matches(Regex("[A-Za-z0-9_-]{1,128}")))
        val journal=File(context.filesDir,"file_operations/$key.json")
        if(journal.isFile) {
            val state=JSONObject(journal.readText())
            if(!state.optBoolean("verified") && state.optString("output").isNotEmpty())
                Docs.deleteDocument(resolver,Uri.parse(state.getString("output")))
            journal.delete()
        }
    }
    /** Journal survives process death, including the commit-before-source-delete boundary. */
    fun copy(args: Map<String, Any?>, cancelled: () -> Boolean): Map<String, Any?> {
        val key = args["key"].toString(); require(key.matches(Regex("[A-Za-z0-9_-]{1,128}")))
        val source = args["uri"].toString(); val target = args["target"].toString(); val name = clean(args["name"].toString())
        val root = File(context.filesDir,"file_operations").apply { mkdirs() }
        val journal = File(root,"$key.json")
        var state = if(journal.isFile) JSONObject(journal.readText()) else JSONObject()
        fun save() { val temp=File(root,"$key.tmp"); temp.writeText(state.toString()); if(!temp.renameTo(journal)) throw IOException("无法保存文件任务状态") }
        if(state.optString("source") != source || state.optString("target") != target) {
            state = JSONObject().put("source",source).put("target",target)
        }
        var output = state.optString("output")
        if(!state.optBoolean("verified")) {
            if(output.isNotEmpty()) { runCatching { Docs.deleteDocument(resolver,Uri.parse(output)) }; state.remove("output"); save() }
            var parent = document(Uri.parse(target))
            val relative=args["relativePath"]?.toString().orEmpty()
            if(relative.isNotEmpty()) for(part in relative.split('/')) {
                clean(part)
                parent=child(parent,part) ?: Docs.createDocument(resolver,parent,Docs.Document.MIME_TYPE_DIR,part) ?: throw IOException("无法创建目标目录")
            }
            var chosen=name; var n=2
            if (args["conflict"] == "skip" && child(parent, name) != null)
                return mapOf("skipped" to true, "size" to 0L)
            while(child(parent,chosen)!=null) { val ext=name.substringAfterLast('.',""); val stem=if(ext.isEmpty()) name else name.dropLast(ext.length+1); chosen=if(ext.isEmpty()) "$stem ($n)" else "$stem ($n).$ext"; n++ }
            val mime=android.webkit.MimeTypeMap.getSingleton().getMimeTypeFromExtension(name.substringAfterLast('.', "").lowercase()) ?: "application/octet-stream"
            val destination=Docs.createDocument(resolver,parent,mime,chosen) ?: throw IOException("目标目录不可写，请重新授权")
            output=destination.toString(); state.put("output",output); save()
            val hash=MessageDigest.getInstance("SHA-256"); var size=0L
            input(source).use { from -> (resolver.openOutputStream(destination,"wt") ?: throw IOException("无法写入视频")).use { to ->
                val buffer=ByteArray(1024*1024)
                while(true) { if(cancelled()) throw IOException("操作已暂停"); val count=from.read(buffer); if(count<0) break; to.write(buffer,0,count); hash.update(buffer,0,count); size+=count }
            } }
            val actual=digest(output,cancelled)
            val expected=hash.digest().joinToString("") { "%02x".format(it) }
            if(actual.first!=expected || actual.second!=size) throw IOException("目标视频校验失败，源视频已保留")
            state.put("verified",true).put("hash",expected).put("size",size); save()
        }
        if(args["move"]==true && !state.optBoolean("sourceDeleted")) {
            if(cancelled()) throw IOException("操作已暂停")
            val actual=digest(output,cancelled)
            require(actual.first==state.getString("hash") && actual.second==state.getLong("size")) { "目标副本已变化，保留源视频" }
            require(source.startsWith("content://")) { "只能移动授权目录内的视频" }
            val sourceExists = resolver.query(Uri.parse(source),arrayOf(Docs.Document.COLUMN_DOCUMENT_ID),null,null,null)?.use { it.moveToFirst() } == true
            if(sourceExists) {
                val sourceNow=digest(source,cancelled)
                require(sourceNow.first==state.getString("hash") && sourceNow.second==state.getLong("size")) { "源视频已变化，保留源视频和副本" }
            }
            if(sourceExists && !Docs.deleteDocument(resolver,Uri.parse(source))) throw IOException("视频已复制，但源文件删除失败，请重新授权后重试")
            state.put("sourceDeleted",true); save()
        }
        return mapOf("uri" to output,"size" to state.getLong("size"))
    }
}
