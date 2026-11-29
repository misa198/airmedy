package me.misa198.airmedy.lyrics

import java.net.Proxy
import java.net.URI
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import okhttp3.Call
import okhttp3.Headers
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody
import okio.BufferedSink

internal data class PluginHttpResponse(val status: Int, val body: ByteArray)

internal enum class PluginHttpMethod { GET, POST, PUT, PATCH, DELETE }

internal fun interface PluginHttp {
    fun request(
        method: PluginHttpMethod, uri: URI, body: ByteArray?, headers: Map<String, String>,
        allowedHosts: Set<String>, control: PluginCallControl,
    ): PluginHttpResponse
}

internal fun checkPluginUri(value: String, allowedHosts: Set<String>): URI {
    val uri = URI(value)
    require(uri.scheme in listOf("http", "https") && uri.host in allowedHosts &&
        uri.rawUserInfo == null && uri.port == -1 && uri.rawAuthority == uri.host
    ) { "Plugin HTTP URL is not allowed" }
    return uri
}

internal class PluginCallControl(timeoutMillis: Long) {
    val deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(timeoutMillis)
    private val cancelled = AtomicBoolean()
    private val active = AtomicReference<Call?>()

    fun shouldStop(): Boolean = cancelled.get() || System.nanoTime() >= deadline

    fun cancel() {
        cancelled.set(true)
        active.get()?.cancel()
    }

    fun attach(call: Call) {
        active.set(call)
        if (shouldStop()) throw LyricsPluginException("Plugin HTTP interrupted")
    }

    fun detach(call: Call) {
        active.compareAndSet(call, null)
    }
}

internal object OkHttpPluginHttp : PluginHttp {
    private val client = OkHttpClient.Builder()
        .proxy(Proxy.NO_PROXY)
        .followRedirects(false)
        .retryOnConnectionFailure(false)
        .build()

    override fun request(
        method: PluginHttpMethod,
        uri: URI,
        body: ByteArray?,
        headers: Map<String, String>,
        allowedHosts: Set<String>,
        control: PluginCallControl,
    ): PluginHttpResponse {
        val deadline = minOf(control.deadline, System.nanoTime() + TimeUnit.SECONDS.toNanos(10))
        val payload = if (method == PluginHttpMethod.GET) null else object : RequestBody() {
            override fun contentType() = null
            override fun contentLength() = body?.size?.toLong() ?: 0L
            override fun isOneShot() = true
            override fun writeTo(sink: BufferedSink) { if (body != null) sink.write(body) }
        }
        val fields = Headers.Builder().apply {
            headers.forEach { (name, value) -> addUnsafeNonAscii(name, value) }
        }.build()
        var target = uri
        repeat(5) { redirects ->
            val remaining = deadline - System.nanoTime()
            require(remaining > 0 && !control.shouldStop()) { "Plugin HTTP timed out" }
            val request = Request.Builder().url(target.toASCIIString()).method(method.name, payload).headers(fields).build()
            val call = client.newCall(request)
            call.timeout().timeout(remaining, TimeUnit.NANOSECONDS)
            try {
                control.attach(call)
                call.execute().use { response ->
                    val location = response.header("Location")
                    if (method != PluginHttpMethod.GET || response.code !in listOf(301, 302, 303, 307, 308) || location == null) {
                        val bytes = response.body.byteStream().readBounded(MaxLyricBytes)
                        require(!control.shouldStop() && System.nanoTime() < deadline) { "Plugin HTTP timed out" }
                        return PluginHttpResponse(response.code, bytes)
                    }
                    require(redirects < 4) { "Too many plugin HTTP redirects" }
                    target = checkPluginUri(target.resolve(location).toString(), allowedHosts)
                }
            } finally {
                control.detach(call)
            }
        }
        throw LyricsPluginException("Too many plugin HTTP redirects")
    }
}
