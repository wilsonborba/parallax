package com.parallax.receiver.core.streaming

import org.junit.Assert.*
import org.junit.Test

class BoundedFrameAssemblerTest {
    @Test fun reordersAndRejectsDuplicates() {
        val assembler = BoundedFrameAssembler()
        assertNull(assembler.add(4, 1, 2, 2, byteArrayOf(2)))
        assertNull(assembler.add(4, 1, 2, 2, byteArrayOf(9)))
        val result = requireNotNull(assembler.add(4, 0, 2, 1, byteArrayOf(1)))
        assertArrayEquals(byteArrayOf(1, 2), result.bytes)
        assertEquals(3, result.flags)
        assertEquals(1L, assembler.droppedPackets)
    }

    @Test fun boundsIncompleteFramesAndRejectsConflictingCounts() {
        val assembler = BoundedFrameAssembler(maxFrames = 1, maxFrameBytes = 2, maxPackets = 2)
        assembler.add(1, 0, 2, 0, byteArrayOf(1))
        assembler.add(2, 0, 2, 0, byteArrayOf(1))
        assembler.add(2, 1, 1, 0, byteArrayOf(1))
        assembler.add(3, 0, 2, 0, byteArrayOf(1, 2, 3))
        assembler.add(4, 0, 3, 0, byteArrayOf(1))
        assertEquals(3L, assembler.incompleteFrames)
        assertEquals(3L, assembler.droppedPackets)
    }

    @Test fun finishCountsPendingFrames() {
        val assembler = BoundedFrameAssembler()
        assembler.add(1, 0, 2, 0, byteArrayOf(1))
        assembler.finish()
        assertEquals(1L, assembler.incompleteFrames)
    }
}
