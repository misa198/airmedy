package me.misa198.airmedy.lyrics

import com.sun.net.httpserver.HttpServer
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.net.InetSocketAddress
import java.net.URI
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.file.Files
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.atomic.AtomicInteger
import java.util.zip.CRC32
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeNotNull
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class AndroidLyricsPluginsTest {
    @get:Rule val temporary = TemporaryFolder()

    @Test
    fun installsValidArchiveAndRejectsDuplicatesAndBundledIds() = runBlocking {
        val root = temporary.root.toPath().resolve("plugins")
        val store = AndroidLyricsPluginStore(root, { throw IOException("No assets") }, metadataOnly)
        assertEquals("custom", store.install(zip()))
        val info = store.inspect("custom").info
        assertEquals(LyricsPluginStatus.Ready, info.status)
        assertEquals("2.3.4-beta.1", info.version)
        assertEquals("https://example.com/project", info.homepage)
        assertThrows(IllegalArgumentException::class.java) { runBlocking { store.install(zip()) } }
        assertThrows(IllegalArgumentException::class.java) { runBlocking { store.install(zip(manifest("lrclib"))) } }
        assertThrows(IllegalArgumentException::class.java) { runBlocking { store.remove("lrclib") } }

        Files.delete(root.resolve("custom/main.lua"))
        assertEquals(LyricsPluginStatus.Missing, store.inspect("custom").info.status)
        Files.createSymbolicLink(root.resolve("custom/main.lua"), root.resolve("custom/plugin.json"))
        assertEquals(LyricsPluginStatus.Invalid, store.inspect("custom").info.status)
        store.remove("custom")
        assertFalse(Files.exists(root.resolve("custom")))
    }

    @Test
    fun homepageAcceptsOnlyWebUrlsWithoutCredentials() {
        assertEquals("https://example.com/path", validPluginHomepage("https://example.com/path"))
        assertEquals("http://example.com", validPluginHomepage("http://example.com"))
        for (value in listOf("", "file:///tmp/file", "https://", "https://user@example.com", "https://bad host")) {
            assertEquals(null, validPluginHomepage(value))
        }
        assertEquals(null, validPluginHomepage(null))
    }

    @Test
    fun refusesBadPathsSymlinksTruncatedArchivesAndOversizedEntries() {
        assertThrows(LyricsPluginException::class.java) { readPluginArchive(zip(scriptName = "../main.lua")) }
        assertThrows(LyricsPluginException::class.java) { readPluginArchive(zip().dropLast(5).toByteArray()) }
        assertThrows(IllegalArgumentException::class.java) { readPluginArchive(zip(script = ByteArray(MaxLyricBytes + 1))) }

        val archive = zip()
        val directory = ByteBuffer.wrap(archive).order(ByteOrder.LITTLE_ENDIAN)
        val centralEntry = directory.getInt(archive.size - 6)
        directory.putShort(centralEntry + 4, 0x0314)
        directory.putInt(centralEntry + 38, 0xa000 shl 16)
        assertThrows(IllegalArgumentException::class.java) { readPluginArchive(archive) }
        directory.putInt(centralEntry + 38, 0x8000 shl 16)
        directory.putInt(centralEntry + 16, directory.getInt(centralEntry + 16) xor 1)
        assertThrows(IllegalArgumentException::class.java) { readPluginArchive(archive) }
    }

    @Test
    fun copiesExtraFilesAndUnwrapsOneTopLevelFolder() = runBlocking {
        val script = "return {}".encodeToByteArray()
        val root = temporary.root.toPath().resolve("plugins")
        val store = AndroidLyricsPluginStore(root, { throw IOException("No assets") }, metadataOnly)
        store.install(zipOf("plugin.json" to manifest(), "main.lua" to script, "lib/" to byteArrayOf(),
            "lib/util.lua" to "util".encodeToByteArray()))
        assertEquals("util", Files.readString(root.resolve("custom/lib/util.lua")))
        store.remove("custom")

        val wrapped = readPluginArchive(zipOf("pkg/" to byteArrayOf(), "pkg/plugin.json" to manifest(), "pkg/main.lua" to script,
            "pkg/assets/icon.txt" to "icon".encodeToByteArray(), "pkg/.DS_Store" to byteArrayOf(1),
            "__MACOSX/pkg/._main.lua" to byteArrayOf(2), "notes.txt" to byteArrayOf(3)))
        assertEquals(setOf("plugin.json", "main.lua", "assets/icon.txt"), wrapped.keys)
        store.install(zipOf("pkg/plugin.json" to manifest(), "pkg/main.lua" to script, "pkg/assets/icon.txt" to "icon".encodeToByteArray()))
        assertEquals("icon", Files.readString(root.resolve("custom/assets/icon.txt")))
        assertEquals(LyricsPluginStatus.Ready, store.inspect("custom").info.status)

        for (names in listOf(
            listOf("a/plugin.json", "a/main.lua", "b/plugin.json", "b/main.lua"),
            listOf("outer/inner/plugin.json", "outer/inner/main.lua"),
            listOf("plugin.json", "pkg/main.lua"),
            listOf("plugin.json", "main.lua", "README.md", "readme.md"),
            listOf("plugin.json", "main.lua", "lib", "lib/util.lua"),
            listOf("plugin.json", "main.lua", "lib/../../escape.txt"),
        )) {
            val archive = zipOf(*names.map { it to if (it.endsWith("plugin.json")) manifest() else script }.toTypedArray())
            assertThrows(names.toString(), Exception::class.java) { readPluginArchive(archive) }
        }
    }

    @Test
    fun storedZipRootWinsOverWrappedPluginAndSkipsMacMetadata() = runBlocking {
        val script = "return {fetch=function() return {} end,search=function() return {} end}".encodeToByteArray()
        val archive = zipOf(
            "plugin.json" to manifest(),
            "main.lua" to script,
            "empty.txt" to byteArrayOf(),
            "other/plugin.json" to manifest("wrapped"),
            "other/main.lua" to script,
            ".DS_Store" to byteArrayOf(1),
            "__MACOSX/._main.lua" to byteArrayOf(2),
            "__MACOSX/._MAIN.lua" to byteArrayOf(3),
            stored = true,
        )
        val files = readPluginArchive(archive)
        assertEquals(setOf("plugin.json", "main.lua", "empty.txt", "other/plugin.json", "other/main.lua"), files.keys)
        val root = temporary.root.toPath().resolve("plugins")
        val store = AndroidLyricsPluginStore(root, { throw IOException("No assets") }, metadataOnly)
        assertEquals("custom", store.install(archive))
        assertTrue(Files.isRegularFile(root.resolve("custom/other/plugin.json")))
        assertFalse(Files.exists(root.resolve("wrapped")))
    }

    @Test
    fun readsWrappedPluginFromCentralDirectoryOffsets() {
        val original = zipOf(
            "pkg/plugin.json" to manifest(),
            "pkg/main.lua" to "return {}".encodeToByteArray(),
        )
        val preamble = "archive preamble\n".encodeToByteArray()
        val archive = preamble + original
        val directory = ByteBuffer.wrap(archive).order(ByteOrder.LITTLE_ENDIAN)
        val end = archive.size - 22
        var entry = directory.getInt(end + 16) + preamble.size
        directory.putInt(end + 16, entry)
        repeat(2) {
            directory.putInt(entry + 42, directory.getInt(entry + 42) + preamble.size)
            entry += 46 + directory.getShort(entry + 28).toInt()
        }
        assertEquals(setOf("plugin.json", "main.lua"), readPluginArchive(archive).keys)
    }

    @Test
    fun rejectsDeflatedEntriesThatExpandBeyondTheDeclaredSize() {
        val archive = zip()
        val directory = ByteBuffer.wrap(archive).order(ByteOrder.LITTLE_ENDIAN)
        val firstEntry = directory.getInt(archive.size - 6)
        directory.putInt(firstEntry + 24, 1)
        assertThrows(IllegalArgumentException::class.java) { readPluginArchive(archive) }
    }

    @Test
    fun readsOptionalPluginVersionAsNonblankText() {
        val legacy = manifest().decodeToString().replace(""""version":"2.3.4-beta.1",""", "")
        assertEquals(null, LyricsPluginManifest.read(legacy.encodeToByteArray()).version)
        for (invalid in listOf("123", "true", "\" \"", "{}")) {
            val json = legacy.replace(""""entry":""", """"version":$invalid,"entry":""")
            assertThrows(IllegalArgumentException::class.java) {
                LyricsPluginManifest.read(json.encodeToByteArray())
            }
        }
    }

    @Test
    fun validatesManifestVersionAndHttpPolicy() {
        assertThrows(IllegalArgumentException::class.java) {
            LyricsPluginManifest.read(manifest().decodeToString().replace("\"api_version\":1", "\"api_version\":2").encodeToByteArray())
        }
        assertEquals("example.com", checkPluginUri("https://example.com/lyrics", setOf("example.com")).host)
        for (url in listOf("https://example.com.evil.test", "https://example.com:443", "https://user@example.com",
            "https://example.com:", "file:///tmp", "https://EXAMPLE.com")) {
            assertThrows(url, IllegalArgumentException::class.java) { checkPluginUri(url, setOf("example.com")) }
        }
        val host = LuaPluginHost(setOf("example.com"), PluginHttp { _, _, _, _, _, _ ->
            error("Invalid request must not reach transport")
        }, PluginCallControl(10_000))
        val get = "GET".encodeToByteArray()
        assertEquals(0.toByte(), host.request(get, "https://evil.test".encodeToByteArray(), null, emptyArray()).first())
        assertEquals(0.toByte(), host.request(get, "https://example.com".encodeToByteArray(), null,
            arrayOf("X-Client-ID".encodeToByteArray(), "a\r\nb".encodeToByteArray())).first())
    }

    @Test
    fun sendsAllMethodsAndReturnsWriteRedirectsWithoutFollowing() {
        val requests = ConcurrentLinkedQueue<Triple<String, ByteArray, String?>>()
        val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        server.createContext("/") { exchange ->
            try {
                requests.add(Triple(exchange.requestMethod, exchange.requestBody.readBytes(),
                    exchange.requestHeaders.getFirst("Content-Type")))
                if (exchange.requestMethod != "GET") exchange.responseHeaders.set("Location", "/other")
                exchange.sendResponseHeaders(if (exchange.requestMethod == "GET") 200 else 307, -1)
            } finally {
                exchange.close()
            }
        }
        server.start()
        try {
            val uri = URI("http://127.0.0.1:${server.address.port}/resource")
            val payload = byteArrayOf(97, 0, 98)
            for (method in PluginHttpMethod.entries) {
                val body = if (method == PluginHttpMethod.GET) null else payload
                val headers = if (body == null) emptyMap() else mapOf("Content-Type" to "application/octet-stream")
                val response = OkHttpPluginHttp.request(method, uri, body, headers, setOf("127.0.0.1"), PluginCallControl(5_000))
                assertEquals(if (body == null) 200 else 307, response.status)
                val (verb, bytes, contentType) = checkNotNull(requests.poll())
                assertEquals(method.name, verb)
                assertArrayEquals(body ?: byteArrayOf(), bytes)
                assertEquals(headers["Content-Type"], contentType)
            }
            assertTrue(requests.isEmpty())
        } finally {
            server.stop(0)
        }
    }

    @Test
    fun passesPatchBodyThroughJni() = runBlocking {
        assumeNotNull(System.getProperty("airmedy.lyrics.hostLibrary"))
        val calls = AtomicInteger()
        val runtime = LuaPluginRuntime(PluginHttp { method, uri, body, headers, _, _ ->
            assertEquals(PluginHttpMethod.PATCH, method)
            assertEquals("/resource", uri.path)
            assertArrayEquals(byteArrayOf(97, 0, 98), body)
            assertEquals("application/octet-stream", headers["Content-Type"])
            calls.incrementAndGet()
            PluginHttpResponse(202, "accepted".encodeToByteArray())
        })
        val script = """
            return {fetch=function()
              assert(host.get == nil)
              local status, body = host.request("PATCH", "https://example.com/resource", "a\0b")
              assert(status == 202 and body == "accepted")
              return {}
            end, search=function() return {} end}
        """.trimIndent().encodeToByteArray()
        runtime.lookup(LyricsPluginManifest.read(manifest()), script, "00000000-0000-4000-8000-000000000000",
            LyricsPluginQuery("Song"), true)
        assertEquals(1, calls.get())
    }

    @Test
    fun executesUnmodifiedDesktopPluginsThroughJni() {
        assumeNotNull(System.getProperty("airmedy.lyrics.hostLibrary"))
        runBlocking {
            val bundle = File(checkNotNull(System.getProperty("airmedy.lyrics.bundle")))
            val isrc = "GBAYE9200070"
            val lrc = "[00:01.00]Tiếng Việt &amp; 😀"
            val ids = mutableListOf<String>()
            val http = PluginHttp { method, uri, _, headers, _, _ ->
                check(method == PluginHttpMethod.GET)
                fun ok(body: String) = PluginHttpResponse(200, body.encodeToByteArray())
                when (uri.host) {
                    "lrclib.net" -> {
                        if (uri.rawQuery.contains("track_name=plain&", ignoreCase = true)) {
                            val plain = """{"trackName":"Plain","artistName":"Adele","duration":295,"syncedLyrics":null,"plainLyrics":"Only plain"}"""
                            ok(if (uri.path == "/api/search") "[$plain]" else plain)
                        } else {
                            val song = """{"trackName":"Hello","artistName":"Adele","duration":295,"syncedLyrics":"$lrc","plainLyrics":"Hi"}"""
                            ok(if (uri.path == "/api/search") "[$song]" else song)
                        }
                    }
                    "lrc.red" -> {
                        val client = headers.getValue("X-Client-ID")
                        assertTrue(client.contains("installation="))
                        ids += client.substringAfter("installation=")
                        when (uri.path) {
                            "/search.json" -> ok("""{"hits":[{"isrc":"$isrc","title":"Creep","artist":"Radiohead","duration":238.64}]}""")
                            "/s/$isrc.json" -> ok("""{"isrc":"$isrc","title":"Creep","artist":"Radiohead","duration":238.64,"files":{"lrc":"https://lrc.red/s/$isrc.lrc","ttml":"https://lrc.red/s/$isrc.ttml"}}""")
                            "/s/$isrc.lrc" -> ok(lrc)
                            "/s/$isrc.ttml" -> ok("""<tt xmlns="http://www.w3.org/ns/ttml" xmlns:lrc="http://lrc.red/lyric-ttml-internal" lrc:timing="Word"><body><div><p begin="1s" end="2s">Tiếng Việt</p></div></body></tt>""")
                            else -> error("Unexpected URL $uri")
                        }
                    }
                    else -> error("Unexpected host $uri")
                }
            }
            val runtime = LuaPluginRuntime(http)
            fun store() = AndroidLyricsPluginStore(temporary.root.toPath(), { bundle.resolve(it).inputStream() }, runtime)
            val hello = LyricsPluginQuery("Hello", "Adele", durationSeconds = 295)
            val creep = LyricsPluginQuery("Creep", "Radiohead", isrc = isrc, durationSeconds = 239)
            for (fetch in listOf(true, false)) {
                val inspected = store().inspect("lrclib")
                val plugin = checkNotNull(inspected.provider) { inspected.info.error.orEmpty() }
                val result = plugin.lookup(hello, fetch).first()
                assertEquals("lrclib-synced", result.source)
                assertEquals(lrc.replace("&amp;", "&"), result.content)
                val plain = plugin.lookup(hello.copy(title = "Plain"), fetch).single()
                assertEquals(Lyric("Only plain", "lrclib-plain", LyricsFormat.PLAIN_TEXT), plain.toLyric())
                val red = store().inspect("lrc-red")
                val ttml = checkNotNull(red.provider) { red.info.error.orEmpty() }
                    .lookup(creep, fetch).single { it.format == LyricsFormat.TTML }
                assertEquals(isrc, ttml.id)
                assertEquals(238, ttml.durationSeconds)
                assertTrue(ttml.content.contains("Tiếng Việt"))
                assertTrue(ttml.content.contains("http://music.apple.com/lyric-ttml-internal"))
                assertEquals("[lrc.red](https://lrc.red)", ttml.credit)
            }
            assertEquals(1, ids.distinct().size)
        }
    }

    @Test
    fun validatesDeclaredFormatsForLuaFetchAndSearch() {
        assumeNotNull(System.getProperty("airmedy.lyrics.hostLibrary"))
        runBlocking {
            val runtime = LuaPluginRuntime(PluginHttp { _, _, _, _, _, _ -> error("Unexpected HTTP request") })
            val pluginManifest = LyricsPluginManifest.read(
                manifest().decodeToString().replace("""["LRC"]""",
                    """["LRC","QRC","LYL","TTML"]""").encodeToByteArray(),
            )
            val script = """
                local function lookup()
                  local qrc = "[1000,1000]Hi (1000,500)there(1500,500)"
                  return {
                    {title="Song", artist="Artist", duration_seconds=2, format="LYL", content=qrc},
                    {title="Song", artist="Artist", duration_seconds=2, format="LRC", content="Untimed"},
                    {title="Song", artist="Artist", duration_seconds=2, format="TTML", content="<tt><body></tt>"},
                    {title="Song", artist="Artist", duration_seconds=2, format="QRC", content=qrc}
                  }
                end
                return {fetch=lookup, search=lookup}
            """.trimIndent().encodeToByteArray()
            for (fetch in listOf(true, false)) {
                val result = runtime.lookup(pluginManifest, script, "00000000-0000-4000-8000-000000000000",
                    LyricsPluginQuery("Song", "Artist"), fetch).single()
                assertEquals("custom-qrc", result.source)
                val timed = PrepareLyrics(result.toLyric()) as LyricsPlaybackContent.Timed
                assertTrue(timed.timeline.hasWordTiming)
                assertEquals("Hi there", timed.timeline.groups.single().lines.single().text)
            }
        }
    }

    @Test
    fun validatesOfflineAndCancelsAnInfiniteScript() {
        assumeNotNull(System.getProperty("airmedy.lyrics.hostLibrary"))
        runBlocking {
            val started = CompletableDeferred<Unit>()
            val calls = AtomicInteger()
            val runtime = LuaPluginRuntime(PluginHttp { _, uri, _, _, _, _ ->
                check(uri.path == "/start")
                if (calls.incrementAndGet() == 3) started.complete(Unit)
                PluginHttpResponse(200, byteArrayOf())
            })
            val store = AndroidLyricsPluginStore(temporary.root.toPath(), { error("Unexpected asset") }, runtime)
            val topLevelNetwork = """host.request("GET", "https://example.com"); return {fetch=function() end,search=function() end}"""
            assertThrows(IllegalArgumentException::class.java) {
                runBlocking { store.install(zip(script = topLevelNetwork.encodeToByteArray())) }
            }
            val finalizer = """local t = setmetatable({}, { __gc=function() while true do end end })
                return {fetch=function() end,search=function() end}"""
            assertThrows(IllegalArgumentException::class.java) {
                runBlocking { store.install(zip(script = finalizer.encodeToByteArray())) }
            }
            assertEquals(LyricsPluginStatus.Missing, store.inspect("custom").info.status)
            val script = """
                return {
                  fetch=function()
                    host.request("GET", "https://example.com/start")
                    while true do
                      xpcall(function() while true do end end, function() while true do end end)
                    end
                  end,
                  search=function()
                    local ok, message = xpcall(function() error("expected") end, function(message) return message end)
                    assert(not ok and message:find("expected"))
                    return {}
                  end
                }
            """.trimIndent()
            store.install(zip(script = script.encodeToByteArray()))
            val provider = checkNotNull(store.inspect("custom").provider)
            val lookups = List(3) { async { provider.lookup(LyricsPluginQuery("Song"), true) } }
            withTimeout(2_000) { started.await() }
            assertEquals(LyricsPluginStatus.Ready, store.inspect("custom").info.status)
            lookups.forEach { it.cancelAndJoin() }
            assertEquals(emptyList<RawPluginLyric>(), withTimeout(2_000) {
                provider.lookup(LyricsPluginQuery("Song"), false)
            })
        }
    }

    private fun zip(
        manifest: ByteArray = manifest(),
        script: ByteArray = "return {fetch=function() return {} end,search=function() return {} end}".encodeToByteArray(),
        scriptName: String = "main.lua",
    ): ByteArray = ByteArrayOutputStream().apply {
        ZipOutputStream(this).use { zip ->
            mapOf("plugin.json" to manifest, scriptName to script).forEach { (name, data) ->
                zip.putNextEntry(ZipEntry(name))
                zip.write(data)
                zip.closeEntry()
            }
        }
    }.toByteArray()

    private fun zipOf(vararg entries: Pair<String, ByteArray>, stored: Boolean = false): ByteArray = ByteArrayOutputStream().apply {
        ZipOutputStream(this).use { zip ->
            entries.forEach { (name, data) ->
                val entry = ZipEntry(name)
                if (stored) {
                    entry.method = ZipEntry.STORED
                    entry.size = data.size.toLong()
                    entry.crc = CRC32().apply { update(data) }.value
                }
                zip.putNextEntry(entry)
                zip.write(data)
                zip.closeEntry()
            }
        }
    }.toByteArray()

    private fun manifest(id: String = "custom") =
        """{"api_version":1,"type":"lyrics_provider","id":"$id","name":"Test","version":"2.3.4-beta.1","homepage":"https://example.com/project","entry":"main.lua","allowed_hosts":["example.com"],"formats":["LRC"]}"""
            .encodeToByteArray()

    private val metadataOnly = object : LyricsPluginRuntime {
        override suspend fun validate(manifest: LyricsPluginManifest, script: ByteArray) = Unit
        override suspend fun lookup(manifest: LyricsPluginManifest, script: ByteArray, installationId: String,
                                    query: LyricsPluginQuery, fetch: Boolean) = emptyList<RawPluginLyric>()
    }
}
