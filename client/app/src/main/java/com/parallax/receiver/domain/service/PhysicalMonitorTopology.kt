package com.parallax.receiver.domain.service

import com.parallax.receiver.core.control.ControlClient

/** macOS exposes active physical screens using this host-defined identifier. */
internal object PhysicalMonitorTopology {
    const val PREFIX = "macos-display-"
    private val extraSlots = 2..3

    fun isMac(displays: ControlClient.DisplaysSnapshot): Boolean =
        displays.physical.any { it.id.startsWith(PREFIX) }

    fun available(
        displays: ControlClient.DisplaysSnapshot,
        streams: List<ControlClient.StreamInfo>,
        assignments: Map<String, Int>,
    ): List<ControlClient.DisplayInfo> {
        val inUse = streams.filter { it.running }.map { it.displayId }.toSet() + assignments.keys
        return displays.physical.filter {
            it.id.startsWith(PREFIX) && it.connected && !it.primary && it.width > 0 && it.height > 0 && it.id !in inUse
        }.sortedWith(compareBy({ it.x }, { it.y }, { it.id }))
    }

    fun freeSlot(streams: List<ControlClient.StreamInfo>, assignments: Map<String, Int>): Int? {
        val used = streams.filter { it.running }.map { it.streamId }.toSet() + assignments.values
        return extraSlots.firstOrNull { it !in used }
    }

    fun assignedSlot(displayId: String, assignments: Map<String, Int>): Int {
        require(displayId.startsWith(PREFIX)) { "Physical monitor identifier required." }
        val slot = assignments[displayId] ?: throw IllegalStateException("Monitor is not attached to this session.")
        require(slot in extraSlots) { "The primary stream cannot be changed as an extra monitor." }
        return slot
    }

    /** Stop and detach only the owned extra slot; never delete a physical display. */
    fun detach(
        displayId: String,
        assignments: MutableMap<String, Int>,
        streams: List<ControlClient.StreamInfo>,
        primaryDisplayId: String,
        stop: (Int) -> Unit,
        reassign: (Int, String) -> Unit,
    ) {
        val slot = assignedSlot(displayId, assignments)
        require(primaryDisplayId.startsWith(PREFIX) && primaryDisplayId != displayId) { "An active primary display is required." }
        val stream = streams.firstOrNull { it.streamId == slot }
        if (stream != null && stream.displayId != displayId) {
            throw IllegalStateException("Monitor stream configuration changed; refresh and retry.")
        }
        if (stream?.running == true) stop(slot)
        reassign(slot, primaryDisplayId)
        assignments.remove(displayId)
    }
}
