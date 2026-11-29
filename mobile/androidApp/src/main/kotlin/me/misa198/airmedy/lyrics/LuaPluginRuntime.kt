package me.misa198.airmedy.lyrics

import java.util.Base64
import java.util.concurrent.FutureTask
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

internal class LuaPluginRuntime(
    private val http: PluginHttp = OkHttpPluginHttp,
) : LyricsPluginRuntime {
    private val lookups = pluginWorkers(3)
    private val validation = pluginWorkers(1)

    override suspend fun validate(manifest: LyricsPluginManifest, script: ByteArray) {
        execute(manifest, script, "00000000-0000-4000-8000-000000000000", null, 0, 1_000)
    }

    override suspend fun lookup(
        manifest: LyricsPluginManifest,
        script: ByteArray,
        installationId: String,
        query: LyricsPluginQuery,
        fetch: Boolean,
    ): List<RawPluginLyric> {
        val fields = if (fetch) listOf(query.title, query.artist, query.isrc, query.album)
            else listOf(query.title, query.artist, query.isrc)
        val input = fields.map(String::encodeToByteArray).toTypedArray()
        require(input.sumOf { it.size } <= 8192) { "Lyrics plugin input too large" }
        val results = execute(manifest, script, installationId, input, query.durationSeconds, 12_000)
            .map { row ->
                val format = LyricsFormat.valueOf(row[2].decodeToString())
                require(format in manifest.formats) { "Undeclared lyric format" }
                val content = row[3].decodeToString()
                require(content.isNotBlank()) { "Empty lyric content" }
                RawPluginLyric(
                    format, manifest.id, row[0].decodeToString(), row[1].decodeToString(),
                    row[6].decodeToString().toInt(), content, row[4].decodeToString(), row[5].decodeToString(),
                )
            }
        require(!fetch || results.distinctBy { it.format }.size == results.size) { "Duplicate lyric format" }
        return withContext(Dispatchers.Default) {
            results.filter { lyric ->
                ensureActive()
                PrepareLyrics.matchesFormat(lyric.content, lyric.format)
            }
        }
    }

    private suspend fun execute(
        manifest: LyricsPluginManifest,
        script: ByteArray,
        installationId: String,
        input: Array<ByteArray>?,
        durationSeconds: Int,
        timeoutMillis: Long,
    ): Array<Array<ByteArray>> {
        require(script.size <= MaxLyricBytes) { "Plugin script too large" }
        // Inspecting plugins must still work while all lookup threads are waiting for HTTP.
        val workers = if (input == null) validation else lookups
        val control = PluginCallControl(timeoutMillis)
        return withTimeoutOrNull(timeoutMillis) {
            suspendCancellableCoroutine { continuation ->
                val future = FutureTask<Unit> {
                    try {
                        val result = LuaPluginNative.run(
                            LuaPluginHost(manifest.allowedHosts.toSet(), http, control),
                            script, installationId.encodeToByteArray(), input, durationSeconds,
                        )
                        if (control.shouldStop()) throw LyricsPluginException("Plugin timed out")
                        continuation.resumeWith(Result.success(result))
                    } catch (failure: Exception) {
                        continuation.resumeWithException(failure)
                    } catch (failure: LinkageError) {
                        continuation.resumeWithException(LyricsPluginException("Lua runtime unavailable", failure))
                    }
                }
                continuation.invokeOnCancellation {
                    control.cancel()
                    future.cancel(false)
                    workers.remove(future)
                }
                if (continuation.isActive) workers.execute(future)
            }
        } ?: throw LyricsPluginException("Plugin timed out")
    }
}

private fun pluginWorkers(count: Int) =
    ThreadPoolExecutor(count, count, 30, TimeUnit.SECONDS, LinkedBlockingQueue()) { work ->
        Thread(null, work, "lyrics-plugin", 8L shl 20).apply { isDaemon = true }
    }.apply { allowCoreThreadTimeOut(true) }

internal object LuaPluginNative {
    init {
        val hostLibrary = System.getProperty("airmedy.lyrics.hostLibrary")
        if (hostLibrary == null) System.loadLibrary("airmedy_lyrics") else System.load(hostLibrary)
    }

    external fun run(
        host: LuaPluginHost,
        script: ByteArray,
        installationId: ByteArray,
        input: Array<ByteArray>?,
        durationSeconds: Int,
    ): Array<Array<ByteArray>>
}

