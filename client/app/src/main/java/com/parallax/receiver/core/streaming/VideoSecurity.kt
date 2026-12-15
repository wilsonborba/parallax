package com.parallax.receiver.core.streaming

import java.nio.ByteBuffer
import java.security.GeneralSecurityException
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/** One instance per authenticated control session, shared across receiver restarts. */
class VideoSecurity(key: ByteArray) {
    private val key = SecretKeySpec(key.copyOf().also { require(it.size == 32) }, "AES")
    private val windows = mutableMapOf<Long, ReplayWindow>()

    @Synchronized
    fun open(packet: ByteArray, length: Int, expectedStreamId: Long): ByteArray? {
        if (length < 48 || length > packet.size || packet[4] != 2.toByte() || packet[5] != 24.toByte()) return null
        val header = ByteBuffer.wrap(packet)
        val streamId = header.getInt(8).toLong() and 0xffffffffL
        val payloadLength = header.getShort(22).toInt() and 0xffff
        val sequence = header.getLong(24)
        if (streamId != expectedStreamId || sequence < 0 || length != 24 + 8 + payloadLength + 16) return null
        val window = windows.getOrPut(streamId) { ReplayWindow() }
        if (!window.canAccept(sequence)) return null
        val nonce = packet.copyOfRange(8, 12) + packet.copyOfRange(24, 32)
        val plain = try {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, nonce))
            cipher.updateAAD(packet, 0, 32)
            cipher.doFinal(packet, 32, length - 32)
        } catch (_: GeneralSecurityException) {
            return null
        }
        window.accept(sequence)
        return packet.copyOfRange(0, 24) + plain
    }

    private class ReplayWindow {
        private var highest = -1L
        private val seen = LongArray(WINDOW_SIZE) { -1L }
        fun canAccept(sequence: Long): Boolean {
            if (sequence > highest) return true
            return highest - sequence < WINDOW_SIZE && seen[(sequence % WINDOW_SIZE).toInt()] != sequence
        }
        fun accept(sequence: Long) {
            if (sequence > highest) highest = sequence
            seen[(sequence % WINDOW_SIZE).toInt()] = sequence
        }
    }

    private companion object { const val WINDOW_SIZE = 4096 }
}
