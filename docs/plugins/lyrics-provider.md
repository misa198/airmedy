# Build a lyrics provider for Airmedy

On Airmedy for macOS, a lyrics provider supplies lyrics during playback and candidates in **Find Lyrics**. For the shared ZIP layout, Lua runtime and log location, see the [plugin development overview](plugin.md).

## Create the manifest

Create a folder named `example-lyrics` and save this as `plugin.json`.

```json
{
  "api_version": 1,
  "type": "lyrics_provider",
  "id": "example-lyrics",
  "name": "Example Lyrics",
  "version": "1.0.0",
  "homepage": "https://example.com/plugin",
  "entry": "main.lua",
  "allowed_hosts": ["lyrics.example.com"],
  "formats": ["LRC", "PLAIN_TEXT"]
}
```

- Keep `api_version`, `type` and `entry` as shown. Set `name` to a nonempty display name. Set `version` to a nonblank release string such as `1.0.0` to show it after the provider type on macOS and Android.
- Set the optional `homepage` string to show an underlined link in Settings on macOS and Android. Use an HTTP or HTTPS URL with a host and no credentials. An omitted, `null` or invalid URL hides the link without disabling the plugin. This URL does not grant Lua network access.
- Choose a stable, unique `id` matching `[a-z0-9][a-z0-9_-]{0,63}`. Airmedy reserves `lrc-red` and `lrclib`.
- List at least one lowercase hostname in `allowed_hosts`. For a live provider, include the exact host of each request and each GET redirect destination. Use bare hostnames without schemes, ports, paths or wildcards.
- List the formats your provider returns, without duplicates. The accepted values on macOS are `TTML`, `LQE` (Lyricify Quick Export), `LYS` (Lyricify Syllable), `YRC` (NetEase YRC), `QRC` (QQ QRC text), `SPL` (Salt Player Lyrics), `LRC`, `LYL` (Lyricify Lines), and `PLAIN_TEXT`. For example, to return QRC text, add `"QRC"` to `formats` in the manifest and set `format = "QRC"` on the returned row.

Airmedy supports only **W3C TTML** and **Apple Music TTML**. If your source uses another TTML variant, convert its lyric content to one of these two forms before returning it with `format = "TTML"`.

## Implement `main.lua`

Save this fixture as `main.lua` alongside the manifest. It supplies two versions of the same original lyric for **Example Song** by **Example Artist** and works offline.

```lua
local function lookup(query)
    if query.title:lower() ~= "example song" or query.artist:lower() ~= "example artist" then
        return {}
    end

    return {
        {
            id = "example-song-lrc",
            title = "Example Song",
            artist = "Example Artist",
            duration_seconds = 30,
            format = "LRC",
            content = "[00:01.00] Morning light across the floor\n[00:04.00] I open up the door"
        },
        {
            id = "example-song-plain",
            title = "Example Song",
            artist = "Example Artist",
            duration_seconds = 30,
            format = "PLAIN_TEXT",
            content = "Morning light across the floor\nI open up the door"
        }
    }
end

return { fetch = lookup, search = lookup }
```

Export both functions from the table returned by the script.

| Function | Input | Return value |
| --- | --- | --- |
| `fetch(track)` | `title`, `artist`, `album`, `isrc` and `duration_seconds`. For artist metadata, Airmedy uses the first credited artist when available. | Up to nine variants on macOS for one matched song, at most one per format. Use the ISRC, title, artist and duration to choose the recording before returning its variants. |
| `search(query)` | `title` and `artist` from Find Lyrics, plus `isrc` and `duration_seconds` from the selected track. | Up to 50 candidates. Multiple recordings and formats can appear so the user can choose. |

`title`, `artist`, `album` and `isrc` are strings when supplied. Handle empty metadata strings. `duration_seconds` is an integer in seconds. The input strings together are capped at 8 KiB.

Both functions return a Lua array indexed consecutively from 1. Return `{}` for a clean miss. A Lua error or invalid row structure fails the entire call. Both functions skip individual timed variants when the content does not match its declared format or contains no playable timed text. For example, if a call returns malformed TTML and valid LRC, Airmedy keeps the LRC. Each row uses the following fields.

| Field | Contract |
| --- | --- |
| `title`, `artist` | Required strings, up to 8 KiB combined. |
| `duration_seconds` | Required finite, nonnegative number in seconds. |
| `format` | Required string matching one of the values in the manifest's `formats`. |
| `content` | Required UTF-8 lyric text, up to 1 MiB, with at least one non-whitespace character. Use the actual syntax for the declared format. |
| `id`, `credit` | Optional strings, up to 1 KiB each. Use a stable candidate ID and any attribution required by your source. |

Airmedy ranks lyrics by the user's format order before provider priority. The matched variant that ranks highest can be saved for the track during playback. Find Lyrics lets the user select a candidate. Use lyrics you have permission to distribute and return attribution where required.

## Connect your service

Replace the fixture lookup with API calls inside `fetch` or `search` and map the response to the rows above. Encode query parameter values with `host.urlencode(value)` and decode JSON bodies with `host.json_decode(body)`. Handle your service's documented no-match response as `{}` and raise an error for an unexpected response. The bundled providers show exact lookup and search fallback. [LRCLIB](../../Airmedy/Resources/LyricsPlugins.bundle/lrclib/main.lua) · [lrc.red](../../Airmedy/Resources/LyricsPlugins.bundle/lrc-red/main.lua)

| Host API | Behavior |
| --- | --- |
| `host.request(method, url, body?, headers?)` | Sends GET, POST, PUT, PATCH or DELETE over HTTPS or HTTP and returns the status and response body. See the [shared network contract](plugin.md#lua-runtime-and-network-access) for body, header and redirect rules. |
| `host.json_decode(body)` | Converts JSON values to Lua values and raises an error on invalid JSON. JSON nulls become absent object fields or are skipped in arrays. |
| `host.urlencode(value)` | Encodes a query parameter value. |
| `host.base64_decode(value)`, `host.html_unescape(value)` | Decode Base64 or supported HTML character references. |
| `host.normalize(value)`, `host.clean_title(value)` | Normalize matching text or clean a track title before matching. |
| `host.score(title, artist, duration, wanted_title, wanted_artist, wanted_duration)` | Scores a candidate against a normalized title and artist and the requested duration in seconds. A score of `-1` rejects the candidate. |
| `host.installation_id` | Random UUID persisted for the lyrics plugin root and shared by its providers. Offline validation uses a placeholder UUID. |

## Package, install and test

From inside `example-lyrics`, create a ZIP with both files at its root.

```sh
zip ../example-lyrics.zip plugin.json main.lua
unzip -l ../example-lyrics.zip
```

1. In Airmedy, open **Settings → Integrations → Lyrics**, select **Install ZIP** and choose the archive. Confirm that the provider is installed and enabled.
2. Right-click a track in the library and choose **Find Lyrics**. Search for **Example Song** by **Example Artist**. The fixture should show a timed and a plain result. Try a different title to check the clean miss. Temporarily disable other providers if you need to isolate this plugin.
3. For `fetch`, play a test track tagged with the fixture title and artist. Choose **Refresh Lyrics** for the playing track and check the provider lyric. With only this plugin enabled and LRC ahead of plain text, its LRC variant ranks first.
4. After connecting a live service, repeat the matching and no-match checks against that service.

## Read debug logs

Filter the [debug log](plugin.md#read-debug-logs) for `category=lyrics`.

The app logs the provider ID, Lua method and input metadata, HTTP requests and responses, returned rows and errors. Use the `call` ID to follow one Lua invocation. Review logs before sharing them because they can include response bodies, request headers and lyric text.

