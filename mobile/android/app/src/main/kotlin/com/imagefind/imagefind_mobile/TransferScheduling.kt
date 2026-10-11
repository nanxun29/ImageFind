package com.imagefind.mobile

/** Platform-free scheduling decisions, shared by the host and its regression tests. */
class TransferScheduleRecord {
    var state = "waiting_system"
    var requestedAt = 0L
    var startedAt = 0L
    var stoppedAt = 0L
    var detail = ""
    var stopReason = ""
    var result: Int? = null
    var missingRetryUsed = false

    fun requested(now: Long, repair: Boolean = false) {
        state = "waiting_system"
        requestedAt = now
        detail = "系统任务已提交，等待执行"
        result = null
        if (!repair) missingRetryUsed = false
    }

    fun started(now: Long) {
        state = "running"
        startedAt = now
        detail = "后台执行器已启动"
    }

    fun stopped(now: Long, reason: String) {
        state = "system_interrupted"
        stoppedAt = now
        stopReason = reason
        detail = "系统停止任务，进度已保存"
    }

    fun failed(message: String) {
        state = "schedule_failed"
        detail = message
    }

    fun repairMissing(now: Long, visible: Boolean, exists: Boolean, leased: Boolean): Boolean {
        if (!visible || exists || leased || missingRetryUsed || requestedAt == 0L ||
            now - requestedAt < 10_000L || state != "waiting_system") return false
        missingRetryUsed = true
        return true
    }

    fun blockingReason(): String = when (state) {
        "schedule_failed", "system_interrupted" -> state
        else -> "waiting_system"
    }

    fun snapshot(): Map<String, Any?> = mapOf(
        "state" to state, "requestedAt" to requestedAt, "startedAt" to startedAt,
        "stoppedAt" to stoppedAt, "detail" to detail, "stopReason" to stopReason,
        "result" to result, "missingRetryUsed" to missingRetryUsed)
}

data class TransferRoute(val connected: Boolean, val wifi: Boolean, val bindLan: Boolean)

fun transferRoute(vpn: Boolean, connected: Boolean, vpnWifi: Boolean, lan: Boolean): TransferRoute =
    if (vpn) TransferRoute(connected, vpnWifi, false)
    else TransferRoute(connected || lan, lan, lan)
