package com.imagefind.mobile

import org.junit.Assert.*
import org.junit.Test

class TransferSchedulingTest {
    @Test fun foregroundStartsImmediatelyAndBackgroundRequiresHandoff() {
        assertTrue(transferExecutionAllowed(true, false))
        assertTrue(transferExecutionAllowed(true, true))
        assertTrue(transferExecutionAllowed(false, true))
        assertFalse(transferExecutionAllowed(false, false))
    }

    @Test fun oldIdleSnapshotCannotFinishNewBackgroundLease() {
        assertFalse(transferSnapshotSettled(7, 8))
        assertTrue(transferSnapshotSettled(8, 8))
        assertFalse(transferSnapshotSettled(8, 9))
        assertTrue(transferSnapshotSettled(9, 9))
    }

    @Test fun vpnNeverBindsPhysicalLan() {
        assertEquals(TransferRoute(true, false, false), transferRoute(true, true, false, true))
        assertEquals(TransferRoute(true, true, false), transferRoute(true, true, true, true))
        assertEquals(TransferRoute(true, true, true), transferRoute(false, false, false, true))
        assertEquals(TransferRoute(false, false, false), transferRoute(false, false, false, false))
    }
    @Test fun stoppedPolicyRemainsBlockedUntilExplicitResumeEvenWithALease() {
        assertFalse(transferExecutionAllowed(true, true, userStopped = true))
        assertFalse(transferExecutionAllowed(false, true, userStopped = true))
        assertTrue(transferExecutionAllowed(false, true, userStopped = false))
    }
    @Test fun waitingIsNotAnInterruptionAndFailurePersistsUntilResume() {
        val record = TransferScheduleRecord()
        assertEquals("waiting_system", record.blockingReason())
        record.failed("quota")
        assertEquals("schedule_failed", record.blockingReason())
        record.requested(21000)
        record.started(21050)
        record.stopped(22000, "stopReason:7")
        assertEquals("system_interrupted", record.blockingReason())
        assertEquals("stopReason:7", record.snapshot()["stopReason"])
        assertEquals(21050L, record.snapshot()["startedAt"])
        record.requested(23000)
        assertEquals("waiting_system", record.blockingReason())
        record.finished(24000, retry = false)
        assertEquals("completed", record.state)
        assertEquals(24000L, record.snapshot()["finishedAt"])
    }
}
