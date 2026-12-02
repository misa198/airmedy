# Bundled plugins

The plugins shipped inside every Airmedy build. Each `*.bundle` folder holds one
directory per plugin with its `plugin.json` and `main.lua`.

| Bundle | Plugins | Packaged by |
| --- | --- | --- |
| `LyricsPlugins.bundle` | `lrc-red`, `lrclib` | macOS app, Android (Gradle `lyricsPluginAssets`), iOS app |
| `ArtistArtworkPlugins.bundle` | `wikimedia` | macOS app |

Builds reference these folders directly; do not copy them into a platform tree. The apps look
up bundles by name at runtime (`LyricsPlugins.bundle`, `ArtistArtworkPlugins.bundle`), so keep
the folder names. Plugin API and authoring: [docs/plugins](../docs/plugins/plugin.md).
