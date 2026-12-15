package com.parallax.receiver.core.streaming

/** Bounds work and memory retained for incomplete or malformed video frames. */
internal class BoundedFrameAssembler(
    private val maxFrames: Int = 8,
    private val maxFrameBytes: Int = 4 * 1024 * 1024,
    private val maxPackets: Int = 4096,
) {
    data class Frame(val bytes: ByteArray, val flags: Int)
    var droppedPackets: Long = 0
        private set
    var incompleteFrames: Long = 0
        private set

    private class Assembly(val count: Int) {
        val packets = arrayOfNulls<ByteArray>(count)
        var received = 0
        var size = 0
        var flags = 0
    }
    private val frames = LinkedHashMap<Long, Assembly>()

    fun rejectPacket() { droppedPackets++ }

    fun add(frameId: Long, packetId: Int, packetCount: Int, flags: Int, payload: ByteArray): Frame? {
        if (packetCount !in 1..maxPackets || packetId !in 0 until packetCount || payload.isEmpty()) {
            droppedPackets++
            return null
        }
        var assembly = frames[frameId]
        if (assembly != null && assembly.count != packetCount) {
            frames.remove(frameId)
            incompleteFrames++
            droppedPackets++
            return null
        }
        if (assembly == null) {
            if (frames.size >= maxFrames) {
                frames.remove(frames.keys.first())
                incompleteFrames++
            }
            assembly = Assembly(packetCount)
            frames[frameId] = assembly
        }
        if (assembly.packets[packetId] != null) {
            droppedPackets++
            return null
        }
        if (payload.size > maxFrameBytes - assembly.size) {
            frames.remove(frameId)
            incompleteFrames++
            droppedPackets++
            return null
        }
        assembly.packets[packetId] = payload
        assembly.received++
        assembly.size += payload.size
        assembly.flags = assembly.flags or flags
        if (assembly.received != packetCount) return null
        frames.remove(frameId)
        val bytes = ByteArray(assembly.size)
        var offset = 0
        for (packet in assembly.packets) {
            val part = requireNotNull(packet)
            part.copyInto(bytes, offset)
            offset += part.size
        }
        return Frame(bytes, assembly.flags)
    }

    fun finish() {
        incompleteFrames += frames.size
        frames.clear()
    }
}
