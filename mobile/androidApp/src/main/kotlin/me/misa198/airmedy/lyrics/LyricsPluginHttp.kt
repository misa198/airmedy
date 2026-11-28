package me.misa198.airmedy.lyrics

import java.net.HttpURLConnection
import java.net.Proxy
import java.net.URI
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

internal data class PluginHttpResponse(val status: Int, val body: ByteArray)

internal fun interface PluginHttp {
    fun get(uri: URI, headers: Map<String, String>, allowedHosts: Set<String>, control: PluginCallControl): PluginHttpResponse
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
    private val active = AtomicReference<HttpURLConnection?>()

    fun shouldStop(): Boolean = cancelled.get() || System.nanoTime() >= deadline

    fun cancel() {
        cancelled.set(true)
        active.get()?.let { connection -> PluginHttpTimer.execute { connection.disconnect() } }
    }

    fun attach(connection: HttpURLConnection) {
        active.set(connection)
        if (shouldStop()) throw LyricsPluginException("Plugin HTTP interrupted")
    }

    fun detach(connection: HttpURLConnection) {
        active.compareAndSet(connection, null)
    }
}

private val PluginHttpTimer = ScheduledThreadPoolExecutor(2) { work ->
    Thread(work, "lyrics-plugin-http").apply { isDaemon = true }
}.apply { removeOnCancelPolicy = true }

internal object UrlConnectionPluginHttp : PluginHttp {
    override fun get(
        uri: URI,
        headers: Map<String, String>,
        allowedHosts: Set<String>,
        control: PluginCallControl,
    ): PluginHttpResponse {
        val deadline = minOf(control.deadline, System.nanoTime() + TimeUnit.SECONDS.toNanos(10))
        var target = uri
        repeat(5) { redirects ->
            val remaining = deadline - System.nanoTime()
            require(remaining > 0 && !control.shouldStop()) { "Plugin HTTP timed out" }
            val connection = target.toURL().openConnection(Proxy.NO_PROXY) as HttpURLConnection
            val timeout = PluginHttpTimer.schedule({ connection.disconnect() }, remaining, TimeUnit.NANOSECONDS)
            try {
                connection.instanceFollowRedirects = false
                connection.useCaches = false
                connection.requestMethod = "GET"
                connection.connectTimeout = TimeUnit.NANOSECONDS.toMillis(remaining).coerceAtLeast(1).toInt()
                connection.readTimeout = connection.connectTimeout
                headers.forEach(connection::setRequestProperty)
                control.attach(connection)
                val status = connection.responseCode
                val location = connection.getHeaderField("Location")
                if (status !in listOf(301, 302, 303, 307, 308) || location == null) {
                    val stream = if (status >= 400) connection.errorStream else connection.inputStream
                    val body = stream?.use { it.readBounded(MaxLyricBytes) } ?: byteArrayOf()
                    require(!control.shouldStop() && System.nanoTime() < deadline) { "Plugin HTTP timed out" }
                    return PluginHttpResponse(status, body)
                }
                require(redirects < 4) { "Too many plugin HTTP redirects" }
                target = checkPluginUri(target.resolve(location).toString(), allowedHosts)
            } finally {
                timeout.cancel(false)
                control.detach(connection)
                connection.disconnect()
            }
        }
        throw LyricsPluginException("Too many plugin HTTP redirects")
    }
}
