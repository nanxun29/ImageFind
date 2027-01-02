package com.imagefind.transfer

/** Platform-free scheduling decisions, shared by the host and its regression tests. */
class TransferScheduleRecord {
    var state = "waiting_system"
    var requestedAt = 0L
    var startedAt = 0L
    var stoppedAt = 0L
    var finishedAt = 0L
    var detail = ""
    var stopReason = ""
    var result: Int? = null

    fun requested(now: Long) {
        state = "waiting_system"
        requestedAt = now
        detail = "系统任务已提交，等待执行"
        result = null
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

    fun finished(now: Long, retry: Boolean) {
        finishedAt = now
        state = if (retry) "waiting_system" else "completed"
        detail = if (retry) "进度已保存，等待系统重新调度" else "后台执行器已结束"
    }

    fun failed(message: String) {
        state = "schedule_failed"
        detail = message
    }

    fun blockingReason(): String = when (state) {
        "schedule_failed", "system_interrupted" -> state
        else -> "waiting_system"
    }

    fun snapshot(): Map<String, Any?> = mapOf(
        "state" to state, "requestedAt" to requestedAt, "startedAt" to startedAt,
        "stoppedAt" to stoppedAt, "finishedAt" to finishedAt, "detail" to detail, "stopReason" to stopReason,
        "result" to result)
}

data class TransferRoute(val connected: Boolean, val wifi: Boolean, val bindLan: Boolean)

fun transferRoute(vpn: Boolean, connected: Boolean, vpnWifi: Boolean, lan: Boolean): TransferRoute =
    if (vpn) TransferRoute(connected, vpnWifi, false)
    else TransferRoute(connected || lan, lan, lan)

/** Visibility permits immediate transfer; system leases preserve it on background handoff. */
fun transferExecutionAllowed(visible: Boolean, systemLeased: Boolean, userStopped: Boolean = false): Boolean =
    !userStopped && (visible || systemLeased)

fun pendingReasonLabel(reason: Int): String = when (reason) {
    1 -> "应用暂时不满足后台运行条件，请返回前台继续"
    2 -> "系统待机限制，请返回前台继续"
    3 -> "系统限制后台活动，请返回前台继续"
    4 -> "系统等待电量恢复"
    5 -> "系统等待充电"
    6 -> "等待符合本任务策略的网络"
    11 -> "系统等待可用存储空间"
    12 -> "设备当前状态限制后台传输"
    13 -> "系统正在安排后台执行时机"
    14 -> "系统后台执行配额暂不可用，请返回前台继续"
    15 -> "后台任务已被用户停止，请返回前台后继续"
    -1 -> "系统执行器正在启动"
    -2 -> "系统任务已丢失，等待重新提交"
    else -> "等待系统启动后台传输（原因 $reason）"
}

/** Only the latest reconciled epoch can decide whether a system job is idle. */
fun transferSnapshotSettled(snapshotEpoch: Long, networkEpoch: Long): Boolean = snapshotEpoch == networkEpoch

/** Historical running text is deliberately not an input: only live job/lease counts. */
fun backgroundHandoffNeeded(visible: Boolean, pending: Long, userStopped: Boolean,
                            leased: Boolean, queued: Boolean): Boolean =
    visible && pending > 0L && !userStopped && !leased && !queued
