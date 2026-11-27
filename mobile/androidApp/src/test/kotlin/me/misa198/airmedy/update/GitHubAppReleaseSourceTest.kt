package me.misa198.airmedy.update

import kotlinx.coroutines.test.runTest
import org.junit.Assert.*
import org.junit.Test

class GitHubAppReleaseSourceTest {
    @Test fun readsOnlyAndroidPointerAndFetchesExactTag() = runTest {
        val urls = mutableListOf<String>()
        val source = GitHubAppReleaseSource { url ->
            urls += url
            if (url == GitHubAppReleaseSource.ManifestUrl) {
                """{"desktop":{"tag":"v9.0.0"},"android":{"tag":"android-v1.10.0"}}"""
            } else release()
        }
        val tag = source.latestAndroidTag()
        val update = source.androidRelease(tag)!!
        assertEquals("1.10.0", update.version)
        assertEquals("New features", update.notes)
        assertEquals("https://github.com/misa198/airmedy/releases/tag/android-v1.10.0", update.releaseUrl)
        assertEquals("https://api.github.com/repos/misa198/airmedy/releases/tags/android-v1.10.0", urls.last())
    }

    @Test fun acceptsPrereleasesAndEmptyNotes() = runTest {
        val source = GitHubAppReleaseSource { release().replace("\"New features\"", "null") }
        assertEquals("", source.androidRelease("android-v1.10.0")!!.notes)
    }

    @Test fun rejectsDraftsMissingApksUnpublishedAndMismatchedTags() = runTest {
        for (body in listOf(
            release().replace("\"draft\":false", "\"draft\":true"),
            release().replace("app.apk", "app.zip"),
            release().replace("uploaded", "starter"),
            release().replace("\"2026-10-31T00:00:00Z\"", "null"),
            release().replace("android-v1.10.0", "android-v1.9.0"),
        )) {
            assertNull(GitHubAppReleaseSource { body }.androidRelease("android-v1.10.0"))
        }
    }

    @Test fun malformedJsonAndHttpFailuresPropagate() = runTest {
        for (source in listOf(
            GitHubAppReleaseSource { "invalid" },
            GitHubAppReleaseSource { throw java.io.IOException("HTTP 403") },
        )) {
            try {
                source.latestAndroidTag()
                fail("Expected failure")
            } catch (_: Exception) { }
        }
    }

    private fun release() = """{"tag_name":"android-v1.10.0","draft":false,"prerelease":true,"published_at":"2026-10-31T00:00:00Z","body":"New features","assets":[{"name":"app.apk","state":"uploaded"}]}"""
}
