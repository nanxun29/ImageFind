package com.imagefind.mobile

import android.app.ActivityManager

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PersistableBundle
import android.os.PowerManager
import androidx.core.app.NotificationCompat
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.ForegroundInfo
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import org.json.JSONObject
import org.json.JSONArray
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.FlutterInjector
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.suspendCancellableCoroutine
import java.io.File
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume

/** Process-wide owner. UI engines only exchange commands and snapshots. Both
 * scheduler paths share this one engine and the Dart permit pool (two total).
 * No Activity, credential or file handle is captured by a scheduled job. */
object TransferHost {
    const val CHANNEL = "imagefind/transfers"
    const val NOTIFICATION = 4815
    const val UPLOAD_NOTICE = 4816
    const val DOWNLOAD_NOTICE = 4817
    private const val WAITING_NOTICE = 4818
    private const val WIFI_JOB = 4816
    private const val ANY_JOB = 4817
    private const val NOTICE_CHANNEL = "imagefind_transfers"
    private val main = Handler(Looper.getMainLooper())
    private lateinit var context: Context
    private var engine: FlutterEngine? = null
    private var worker: MethodChannel? = null
    private var saf: SafFolderChannel? = null
    private val diagnosticEvents = ArrayDeque<Map<String, Any?>>()
    private var networkEpoch = 0L
    private var ready = false
    private val queue = ArrayList<() -> Unit>()
    private val clients = mutableSetOf<MethodChannel>()
    private val playing = mutableMapOf<MethodChannel, MutableSet<Int>>()
    private var thermalLevel = 0
    private var appliedThermalLevel = 0
    private val thermalRecovery = Runnable {
        appliedThermalLevel = thermalLevel
        refreshTransferBudget()
    }
    private val leases = mutableMapOf<String, (Boolean) -> Unit>()
    @Volatile private var snapshot: Map<String, Any?> = emptyMap()
    private var pendingCommands = 0
    private var lastNotification = 0L
    private var lastNotificationState = ""
    private var shutdownPosted = false
    private var shuttingDown = false
    private var initialized = false
    private var defaultNetwork: Network? = null
    private val records = mutableMapOf(false to TransferScheduleRecord(), true to TransferScheduleRecord())
    private val replies = mutableListOf<MethodChannel.Result>()
    private var scheduling = false
    private var scheduleAgain = false
    private val watchedSchedules = mutableSetOf<Boolean>()
    var visible = false
        private set
    var openTransfers = false

