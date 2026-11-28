package me.misa198.airmedy.pairing

import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.StateFlow
import me.misa198.airmedy.pairing.PairingEndpoint
import me.misa198.airmedy.pairing.PairedDesktop
import me.misa198.airmedy.sync.SyncIncompatibility

interface SyncSession {
    val isConnected: StateFlow<Boolean>
    /** Set when the desktop refused the latest session as incompatible; the pairing is kept. */
    val incompatibility: StateFlow<SyncIncompatibility?>
    val connectedEndpoint: StateFlow<PairingEndpoint?>
    val syncRequests: Flow<String>
    /** Playlist reconciliation is deliberately separate from asset-download requests. */
    val playlistReconciliationRequests: Flow<String>
    /** Signed `library.sync.aborted` notices: the desktop stopped preparing a plan. */
    val syncAborts: Flow<String>

    /** Reconnects only while [reconnect] remains enabled for this in-memory route. */
    fun connect(desktop: PairedDesktop, endpoint: PairingEndpoint, mobileId: String, reconnect: Boolean)
    fun stopReconnecting()
    suspend fun publish(topic: String, payload: String)
    fun disconnect()
}
