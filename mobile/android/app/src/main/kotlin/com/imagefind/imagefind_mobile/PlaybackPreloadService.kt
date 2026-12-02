package com.imagefind.mobile

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import org.json.JSONArray
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.Future

/** Best-effort, bounded preparation. No keys, signed URLs or headers are saved. */
class PlaybackPreloadService : Service() {
    private val executor = Executors.newSingleThreadExecutor()
    private var work: Future<*>? = null
    @Volatile private var taskId: String? = null
    @Volatile private var connection: HttpURLConnection? = null

    companion object {
        private const val CHANNEL = "imagefind-playback-preload"
        private const val NOTIFICATION = 9183
        private const val BLOCK = 1024 * 1024L
        private val pending = ConcurrentHashMap.newKeySet<String>()
        private val cancelled = ConcurrentHashMap.newKeySet<String>()
        @Volatile private var running: PlaybackPreloadService? = null

        fun attach(context: Context, channel: MethodChannel) {
            channel.setMethodCallHandler { call, result ->
                try {
                    val id = call.argument<String>("id") ?: error("Missing preparation id")
                    when (call.method) {
                        "cancel" -> {
                            if (pending.contains(id)) cancelled.add(id)
                            running?.let { if (it.taskId == id) it.stopSelf() }
                            result.success(null)
                        }
                        "start" -> {
                            val path = File(call.argument<String>("directory")!!).canonicalFile
                            val root = File(context.cacheDir, "playback-ranges").canonicalFile
                            require(path.path.startsWith(root.path + File.separator))
                            val intent = Intent(context, PlaybackPreloadService::class.java)
                                .putExtra("id", id).putExtra("directory", path.path)
                                .putExtra("url", call.argument<String>("url"))
                                .putExtra("headers", JSONObject(call.argument<Map<String,String>>("headers") ?: emptyMap<String,String>()).toString())
                                .putExtra("size", call.argument<Number>("size")!!.toLong())
                                .putExtra("limit", call.argument<Number>("limit")!!.toLong())
                                .putExtra("wifi", call.argument<Boolean>("wifi") ?: true)
                                .putExtra("hash", call.argument<String>("hash"))
                            pending.add(id)
                            try {
                                if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(intent) else context.startService(intent)
                            } catch (error: Exception) { pending.remove(id); cancelled.remove(id); throw error }
                            result.success(null)
                        }
                        else -> result.notImplemented()
                    }
                } catch (error: Exception) {
                    result.error("preparation-unavailable", "暂时无法后台预加载", null)
                }
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null
    override fun onCreate() {
        super.onCreate()
        running = this
        if (Build.VERSION.SDK_INT >= 26) {
            getSystemService(NotificationManager::class.java).createNotificationChannel(
                NotificationChannel(CHANNEL, "播放预加载", NotificationManager.IMPORTANCE_LOW))
        }
    }
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        startForeground(NOTIFICATION, NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.stat_sys_download).setContentTitle("ImageFind")
            .setContentText("正在准备下一集").setOngoing(true).setOnlyAlertOnce(true).build())
        work?.cancel(true)
        connection?.disconnect()
        val id = intent?.getStringExtra("id")
        taskId = id
        if (id != null) pending.remove(id)
        if (id == null || cancelled.remove(id)) { stopSelf(startId); return START_NOT_STICKY }
        work = executor.submit {
            try {
                val source = URL(intent.getStringExtra("url"))
                require(source.protocol == "http" || source.protocol == "https")
                val directory = File(intent.getStringExtra("directory")!!).apply { mkdirs() }
                val size = intent.getLongExtra("size", 0)
                val limit = intent.getLongExtra("limit", 0).coerceAtMost(size)
                require(size > 0 && limit > 0)
                val headers = JSONObject(intent.getStringExtra("headers") ?: "{}")
                val indices = linkedSetOf<Long>()
                var offset = 0L
                while (offset < (limit - BLOCK).coerceAtLeast(0)) { indices.add(offset / BLOCK); offset += BLOCK }
                indices.add((size - 1) / BLOCK)
                val until = System.nanoTime() + java.util.concurrent.TimeUnit.MINUTES.toNanos(30)
                var observedVersion: String? = null
                for (index in indices) {
                    if (Thread.currentThread().isInterrupted || cancelled.contains(id) || taskId != id || System.nanoTime() >= until) break
                    val manager = getSystemService(ConnectivityManager::class.java)
                    val capabilities = manager.getNetworkCapabilities(manager.activeNetwork) ?: break
                    if (intent.getBooleanExtra("wifi", true) && !capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) && !capabilities.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) break
                    // Formal transfers always have priority over speculative reads.
                    if (TransferHost.hasActiveByteTransfers()) break
                    val start = index * BLOCK
                    val end = minOf(size - 1, start + BLOCK - 1)
                    val file = File(directory, "$index.range")
                    if (observedVersion != null && file.exists() && file.length() == end - start + 1) continue
                    var target = source
                    var redirects = 0
                    var sameOrigin = true
                    var remote: HttpURLConnection
                    while (true) {
                        remote = target.openConnection() as HttpURLConnection
                        connection = remote
                        remote.instanceFollowRedirects = false
                        remote.connectTimeout = 15000
                        remote.readTimeout = 15000
                        for (key in headers.keys()) {
                            if (sameOrigin || !key.equals("Authorization", true) && !key.equals("Cookie", true)) remote.setRequestProperty(key, headers.getString(key))
                        }
                        remote.setRequestProperty("Range", "bytes=$start-$end")
                        if (remote.responseCode !in listOf(301,302,303,307,308)) break
                        require(++redirects <= 5)
                        val next = URL(target, remote.getHeaderField("Location"))
                        sameOrigin = sameOrigin && source.protocol == next.protocol && source.host == next.host && source.port == next.port
                        remote.disconnect()
                        target = next
                    }
                    require(remote.responseCode == 206 && remote.getHeaderField("Content-Range") == "bytes $start-$end/$size")
                    val etag = remote.getHeaderField("ETag")?.takeUnless { it.startsWith("W/") }
                    val modified = remote.getHeaderField("Last-Modified")
                    val hash = intent.getStringExtra("hash")
                    val version = JSONArray().put(size).put(etag ?: JSONObject.NULL).put(modified ?: JSONObject.NULL).put(hash ?: JSONObject.NULL).toString()
                    if (observedVersion != null) require(observedVersion == version)
                    else {
                        val metadata = File(directory, "version.json")
                        if (etag == null && modified == null && hash == null || !metadata.exists() || metadata.readText() != version) {
                            directory.listFiles()?.filter { it.name.endsWith(".range") }?.forEach { it.delete() }
                        }
                        metadata.writeText(version)
                        observedVersion = version
                    }
                    if (file.exists() && file.length() == end - start + 1) { remote.disconnect(); continue }
                    val temporary = File(directory, "$index.$id.tmp")
                    try {
                        remote.inputStream.use { input -> temporary.outputStream().use { output ->
                            val buffer = ByteArray(65536)
                            var bytes = 0L
                            while (true) {
                                if (Thread.currentThread().isInterrupted || taskId != id || cancelled.contains(id)) error("Cancelled")
                                val count = input.read(buffer)
                                if (count < 0) break
                                bytes += count
                                require(bytes <= end - start + 1)
                                output.write(buffer,0,count)
                            }
                            require(bytes == end - start + 1)
                        } }
                        if (!file.exists()) require(temporary.renameTo(file))
                    } finally { temporary.delete(); remote.disconnect() }
                    Thread.sleep(100)
                }
            } catch (_: Exception) { /* Foreground playback performs normal recovery. */ }
            finally { cancelled.remove(id); if (taskId == id) stopSelf(startId) }
        }
        return START_NOT_STICKY
    }
    override fun onTimeout(startId: Int, fgsType: Int) { stopSelf(startId) }
    override fun onDestroy() {
        taskId = null
        work?.cancel(true)
        connection?.disconnect()
        executor.shutdownNow()
        if (running === this) running = null
        stopForeground(STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }
}