    @Synchronized
    fun initialize(caller: Context) {
        if (initialized) return
        initialized = true
        context = caller.applicationContext
        if (Build.VERSION.SDK_INT >= 29) {
            val power = context.getSystemService(PowerManager::class.java)
            thermalLevel = power.currentThermalStatus
            appliedThermalLevel = thermalLevel
            power.addThermalStatusListener(context.mainExecutor) { level ->
                thermalLevel = level
                main.removeCallbacks(thermalRecovery)
                if (level >= appliedThermalLevel) {
                    appliedThermalLevel = level
                    refreshTransferBudget()
                } else if (appliedThermalLevel < PowerManager.THERMAL_STATUS_SEVERE ||
                    level < PowerManager.THERMAL_STATUS_MODERATE) {
                    main.postDelayed(thermalRecovery, 30_000)
                }
            }
        }
        for ((cellular, record) in records) {
            val saved = preferences().getString("schedule_$cellular", null) ?: continue
            runCatching {
                val json = JSONObject(saved)
                record.state = json.optString("state", "waiting_system")
                record.requestedAt = json.optLong("requestedAt")
                record.startedAt = json.optLong("startedAt")
                record.stoppedAt = json.optLong("stoppedAt")
                record.detail = json.optString("detail")
                record.stopReason = json.optString("stopReason")
                record.missingRetryUsed = json.optBoolean("missingRetryUsed")
                if (json.has("result") && !json.isNull("result")) record.result = json.getInt("result")
            }
        }
        runCatching {
            val saved = JSONArray(preferences().getString("diagnostics", "[]"))
            for (i in 0 until saved.length()) {
                val row = saved.getJSONObject(i)
                diagnosticEvents.addLast(mapOf("at" to row.optLong("at"), "event" to row.optString("event"), "detail" to row.optString("detail")))
            }
        }
        exitHistory().forEach { previous ->
            recordEvent("process-exit", "reason=${previous["reason"]};status=${previous["status"]};pssKb=${previous["pssKb"]};rssKb=${previous["rssKb"]}")
        }
        val manager = context.getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= 26) manager.createNotificationChannel(
            NotificationChannel(NOTICE_CHANNEL, "上传与下载", NotificationManager.IMPORTANCE_LOW)
        )
        val connectivity = context.getSystemService(ConnectivityManager::class.java)
        // INTERNET/VALIDATED are intentionally absent: a NAS-only Wi-Fi is
        // eligible even when Android labels it "no internet".
        val changes = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) = changed()
            override fun onLost(network: Network) = changed()
            override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) = changed()
            private fun changed() { main.post { sendNetwork() } }
        }
        connectivity.registerNetworkCallback(NetworkRequest.Builder()
            .removeCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN).build(), changes)
        connectivity.registerDefaultNetworkCallback(object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) { main.post { defaultNetwork = network; sendNetwork() } }
            override fun onLost(network: Network) { main.post { if (defaultNetwork == network) defaultNetwork = null; sendNetwork() } }
            override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
                main.post { defaultNetwork = network; sendNetwork() }
            }
        })
    }

    fun attach(context: Context, channel: MethodChannel) {
        initialize(context)
        clients.add(channel)
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "exitHistory" -> result.success(exitHistory())
                    "settings" -> {
                        result.success(mapOf("cellular" to preferences().getBoolean("cellular", false),
                            "openTransfers" to openTransfers))
                        openTransfers = false
                    }
                    "snapshot" -> result.success(hostSnapshot())
                    "setDefaultCellular" -> {
                        preferences().edit().putBoolean("cellular", call.arguments == true).apply()
                        result.success(null)
                    }
                    "bind" -> invoke("bind", call.arguments, result) { schedule() }
                    "playback" -> {
                        val owner = call.argument<Int>("owner") ?: error("Missing playback owner")
                        val owners = playing.getOrPut(channel) { mutableSetOf() }
                        val changed = if (call.argument<Boolean>("playing") == true) owners.add(owner) else owners.remove(owner)
                        if (owners.isEmpty()) playing.remove(channel)
                        if (changed) sendNetwork()
                        result.success(null)
                    }
                    "command" -> invoke("command", call.arguments, result)
                    "schedule" -> schedule(result)
                    else -> result.notImplemented()
                }
            } catch (error: Exception) {
                result.error("transfer-host", error.message, null)
            }
        }
    }

    fun resumeVisible() {
        visible = true
        if (initialized) sendNetwork()
        // Staging can outlive the visible Activity. Submit a missed UIDT when
        // the user returns, without creating an engine for an empty queue.
        if (initialized && (preferences().getBoolean("schedule_pending", false) ||
            number("wifiPending") + number("cellularPending") > 0L)) schedule()
    }

    fun pauseVisible() {
        visible = false
        if (initialized) sendNetwork()
    }

    fun detach(channel: MethodChannel) {
        clients.remove(channel)
        if (playing.remove(channel) != null) sendNetwork()
    }
    private var lastMemorySample = 0L
    private fun samplePerformance() {
        val now = android.os.SystemClock.elapsedRealtime()
        if (now - lastMemorySample < 30_000) return
        lastMemorySample = now
        val memory = android.os.Debug.MemoryInfo()
        android.os.Debug.getMemoryInfo(memory)
        recordEvent("performance", "pssKb=${memory.totalPss};pendingCommands=$pendingCommands")
    }

    private fun exitHistory(): List<Map<String, Any>> = if (Build.VERSION.SDK_INT < 30) emptyList() else runCatching {
        context.getSystemService(ActivityManager::class.java).getHistoricalProcessExitReasons(null, 0, 5).map {
            mapOf<String, Any>("at" to it.timestamp, "reason" to it.reason, "status" to it.status,
                "pssKb" to it.pss, "rssKb" to it.rss)
        }
    }.getOrDefault(emptyList())

    private fun preferences() = context.getSharedPreferences("transfer_host", Context.MODE_PRIVATE)

    private fun ensureEngine() {
        if (engine != null) return
        val loader = FlutterInjector.instance().flutterLoader()
        loader.startInitialization(context)
        loader.ensureInitializationComplete(context, null)
        val created = FlutterEngine(context)
        engine = created
        ready = false
        saf = SafFolderChannel(context).also {
            it.attachStagingRoot { File(context.filesDir, "upload_queue") }
            MethodChannel(created.dartExecutor.binaryMessenger, SafFolderChannel.CHANNEL)
                .setMethodCallHandler(it)
        }
        AuthRefreshLock.attach(MethodChannel(created.dartExecutor.binaryMessenger, "imagefind/auth_lock"))
        worker = MethodChannel(created.dartExecutor.binaryMessenger, "imagefind/transfer_worker").also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "ready" -> {
                        ready = true
                        result.success(mapOf("sdk" to Build.VERSION.SDK_INT))
                        val operations = queue.toList(); queue.clear()
                        operations.forEach { it() }
                        sendNetwork()
                    }
                    "progress" -> {
                        @Suppress("UNCHECKED_CAST")
                        snapshot = call.arguments as? Map<String, Any?> ?: emptyMap()
                        TransferAwake.active((snapshot["active"] as? Number)?.toInt()?.let { it > 0 } == true)
                        samplePerformance()
                        broadcast()
                        updateNotification()
                        result.success(null)
                        finishIfIdle()
                    }
                    else -> result.notImplemented()
                }
            }
        }
        created.dartExecutor.executeDartEntrypoint(
            DartExecutor.DartEntrypoint(loader.findAppBundlePath(), "package:imagefind_mobile/main.dart", "backgroundTransferMain"))
    }

    private fun invoke(method: String, args: Any?, result: MethodChannel.Result? = null,
                       after: (() -> Unit)? = null) {
        if (!shuttingDown) ensureEngine()
        pendingCommands++
        val operation = {
            worker!!.invokeMethod(method, args, object : MethodChannel.Result {
                override fun success(value: Any?) {
                    pendingCommands--
                    after?.invoke()
                    result?.success(value)
                    finishIfIdle()
                }
                override fun error(code: String, message: String?, details: Any?) {
                    pendingCommands--
                    result?.error(code, message, details)
                    finishIfIdle()
                }
                override fun notImplemented() {
                    pendingCommands--
                    result?.notImplemented()
                    finishIfIdle()
                }
            })
        }
        if (ready && !shuttingDown) operation() else queue.add(operation)
    }

    fun hasActiveByteTransfers(): Boolean = (snapshot["active"] as? Number)?.toInt()?.let { it > 0 } == true

    private fun number(key: String) = (snapshot[key] as? Number)?.toLong() ?: 0L

    private fun hostSnapshot(): Map<String, Any?> = snapshot + mapOf("diagnostics" to diagnosticEvents.toList(), "scheduler" to
        mapOf("wifi" to records.getValue(false).snapshot(), "cellular" to records.getValue(true).snapshot()))

    private fun recordEvent(event: String, detail: String) {
        diagnosticEvents.addLast(mapOf("at" to System.currentTimeMillis(), "event" to event, "detail" to detail))
        while (diagnosticEvents.size > 40) diagnosticEvents.removeFirst()
        preferences().edit().putString("diagnostics", JSONArray(diagnosticEvents.map { JSONObject(it) }).toString()).apply()
        android.util.Log.i("ImageFindTransfer", "$event: $detail")
    }

    private fun broadcast() {
        clients.toList().forEach { it.invokeMethod("progress", hostSnapshot()) }
    }

    private fun saveSchedules() {
        val edit = preferences().edit()
        records.forEach { (cellular, record) ->
            edit.putString("schedule_$cellular", JSONObject(record.snapshot()).toString())
        }
        edit.apply()
        broadcast()
    }

    private fun requiredNetwork(cellular: Boolean): NetworkRequest {
        val network = NetworkRequest.Builder().removeCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
        if (!cellular) network.addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .addTransportType(NetworkCapabilities.TRANSPORT_ETHERNET)
            .addTransportType(NetworkCapabilities.TRANSPORT_VPN)
        return network.build()
    }

    fun schedule(result: MethodChannel.Result? = null) {
        if (!initialized) { result?.error("not-ready", "后台传输尚未初始化", null); return }
        preferences().edit().putBoolean("schedule_pending", true).commit()
        result?.let { replies.add(it) }
        if (scheduling) { scheduleAgain = true; return }
        scheduling = true
        val refreshResult = object : MethodChannel.Result {
            override fun success(value: Any?) {
                var failure: String? = null
                var deferred = false
                for ((cellular, count) in listOf(false to number("wifiPending"), true to number("cellularPending"))) {
                    if (count == 0L) continue
                    val record = records.getValue(cellular)
                    try {
                        if (Build.VERSION.SDK_INT >= 34) {
                            val jobId = if (cellular) ANY_JOB else WIFI_JOB
                            val scheduler = context.getSystemService(JobScheduler::class.java)
                            if (leases.containsKey("job:$jobId") || scheduler.getPendingJob(jobId) != null) {
                                // Never replace a queued/running UIDT on resume or repeated taps.
                                if (!leases.containsKey("job:$jobId")) {
                                    record.state = "waiting_system"
                                    record.detail = "系统任务已存在，等待网络或执行配额"
                                    watchStart(cellular)
                                }
                                continue
                            }
                            if (!visible) {
                                deferred = true
                                record.state = "waiting_system"
                                record.detail = "等待应用回到前台后提交系统任务"
                                continue
                            }
                            submit(cellular)
                        } else {
                            record.requested(System.currentTimeMillis())
                            enqueueLegacy(cellular)
                        }
                    } catch (error: Exception) {
                        failure = error.message ?: "系统未接受后台传输任务"
                        record.failed(failure!!)
                    }
                }
                preferences().edit().putBoolean("schedule_pending", deferred).apply()
                complete(failure)
            }
            override fun error(code: String, message: String?, details: Any?) = complete(message ?: code)
            override fun notImplemented() = complete("后台执行器不支持刷新任务")
            private fun complete(error: String?) {
                if (error != null) {
                    records.values.filter { it.state != "running" }.forEach { it.failed(error) }
                }
                saveSchedules()
                scheduling = false
                val waiting = replies.toList(); replies.clear()
                waiting.forEach { if (error == null) it.success(null) else it.error("schedule-failed", error, null) }
                sendNetwork()
                if (scheduleAgain) { scheduleAgain = false; schedule() }
                finishIfIdle()
            }
        }
        try { invoke("command", mapOf("action" to "refresh"), refreshResult) }
        catch (error: Exception) { refreshResult.error("startup-failed", error.message, null) }
    }

    private fun submit(cellular: Boolean, repair: Boolean = false) {
        val record = records.getValue(cellular)
        record.requested(System.currentTimeMillis(), repair)
        val extras = PersistableBundle().apply { putBoolean("cellular", cellular) }
        val id = if (cellular) ANY_JOB else WIFI_JOB
        val job = JobInfo.Builder(id, ComponentName(context, TransferJobService::class.java))
            .setUserInitiated(true).setPersisted(true).setRequiredNetwork(requiredNetwork(cellular))
            .setEstimatedNetworkBytes(number("totalBytes").coerceAtLeast(1), number("totalBytes").coerceAtLeast(1))
            .setExtras(extras).build()
        val result = context.getSystemService(JobScheduler::class.java).schedule(job)
        record.result = result
        recordEvent("提交后台任务", "job=$id result=$result visible=$visible")
        check(result == JobScheduler.RESULT_SUCCESS) { "系统未接受后台传输任务（返回 $result）" }
        watchStart(cellular)
    }

    private fun watchStart(cellular: Boolean) {
        if (!watchedSchedules.add(cellular)) return
        main.postDelayed({
            watchedSchedules.remove(cellular)
            if (number(if (cellular) "cellularPending" else "wifiPending") == 0L) return@postDelayed
            val record = records.getValue(cellular)
            val id = if (cellular) ANY_JOB else WIFI_JOB
            val exists = context.getSystemService(JobScheduler::class.java).getPendingJob(id) != null
            val leased = leases.containsKey("job:$id")
            if (record.repairMissing(System.currentTimeMillis(), visible, exists, leased)) {
                try { submit(cellular, repair = true) }
                catch (error: Exception) { record.failed(error.message ?: "补提交失败") }
            } else if (!leased && exists && record.state == "waiting_system") {
                val scheduler = context.getSystemService(JobScheduler::class.java)
                val reasons = if (Build.VERSION.SDK_INT >= 35) scheduler.getPendingJobReasons(id).toList()
                    else if (Build.VERSION.SDK_INT >= 34) listOf(scheduler.getPendingJobReason(id)) else emptyList()
                record.detail = reasons.joinToString("；") { pendingReasonLabel(it) }.ifEmpty { "等待系统启动后台传输" }

            }
            saveSchedules()
            sendNetwork()
            if (exists && !leased && !visible) watchStart(cellular)
        }, 10_000)
    }

    fun enqueueLegacy(cellular: Boolean, replace: Boolean = false): androidx.work.Operation {
        val name = if (cellular) "transfer_cellular" else "transfer_wifi"
        val request = OneTimeWorkRequestBuilder<TransferWorker>()
            // WorkManager CONNECTED requires validated internet. A separate
            // persisted JobScheduler wakeup handles NAS-only LAN reconnects.
            .setConstraints(Constraints.NONE)
            .setInputData(workDataOf("cellular" to cellular))
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 10, TimeUnit.SECONDS)
            .addTag("imagefind_transfers").build()
        return WorkManager.getInstance(context).enqueueUniqueWork(name,
            if (replace) ExistingWorkPolicy.REPLACE else ExistingWorkPolicy.KEEP, request)
    }

    private fun manageLegacyWakeups() {
        if (Build.VERSION.SDK_INT >= 34) return
        val scheduler = context.getSystemService(JobScheduler::class.java)
        for ((cellular, count) in listOf(false to number("wifiPending"), true to number("cellularPending"))) {
            val id = if (cellular) 4819 else 4818
            if (count == 0L) { scheduler.cancel(id); continue }
            val network = requiredNetwork(cellular)
            val extras = PersistableBundle().apply { putBoolean("cellular", cellular) }
            val wake = JobInfo.Builder(id, ComponentName(context, TransferNetworkWakeService::class.java))
                .setPersisted(true).setExtras(extras)
            if (Build.VERSION.SDK_INT >= 28) wake.setRequiredNetwork(network)
            else wake.setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
            // API 24–27 cannot express a NAS-only NetworkRequest; the durable
            // WorkManager retry remains the fallback for unvalidated LANs.
            scheduler.schedule(wake.build())
        }
    }

    fun begin(context: Context, lease: String, cellular: Boolean, finished: (Boolean) -> Unit) {
        initialize(context)
        android.util.Log.i("ImageFindTransfer", "begin $lease")
        recordEvent("系统任务接管", lease)
        leases[lease] = finished
        records.getValue(cellular).started(System.currentTimeMillis())
        saveSchedules()
        ensureEngine()
        sendNetwork()
    }

    fun stop(lease: String, cellular: Boolean, reason: String) {
        android.util.Log.i("ImageFindTransfer", "stop $lease: $reason")
        recordEvent("系统任务停止", "$lease $reason")
        leases.remove(lease)
        records.getValue(cellular).stopped(System.currentTimeMillis(), reason)
        saveSchedules()
        sendNetwork()
    }

    private fun transferBudget() = when {
        appliedThermalLevel >= PowerManager.THERMAL_STATUS_SEVERE -> 0
        appliedThermalLevel >= PowerManager.THERMAL_STATUS_MODERATE || playing.isNotEmpty() -> 1
        else -> 2
    }

    private fun refreshTransferBudget() {
        sendNetwork()
        if (transferBudget() > 0 && number("wifiPending") + number("cellularPending") > 0L) schedule()
    }

    private fun sendNetwork() {
        if (engine == null || shuttingDown) return
        val manager = context.getSystemService(ConnectivityManager::class.java)
        // Network callbacks can arrive before the new default is published.
        // Any VPN visible to this app must prevent a physical-network binding.
        val vpnNetwork = manager.allNetworks.firstOrNull {
            manager.getNetworkCapabilities(it)?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true
        }
        val active = vpnNetwork ?: defaultNetwork ?: manager.activeNetwork
        val activeCaps = manager.getNetworkCapabilities(active)
        val vpn = activeCaps?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true
        val lan = manager.allNetworks.firstOrNull { network ->
            val caps = manager.getNetworkCapabilities(network)
            caps != null && !caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) &&
                (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) || caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET))
        }
        fun wifiCaps(caps: NetworkCapabilities?): Boolean = caps != null &&
            !caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) &&
            (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) || caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET))
        // Public capabilities may expose the VPN's underlying transports.
        // If only VPN is reported, do not infer Wi-Fi from a separate physical
        // network: that network may not carry this tunnel.
        val vpnWifi = wifiCaps(activeCaps)
        val route = transferRoute(vpn, activeCaps != null, vpnWifi, lan != null)
        // Preserve VPN routing. Binding a physical Wi-Fi here bypasses it.
        manager.bindProcessToNetwork(if (route.bindLan) lan else null)
        networkEpoch++
        invoke("network", mapOf("epoch" to networkEpoch, "wifi" to route.wifi, "connected" to route.connected,
            "transferBudget" to transferBudget(),
            "leased" to transferExecutionAllowed(visible, leases.isNotEmpty()), "reasons" to mapOf(
                "wifi" to records.getValue(false).blockingReason(),
                "cellular" to records.getValue(true).blockingReason())))
    }

    private fun finishIfIdle() {
        if (!ready || scheduling || pendingCommands > 0 || !transferSnapshotSettled(number("networkEpoch"), networkEpoch) || number("active") > 0L || number("runnable") > 0L) return
        val pendingNetwork = number("wifiPending") + number("cellularPending") > 0
        if (pendingNetwork && transferBudget() == 0 && leases.isNotEmpty()) return
        if (leases.isNotEmpty()) android.util.Log.i("ImageFindTransfer", "idle: active=${number("active")} runnable=${number("runnable")}")
        manageLegacyWakeups()
        // A runnable snapshot from before lease acquisition must never finish
        // the new job. Wait for Dart to reconcile this exact network epoch.
        val callbacks = leases.values.toList(); leases.clear()
        // UIDT reschedules on constraint/system interruption. Old WorkManager
        // retains its durable request while waiting for a network.
        callbacks.forEach { it(pendingNetwork) }
        if (callbacks.isNotEmpty()) sendNetwork()
        if (visible && pendingNetwork) return
        if (shutdownPosted) return
        shutdownPosted = true
        main.postDelayed({
            shutdownPosted = false
            if (!shuttingDown && !scheduling && pendingCommands == 0 && leases.isEmpty() && !(visible && (number("wifiPending") + number("cellularPending") > 0)) && number("active") == 0L && number("runnable") == 0L && engine != null) {
                recordEvent("释放传输引擎", "pending=${number("wifiPending") + number("cellularPending")} epoch=$networkEpoch")
                shuttingDown = true
                ready = false
                worker?.invokeMethod("shutdown", emptyMap<String, Any>(), object : MethodChannel.Result {
                    override fun success(value: Any?) {
                        // Commands can arrive while shutdown was flushing DB.
                        val oldEngine = engine
                        engine = null; worker = null; ready = false; shuttingDown = false
                        saf?.close(); saf = null
                        oldEngine?.destroy()
                        if (queue.isNotEmpty() || leases.isNotEmpty()) ensureEngine()
                    }
                    override fun error(code: String, message: String?, details: Any?) { success(null) }
                    override fun notImplemented() { success(null) }
                })
                context.getSystemService(NotificationManager::class.java).also {
                    it.cancel(NOTIFICATION)
                    if (number("wifiPending") + number("cellularPending") == 0L) {
                        recordEvent("移除传输通知", "队列已无待执行任务")
                        it.cancel(UPLOAD_NOTICE); it.cancel(DOWNLOAD_NOTICE); it.cancel(WAITING_NOTICE)
                    } else publishWaiting()
                }
            }
        }, 1000)
    }

    fun notification(): Notification {
        val launch = Intent(context, MainActivity::class.java).apply {
            putExtra("transfers", true); flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val open = PendingIntent.getActivity(context, 0, launch,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        fun action(name: String) = PendingIntent.getBroadcast(context, name.hashCode(),
            Intent(context, TransferNotificationReceiver::class.java).setAction(name),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val count = number("wifiPending") + number("cellularPending")
        val lines = listOfNotNull(progressLine("uploadProgress", "上传"), progressLine("downloadProgress", "下载"))
        return NotificationCompat.Builder(context, NOTICE_CHANNEL)
            .setSmallIcon(android.R.drawable.stat_sys_upload).setContentTitle("ImageFind 传输 · $count 项待处理")
            .setContentText(lines.joinToString(" · ").ifEmpty { "准备上传与下载" })
            .setStyle(NotificationCompat.InboxStyle().also { style -> lines.forEach { style.addLine(it) } })
            .setGroup("imagefind.transfers").setGroupSummary(true)
            .setContentIntent(open).setOngoing(true).setOnlyAlertOnce(true)
            .addAction(0, "暂停", action("imagefind.pauseTransfers"))
            .addAction(0, "取消", action("imagefind.cancelTransfers"))
            .addAction(0, "打开", open).build()
    }

    private fun transferSize(bytes: Long): String {
        val units = listOf("B", "KB", "MB", "GB", "TB")
        var value = bytes.coerceAtLeast(0).toDouble()
        var unit = 0
        while (value >= 1024 && unit < units.lastIndex) { value /= 1024; unit++ }
        return if (unit == 0) "${value.toLong()} B" else String.format(java.util.Locale.ROOT, "%.2f %s", value, units[unit])
    }

    private fun progressLine(key: String, label: String): String? {
        val progress = snapshot[key] as? Map<*, *> ?: return null
        val count = (progress["count"] as? Number)?.toInt() ?: 0
        if (count == 0) return null
        val percent = (progress["percent"] as? Number)?.toInt() ?: 0
        val failed = (progress["failed"] as? Number)?.toInt() ?: 0
        val done = transferSize((progress["doneBytes"] as? Number)?.toLong() ?: 0L)
        val total = if (progress["indeterminate"] == true) "大小未知" else transferSize((progress["totalBytes"] as? Number)?.toLong() ?: 0L)
        val speed = transferSize((progress["bytesPerSecond"] as? Number)?.toLong() ?: 0L)
        return "$label $count 项 · $done / $total · $speed/s · " + (if (progress["indeterminate"] == true) "准备中" else "$percent%") +
            (if (failed > 0) " · $failed 项失败" else "")
    }

    private fun publishDirection(id: Int, key: String, label: String, icon: Int) {
        val manager = context.getSystemService(NotificationManager::class.java)
        val line = progressLine(key, label)
        if (line == null) { manager.cancel(id); return }
        val progress = snapshot[key] as Map<*, *>
        val launch = Intent(context, MainActivity::class.java).apply { putExtra("transfers", true) }
        val open = PendingIntent.getActivity(context, 0, launch, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        manager.notify(id, NotificationCompat.Builder(context, NOTICE_CHANNEL)
            .setSmallIcon(icon).setContentTitle("ImageFind $label").setContentText(line)
            .setContentIntent(open).setGroup("imagefind.transfers").setOnlyAlertOnce(true)
            .setOngoing((progress["pending"] as? Number)?.toInt() != 0)
            .setProgress(100, (progress["percent"] as? Number)?.toInt() ?: 0, progress["indeterminate"] == true)
            .build())
    }

    private fun updateNotification() {
        if (leases.isEmpty() && !visible) {
            publishWaiting()
            return
        }
        context.getSystemService(NotificationManager::class.java).cancel(WAITING_NOTICE)
        val now = System.currentTimeMillis()
        val state = listOf("uploadProgress", "downloadProgress").joinToString("|") { key ->
            val progress = snapshot[key] as? Map<*, *>
            "${progress?.get("count")}:${progress?.get("pending")}:${progress?.get("failed")}"
        }
        if (now - lastNotification < 1000 && number("active") != 0L && state == lastNotificationState) return
        lastNotification = now
        lastNotificationState = state
        context.getSystemService(NotificationManager::class.java).notify(NOTIFICATION, notification())
        publishDirection(UPLOAD_NOTICE, "uploadProgress", "上传", android.R.drawable.stat_sys_upload)
        publishDirection(DOWNLOAD_NOTICE, "downloadProgress", "下载", android.R.drawable.stat_sys_download)
    }

    private fun publishWaiting() {
        val manager = context.getSystemService(NotificationManager::class.java)
        val pending = number("wifiPending") + number("cellularPending")
        if (pending == 0L) { manager.cancel(WAITING_NOTICE); return }
        val detail = records.values.map { it.detail }.firstOrNull { it.isNotBlank() }
            ?: "等待网络或系统调度，已保存传输进度"
        manager.notify(WAITING_NOTICE, NotificationCompat.Builder(context, NOTICE_CHANNEL)
            .setSmallIcon(android.R.drawable.stat_sys_upload)
            .setContentTitle("ImageFind · $pending 项等待继续")
            .setContentText(detail).setOnlyAlertOnce(true).setAutoCancel(true)
            .setContentIntent(PendingIntent.getActivity(context, 0,
                Intent(context, MainActivity::class.java).putExtra("transfers", true),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)).build())
    }

    fun notificationCommand(context: Context, action: String) {
        initialize(context)
        invoke("command", mapOf("action" to action))
    }

    fun opened() {
        openTransfers = true
        clients.forEach { it.invokeMethod("openTransfers", null) }
    }
}

class TransferJobService : JobService() {
    override fun onStartJob(params: JobParameters): Boolean {
        TransferHost.initialize(this)
        if (Build.VERSION.SDK_INT >= 34) setNotification(params, TransferHost.NOTIFICATION,
            TransferHost.notification(), JOB_END_NOTIFICATION_POLICY_REMOVE)
        TransferHost.begin(this, "job:${params.jobId}", params.extras.getBoolean("cellular")) { retry -> jobFinished(params, retry) }
        return true
    }
    override fun onStopJob(params: JobParameters): Boolean {
        // Returning true preserves the UIDT request after network/system stop.
        TransferHost.stop("job:${params.jobId}", params.extras.getBoolean("cellular"), "stopReason:${params.stopReason}")
        return true
    }
}

class TransferWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        TransferHost.initialize(applicationContext)
        setForeground(ForegroundInfo(TransferHost.NOTIFICATION, TransferHost.notification(),
            if (Build.VERSION.SDK_INT >= 29) ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC else 0))
        return suspendCancellableCoroutine { continuation ->
            Handler(Looper.getMainLooper()).post {
                TransferHost.begin(applicationContext, "work:$id", inputData.getBoolean("cellular", false)) { retry ->
                    if (continuation.isActive) continuation.resume(if (retry) Result.retry() else Result.success())
                }
            }
            continuation.invokeOnCancellation {
                Handler(Looper.getMainLooper()).post { TransferHost.stop("work:$id", inputData.getBoolean("cellular", false), "system_interrupted") }
            }
        }
    }
}

class TransferNotificationReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val action = when (intent.action) {
            "imagefind.pauseTransfers" -> "pauseAll"
            "imagefind.cancelTransfers" -> "cancelAll"
            else -> return
        }
        TransferHost.notificationCommand(context, action)
    }
}


/** Pre-14 network constraints without INTERNET/VALIDATED. Execution is still
 * delegated to the foreground WorkManager worker, including after reboot. */
class TransferNetworkWakeService : JobService() {
    private var pending: androidx.lifecycle.LiveData<androidx.work.Operation.State>? = null
    private var observer: androidx.lifecycle.Observer<androidx.work.Operation.State>? = null

    private fun clear() {
        observer?.let { pending?.removeObserver(it) }
        observer = null; pending = null
    }

    override fun onStartJob(params: JobParameters): Boolean {
        TransferHost.initialize(this)
        val operation = TransferHost.enqueueLegacy(params.extras.getBoolean("cellular"), true)
        pending = operation.state
        observer = androidx.lifecycle.Observer { state ->
            if (state is androidx.work.Operation.State.SUCCESS || state is androidx.work.Operation.State.FAILURE) {
                clear()
                jobFinished(params, state is androidx.work.Operation.State.FAILURE)
            }
        }
        pending!!.observeForever(observer!!)
        return true
    }
    override fun onStopJob(params: JobParameters): Boolean { clear(); return true }
    override fun onDestroy() { clear(); super.onDestroy() }
}
