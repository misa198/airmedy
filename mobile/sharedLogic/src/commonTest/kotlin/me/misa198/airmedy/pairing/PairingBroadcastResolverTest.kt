package me.misa198.airmedy.pairing

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class PairingBroadcastResolverTest {
    private val token = "sVZFeF7W7y4HnuxJO_bLbA"
    private val valid = mapOf("v" to "2", "ip" to "192.168.1.20", "port" to "1883", "id" to token)

    @Test
    fun resolvesOnlyAMatchingTrustedDesktopRecord() {
        assertEquals(
            PairingEndpoint("192.168.1.20", 1883),
            PairingBroadcastResolver.resolve(PairingBroadcastRecord(1883, valid), token),
        )
    }

    @Test
    fun rejectsMalformedUnknownAndMismatchedRecords() {
        listOf(
            PairingBroadcastRecord(1884, valid),
            PairingBroadcastRecord(1883, valid + ("id" to "AAAAAAAAAAAAAAAAAAAAAA")),
            PairingBroadcastRecord(1883, valid + ("v" to "1")),
            PairingBroadcastRecord(1883, valid - "v"),
            PairingBroadcastRecord(1883, valid - "id"),
            PairingBroadcastRecord(1883, valid + ("ip" to "not-an-ip")),
            PairingBroadcastRecord(1883, valid + ("port" to "mqtt")),
            PairingBroadcastRecord(1883, valid - "ip"),
            // v1 records named the desktop UUID; they are no longer accepted.
            PairingBroadcastRecord(1883, mapOf("ip" to "192.168.1.20", "port" to "1883",
                "device_id" to "01234567-89ab-cdef-0123-456789abcdef")),
        ).forEach { record ->
            assertNull(PairingBroadcastResolver.resolve(record, token))
        }
        assertNull(PairingBroadcastResolver.resolve(PairingBroadcastRecord(1883, valid + ("id" to "")), ""))
    }

    @Test
    fun derivesTokenFromContextAndPublicKeyPrefix() {
        val publicKey = ByteArray(32) { (it + 1).toByte() }
        var hashed: ByteArray? = null
        val derived = PairingDiscoveryToken.derive(publicKey) { input ->
            hashed = input
            ByteArray(32) { it.toByte() }
        }
        assertEquals("airmedy-discovery-v1".encodeToByteArray().toList() + publicKey.toList(), hashed?.toList())
        // The first 16 digest bytes, unpadded base64url.
        assertEquals("AAECAwQFBgcICQoLDA0ODw", derived)
    }
}
