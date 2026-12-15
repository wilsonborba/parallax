package com.parallax.receiver.domain.model

data class ReceiverStats(
    val firstFrameMs: Long? = null,
    val droppedPackets: Long = 0,
    val incompleteFrames: Long = 0,
)
