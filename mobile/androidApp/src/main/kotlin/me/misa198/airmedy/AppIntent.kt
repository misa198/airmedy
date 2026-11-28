package me.misa198.airmedy

import me.misa198.airmedy.settings.ThemeMode

/** User-initiated inputs accepted by the app shell. */
sealed interface AppIntent {
    data class SelectDestination(val destination: AppDestination) : AppIntent

    data class OpenPage(val page: AppStackPage) : AppIntent

    /** Shows [page] directly above its destination root, e.g. when an external link opens the app. */
    data class ShowPageFromRoot(val page: AppStackPage) : AppIntent

    data class OpenAlbumDetails(val albumId: String) : AppIntent

    data class OpenPlaylistDetails(val playlistId: String) : AppIntent

    data class OpenArtistDetails(val artistId: String) : AppIntent

    data class OpenGenreDetails(val genreId: String) : AppIntent

    data class OpenComposerDetails(val composerId: String) : AppIntent

    data object NavigateBack : AppIntent

    data class SetThemeMode(val themeMode: ThemeMode) : AppIntent

    data class SetReduceTransparency(val enabled: Boolean) : AppIntent

    data class OpenExternalUrl(val url: String) : AppIntent
}

/** One-time work delegated by the app shell to the Android host. */
sealed interface AppEffect {
    data class OpenExternalUrl(val url: String) : AppEffect

    data class ResetPoppedPage(val page: AppStackPage) : AppEffect
}
