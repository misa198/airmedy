package me.misa198.airmedy.sync

/** Which side must update before a paired desktop and this phone can sync again. */
enum class SyncIncompatibility { MobileOutdated, DesktopOutdated }

/**
 * Per-session compatibility with the paired desktop. Pairing is trust only: an incompatible
 * session is refused, but the binding is kept, so updating the outdated side restores sync
 * without pairing again.
 */
object SyncCompatibility {
    /** Library and playlist sync message versions this build can speak. */
    val SupportedSyncProtocols: IntRange = ProtocolVersion..ProtocolVersion

    /** Raise to refuse sync with a broken desktop release; the pairing is kept. */
    const val MinimumDesktopBuild = 0

    private const val MaxAppVersion = 32

    /**
     * MQTT 3.1.1 CONNECT user name for the sync session, e.g.
     * `airmedy-sync;build=13;sync=1-1;min_peer_build=0;app=1.3.0;lyrics=extended`. The desktop ignores unknown keys.
     */
    fun hello(appVersion: String, build: Int): String {
        val app = appVersion.filter { it != ';' && it != '=' && it != '\r' && it != '\n' && it != '\u0000' }.take(MaxAppVersion)
        return "airmedy-sync;build=$build;sync=${SupportedSyncProtocols.first}-${SupportedSyncProtocols.last}" +
            ";min_peer_build=$MinimumDesktopBuild;app=$app;lyrics=extended"
    }

    /** Maps the CONNACK return codes the desktop broker uses to refuse an incompatible session. */
    fun refusal(connAckReturnCode: Int): SyncIncompatibility? = when (connAckReturnCode) {
        1 -> SyncIncompatibility.MobileOutdated
        3 -> SyncIncompatibility.DesktopOutdated
        else -> null
    }
}
