package com.parallax.receiver.core.config

import org.junit.Assert.assertEquals
import org.junit.Test

class BuildLabelTest {
    @Test fun displaysBangkokReleaseTime() {
        assertEquals("v0.3.0 · 2026-12-15 15:04:05 ICT", buildLabel("0.3.0", "2026-12-15T15:04:05+07:00"))
    }
    @Test fun displaysDevelopmentWithoutReleaseTimestamp() {
        assertEquals("v0.3.0 · Development", buildLabel("0.3.0", ""))
    }
}
