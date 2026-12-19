package com.jive.app.jive

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class DownloadServiceStartsTest {
    private val events = mutableListOf<String>()
    private val current = DownloadProgress(1, 0, 1, 500L, 73)

    private fun starts(sdk: Int, lastRequest: Int) = DownloadServiceStarts(
        sdk = sdk,
        promote = { events.add("foreground:${it?.percent ?: "idle"}") },
        stopSelfResult = { id ->
            events.add("stop:$id")
            id == lastRequest
        },
        removeForeground = { events.add("remove") },
    )

    @Test fun queueEndsBeforeForegroundStartIsDelivered() {
        for (sdk in listOf(26, 33)) {
            events.clear()
            starts(sdk, 1).received(1, publishing = false, current = null)
            assertEquals(listOf("foreground:idle", "stop:1", "remove"), events)
        }
    }

    @Test fun cancelledRegularStartDoesNotPostANotification() {
        for (sdk in listOf(24, 25)) {
            events.clear()
            starts(sdk, 1).received(1, publishing = false, current = null)
            assertEquals("stop:1", events.first())
            assertTrue(events.none { it.startsWith("foreground:") })
        }
    }

    @Test fun staleStartWhileNextBatchIsPendingUsesOnlyCurrentProgress() {
        val starts = starts(33, 2)
        starts.received(1, publishing = false, current)
        assertEquals(listOf("foreground:73"), events)
        starts.received(2, publishing = true, current)
        starts.finish()
        assertEquals(listOf("foreground:73", "stop:2", "remove"), events)
    }

    @Test fun lateStartCannotReplaceOrStopAnActiveNotification() {
        val starts = starts(26, 2)
        starts.received(2, publishing = true, current)
        starts.received(1, publishing = true, current)
        assertTrue(events.isEmpty())
        starts.finish()
        assertEquals(listOf("stop:2", "remove"), events)
    }

    @Test fun repeatedStartAdvancesTheIdNeededToFinish() {
        val starts = starts(33, 3)
        starts.received(2, publishing = true, current)
        starts.received(3, publishing = true, current)
        assertTrue(events.isEmpty())
        starts.finish()
        assertEquals(listOf("stop:3", "remove"), events)
    }

    @Test fun pendingStartPreventsRemovingTheForegroundNotification() {
        val starts = starts(33, 2)
        starts.received(1, publishing = false, current = null)
        assertEquals(listOf("foreground:idle", "stop:1"), events)
        starts.received(2, publishing = false, current = null)
        assertEquals(listOf("foreground:idle", "stop:2", "remove"), events.takeLast(3))
    }
}
