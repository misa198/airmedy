package me.misa198.airmedy.interop

import kotlinx.cinterop.ExperimentalForeignApi
import kotlinx.cinterop.addressOf
import kotlinx.cinterop.usePinned
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.serialization.json.JsonObject
import me.misa198.airmedy.mood.MoodRadioTrack
import me.misa198.airmedy.mood.selectMoodRadio
import me.misa198.airmedy.pairing.PairedDesktop
import me.misa198.airmedy.pairing.PairingBindingStore
import me.misa198.airmedy.sync.LibrarySyncManifest
import me.misa198.airmedy.sync.LibrarySyncProtocol
import me.misa198.airmedy.sync.ListeningSyncSnapshot
import me.misa198.airmedy.sync.PlaylistMutation
import me.misa198.airmedy.sync.PlaylistMutationBatch
import me.misa198.airmedy.sync.PlaylistMutationBatchResult
import me.misa198.airmedy.sync.PlaylistMutationResult
import platform.Foundation.NSData
import platform.Foundation.create
import platform.posix.memcpy

/** Exposes a typed List to Swift, since Kotlin Iterable is exported as Any. */
object IosMoodRadio {
    fun selectTrackIds(seedId: String, tracks: List<MoodRadioTrack>, excludedIds: Set<String>): List<String> =
        selectMoodRadio(seedId, tracks, excludedIds).map(MoodRadioTrack::id)
}

/** Copies bytes across the Swift boundary without per-element bridging. */
@OptIn(ExperimentalForeignApi::class, kotlinx.cinterop.BetaInteropApi::class)
object IosBytes {
    fun toByteArray(data: NSData): ByteArray {
        val size = data.length.toInt()
        if (size == 0) return ByteArray(0)
        return ByteArray(size).apply { usePinned { memcpy(it.addressOf(0), data.bytes, data.length) } }
    }

    fun toData(bytes: ByteArray): NSData {
        if (bytes.isEmpty()) return NSData()
        return bytes.usePinned { NSData.create(bytes = it.addressOf(0), length = bytes.size.toULong()) }
    }
}

/** Synchronous persistence the iOS app implements; it holds no business rules. */
interface PairingBindingPersistence {
    fun load(): PairedDesktop?
    fun save(desktop: PairedDesktop)
    fun clear()
}

/**
 * Exposes iOS binding persistence through the shared, Flow-based [PairingBindingStore] port so
 * Swift does not have to construct Kotlin flows.
 */
class ObservablePairingBindingStore(private val persistence: PairingBindingPersistence) : PairingBindingStore {
    private val state = MutableStateFlow(persistence.load())
    override val pairedDesktop: Flow<PairedDesktop?> = state

    /** The binding as last saved, read synchronously by Swift. */
    val currentDesktop: PairedDesktop? get() = state.value

    override suspend fun current(): PairedDesktop? = state.value

    override suspend fun save(desktop: PairedDesktop) {
        persistence.save(desktop)
        state.value = desktop
    }

    override suspend fun clear() {
        persistence.clear()
        state.value = null
    }
}

/**
 * JSON views of shared sync models for iOS adapters. Kotlin maps bridge to Swift dictionaries and
 * lose their JSON form, so the store and HTTP adapters exchange encoded text instead. Decoding
 * returns null instead of throwing, because an uncaught Kotlin exception is fatal across the
 * Objective-C boundary.
 */
object SyncWireJson {
    private val json = LibrarySyncProtocol.json

    fun manifestTracks(manifest: LibrarySyncManifest): List<String> = manifest.tracks.orEmpty().map(JsonObject::toString)
    fun manifestPlaylists(manifest: LibrarySyncManifest): List<String> = manifest.playlists.orEmpty().map(JsonObject::toString)
    fun manifestLyrics(manifest: LibrarySyncManifest): Map<String, String> = manifest.lyrics.mapValues { it.value.toString() }
    fun manifestAnalysis(manifest: LibrarySyncManifest): Map<String, String> = manifest.analysis.mapValues { it.value.toString() }
    fun encodeManifest(manifest: LibrarySyncManifest): String = json.encodeToString(LibrarySyncManifest.serializer(), manifest)

    fun encodeMutationBatch(reconciliationId: String, mutations: List<PlaylistMutation>): String =
        json.encodeToString(PlaylistMutationBatch.serializer(), PlaylistMutationBatch(reconciliationId = reconciliationId, mutations = mutations))

    fun decodeMutationResults(body: String): List<PlaylistMutationResult>? =
        runCatching { json.decodeFromString(PlaylistMutationBatchResult.serializer(), body).results }.getOrNull()

    fun encodeListeningSnapshot(snapshot: ListeningSyncSnapshot): String =
        json.encodeToString(ListeningSyncSnapshot.serializer(), snapshot)

    fun decodeListeningSnapshot(body: String): ListeningSyncSnapshot? =
        runCatching { json.decodeFromString(ListeningSyncSnapshot.serializer(), body) }.getOrNull()
}
