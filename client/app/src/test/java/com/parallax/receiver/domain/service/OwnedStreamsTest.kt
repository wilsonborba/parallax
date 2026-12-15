package com.parallax.receiver.domain.service

import org.junit.Assert.*
import org.junit.Test

class OwnedStreamsTest {
    @Test fun failureStopsOnlyTheFailedStreamAndKeepsSiblingSessionAlive() {
        val streams = OwnedStreams()
        val stopped = mutableListOf<Int>()
        var closes = 0
        streams.started(1)
        streams.started(2)
        streams.fail(1, { stopped.add(it) }, { closes++ })
        assertEquals(listOf(1), stopped)
        assertEquals(setOf(2), streams.all())
        assertEquals(0, closes)
        streams.fail(2, { stopped.add(it) }, { closes++ })
        assertEquals(listOf(1, 2), stopped)
        assertEquals(1, closes)
    }

    @Test fun failedStopDoesNotForgetAnOwnedWorker() {
        val streams = OwnedStreams()
        streams.started(2)
        try {
            streams.fail(2, { error("connection lost") }, { fail("must not close early") })
            fail("failure should propagate")
        } catch (_: IllegalStateException) { }
        assertEquals(setOf(2), streams.all())
    }

    @Test fun failureClosesOnlyAfterLastOwnedStream() {
        val streams = OwnedStreams()
        streams.started(1)
        streams.started(2)
        assertFalse(streams.stopped(1))
        assertEquals(setOf(2), streams.all())
        assertTrue(streams.stopped(2))
        streams.started(3)
        streams.clear()
        assertTrue(streams.all().isEmpty())
    }
}
