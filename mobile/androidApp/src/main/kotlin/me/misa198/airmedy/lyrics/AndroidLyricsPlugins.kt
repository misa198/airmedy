package me.misa198.airmedy.lyrics

import android.content.Context
import android.net.Uri
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import java.io.ByteArrayInputStream
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.Path
import java.nio.file.StandardCopyOption.ATOMIC_MOVE
import java.nio.file.attribute.BasicFileAttributes
import java.util.UUID
import java.util.zip.ZipInputStream
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withContext
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

internal fun createLyricsPluginService(context: Context): LyricsPluginService {
    val root = context.filesDir.toPath().resolve("plugins").resolve("lyrics")
    return LyricsPluginService(
        AndroidLyricsPluginStore(root, { path -> context.assets.open("lyrics-plugins/$path") }, LuaPluginRuntime()),
        AndroidLyricsPluginSettings(context),
    )
}

internal suspend fun readLyricsPluginArchive(context: Context, uri: Uri): ByteArray = withContext(Dispatchers.IO) {
    requireNotNull(context.contentResolver.openInputStream(uri)) { "Cannot open plugin ZIP" }
        .use { it.readBounded(MaxArchiveBytes) }
}

private val PluginJson = Json { ignoreUnknownKeys = true }
private val PluginSettingsKey = stringPreferencesKey("lyrics_plugin_preferences")

private class AndroidLyricsPluginSettings(private val context: Context) : LyricsPluginSettings {
    override suspend fun read(): LyricsPluginPreferences {
        val saved = context.lyricsDataStore.data.first()
        return readPluginPreferences(saved[PluginSettingsKey], saved[LegacyLrclibKey])
    }

    override suspend fun save(preferences: LyricsPluginPreferences) {
        preferences.validate()
        context.lyricsDataStore.edit { it[PluginSettingsKey] = PluginJson.encodeToString(preferences) }
    }
}

internal fun readPluginPreferences(json: String?, legacyLrclib: Boolean?): LyricsPluginPreferences =
    (json?.let { PluginJson.decodeFromString<LyricsPluginPreferences>(it) }
        ?: LyricsPluginPreferences().let { defaults ->
            defaults.copy(providers = defaults.providers.map {
                if (it.id == "lrclib" && legacyLrclib == false) it.copy(enabled = false) else it
            })
        }).completeFormats().also { it.validate() }

private val InstallationIdLock = Any()

private const val ManifestName = "plugin.json"
private const val ScriptName = "main.lua"
internal const val MaxLyricBytes = 1 shl 20
private const val MaxArchiveBytes = 2 shl 20
private val FileLimits = mapOf(ManifestName to (16 shl 10), ScriptName to MaxLyricBytes)

@Serializable
internal data class LyricsPluginManifest(
    @SerialName("api_version") val apiVersion: Int,
    val type: String,
    val id: String,
    val name: String,
    val entry: String,
    @SerialName("allowed_hosts") val allowedHosts: List<String>,
    val formats: List<LyricsFormat>,
) {
    companion object {
        fun read(bytes: ByteArray, directoryId: String? = null): LyricsPluginManifest {
            require(bytes.size <= FileLimits.getValue(ManifestName)) { "Plugin manifest too large" }
            val manifest = PluginJson.decodeFromString<LyricsPluginManifest>(bytes.decodeToString(throwOnInvalidSequence = true))
            require(manifest.apiVersion == 1 && manifest.type == "lyrics_provider" && manifest.entry == ScriptName &&
                validLyricsPluginId(manifest.id) && (directoryId == null || manifest.id == directoryId) &&
                manifest.name.isNotEmpty() && manifest.allowedHosts.isNotEmpty() && manifest.formats.isNotEmpty() &&
                manifest.formats.distinct().size == manifest.formats.size
            ) { "Unsupported or invalid lyrics plugin manifest" }
            require(manifest.allowedHosts.all { host ->
                host.isNotEmpty() && host.lowercase() == host && host.none { it in "/:@" || it.isWhitespace() }
            }) { "Invalid allowed host" }
            return manifest
        }
    }
}

internal interface LyricsPluginRuntime {
    suspend fun validate(manifest: LyricsPluginManifest, script: ByteArray)
    suspend fun lookup(
        manifest: LyricsPluginManifest,
        script: ByteArray,
        installationId: String,
        query: LyricsPluginQuery,
        fetch: Boolean,
    ): List<RawPluginLyric>
}

