package com.parallax.receiver.core.control

import com.parallax.receiver.core.logging.Logger
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.nio.file.Files
import java.nio.file.Paths
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

/** Opt in with PARALLAX_INTEROP_DAEMON pointing to the release host binary. */
class HostInteropTest {
    private val logger = object : Logger {
        override fun debug(tag: String, message: String, metadata: Map<String, Any?>) = Unit
        override fun info(tag: String, message: String, metadata: Map<String, Any?>) = Unit
        override fun warn(tag: String, message: String, metadata: Map<String, Any?>) = Unit
        override fun error(tag: String, message: String, metadata: Map<String, Any?>) = Unit
    }

    @Test fun realHostAndProductionClientAuthenticateAndDecryptTwoStreams() {
        val binary = System.getenv("PARALLAX_INTEROP_DAEMON")
        assumeTrue("Set PARALLAX_INTEROP_DAEMON to run host integration", !binary.isNullOrBlank())
        val cache = Paths.get(System.getenv("PARALLAX_INTEROP_TMP") ?: ".cache/backend-159/tmp").toAbsolutePath()
        Files.createDirectories(cache)
        val temporary = Files.createTempDirectory(cache, "kotlin-host-")
        val xvfb = ProcessBuilder("Xvfb", "-displayfd", "1", "-screen", "0", "640x480x24", "-nolisten", "tcp").redirectError(temporary.resolve("xvfb.log").toFile()).start()
        var daemon: Process? = null
        var session: ControlClient.ControlSession? = null
        var first: DatagramSocket? = null
        var second: DatagramSocket? = null
        try {
            val display = xvfb.inputStream.bufferedReader().readLine().toInt()
            val sockets = adjacentSockets()
            first = sockets.first
            second = sockets.second
            val streamPort = sockets.first.localPort
            val bindPort = adjacentSockets().let { (a, b) -> val p = a.localPort; a.close(); b.close(); p }
            val process = ProcessBuilder(
                binary!!, "--display", ":$display", "--bind", "127.0.0.1:$bindPort",
                "--target", "127.0.0.1:$streamPort", "--control-bind", "127.0.0.1:0",
                "--pairing-token", "integration-test-pin", "--software",
            ).redirectErrorStream(true).directory(temporary.toFile()).apply {
                environment()["DISPLAY"] = ":$display"
                // Unix-domain socket paths have a short platform limit. A relative
                // path keeps the socket inside the test directory without exceeding it.
                environment()["PRLX_SOCKET_PATH"] = "./status.sock"
            }.start()
            val lines = LinkedBlockingQueue<String>()
            daemon = process
            Thread { process.inputStream.bufferedReader().useLines { it.forEach { line -> lines.offer(line) } } }.apply { isDaemon = true }.start()
            var port: Int? = null
            var fingerprint: String? = null
            var statusReady = false
            val startup = mutableListOf<String>()
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(20)
            while ((port == null || fingerprint == null || !statusReady) && System.nanoTime() < deadline) {
                val line = lines.poll(1, TimeUnit.SECONDS) ?: continue
                startup.add(line)
                if (line.contains("Control listener ready on port ")) port = line.substringAfter("Control listener ready on port ").trim().toInt()
                if (line.contains("Host certificate fingerprint: ")) fingerprint = line.substringAfter("Host certificate fingerprint: ").trim()
                if (line.contains("Status socket ready")) statusReady = true
            }
            check(statusReady) { "Host did not finish startup: ${startup.joinToString(" | ")}" }
            val controlPort = requireNotNull(port) { "Host did not start" }
            val pin = requireNotNull(fingerprint) { "Host identity unavailable" }
            val wrong = (if (pin[0] == '0') "1" else "0") + pin.substring(1)
            try {
                ControlClient("integration-test-pin/$wrong", logger).openSession("127.0.0.1", controlPort, streamPort)
                fail("A different fingerprint must fail")
            } catch (_: IllegalStateException) { }
            try {
                ControlClient("wrong-pin/$pin", logger).openSession("127.0.0.1", controlPort, streamPort)
                fail("An incorrect pairing PIN must fail")
            } catch (_: IllegalStateException) { }
            val connected = ControlClient("integration-test-pin/$pin", logger, readTimeoutMillis = 20_000)
                .openSession("127.0.0.1", controlPort, streamPort)
            session = connected
            connected.ping()
            connected.startStream(1)
            // A secondary capture is configured independently and must not take
            // ownership of or interrupt stream 1.
            connected.setStreamConfig(streamId = 2, displayId = ":$display")
            connected.startStream(2)
            fun receive(socket: DatagramSocket, streamId: Long) {
                socket.soTimeout = 20_000
                val buffer = ByteArray(1200)
                repeat(100) {
                    val packet = DatagramPacket(buffer, buffer.size)
                    socket.receive(packet)
                    val tampered = buffer.copyOf(packet.length).also { it[it.lastIndex] = (it.last().toInt() xor 1).toByte() }
                    assertNull(connected.videoSecurity.open(tampered, tampered.size, streamId))
                    if (connected.videoSecurity.open(buffer, packet.length, streamId) != null) {
                        assertNull(connected.videoSecurity.open(buffer, packet.length, streamId))
                        return
                    }
                }
                fail("No authenticated video received for stream $streamId")
            }
            receive(sockets.first, 1)
            receive(sockets.second, 2)
            connected.stopStream(2)
            val afterStop = connected.listStreams()
            assertTrue(afterStop.first { it.streamId == 1 }.running)
            assertFalse(afterStop.first { it.streamId == 2 }.running)
            receive(sockets.first, 1)
        } finally {
            session?.close()
            first?.close()
            second?.close()
            daemon?.destroyForcibly()
            xvfb.destroyForcibly()
            Files.deleteIfExists(temporary.resolve("status.sock"))
            Files.deleteIfExists(temporary.resolve("xvfb.log"))
            Files.deleteIfExists(temporary)
        }
    }

    private fun adjacentSockets(): Pair<DatagramSocket, DatagramSocket> {
        repeat(100) {
            val first = DatagramSocket(InetSocketAddress(InetAddress.getByName("127.0.0.1"), 0))
            if (first.localPort == 65535) { first.close(); return@repeat }
            try {
                return first to DatagramSocket(InetSocketAddress(InetAddress.getByName("127.0.0.1"), first.localPort + 1))
            } catch (_: Exception) { first.close() }
        }
        error("Cannot reserve adjacent UDP ports")
    }
}
