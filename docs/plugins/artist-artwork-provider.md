# Build an artist artwork provider for Airmedy

On Airmedy for macOS, an artist artwork provider supplies image candidates for automatic lookup and the artist artwork editor. For the shared ZIP layout, Lua runtime and log location, see the [plugin development overview](plugin.md).

## Create the manifest

Create a folder named `example-artist-artwork` and save this as `plugin.json`.

```json
{
  "api_version": 1,
  "type": "artist_artwork_provider",
  "id": "example-artist-artwork",
  "name": "Example Artist Artwork",
  "version": "1.0.0",
  "homepage": "https://example.com/plugin",
  "entry": "main.lua",
  "allowed_hosts": ["api.example.com"],
  "image_hosts": ["images.example.com"],
  "requires_musicbrainz": false,
  "rate_limits": {
    "api.example.com": { "min_interval_ms": 1000 }
  }
}
```

| Field | Contract |
| --- | --- |
| `api_version`, `type`, `entry` | Required values `1`, `artist_artwork_provider` and `main.lua`. |
| `id`, `name` | Choose a stable, unique ID matching `[a-z0-9][a-z0-9_-]{0,63}` and a nonblank display name. Airmedy reserves `wikimedia`. |
| `version` | Optional nonblank release string displayed after the provider type in Settings. Omission or `null` leaves the version hidden. |
| `homepage` | Optional string shown as an underlined link in Settings. Use an HTTP or HTTPS URL with a host and no credentials. Omission, `null` or an invalid URL hides the link without disabling the plugin. It does not grant Lua network access. |
| `allowed_hosts` | Required nonempty array of exact lowercase hostnames for Lua HTTP requests, including GET redirect destinations. |
| `image_hosts` | Optional array of exact lowercase hostnames for image downloads by Airmedy, including redirect destinations. Omit it to use `allowed_hosts` for image downloads. An empty array permits no image downloads. |
| `requires_musicbrainz` | Optional Boolean, default `false`. Enable it if your search depends on identity or relations resolved through MusicBrainz. |
| `rate_limits` | Optional map keyed by a hostname in `allowed_hosts`. Each value contains a positive integer `min_interval_ms`. Airmedy spaces Lua request starts for that provider and host, including across concurrent calls and GET redirect hops. Waiting counts toward the request deadline. |

Use bare hostnames without schemes, ports, paths or wildcards. Replace the example hosts with those your provider uses.

## Implement `main.lua`

Save this fixture as `main.lua` alongside the manifest. It returns a candidate for **Example Artist**. To test the preview and save flow, replace both example URLs with a real image you may distribute and its source page. Add the real image hostname and any redirect destinations to `image_hosts`.

```lua
local function search(query)
    if not query.artist_name or query.artist_name:lower() ~= "example artist" then
        return {}
    end

    return {{
        artist_name = "Example Artist",
        external_id = "example-artist-123",
        image_url = "https://images.example.com/example-artist.jpg",
        source_url = "https://example.com/artists/example-artist"
    }}
end

return { search = search }
```

Export `search(query)` from the returned table. Inputs may contain the following fields. Check for `nil` before using optional values.

| Field | Meaning |
| --- | --- |
| `artist_name` | Trimmed artist name, up to 8 KiB. |
| `musicbrainz_artist_id` | Lowercase UUID identifying the artist. |
| `disambiguation` | Description that helps distinguish artists with the same name, when available. |
| `wikidata_id` | Wikidata entity ID such as `Q333`, when available. |

The query has an artist name, a MusicBrainz artist ID, or both. With `requires_musicbrainz: true`, Airmedy resolves the artist first and calls `search` separately for each resolved artist with their canonical name, MBID and available disambiguation and Wikidata ID. When MusicBrainz yields no match, Airmedy returns an empty result without calling Lua.

Return a Lua array indexed consecutively from 1 with up to 50 candidates, ordered by preference. Return `{}` for a clean miss. A Lua error or invalid row fails that call. Each field you supply must be a nonblank UTF-8 string of at most 8 KiB with no NUL bytes.

| Field | Contract |
| --- | --- |
| `artist_name` | Required display name of the matched artist. |
| `external_id` | Required stable identifier scoped to your provider, such as an artist ID from your service. |
| `image_url` | Required absolute HTTPS URL pointing to the image. It must use a host permitted by `image_hosts` or its fallback. Airmedy downloads up to 8 MiB and validates that the data is an image. |
| `source_url` | Required absolute HTTPS URL pointing to the original source or attribution page. Airmedy exposes it as a link. |
| `musicbrainz_artist_id`, `disambiguation` | Optional UUID string and description to identify the match. |

Both URLs must omit credentials and explicit ports. The attribution page can use a separate hostname. Include any source credit and license information on the linked page.

## Connect your service

Inside `search`, call your HTTPS API with `host.request(method, url, body?, headers?)`. It returns the status code and response body. Encode parameter values with `host.urlencode` and decode JSON with `host.json_decode`. Handle your API's no-match response with `{}` and raise an error for an unexpected response. [Shared network contract](plugin.md#lua-runtime-and-network-access)

Lua HTTP requests require HTTPS. Image downloads use a separate HTTPS policy with the image host list and up to four redirects. The bundled provider shows how to use resolved Wikidata IDs and return Commons thumbnails with their original source pages. [Image download adapter](../../Airmedy/Infrastructure/Artwork/ArtistArtworkHTTP.swift) · [Wikimedia manifest](../../Airmedy/Resources/ArtistArtworkPlugins.bundle/wikimedia/plugin.json) · [Wikimedia Lua script](../../Airmedy/Resources/ArtistArtworkPlugins.bundle/wikimedia/main.lua)

The host helper functions are shared with lyrics providers. Here, `host.installation_id` belongs to the artist artwork plugin root and is shared by its providers. [Host helper reference](lyrics-provider.md#connect-your-service)

## Package, install and test

From inside `example-artist-artwork`, create a ZIP with both files at its root.

```sh
zip ../example-artist-artwork.zip plugin.json main.lua
unzip -l ../example-artist-artwork.zip
```

1. In Airmedy, open **Settings → Integrations → Artist Artwork**, select **Install ZIP** and choose the archive. Confirm that the provider is installed and enabled.
2. Open an artist in the library and open the artwork editor from the artist image. Search for **Example Artist** and check that the candidate appears with your provider's name. The placeholder image URL will fail to load. Search for a different name to check the clean miss. Temporarily disable other providers if you need to isolate this plugin.
3. With real URLs in the fixture, verify that the thumbnail loads and the source link opens the attribution page. Select the image, check the preview and save it.
4. To test automatic lookup, enable it under **Artist Artwork** and open an artist without a saved image or a previous lookup attempt. Airmedy tries enabled providers in the order shown in settings.

## Read debug logs

Filter the [debug log](plugin.md#read-debug-logs) for `category=artist-artwork`.

The app logs provider IDs, candidate counts and search duration. It also logs HTTP hosts, statuses and failures for Lua requests and image downloads. Check the provider response to see whether the search returned candidates, then check the image download entries if a thumbnail or preview fails to load.