internal class AndroidLyricsPluginStore(
    private val root: Path,
    private val openAsset: (String) -> InputStream,
    private val runtime: LyricsPluginRuntime,
) : LyricsPluginStore {
    override suspend fun inspect(id: String): LyricsPluginInspection = withContext(Dispatchers.IO) {
        val bundled = id in LyricsPluginPreferences.bundledIds
        val info = LyricsPluginInfo(id, id, bundled, LyricsPluginStatus.Invalid)
        try {
            require(validLyricsPluginId(id)) { "Invalid plugin ID" }
            val files = if (bundled) {
                FileLimits.mapValues { (name, limit) -> openAsset("$id/$name").use { it.readBounded(limit) } }
            } else {
                val directory = root.resolve(id)
                val paths = listOf(root, directory, directory.resolve(ManifestName), directory.resolve(ScriptName))
                paths.forEachIndexed { index, path ->
                    val metadata = Files.readAttributes(path, BasicFileAttributes::class.java, NOFOLLOW_LINKS)
                    require(if (index < 2) metadata.isDirectory else metadata.isRegularFile) {
                        "Expected regular plugin files and directories"
                    }
                }
                FileLimits.mapValues { (name, limit) ->
                    Files.newInputStream(directory.resolve(name), NOFOLLOW_LINKS).use { it.readBounded(limit) }
                }
            }

            val manifest = LyricsPluginManifest.read(files.getValue(ManifestName), id)
            val script = files.getValue(ScriptName)
            runtime.validate(manifest, script)
            val installation = installationId()
            LyricsPluginInspection(
                info.copy(name = manifest.name, status = LyricsPluginStatus.Ready, formats = manifest.formats),
            ) { query, fetch -> runtime.lookup(manifest, script, installation, query, fetch) }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: java.nio.file.NoSuchFileException) {
            LyricsPluginInspection(info.copy(status = LyricsPluginStatus.Missing, error = "Plugin files are missing"))
        } catch (failure: Exception) {
            LyricsPluginInspection(info.copy(error = failure.message ?: "Invalid plugin"))
        }
    }

    override suspend fun install(archive: ByteArray): String = withContext(Dispatchers.IO) {
        val files = readPluginArchive(archive)
        val manifest = LyricsPluginManifest.read(files.getValue(ManifestName))
        val id = manifest.id
        requireCustomId(id)
        val destination = root.resolve(id)
        ensureRoot()
        require(Files.notExists(destination, NOFOLLOW_LINKS)) { "Plugin already installed" }
        val staging = Files.createTempDirectory(root, ".install-")
        try {
            files.forEach { (name, bytes) ->
                val path = staging.resolve(name)
                check(path.normalize().startsWith(staging)) { "Plugin file escapes its folder" }
                Files.createDirectories(path.parent)
                Files.write(path, bytes, java.nio.file.StandardOpenOption.CREATE_NEW)
            }
            runtime.validate(manifest, files.getValue(ScriptName))
            Files.move(staging, destination, ATOMIC_MOVE)
        } finally {
            deleteTree(staging)
        }
        id
    }

    override suspend fun remove(id: String) = withContext(Dispatchers.IO) {
        requireCustomId(id)
        require(!Files.isSymbolicLink(root)) { "Plugin root cannot be a symlink" }
        deleteTree(root.resolve(id))
    }

    private fun ensureRoot() {
        Files.createDirectories(root)
        require(Files.isDirectory(root, NOFOLLOW_LINKS)) { "Invalid plugin root" }
    }

    private fun installationId(): String = synchronized(InstallationIdLock) {
        ensureRoot()
        val path = root.resolve(".installation-id")
        if (Files.notExists(path, NOFOLLOW_LINKS)) {
            val temporary = Files.createTempFile(root, ".installation-id-", null)
            try {
                Files.write(temporary, UUID.randomUUID().toString().encodeToByteArray())
                Files.move(temporary, path, ATOMIC_MOVE)
            } finally {
                Files.deleteIfExists(temporary)
            }
        }
        val id = Files.newInputStream(path, NOFOLLOW_LINKS).use { it.readBounded(36).decodeToString() }
        require(UUID.fromString(id).toString().equals(id, ignoreCase = true)) { "Invalid installation ID" }
        id
    }

    private fun requireCustomId(id: String) {
        require(validLyricsPluginId(id) && id !in LyricsPluginPreferences.bundledIds) { "Invalid or reserved plugin ID" }
    }

    private fun deleteTree(path: Path) {
        if (Files.isDirectory(path, NOFOLLOW_LINKS)) {
            Files.newDirectoryStream(path).use { children -> children.forEach(::deleteTree) }
        }
        Files.deleteIfExists(path)
    }
}

internal fun InputStream.readBounded(limit: Int): ByteArray {
    val output = java.io.ByteArrayOutputStream()
    val buffer = ByteArray(8192)
    while (true) {
        val count = read(buffer, 0, minOf(buffer.size, limit + 1 - output.size()))
        if (count < 0) return output.toByteArray()
        output.write(buffer, 0, count)
        require(output.size() <= limit) { "Input exceeds $limit bytes" }
    }
}

private const val MaxArchiveEntries = 256
private const val MaxArchiveTotalBytes = 8 shl 20

/**
 * Files under the plugin root, keyed by relative path. The root is the archive root when it holds
 * `plugin.json` and `main.lua`, else the single top-level folder that does (archivers often wrap
 * content in one folder). Files outside that root and macOS metadata are ignored.
 */
