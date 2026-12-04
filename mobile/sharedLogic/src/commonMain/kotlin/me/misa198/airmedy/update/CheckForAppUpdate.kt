package me.misa198.airmedy.update

class AppVersion private constructor(val major: Int, val minor: Int, val patch: Int) : Comparable<AppVersion> {
    override fun compareTo(other: AppVersion): Int =
        compareValuesBy(this, other, AppVersion::major, AppVersion::minor, AppVersion::patch)

    companion object {
        fun parse(value: String): AppVersion? {
            if (!Regex("[0-9]+\\.[0-9]+\\.[0-9]+").matches(value)) return null
            val parts = value.split('.').map { it.toIntOrNull() ?: return null }
            return AppVersion(parts[0], parts[1], parts[2])
        }
    }
}

/** A platform's release line: its GitHub tags are `<tagPrefix>X.Y.Z`. */
enum class ReleaseChannel(val tagPrefix: String) {
    Android("android-v"),
    Ios("ios-v");

    /** The `X.Y.Z` version of a tag on this channel, or null for any other tag. */
    fun versionOf(tag: String): String? {
        if (!tag.startsWith(tagPrefix)) return null
        return tag.removePrefix(tagPrefix).takeIf { AppVersion.parse(it) != null }
    }

    fun tagOf(version: String): String = "$tagPrefix$version"
}

data class AppUpdate(val version: String, val notes: String, val releaseUrl: String)

// Suspend members declare @Throws so Swift adapters and callers exchange failures as errors.
interface AppReleaseSource {
    /** The latest published tag of this source's channel. */
    @Throws(Exception::class)
    suspend fun latestTag(): String

    /** The published release for [tag], or null when it is not installable yet. */
    @Throws(Exception::class)
    suspend fun publishedRelease(tag: String): AppUpdate?
}

interface UpdateNoticeStore {
    @Throws(Exception::class)
    suspend fun wasShown(version: String): Boolean

    /** Atomically persists the version before presentation; false if already recorded. */
    @Throws(Exception::class)
    suspend fun markShown(version: String): Boolean
}

class CheckForAppUpdate(
    private val releases: AppReleaseSource,
    private val notices: UpdateNoticeStore,
    private val channel: ReleaseChannel,
) {
    @Throws(Exception::class)
    suspend fun check(installedVersion: String): AppUpdate? {
        val installed = AppVersion.parse(installedVersion) ?: return null
        val tag = releases.latestTag()
        val version = channel.versionOf(tag) ?: return null
        val latest = AppVersion.parse(version) ?: return null
        if (latest <= installed || notices.wasShown(version)) return null
        return releases.publishedRelease(tag)?.takeIf { it.version == version }
    }

    @Throws(Exception::class)
    suspend fun markShown(update: AppUpdate): Boolean = notices.markShown(update.version)
}
