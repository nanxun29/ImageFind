package com.imagefind.transfer

import java.io.Closeable
import java.io.IOException
import java.io.InputStream
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors

/** Native byte counts are Long on every Android ABI. Sessions retain the
 * digest and owned stream across a pause, but never across a process restart. */
class UploadHashSessions : Closeable {
    private val executor = Executors.newFixedThreadPool(4)
    private val sessions = ConcurrentHashMap<String, Session>()

    class Session(val total: Long, private val stream: InputStream) : Closeable {
        private val gate = Object()
        @Volatile var read = 0L
            private set
        @Volatile private var paused = false
        @Volatile private var cancelled = false
        @Volatile private var digest: String? = null
        @Volatile private var error: String? = null
        @Volatile private var errorKind: String? = null
        fun run() {
            try {
                val sha = MessageDigest.getInstance("SHA-256")
                val buffer = ByteArray(256 * 1024)
                stream.use { input ->
                    while (read < total) {
                        synchronized(gate) {
                            while (paused && !cancelled) gate.wait()
                            if (cancelled) return
                        }
                        val count = input.read(buffer, 0, minOf(buffer.size.toLong(), total - read).toInt())
                        if (count < 0) throw IOException("文件读取提前结束：已读取 $read / $total 字节")
                        if (count == 0) continue
                        sha.update(buffer, 0, count)
                        read += count.toLong()
                    }
                    if (input.read() != -1) throw IOException("文件大小已变化：超过 $total 字节")
                }
                if (!cancelled) digest = sha.digest().joinToString("") { "%02x".format(it.toInt() and 255) }
            } catch (failure: Exception) {
                if (!cancelled) {
                    errorKind = if (failure is IOException || failure is SecurityException) "read" else "hash"
                    error = failure.message ?: failure.javaClass.simpleName
                }
            } finally { try { stream.close() } catch (_: Exception) {} }
        }
        fun pause() { paused = true }
        fun resume() { synchronized(gate) { paused = false; gate.notifyAll() } }
        fun status(): Map<String, Any?> {
            val completed = digest
            val failure = error
            return mapOf("read" to read, "total" to total,
                "digest" to completed, "error" to failure, "errorKind" to errorKind, "paused" to paused)
        }
        override fun close() {
            synchronized(gate) { cancelled = true; gate.notifyAll() }
            try { stream.close() } catch (_: Exception) {}
        }
    }

    @Synchronized fun start(key: String, total: Long, open: () -> InputStream): Map<String, Any?> {
        require(total > 0) { "所选文件为空" }
        sessions[key]?.let { it.resume(); return it.status() }
        // Only paused/finished tasks may be evicted; active workers own permits.
        if (sessions.size >= 8) {
            sessions.entries.firstOrNull { (_, s) ->
                val v = s.status(); v["paused"] == true || v["digest"] != null || v["error"] != null
            }?.let { sessions.remove(it.key)?.close() }
        }
        check(sessions.size < 8) { "文件校验任务过多" }
        val session = Session(total, open())
        sessions[key] = session
        executor.execute { session.run() }
        return session.status()
    }
    fun status(key: String) = sessions[key]?.status()
    fun pause(key: String) { sessions[key]?.pause() }
    fun dispose(key: String) { sessions.remove(key)?.close() }
    fun forget(prefix: String) { sessions.keys.filter { it.startsWith("$prefix:") }.forEach(::dispose) }
    override fun close() { sessions.values.forEach { it.close() }; sessions.clear(); executor.shutdownNow() }
}
