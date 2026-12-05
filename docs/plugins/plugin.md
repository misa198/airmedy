# Airmedy plugin development

Airmedy uses Lua plugins to look up lyrics on macOS, Android, and iOS. Artist artwork plugins are available on macOS. These guides cover plugin API v1.

| Plugin type | What it provides |
| --- | --- |
| [Lyrics provider](lyrics-provider.md) | Lyrics for the playing track and candidates in **Find Lyrics**. |
| [Artist artwork provider](artist-artwork-provider.md) | Image candidates for automatic lookup and the artist artwork editor. |

## Package and install

Each plugin needs a `plugin.json` manifest and a `main.lua` script. The manifest declares the plugin type, identity and permitted network hosts. It can include a nonblank `version` string such as `1.0.0` for display in Settings. An optional `homepage` string adds a link in Settings. `api_version` selects the plugin API contract. The script returns a table with the functions for that plugin type. Use the relevant guide for a complete example.

Put both files at the ZIP root or together in one top-level folder. Use stored or deflated ZIP entries and regular files. The limits are 2 MiB for the ZIP, 256 entries, 1 MiB per expanded file, 8 MiB of expanded files in total and 16 KiB for `plugin.json`. Airmedy rejects symlinks, path traversal, case-insensitive duplicate file paths, encrypted entries and ZIP64. [ZIP validation](../../Airmedy/Infrastructure/Lyrics/LyricsPluginArchive.swift)

In **Settings → Integrations**, open the section for your plugin type and choose **Install ZIP**. To install a revised ZIP with the same ID, remove the installed custom provider first.

## Lua runtime and network access

Airmedy loads `main.lua` as text and checks its exports offline at installation with a one-second deadline. Put network calls inside the exported functions. Each call runs in a fresh Lua 5.4 state with a 64 MiB memory limit and a 12-second deadline. The sandbox exposes restricted base, table, string and math libraries. File access and `require` are unavailable. [NativeLua sandbox](../../Packages/NativeLua/README.md)

Use `host.request(method, url, body?, headers?)`. It returns the HTTP status and response body, including for HTTP error statuses. The supported methods are `GET`, `POST`, `PUT`, `PATCH` and `DELETE`. Supply the method in uppercase and pass a Lua string for an optional request body. For `GET`, omit the body or pass `nil`. The allowed headers are `User-Agent`, `X-Client-Id` and `Content-Type`. A body defaults to `application/octet-stream` if you omit `Content-Type`.

```lua
local status, body = host.request("POST", "https://api.example.com/search",
    '{"title":"Example"}', {["Content-Type"] = "application/json"})
```

The host checks the destination against the exact hostnames in `allowed_hosts`. Omit credentials and explicit ports from URLs. Each call has a 10-second transport budget and a 1 MiB limit each for the request and response body. A `GET` can follow up to four redirects through the same allowlist. Other methods return the redirect response to Lua. Invalid arguments, transport failures and policy violations raise Lua errors. See the provider guides for scheme support and artist image downloads. [Host helper reference](lyrics-provider.md#connect-your-service)

## Read debug logs

Run Airmedy with the **Debug** build configuration in Xcode and reproduce the lookup. Open `~/Library/Application Support/misa198.airmedy-dev/logs/airmedy.log` and filter by category.

| Category | What to look for |
| --- | --- |
| `category=lyrics` | [Lua calls, HTTP responses and returned lyrics](lyrics-provider.md#read-debug-logs) |
| `category=artist-artwork` | [Search results, API requests and image downloads](artist-artwork-provider.md#read-debug-logs) |

Release builds omit debug traces and still record reported warnings and errors. Lua `print()` produces no log output. [App logging](../../Airmedy/Infrastructure/Logging/AppLog.swift) · [Lua sandbox](../../Packages/NativeLua/README.md)
