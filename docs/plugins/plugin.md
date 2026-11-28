# Airmedy plugin development

Airmedy for macOS uses Lua plugins to look up lyrics and artist artwork. These guides cover plugin API v1.

| Plugin type | What it provides |
| --- | --- |
| [Lyrics provider](lyrics-provider.md) | Lyrics for the playing track and candidates in **Find Lyrics**. |
| [Artist artwork provider](artist-artwork-provider.md) | Image candidates for automatic lookup and the artist artwork editor. |

## Package and install

Each plugin needs a `plugin.json` manifest and a `main.lua` script. The manifest declares the plugin type, identity and permitted network hosts. The script returns a table with the functions for that plugin type. Use the relevant guide for a complete example.

Put both files at the ZIP root or together in one top-level folder. Use stored or deflated ZIP entries and regular files. The limits are 2 MiB for the ZIP, 256 entries, 1 MiB per expanded file, 8 MiB of expanded files in total and 16 KiB for `plugin.json`. Airmedy rejects symlinks, path traversal, case-insensitive duplicate file paths, encrypted entries and ZIP64. [ZIP validation](../../Airmedy/Infrastructure/Lyrics/LyricsPluginArchive.swift)

In **Settings → Integrations**, open the section for your plugin type and choose **Install ZIP**. To install a revised ZIP with the same ID, remove the installed custom provider first.

## Lua runtime and network access

Airmedy loads `main.lua` as text and checks its exports offline at installation with a one-second deadline. Put network calls inside the exported functions. Each call runs in a fresh Lua 5.4 state with a 64 MiB memory limit and a 12-second deadline. The sandbox exposes restricted base, table, string and math libraries. File access and `require` are unavailable. [NativeLua sandbox](../../Packages/NativeLua/README.md)

Use `host.get(url, headers?)` for network calls. It returns an HTTP status and body. The host checks each request and redirect against the exact hostnames in `allowed_hosts`. Omit credentials and explicit ports from URLs. The optional headers are `User-Agent` and `X-Client-Id`. Each GET has a 10-second budget across up to four redirects and a 1 MiB response limit. Transport and policy failures raise Lua errors. See the provider guides for scheme support and artist image downloads. [Host helper reference](lyrics-provider.md#connect-your-service)

## Read debug logs

Run Airmedy with the **Debug** build configuration in Xcode and reproduce the lookup. Open `~/Library/Application Support/misa198.airmedy-dev/logs/airmedy.log` and filter by category.

| Category | What to look for |
| --- | --- |
| `category=lyrics` | [Lua calls, HTTP responses and returned lyrics](lyrics-provider.md#read-debug-logs) |
| `category=artist-artwork` | [Search results, API requests and image downloads](artist-artwork-provider.md#read-debug-logs) |

Release builds omit debug traces and still record reported warnings and errors. Lua `print()` produces no log output. [App logging](../../Airmedy/Infrastructure/Logging/AppLog.swift) · [Lua sandbox](../../Packages/NativeLua/README.md)
