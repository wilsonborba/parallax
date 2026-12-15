package com.parallax.receiver.domain.service

import com.parallax.receiver.core.control.ControlClient
import org.junit.Assert.*
import org.junit.Test

class PhysicalMonitorTopologyTest {
    private fun display(id: String, primary: Boolean = false, connected: Boolean = true, width: Int = 1920) =
        ControlClient.DisplayInfo(id, id, primary, connected, width, 1080, 0, 0)
    private fun stream(id: Int, display: String, running: Boolean = false) =
        ControlClient.StreamInfo(id, display, "", "", false, running, 0, 0, 0f, 0)

    @Test fun macOffersOnlyConnectedNonPrimaryActiveDisplays() {
        val snapshot = ControlClient.DisplaysSnapshot(
            physical = listOf(
                display("macos-display-1", primary = true),
                display("macos-display-2"),
                display("macos-display-3", connected = false),
                display("macos-display-4", width = 0),
                display("not-a-mac-display"),
            ), virtual = emptyList(),
        )
        assertTrue(PhysicalMonitorTopology.isMac(snapshot))
        assertEquals(listOf("macos-display-2"), PhysicalMonitorTopology.available(snapshot, emptyList(), emptyMap()).map { it.id })
        assertTrue(PhysicalMonitorTopology.available(snapshot, listOf(stream(2, "macos-display-2", true)), emptyMap()).isEmpty())
        assertTrue(PhysicalMonitorTopology.available(snapshot, emptyList(), mapOf("macos-display-2" to 2)).isEmpty())
        assertFalse(PhysicalMonitorTopology.isMac(ControlClient.DisplaysSnapshot(listOf(display("HDMI-1", primary = true)), emptyList())))
    }

    @Test fun choosesOnlyFreeExtraSlots() {
        val streams = listOf(stream(1, "macos-display-1", true), stream(2, "macos-display-2", true))
        assertEquals(3, PhysicalMonitorTopology.freeSlot(streams, emptyMap()))
        assertNull(PhysicalMonitorTopology.freeSlot(streams, mapOf("macos-display-3" to 3)))
        assertEquals(2, PhysicalMonitorTopology.freeSlot(listOf(stream(1, "macos-display-1", true)), emptyMap()))
    }

    @Test fun detachStopsOnlyOwnedExtraSlotAndReassignsItWithoutRemovingDisplay() {
        val assignments = mutableMapOf("macos-display-2" to 2)
        val calls = mutableListOf<String>()
        PhysicalMonitorTopology.detach(
            "macos-display-2", assignments,
            listOf(stream(1, "macos-display-1", true), stream(2, "macos-display-2", true)),
            "macos-display-1",
            stop = { calls.add("stop:$it") }, reassign = { id, display -> calls.add("set:$id:$display") },
        )
        assertEquals(listOf("stop:2", "set:2:macos-display-1"), calls)
        assertTrue(assignments.isEmpty())
    }

    @Test fun detachRejectsPrimaryUnownedAndChangedSlotsWithoutSideEffects() {
        fun reject(id: String, assignments: MutableMap<String, Int>, streams: List<ControlClient.StreamInfo>) {
            val calls = mutableListOf<Int>()
            try {
                PhysicalMonitorTopology.detach(id, assignments, streams, "macos-display-1", { calls.add(it) }, { slot, _ -> calls.add(slot) })
                fail("unsafe detach accepted")
            } catch (_: IllegalArgumentException) {
            } catch (_: IllegalStateException) { }
            assertTrue(calls.isEmpty())
        }
        reject("macos-display-1", mutableMapOf("macos-display-1" to 1), listOf(stream(1, "macos-display-1", true)))
        reject("macos-display-2", mutableMapOf(), listOf(stream(2, "macos-display-2", true)))
        reject("macos-display-2", mutableMapOf("macos-display-2" to 2), listOf(stream(2, "macos-display-3", true)))
    }

    @Test fun failedReassignmentRetainsTheBindingForRetry() {
        val assignments = mutableMapOf("macos-display-2" to 2)
        try {
            PhysicalMonitorTopology.detach("macos-display-2", assignments, listOf(stream(2, "macos-display-2")), "macos-display-1", {}, { _, _ -> error("failed") })
            fail("failure not propagated")
        } catch (_: IllegalStateException) { }
        assertEquals(2, assignments["macos-display-2"])
    }
}
