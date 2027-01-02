package com.imagefind.transfer

import org.junit.Assert.*
import org.junit.Test

class TransferSchedulingTest {
    @Test fun userStopCannotBeOverriddenByVisibilityOrLease() {
        for (visible in listOf(false, true)) for (leased in listOf(false, true)) {
            assertFalse(transferExecutionAllowed(visible, leased, userStopped = true))
        }
        assertTrue(transferExecutionAllowed(true, false))
        assertTrue(transferExecutionAllowed(false, true))
        assertFalse(transferExecutionAllowed(false, false))
    }

    @Test fun nasOnlyWifiWorksWithoutInternetValidationAndVpnKeepsItsRoute() {
        assertEquals(TransferRoute(true, true, true), transferRoute(false, false, false, true))
        assertEquals(TransferRoute(true, false, false), transferRoute(true, true, false, true))
        assertEquals(TransferRoute(true, true, false), transferRoute(true, true, true, true))
        assertEquals(TransferRoute(false, false, false), transferRoute(false, false, false, false))
    }

    @Test fun staleSnapshotCannotFinishNewNetworkWork() {
        assertFalse(transferSnapshotSettled(4, 5))
        assertTrue(transferSnapshotSettled(5, 5))
    }

    @Test fun systemStopReasonAndSavedProgressSurviveUntilRestart() {
        val record = TransferScheduleRecord()
        record.requested(10)
        record.started(20)
        record.stopped(30, "user")
        assertEquals("system_interrupted", record.blockingReason())
        assertEquals("user", record.snapshot()["stopReason"])
        record.finished(40, true)
        assertEquals("waiting_system", record.state)
        assertEquals(40L, record.finishedAt)
    }
    @Test fun restoredForegroundQueueMustAcquireARealBackgroundJob() {
        assertTrue(backgroundHandoffNeeded(true, 718, false, false, false))
        assertFalse(backgroundHandoffNeeded(false, 718, false, false, false))
        assertFalse(backgroundHandoffNeeded(true, 718, true, false, false))
        assertFalse(backgroundHandoffNeeded(true, 718, false, true, false))
        assertFalse(backgroundHandoffNeeded(true, 718, false, false, true))
        assertFalse(backgroundHandoffNeeded(true, 0, false, false, false))
    }
}
