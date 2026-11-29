package me.misa198.airmedy.sync

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

class SyncCompatibilityTest {
    @Test
    fun helloDeclaresBuildSyncRangeAndMinimumDesktopBuild() {
        assertEquals(
            "airmedy-sync;build=13;sync=1-1;min_peer_build=0;app=1.3.0;lyrics=extended",
            SyncCompatibility.hello("1.3.0", 13),
        )
        assertEquals(
            "airmedy-sync;build=2;sync=1-1;min_peer_build=0;app=1.0beta;lyrics=extended",
            SyncCompatibility.hello("1.0;be=ta\n", 2),
        )
    }

    @Test
    fun supportedRangeCoversEveryShippedSyncMessageVersion() {
        assertTrue(ProtocolVersion in SyncCompatibility.SupportedSyncProtocols)
        assertTrue(PlaylistSyncVersion in SyncCompatibility.SupportedSyncProtocols)
    }

    @Test
    fun mapsDesktopRefusalCodes() {
        assertEquals(SyncIncompatibility.MobileOutdated, SyncCompatibility.refusal(1))
        assertEquals(SyncIncompatibility.DesktopOutdated, SyncCompatibility.refusal(3))
        assertNull(SyncCompatibility.refusal(5))
    }
}
