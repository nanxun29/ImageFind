package com.imagefind.transfer

import android.app.ActivityManager
import android.app.Application
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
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
    private var authLock: MethodChannel? = null
    private var saf: SafFolderChannel? = null
    private val diagnosticEvents = ArrayDeque<Map<String, Any?>>()
    private var networkEpoch = 0L
    private var ready = false
    private val queue = ArrayList<() -> Unit>()
    private val clients = mutableSetOf<MethodChannel>()
    private data class Lease(val cellular: Boolean, val finish: (Boolean) -> Unit)
    private val leases = mutableMapOf<String, Lease>()
    private val jobUpdates = mutableMapOf<Int, () -> Unit>()
    private val fallbackPending = mutableSetOf<Boolean>()
    private var allowSubmission = false
    private val debugDiagnostics get() = context.applicationInfo.flags and
        android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE != 0
    private var snapshot: Map<String, Any?> = emptyMap()
    private val payloadBase = mutableMapOf<String, Long>()
    private val payloadTotals = mutableMapOf<String, Long>()
    private val payloadKeys = listOf("wifiDownload", "wifiUpload", "cellularDownload", "cellularUpload")
    private var pendingCommands = 0
    private var lastNotification = 0L
    private var lastNotificationState = ""
    private var shutdownPosted = false
    private var shuttingDown = false
    private var initialized = false
    private val availableNetworks = linkedMapOf<Network, NetworkCapabilities>()
    private var defaultNetwork: Network? = null
    private var lastRoute = ""
    private var previewConnected = false
    private var previewWifi = false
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
        if (Build.VERSION.SDK_INT >= 30) {
            val exits = runCatching {
                context.getSystemService(ActivityManager::class.java)
                    .getHistoricalProcessExitReasons(context.packageName, 0, 5)
            }.getOrDefault(emptyList())
            val latest = exits.maxByOrNull { it.timestamp }
            if (latest != null && latest.timestamp > preferences().getLong("last_exit_seen", 0L)) {
                val edit = preferences().edit().putLong("last_exit_seen", latest.timestamp)
                if (latest.reason == android.app.ApplicationExitInfo.REASON_USER_REQUESTED) {
                    edit.putBoolean("hold_false", true).putBoolean("hold_true", true)
                }
                edit.apply()
            }
            if (debugDiagnostics) exits.forEach {
                recordEvent("exit", "pid=${it.pid} process=${it.processName} reason=${it.reason} at=${it.timestamp}")
            }
        }
        for ((cellular, record) in records) {
            val saved = preferences().getString("schedule_$cellular", null) ?: continue
            runCatching {
                val json = JSONObject(saved)
                record.state = json.optString("state", "waiting_system").let { if (it == "running") "waiting_system" else it }
                record.requestedAt = json.optLong("requestedAt")
                record.startedAt = json.optLong("startedAt")
                record.stoppedAt = json.optLong("stoppedAt")
                record.finishedAt = json.optLong("finishedAt")
                record.detail = json.optString("detail")
                record.stopReason = json.optString("stopReason")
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
            override fun onLost(network: Network) {
                main.post { availableNetworks.remove(network); sendNetwork() }
            }

            override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
                main.post { availableNetworks[network] = caps; sendNetwork() }
            }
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
                    "previewAllowed" -> result.success(visible && previewConnected && (previewWifi || preferences().getBoolean("cellular", false)))
                    "exitHistory" -> result.success(exitHistory())
                    "settings" -> {
                        @Suppress("DEPRECATION")
                        val info = context.packageManager.getPackageInfo(context.packageName, 0)
                        @Suppress("DEPRECATION")
                        val versionCode = if (Build.VERSION.SDK_INT >= 28) info.longVersionCode else info.versionCode.toLong()
                        result.success(mapOf("cellular" to preferences().getBoolean("cellular", false),
                            "openTransfers" to openTransfers,
                            "versionName" to info.versionName,
                            "versionCode" to versionCode,
                            "sourceCommit" to BuildConfig.SOURCE_COMMIT))
                        openTransfers = false
                    }
                    "snapshot" -> result.success(hostSnapshot())
                    "setDefaultCellular" -> {
                        preferences().edit().putBoolean("cellular", call.arguments == true).apply()
                        result.success(null)
                    }
                    "bind" -> invoke("bind", call.arguments, result) { schedule() }
                    "command" -> invoke("command", call.arguments, result)
                    "schedule" -> schedule(result, userInitiated = call.arguments == true)
                    else -> result.notImplemented()
                }
            } catch (error: Exception) {
                result.error("transfer-host", error.message, null)
            }
        }
    }

    fun resumeVisible() {
        visible = true
        if (initialized) {
            // Cold process starts have no in-memory snapshot. Reconcile the durable
            // queue before deciding it is idle; reopening must not require an add.
            invoke("command", mapOf("action" to "refresh"), after = { schedule() })
            sendNetwork()
        }
    }

    fun pauseVisible() {
        visible = false
        if (initialized) sendNetwork()
    }

    fun detach(channel: MethodChannel) { clients.remove(channel) }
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
        payloadBase.putAll(payloadTotals)
        val created = FlutterEngine(context)
        engine = created
        CryptNames.attach(created.dartExecutor.binaryMessenger)
        TransferStorageChannel.attach(context, created.dartExecutor.binaryMessenger)
        ready = false
        saf = SafFolderChannel(context).also {
            it.attachStagingRoot { File(context.filesDir, "upload_queue") }
            MethodChannel(created.dartExecutor.binaryMessenger, SafFolderChannel.CHANNEL)
                .setMethodCallHandler(it)
        }
        authLock = MethodChannel(created.dartExecutor.binaryMessenger, "imagefind/auth_lock").also { AuthRefreshLock.attach(it) }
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
                        for (key in payloadKeys) {
                            payloadTotals[key] = (payloadBase[key] ?: 0L) + number("${key}Transferred")
                        }
                        TransferAwake.active((snapshot["active"] as? Number)?.toInt()?.let { it > 0 } == true)
                        ensureBackgroundHandoff()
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
            DartExecutor.DartEntrypoint(loader.findAppBundlePath(), "package:imagefind_transfer/main.dart", "backgroundTransferMain"))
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

    private fun number(key: String) = (snapshot[key] as? Number)?.toLong() ?: 0L

    private fun hostSnapshot(): Map<String, Any?> = snapshot + mapOf("diagnostics" to diagnosticEvents.toList(), "scheduler" to
        mapOf("wifi" to records.getValue(false).snapshot(), "cellular" to records.getValue(true).snapshot()))

    private fun recordEvent(event: String, detail: String) {
        diagnosticEvents.addLast(mapOf("at" to System.currentTimeMillis(), "event" to event, "detail" to detail))
        while (diagnosticEvents.size > 40) diagnosticEvents.removeFirst()
        preferences().edit().putString("diagnostics", JSONArray(diagnosticEvents.map { JSONObject(it) }).toString()).apply()
        if (debugDiagnostics) logDiagnostic(event, detail)
    }

    private fun logDiagnostic(event: String, detail: String) {
        val info = ActivityManager.RunningAppProcessInfo()
        ActivityManager.getMyMemoryState(info)
        val process = if (Build.VERSION.SDK_INT >= 28) Application.getProcessName() else context.packageName
        android.util.Log.i("ImageFindTransfer",
            "pid=${android.os.Process.myPid()} process=$process importance=${info.importance} $event: $detail")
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

    private var lastSubmissionAttempt = 0L
    private fun submitKnownWork(maySubmit: Boolean): String? {
        var failure: String? = null
        for ((cellular, count) in listOf(false to number("wifiPending"), true to number("cellularPending"))) {
            if (count == 0L || held(cellular)) continue
            val record = records.getValue(cellular)
            try {
                if (Build.VERSION.SDK_INT >= 34) {
                    val jobId = if (cellular) ANY_JOB else WIFI_JOB
                    val scheduler = context.getSystemService(JobScheduler::class.java)
                    if (leases.containsKey("fallback:$cellular") || cellular in fallbackPending) continue
                    if (leases.containsKey("job:$jobId") || scheduler.getPendingJob(jobId) != null) {
                        // Never replace a queued/running UIDT on resume or repeated taps.
                        if (!leases.containsKey("job:$jobId")) {
                            record.state = "waiting_system"
                            record.detail = "系统任务已存在，等待网络或执行配额"
                            watchStart(cellular)
                        }
                        continue
                    }
                    if (!maySubmit) continue
                    submit(cellular)
                } else if (maySubmit) {
                    record.requested(System.currentTimeMillis())
                    enqueueLegacy(cellular)
                }
            } catch (_: IllegalStateException) {
                if (!startFallback(cellular, maySubmit)) {
                    failure = "系统未接受后台传输任务，请在前台手动继续"
                    record.failed(failure)
                }
            } catch (_: SecurityException) {
                if (!startFallback(cellular, maySubmit)) {
                    failure = "系统拒绝后台传输任务，请在前台手动继续"
                    record.failed(failure)
                }
            }
        }
        return failure
    }

    private fun ensureBackgroundHandoff() {
        if (!visible || !initialized || System.currentTimeMillis() - lastSubmissionAttempt < 5000L) return
        val scheduler = context.getSystemService(JobScheduler::class.java)
        val missing = listOf(false to WIFI_JOB, true to ANY_JOB).any { (cellular, id) ->
            backgroundHandoffNeeded(visible, number(if (cellular) "cellularPending" else "wifiPending"), held(cellular),
                leases.values.any { it.cellular == cellular } || cellular in fallbackPending,
                Build.VERSION.SDK_INT >= 34 && scheduler.getPendingJob(id) != null)
        }
        if (!missing) return
        lastSubmissionAttempt = System.currentTimeMillis()
        // Submit while the Activity is still visible. Waiting for worker refresh
        // first can lose Android's foreground submission window on Home/lock.
        submitKnownWork(true)?.let { recordEvent("handoff-failed", it) }
        saveSchedules()
    }

    fun schedule(result: MethodChannel.Result? = null, userInitiated: Boolean = false) {
        if (!initialized) { result?.error("not-ready", "后台传输尚未初始化", null); return }
        if (userInitiated && visible) {
            allowSubmission = true
            preferences().edit().remove("hold_false").remove("hold_true").apply()
        }
        ensureBackgroundHandoff()
        result?.let { replies.add(it) }
        if (scheduling) { scheduleAgain = true; return }
        scheduling = true
        val refreshResult = object : MethodChannel.Result {
            override fun success(value: Any?) {
                val maySubmit = visible && allowSubmission
                allowSubmission = false
                complete(submitKnownWork(maySubmit))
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

    private fun submit(cellular: Boolean) {
        val record = records.getValue(cellular)
        record.requested(System.currentTimeMillis())
        val extras = PersistableBundle().apply { putBoolean("cellular", cellular) }
        val id = if (cellular) ANY_JOB else WIFI_JOB
        val job = JobInfo.Builder(id, ComponentName(context, TransferJobService::class.java))
            .setUserInitiated(true).setRequiredNetwork(requiredNetwork(cellular))
            .setEstimatedNetworkBytes(estimate(cellular, "Download"), estimate(cellular, "Upload"))
            .setExtras(extras).build()
        val result = context.getSystemService(JobScheduler::class.java).schedule(job)
        record.result = result
        recordEvent("提交后台任务", "job=$id result=$result visible=$visible")
        check(result == JobScheduler.RESULT_SUCCESS) { "系统未接受后台传输任务（返回 $result）" }
        watchStart(cellular)
    }

    private fun startFallback(cellular: Boolean, maySubmit: Boolean): Boolean {
        if (Build.VERSION.SDK_INT < 34 || !maySubmit || !visible || held(cellular)) return false
        fallbackPending.add(cellular)
        return try {
            context.startForegroundService(Intent(context, TransferFallbackService::class.java)
                .putExtra("cellular", cellular))
            main.postDelayed({
                if (fallbackPending.remove(cellular)) fallbackFailed(cellular)
            }, 10_000)
            true
        } catch (_: IllegalStateException) {
            fallbackPending.remove(cellular)
            false
        } catch (_: SecurityException) {
            fallbackPending.remove(cellular)
            false
        }
    }

    fun claimFallback(cellular: Boolean): Boolean = fallbackPending.remove(cellular)

    fun fallbackFailed(cellular: Boolean) {
        records.getValue(cellular).failed("前台服务无法启动，请在前台手动继续")
        jobEvent("fgs", "fallback policyCellular=$cellular promotionDenied=true")
        saveSchedules()
        sendNetwork()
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
            if (!leased && !exists && record.state == "waiting_system") {
                record.failed("系统任务已结束，请手动继续")
            } else if (!leased && exists && record.state == "waiting_system") {
                val scheduler = context.getSystemService(JobScheduler::class.java)
                val reasons = if (Build.VERSION.SDK_INT >= 35) scheduler.getPendingJobReasons(id).toList()
                    else if (Build.VERSION.SDK_INT >= 34) listOf(scheduler.getPendingJobReason(id)) else emptyList()
                record.detail = reasons.joinToString("；") { pendingReasonLabel(it) }.ifEmpty { "等待系统启动后台传输" }

            }
            saveSchedules()
            sendNetwork()
        }, 10_000)
    }

    fun enqueueLegacy(cellular: Boolean): androidx.work.Operation {
        val name = if (cellular) "transfer_cellular" else "transfer_wifi"
        val request = OneTimeWorkRequestBuilder<TransferWorker>()
            // WorkManager CONNECTED requires validated internet. A separate
            // persisted JobScheduler wakeup handles NAS-only LAN reconnects.
            .setConstraints(Constraints.NONE)
            .setInputData(workDataOf("cellular" to cellular))
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 10, TimeUnit.SECONDS)
            .addTag("imagefind_transfers").build()
        return WorkManager.getInstance(context).enqueueUniqueWork(name,
            ExistingWorkPolicy.KEEP, request)
    }

    private fun manageLegacyWakeups() {
        if (Build.VERSION.SDK_INT >= 34) return
        val scheduler = context.getSystemService(JobScheduler::class.java)
        for ((cellular, count) in listOf(false to number("wifiPending"), true to number("cellularPending"))) {
            val id = if (cellular) 4819 else 4818
            if (count == 0L || held(cellular)) { scheduler.cancel(id); continue }
            if (scheduler.getPendingJob(id) != null) continue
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
        recordEvent("系统任务接管", lease)
        leases[lease] = Lease(cellular, finished)
        records.getValue(cellular).started(System.currentTimeMillis())
        saveSchedules()
        ensureEngine()
        sendNetwork()
    }

    fun stop(lease: String, cellular: Boolean, reason: String, userStopped: Boolean = false) {
        recordEvent("系统任务停止", "$lease $reason")
        if (leases.remove(lease) == null) return
        if (userStopped) preferences().edit().putBoolean("hold_$cellular", true).commit()
        records.getValue(cellular).stopped(System.currentTimeMillis(), reason)
        saveSchedules()
        sendNetwork()
    }

    private fun held(cellular: Boolean) = preferences().getBoolean("hold_$cellular", false)

    private fun sendNetwork() {
        if (engine == null || shuttingDown) return
        val manager = context.getSystemService(ConnectivityManager::class.java)
        // Network callbacks can arrive before the new default is published.
        // Any VPN visible to this app must prevent a physical-network binding.
        val currentDefault = defaultNetwork ?: manager.activeNetwork
        val defaultCaps = currentDefault?.let { availableNetworks[it] ?: manager.getNetworkCapabilities(it) }
        val vpnCaps = availableNetworks.values.firstOrNull { it.hasTransport(NetworkCapabilities.TRANSPORT_VPN) }
        val activeCaps = vpnCaps ?: defaultCaps
        val vpn = activeCaps?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true
        val lan = availableNetworks.entries.firstOrNull { (_, caps) ->
            !caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) &&
                (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) || caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET))
        }?.key ?: currentDefault?.takeIf {
            defaultCaps != null && !defaultCaps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) &&
                (defaultCaps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                    defaultCaps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET))
        }
        fun wifiCaps(caps: NetworkCapabilities?): Boolean = caps != null &&
            !caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) &&
            (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) || caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET))
        // Public capabilities may expose the VPN's underlying transports.
        // If only VPN is reported, do not infer Wi-Fi from a separate physical
        // network: that network may not carry this tunnel.
        val vpnWifi = wifiCaps(activeCaps)
        val route = transferRoute(vpn, activeCaps != null, vpnWifi, lan != null)
        previewConnected = route.connected
        previewWifi = route.wifi
        val state = "connected=${route.connected} wifi=${route.wifi} vpn=$vpn"
        if (debugDiagnostics && state != lastRoute) recordEvent("network", state)
        lastRoute = state
        // Preserve VPN routing. Binding a physical Wi-Fi here bypasses it.
        val binding = if (route.bindLan) lan else null
        if (manager.boundNetworkForProcess != binding) manager.bindProcessToNetwork(binding)
        networkEpoch++
        invoke("network", mapOf("epoch" to networkEpoch, "wifi" to route.wifi, "connected" to route.connected,
            "visible" to visible,
            "wifiLeased" to transferExecutionAllowed(visible, leases.values.any { !it.cellular }, held(false)),
            "cellularLeased" to transferExecutionAllowed(visible, leases.values.any { it.cellular }, held(true)),
            "reasons" to mapOf(
                "wifi" to records.getValue(false).blockingReason(),
                "cellular" to records.getValue(true).blockingReason())))
    }

    private fun finishIfIdle() {
        if (!ready || scheduling || pendingCommands > 0 || !transferSnapshotSettled(number("networkEpoch"), networkEpoch) || number("active") > 0L || number("runnable") > 0L) return
        manageLegacyWakeups()
        // A runnable snapshot from before lease acquisition must never finish
        // the new job. Wait for Dart to reconcile this exact network epoch.
        val callbacks = leases.toMap()
        leases.clear()
        callbacks.forEach { (name, lease) ->
            val pending = number(if (lease.cellular) "cellularPending" else "wifiPending") > 0L
            val retry = pending && !held(lease.cellular) && !name.startsWith("fallback:")
            val record = records.getValue(lease.cellular)
            if (pending && !retry) record.stopped(System.currentTimeMillis(), "waiting_user")
            else record.finished(System.currentTimeMillis(), retry)
            lease.finish(retry)
        }
        if (callbacks.isNotEmpty()) {
            saveSchedules()
            sendNetwork()
        }
        // Retain the foreground worker across page changes. Job leases above
        // still finish normally; keeping an engine is not a payload lease.
        if (visible) return
        if (shutdownPosted) return
        shutdownPosted = true
        main.postDelayed({
            shutdownPosted = false
            if (!visible && !shuttingDown && !scheduling && pendingCommands == 0 && leases.isEmpty() && number("active") == 0L && number("runnable") == 0L && engine != null) {
                recordEvent("释放传输引擎", "pending=${number("wifiPending") + number("cellularPending")} epoch=$networkEpoch")
                shuttingDown = true
                ready = false
                worker?.invokeMethod("shutdown", emptyMap<String, Any>(), object : MethodChannel.Result {
                    override fun success(value: Any?) {
                        // Commands can arrive while shutdown was flushing DB.
                        val oldEngine = engine
                        engine = null; worker = null; ready = false; shuttingDown = false
                        saf?.close(); saf = null
                        authLock?.let { AuthRefreshLock.detach(it) }; authLock = null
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

    fun estimate(cellular: Boolean, direction: String): Long {
        val prefix = if (cellular) "cellular" else "wifi"
        return (snapshot["${prefix}${direction}Remaining"] as? Number)?.toLong()
            ?: JobInfo.NETWORK_BYTES_UNKNOWN.toLong()
    }

    fun transferred(cellular: Boolean, direction: String): Long {
        val prefix = if (cellular) "cellular" else "wifi"
        return payloadTotals["$prefix$direction"] ?: 0L
    }

    fun jobNetworkChanged(id: Int, assigned: Boolean) {
        if (debugDiagnostics) logDiagnostic("uidt-network", "job=$id assigned=$assigned")
        sendNetwork()
    }

    fun observeJob(id: Int, update: (() -> Unit)?) {
        if (update == null) jobUpdates.remove(id) else jobUpdates[id] = update
    }

    fun jobEvent(event: String, detail: String) {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            main.post { jobEvent(event, detail) }
            return
        }
        if (event == "uidt-progress") {
            if (debugDiagnostics) logDiagnostic(event, detail)
        } else recordEvent(event, detail)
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
        val lines = listOfNotNull(progressLine("totalProgress", "本轮总进度"), progressLine("uploadProgress", "上传"), progressLine("downloadProgress", "下载"))
        val total = snapshot["totalProgress"] as? Map<*, *> ?: emptyMap<Any, Any>()
        return NotificationCompat.Builder(context, NOTICE_CHANNEL)
            .setSmallIcon(android.R.drawable.stat_sys_upload).setContentTitle("ImageFind 传输 · $count 项待处理")
            .setContentText(lines.joinToString(" · ").ifEmpty { "准备上传与下载" })
            .setStyle(NotificationCompat.InboxStyle().also { style -> lines.forEach { style.addLine(it) } })
            .setProgress(100, (total["percent"] as? Number)?.toInt() ?: 0, total["indeterminate"] == true)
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
        val state = listOf("totalProgress", "uploadProgress", "downloadProgress").joinToString("|") { key ->
            val progress = snapshot[key] as? Map<*, *>
            "${progress?.get("count")}:${progress?.get("pending")}:${progress?.get("failed")}"
        }
        if (now - lastNotification < 1000 && number("active") != 0L && state == lastNotificationState) return
        lastNotification = now
        lastNotificationState = state
        jobUpdates.values.toList().forEach { it() }
        val manager = context.getSystemService(NotificationManager::class.java)
        if (jobUpdates.isNotEmpty() && leases.keys.none { it.startsWith("fallback:") }) {
            manager.cancel(NOTIFICATION)
        } else {
            manager.notify(NOTIFICATION, notification())
        }
        publishDirection(UPLOAD_NOTICE, "uploadProgress", "上传", android.R.drawable.stat_sys_upload)
        publishDirection(DOWNLOAD_NOTICE, "downloadProgress", "下载", android.R.drawable.stat_sys_download)
    }

    private fun publishWaiting() {
        val manager = context.getSystemService(NotificationManager::class.java)
        val pending = number("wifiPending") + number("cellularPending")
        if (pending == 0L) { manager.cancel(WAITING_NOTICE); return }
        val detail = records.values.map { it.detail }.firstOrNull { it.isNotBlank() }
            ?: "等待网络或系统调度，已保存传输进度"
        val total = snapshot["totalProgress"] as? Map<*, *> ?: emptyMap<Any, Any>()
        manager.notify(WAITING_NOTICE, NotificationCompat.Builder(context, NOTICE_CHANNEL)
            .setSmallIcon(android.R.drawable.stat_sys_upload)
            .setContentTitle("ImageFind · $pending 项等待继续")
            .setContentText(progressLine("totalProgress", "本轮总进度") ?: detail)
            .setStyle(NotificationCompat.BigTextStyle().bigText(listOfNotNull(progressLine("totalProgress", "本轮总进度"), detail).joinToString("\n")))
            .setProgress(100, (total["percent"] as? Number)?.toInt() ?: 0, total["indeterminate"] == true)
            .setOnlyAlertOnce(true).setAutoCancel(true)
            .setContentIntent(PendingIntent.getActivity(context, 0,
                Intent(context, MainActivity::class.java).putExtra("transfers", true),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)).build())
    }

    fun notificationCommand(context: Context, action: String, done: () -> Unit) {
        val timeout = Runnable { done() }
        main.postDelayed(timeout, 8_000)
        val result = object : MethodChannel.Result {
            override fun success(value: Any?) {
                main.removeCallbacks(timeout)
                done()
            }
            override fun error(code: String, message: String?, details: Any?) = success(null)
            override fun notImplemented() = success(null)
        }
        try {
            initialize(context)
            invoke("command", mapOf("action" to action), result)
        } catch (_: Exception) {
            result.error("notification-command", null, null)
        }
    }

    fun opened() {
        openTransfers = true
        clients.forEach { it.invokeMethod("openTransfers", null) }
    }
}

class TransferJobService : JobService() {
    override fun onStartJob(params: JobParameters): Boolean {
        if (Build.VERSION.SDK_INT < 34 || !params.isUserInitiatedJob) return false
        TransferHost.initialize(this)
        val id = params.jobId
        val cellular = params.extras.getBoolean("cellular")
        val startDown = TransferHost.transferred(cellular, "Download")
        val startUp = TransferHost.transferred(cellular, "Upload")
        val notice = 10_000 + id
        var lastReport = 0L
        setNotification(params, notice, TransferHost.notification(), JOB_END_NOTIFICATION_POLICY_REMOVE)
        fun report(updateNotice: Boolean) {
            val down = TransferHost.estimate(cellular, "Download")
            val up = TransferHost.estimate(cellular, "Upload")
            val received = (TransferHost.transferred(cellular, "Download") - startDown).coerceAtLeast(0)
            val sent = (TransferHost.transferred(cellular, "Upload") - startUp).coerceAtLeast(0)
            val now = android.os.SystemClock.elapsedRealtime()
            if (lastReport == 0L || now - lastReport >= 5_000L || !updateNotice) {
                lastReport = now
                updateEstimatedNetworkBytes(params, down, up)
                updateTransferredNetworkBytes(params, received, sent)
                TransferHost.jobEvent("uidt-progress",
                    "job=$id remainingDown=$down remainingUp=$up transferredDown=$received transferredUp=$sent")
            }
            if (updateNotice) setNotification(params, notice, TransferHost.notification(), JOB_END_NOTIFICATION_POLICY_REMOVE)
        }
        TransferHost.observeJob(id) { report(true) }
        TransferHost.begin(this, "job:$id", cellular) { retry ->
            report(false)
            TransferHost.observeJob(id, null)
            TransferHost.jobEvent("uidt-finished", "job=$id retry=$retry")
            jobFinished(params, retry)
        }
        return true
    }

    override fun onNetworkChanged(params: JobParameters) {
        TransferHost.jobNetworkChanged(params.jobId, params.network != null)
    }

    override fun onStopJob(params: JobParameters): Boolean {
        val id = params.jobId
        val reason = params.stopReason
        TransferHost.observeJob(id, null)
        TransferHost.stop("job:$id", params.extras.getBoolean("cellular"), "stopReason:$reason",
            userStopped = reason == JobParameters.STOP_REASON_USER)
        return reason != JobParameters.STOP_REASON_USER && reason != JobParameters.STOP_REASON_CANCELLED_BY_APP
    }
}

/** A visible, explicit transfer may fall back if the platform rejects UIDT. */
class TransferFallbackService : Service() {
    private val active = mutableSetOf<Boolean>()
    private var latestStartId = 0

    override fun onBind(intent: Intent?) = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        latestStartId = startId
        val cellular = intent?.getBooleanExtra("cellular", false) ?: false
        if (Build.VERSION.SDK_INT < 34 || !TransferHost.claimFallback(cellular)) {
            if (active.isEmpty()) stopSelf(startId)
            return START_NOT_STICKY
        }
        try {
            startForeground(TransferHost.NOTIFICATION, TransferHost.notification(),
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } catch (_: IllegalStateException) {
            TransferHost.fallbackFailed(cellular)
            if (active.isEmpty()) stopSelf(startId)
            return START_NOT_STICKY
        } catch (_: SecurityException) {
            TransferHost.fallbackFailed(cellular)
            if (active.isEmpty()) stopSelf(startId)
            return START_NOT_STICKY
        }
        active.add(cellular)
        TransferHost.jobEvent("fgs", "fallback policyCellular=$cellular promoted=true")
        TransferHost.begin(this, "fallback:$cellular", cellular) {
            active.remove(cellular)
            TransferHost.jobEvent("fgs", "fallback policyCellular=$cellular finished=true")
            if (active.isEmpty()) stopSelf(latestStartId)
        }
        return START_NOT_STICKY
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        release("fgs_timeout")
        stopSelf()
    }

    override fun onDestroy() {
        release("fgs_destroyed")
        super.onDestroy()
    }

    private fun release(reason: String) {
        active.toList().forEach { cellular ->
            TransferHost.stop("fallback:$cellular", cellular, reason)
        }
        active.clear()
    }
}

class TransferWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        TransferHost.initialize(applicationContext)
        // A persisted compatibility worker may survive an OS upgrade.
        if (Build.VERSION.SDK_INT >= 34) return Result.success()
        try {
            setForeground(ForegroundInfo(TransferHost.NOTIFICATION, TransferHost.notification(),
                if (Build.VERSION.SDK_INT >= 29) ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC else 0))
        } catch (_: IllegalStateException) {
            TransferHost.jobEvent("fgs", "work=$id promotionDenied=true retry=true")
            return Result.retry()
        } catch (_: SecurityException) {
            TransferHost.jobEvent("fgs", "work=$id permissionDenied=true")
            return Result.failure()
        }
        return suspendCancellableCoroutine { continuation ->
            Handler(Looper.getMainLooper()).post {
                if (!continuation.isActive) return@post
                TransferHost.jobEvent("fgs", "work=$id promoted=true")
                TransferHost.begin(applicationContext, "work:$id", inputData.getBoolean("cellular", false)) { retry ->
                    TransferHost.jobEvent("fgs", "work=$id finished=true retry=$retry")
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
        val pending = goAsync()
        var completed = false
        TransferHost.notificationCommand(context, action) {
            if (!completed) {
                completed = true
                pending.finish()
            }
        }
    }
}


/** Pre-14 network constraints without INTERNET/VALIDATED. Execution is still
 * delegated to the foreground WorkManager worker, including after reboot. */
class TransferNetworkWakeService : JobService() {
    private val observers = mutableMapOf<Int, Pair<
        androidx.lifecycle.LiveData<androidx.work.Operation.State>,
        androidx.lifecycle.Observer<androidx.work.Operation.State>>>()

    private fun clear(jobId: Int) {
        observers.remove(jobId)?.let { (state, observer) -> state.removeObserver(observer) }
    }

    override fun onStartJob(params: JobParameters): Boolean {
        if (Build.VERSION.SDK_INT >= 34) return false
        TransferHost.initialize(this)
        val id = params.jobId
        clear(id)
        val state = TransferHost.enqueueLegacy(params.extras.getBoolean("cellular")).state
        val observer = androidx.lifecycle.Observer<androidx.work.Operation.State> { outcome ->
            if (outcome is androidx.work.Operation.State.SUCCESS || outcome is androidx.work.Operation.State.FAILURE) {
                val current = observers[id]
                // Observe may deliver a terminal state synchronously.
                Handler(Looper.getMainLooper()).post {
                    if (current != null && observers[id] === current) {
                        clear(id)
                        jobFinished(params, outcome is androidx.work.Operation.State.FAILURE)
                    }
                }
            }
        }
        observers[id] = state to observer
        state.observeForever(observer)
        return true
    }

    override fun onStopJob(params: JobParameters): Boolean {
        clear(params.jobId)
        return true
    }

    override fun onDestroy() {
        observers.keys.toList().forEach(::clear)
        super.onDestroy()
    }
}
