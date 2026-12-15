package com.parallax.receiver.core.streaming

import org.junit.Assert.*
import org.junit.Test
import java.nio.ByteBuffer
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

class VideoSecurityTest {
    private val fixture = javaClass.getResourceAsStream("/secure_video_fixture.txt")!!.bufferedReader().readLines()
        .associate { it.substringBefore('=') to it.substringAfter('=') }
    private fun bytes(name: String) = fixture.getValue(name).chunked(2).map { it.toInt(16).toByte() }.toByteArray()

    @Test fun authenticatesSharedFixtureAndRejectsReplay() {
        val security = VideoSecurity(bytes("key"))
        val sealed = bytes("sealed")
        assertArrayEquals(bytes("packet"), security.open(sealed, sealed.size, 1))
        assertNull(security.open(sealed, sealed.size, 1))
    }

    @Test fun rejectsTamperingAndWrongSession() {
        val sealed = bytes("sealed")
        for (index in listOf(6, 12, 24, 32, sealed.lastIndex)) {
            val corrupted = sealed.clone().also { it[index] = (it[index].toInt() xor 1).toByte() }
            assertNull(VideoSecurity(bytes("key")).open(corrupted, corrupted.size, 1))
        }
        val wrongKey = bytes("key").also { it[0] = (it[0].toInt() xor 1).toByte() }
        assertNull(VideoSecurity(wrongKey).open(sealed, sealed.size, 1))
        assertNull(VideoSecurity(bytes("key")).open(sealed, sealed.size - 1, 1))
    }
    private fun packetFor(sequence: Long): ByteArray {
        val packet = bytes("packet")
        val header = packet.copyOfRange(0, 24)
        val seq = ByteBuffer.allocate(8).putLong(sequence).array()
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(bytes("key"), "AES"), GCMParameterSpec(128, header.copyOfRange(8, 12) + seq))
        cipher.updateAAD(header + seq)
        return header + seq + cipher.doFinal(packet.copyOfRange(24, packet.size))
    }

    @Test fun allowsReorderingButRejectsDuplicatesAndOldPackets() {
        val security = VideoSecurity(bytes("key"))
        fun open(n: Long): ByteArray? = packetFor(n).let { security.open(it, it.size, 1) }
        assertNotNull(open(2))
        assertNotNull(open(0))
        assertNotNull(open(1))
        assertNull(open(1))
        assertNotNull(open(4097))
        assertNull(open(0))
    }

}
