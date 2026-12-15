package com.parallax.receiver.core.streaming

import java.util.concurrent.atomic.AtomicLong

/** Progress is per receiver, and only decoder output counts as a displayed frame. */
internal class DecodeProgress(private val startedNs: Long) {
    private val lastOutputNs = AtomicLong(startedNs)
    private val firstFrame = AtomicLong(-1)

    val firstFrameMs: Long? get() = firstFrame.get().takeIf { it >= 0 }

    fun rendered(nowNs: Long): Boolean {
        lastOutputNs.set(nowNs)
        return firstFrame.compareAndSet(-1, ((nowNs - startedNs) / 1_000_000).coerceAtLeast(0))
    }

    fun stalled(nowNs: Long, timeoutMs: Long): Boolean =
        nowNs - lastOutputNs.get() >= timeoutMs * 1_000_000
}
