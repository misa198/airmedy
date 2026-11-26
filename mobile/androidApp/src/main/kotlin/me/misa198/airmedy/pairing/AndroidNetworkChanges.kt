package me.misa198.airmedy.pairing

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.os.Handler
import android.os.Looper

/**
 * Reports default-network changes on the main thread while started. The owner starts it when the
 * app becomes visible and stops it when the app is hidden.
 */
class AndroidNetworkChanges(
    context: Context,
    /** A default network is available or its addresses changed. */
    private val onChange: () -> Unit,
    /** The default network the app was using went away or was replaced by another one. */
    private val onLost: () -> Unit,
) {
    private val connectivity = context.applicationContext.getSystemService(ConnectivityManager::class.java)
    private var callback: ConnectivityManager.NetworkCallback? = null
    private val tracker = DefaultNetworkTracker<Network>()

    fun start() {
        if (callback != null) return
        val registered = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                if (tracker.available(network)) onLost()
                onChange()
            }
            override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) = onChange()
            override fun onLost(network: Network) {
                if (tracker.lost(network)) onLost()
            }
        }
        runCatching { connectivity.registerDefaultNetworkCallback(registered, Handler(Looper.getMainLooper())) }
            .onSuccess { callback = registered }
    }

    fun stop() {
        val registered = callback ?: return
        callback = null
        tracker.reset()
        runCatching { connectivity.unregisterNetworkCallback(registered) }
    }
}

/** Tracks the default network; reports when the one in use disappears or is replaced. */
class DefaultNetworkTracker<T : Any> {
    private var current: T? = null

    /** Returns true when [network] replaces a different default network. */
    fun available(network: T): Boolean {
        val replaced = current != null && current != network
        current = network
        return replaced
    }

    /** Returns true when the current default network was lost. */
    fun lost(network: T): Boolean {
        if (network != current) return false
        current = null
        return true
    }

    fun reset() { current = null }
}