internal class LuaPluginHost(
    private val allowedHosts: Set<String>,
    private val http: PluginHttp,
    private val control: PluginCallControl,
) {
    fun shouldStop(): Boolean = control.shouldStop()

    // JNI consumes a status byte followed by raw response bytes or a UTF-8 error.
    fun transform(kind: Int, input: ByteArray): ByteArray = encodeHostResponse {
        when (kind) {
            1 -> pluginQueryEscape(input).encodeToByteArray()
            2 -> {
                val encoded = input.decodeToString().replace("\r", "").replace("\n", "")
                require(encoded.length % 4 == 0) { "Invalid Base64" }
                Base64.getDecoder().decode(encoded)
            }
            3 -> pluginHtmlUnescape(input.decodeToString()).encodeToByteArray()
            4 -> normalizeLyricsText(input.decodeToString()).encodeToByteArray()
            5 -> normalizeLyricsText(removeFeaturedLyricsTitle(input.decodeToString())).encodeToByteArray()
            else -> throw LyricsPluginException("Unknown plugin host function")
        }
    }

    fun request(verb: ByteArray, url: ByteArray, body: ByteArray?, pairs: Array<ByteArray>): ByteArray = encodeHostResponse {
        val method = PluginHttpMethod.valueOf(verb.decodeToString())
        require(method != PluginHttpMethod.GET || body == null) { "GET cannot have a request body" }
        require(body == null || body.size <= MaxLyricBytes) { "HTTP request body too large" }
        val headers = linkedMapOf("User-Agent" to "Airmedy/1.0")
        for (index in pairs.indices step 2) {
            val name = when (pairs[index].decodeToString().lowercase()) {
                "user-agent" -> "User-Agent"
                "x-client-id" -> "X-Client-ID"
                "content-type" -> "Content-Type"
                else -> throw LyricsPluginException("Invalid plugin HTTP header")
            }
            val raw = pairs[index + 1]
            require(raw.size in 1..1024 && raw.none { it in 0..8 || it in 10..31 || it == 127.toByte() }) {
                "Invalid plugin HTTP header"
            }
            headers[name] = raw.decodeToString()
        }
        if (body != null) headers.putIfAbsent("Content-Type", "application/octet-stream")
        val uri = checkPluginUri(url.decodeToString(), allowedHosts)
        val response = http.request(method, uri, body, headers, allowedHosts, control)
        require(response.body.size <= MaxLyricBytes && response.status in 100..599) { "Invalid plugin HTTP response" }
        byteArrayOf((response.status ushr 8).toByte(), response.status.toByte()) + response.body
    }

    fun score(
        title: ByteArray, artist: ByteArray, duration: Double,
        wantedTitle: ByteArray, wantedArtist: ByteArray, wantedDuration: Long,
    ): Double {
        if (!duration.isFinite() || listOf(title, artist, wantedTitle, wantedArtist).any { it.size > 512 }) return -1.0
        return lyricsCandidateScore(
            LyricsCandidate(title.decodeToString(), artist.decodeToString(), duration),
            wantedTitle.decodeToString(), wantedArtist.decodeToString(),
            wantedDuration.coerceIn(Int.MIN_VALUE.toLong(), Int.MAX_VALUE.toLong()).toInt(),
        )
    }

    private inline fun encodeHostResponse(action: () -> ByteArray): ByteArray = try {
        byteArrayOf(1) + action()
    } catch (failure: Exception) {
        byteArrayOf(0) + (failure.message ?: "Plugin host call failed").encodeToByteArray()
    }
}

private fun pluginQueryEscape(input: ByteArray): String = buildString {
    val hex = "0123456789ABCDEF"
    for (byte in input) {
        val value = byte.toInt() and 0xff
        val char = value.toChar()
        when (char) {
            in 'a'..'z', in 'A'..'Z', in '0'..'9', '-', '_', '.', '~' -> append(char)
            ' ' -> append('+')
            else -> append('%').append(hex[value ushr 4]).append(hex[value and 15])
        }
    }
}

private val PluginHtmlReference = Regex("&(#(?:[xX][0-9a-fA-F]+|[0-9]+)|[a-zA-Z][a-zA-Z0-9]*);")
private val PluginHtmlNames = mapOf(
    "amp" to "&", "apos" to "'", "lt" to "<", "gt" to ">", "quot" to "\"", "nbsp" to " ",
    "ndash" to "–", "mdash" to "—", "lsquo" to "‘", "rsquo" to "’", "ldquo" to "“", "rdquo" to "”",
    "hellip" to "…", "middot" to "·", "copy" to "©", "reg" to "®", "trade" to "™", "laquo" to "«", "raquo" to "»",
)
internal fun pluginHtmlUnescape(input: String): String = PluginHtmlReference.replace(input) { match ->
    val name = match.groupValues[1]
    if (name.startsWith('#')) {
        val hex = name.getOrNull(1)?.lowercaseChar() == 'x'
        val scalar = name.drop(if (hex) 2 else 1).toIntOrNull(if (hex) 16 else 10)
        if (scalar == null || scalar !in 1..0x10ffff || scalar in 0xd800..0xdfff) "�"
        else String(Character.toChars(scalar))
    } else {
        PluginHtmlNames[name] ?: match.value
    }
}
