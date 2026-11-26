package me.misa198.airmedy

import android.app.Application
import me.misa198.airmedy.lyrics.createLyricsPluginService

internal class AirmedyApplication : Application() {
    internal val lyricsPlugins by lazy { createLyricsPluginService(this) }
}