internal fun readPluginArchive(archive: ByteArray): Map<String, ByteArray> {
    require(archive.size in 22..MaxArchiveBytes) { "Invalid plugin ZIP size" }
    // ZipInputStream checks local entries and CRC. Check central Unix file types separately.
    val directory = ByteBuffer.wrap(archive).order(ByteOrder.LITTLE_ENDIAN)
    fun short(offset: Int) = directory.getShort(offset).toInt() and 0xffff
    val end = (archive.size - 22 downTo maxOf(0, archive.size - 22 - 0xffff)).firstOrNull {
        directory.getInt(it) == 0x06054b50 && it + 22 + short(it + 20) == archive.size
    } ?: throw LyricsPluginException("Invalid plugin ZIP directory")
    val count = short(end + 10)
    require(short(end + 4) == 0 && short(end + 6) == 0 && short(end + 8) == count && count in 1..MaxArchiveEntries) {
        "Unsupported plugin ZIP directory"
    }
    var offset = directory.getInt(end + 16)
    require(offset in 0..end && directory.getInt(end + 12) == end - offset) { "Invalid ZIP directory size" }
    data class Entry(val size: Int, val crc: Long, val method: Int)
    val entries = mutableMapOf<String, Entry>()
    val folded = mutableSetOf<String>()
    var total = 0L
    repeat(count) {
        require(offset <= end - 46 && directory.getInt(offset) == 0x02014b50) { "Invalid ZIP entry" }
        val nameLength = short(offset + 28)
        val next = offset + 46 + nameLength + short(offset + 30) + short(offset + 32)
        require(next <= end) { "Truncated ZIP entry" }
        val name = archive.decodeToString(offset + 46, offset + 46 + nameLength, throwOnInvalidSequence = true)
        val folder = name.endsWith("/")
        if (!safeArchivePath(name.removeSuffix("/"))) throw LyricsPluginException("Unexpected ZIP path")
        val attributes = directory.getInt(offset + 38)
        val mode = if (short(offset + 4) ushr 8 == 3) attributes ushr 16 and 0xf000 else 0
        val size = directory.getInt(offset + 24)
        if (folder) {
            require(size == 0 && (mode == 0 || mode == 0x4000)) { "Invalid ZIP folder entry" }
        } else {
            val method = short(offset + 10)
            val local = directory.getInt(offset + 42)
            val crc = directory.getInt(offset + 16).toLong() and 0xffffffffL
            total += size
            require((mode == 0 || mode == 0x8000) && attributes and 0x10 == 0 &&
                short(offset + 8) and 1 == 0 && short(offset + 34) == 0 &&
                method in listOf(0, 8) && directory.getInt(offset + 20) in 0..archive.size &&
                local in 0..end - 30 && directory.getInt(local) == 0x04034b50 &&
                size in 0..MaxLyricBytes && total <= MaxArchiveTotalBytes &&
                folded.add(name.lowercase()) && entries.put(name, Entry(size, crc, method)) == null
            ) { "Invalid, duplicate or oversized ZIP entry" }
        }
        offset = next
    }
    require(offset == end) { "Invalid ZIP directory" }
    val files = mutableMapOf<String, ByteArray>()
    ZipInputStream(ByteArrayInputStream(archive)).use { zip ->
        while (true) {
            val entry = zip.nextEntry ?: break
            if (entry.isDirectory) continue
            val metadata = entries[entry.name] ?: throw LyricsPluginException("Unexpected ZIP path")
            require(entry.name !in files) { "Duplicate ZIP entry" }
            val data = zip.readBounded(metadata.size)
            require(data.size == metadata.size && entry.crc == metadata.crc && entry.method == metadata.method) {
                "ZIP entry disagrees with its directory"
            }
            files[entry.name] = data
        }
    }
    require(files.keys == entries.keys) { "ZIP entries disagree with its directory" }
    files.keys.removeAll { it.startsWith("__MACOSX/") || it == ".DS_Store" || it.endsWith("/.DS_Store") }
    val prefix = if (files.keys.containsAll(FileLimits.keys)) "" else {
        val folders = files.keys.mapNotNull { name -> name.split('/').takeIf { it.size == 2 }?.first() }.toSet()
            .filter { folder -> FileLimits.keys.all { "$folder/$it" in files } }
        if (folders.size != 1) {
            throw LyricsPluginException("ZIP must contain plugin.json and main.lua at its root or in one top-level folder")
        }
        folders.single() + "/"
    }
    val plugin = files.filterKeys { it.startsWith(prefix) }.mapKeys { it.key.removePrefix(prefix) }
    FileLimits.forEach { (name, limit) -> require(plugin.getValue(name).size <= limit) { "Oversized plugin file $name" } }
    // A path used as both a file and a folder cannot be published.
    plugin.keys.forEach { name ->
        generateSequence(name.substringBeforeLast('/', "")) { parent -> parent.substringBeforeLast('/', "").takeIf(String::isNotEmpty) }
            .filter(String::isNotEmpty)
            .forEach { parent -> if (parent in plugin) throw LyricsPluginException("ZIP path is both a file and a folder") }
    }
    return plugin
}

/** Relative, normalized paths only: no absolute paths, backslashes, empty, `.` or `..` parts. */
private fun safeArchivePath(name: String): Boolean =
    name.isNotEmpty() && !name.startsWith("/") && '\\' !in name && '\u0000' !in name &&
        name.split('/').all { it.isNotEmpty() && it != "." && it != ".." }
