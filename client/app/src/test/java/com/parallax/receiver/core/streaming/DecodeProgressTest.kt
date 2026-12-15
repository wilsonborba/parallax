package com.parallax.receiver.core.streaming

import org.junit.Assert.*
import org.junit.Test

class DecodeProgressTest {
    @Test fun onlyRenderedOutputAcknowledgesFirstFrame() {
        val decoder = DecodeProgress(0)
        assertNull(decoder.firstFrameMs)
        assertFalse(decoder.stalled(14_999_000_000, 15_000))
        assertTrue(decoder.stalled(15_000_000_000, 15_000))
        assertTrue(decoder.rendered(15_001_000_000))
        assertEquals(15_001L, decoder.firstFrameMs)
        assertFalse(decoder.rendered(16_000_000_000))
        assertFalse(decoder.stalled(30_999_000_000, 15_000))
        assertTrue(decoder.stalled(31_000_000_000, 15_000))
    }

    @Test fun streamsAndRetriesHaveIndependentProgress() {
        val first = DecodeProgress(0)
        val second = DecodeProgress(0)
        first.rendered(500_000_000)
        assertNull(second.firstFrameMs)
        val retry = DecodeProgress(1_000_000_000)
        assertNull(retry.firstFrameMs)
        assertTrue(retry.rendered(1_250_000_000))
        assertEquals(250L, retry.firstFrameMs)
    }
}
