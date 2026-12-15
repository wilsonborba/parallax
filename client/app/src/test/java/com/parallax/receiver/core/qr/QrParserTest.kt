package com.parallax.receiver.core.qr

import org.junit.Assert.*
import org.junit.Test

class QrParserTest {
    @Test fun acceptsOnlyFingerprintBearingPairingCodes() {
        val fingerprint = "01".repeat(32)
        val endpoint = QrParser.parse("prlx://192.0.2.1:7000?pin=123456&fingerprint=$fingerprint&streamPort=5000")
        assertEquals("123456/$fingerprint", endpoint?.accessPin)
        assertEquals(5000, endpoint?.streamPort)
        assertNull(QrParser.parse("prlx://192.0.2.1:7000?pin=123456"))
        assertNull(QrParser.parse("prlx://192.0.2.1:7000?pin=123456&fingerprint=abcd"))
    }
}
