# Artist artwork plugins

Settings → Integrations → Artist Artwork manages Lua providers on macOS. The
[application service](../../Airmedy/Application/Artwork/ArtistArtworkPluginService.swift)
owns installation, removal, enablement and provider priority. Each enabled provider can
return artwork candidates with an image URL and a source page. Use the
application service's `search(providerID:query:)` to query one provider.
Library import and artwork selection have their own [artwork flow](../artwork/README.md).

## Installation and priority

```mermaid
sequenceDiagram
    actor User
    participant Settings
    participant Service as ArtistArtworkPluginService
    participant Files as FileArtistArtworkPluginStore
    participant SQLite as SQLiteStore
    User->>Settings: Choose a provider ZIP
    Settings->>Service: Install archive
    Service->>SQLite: Read provider order
    Service->>Files: Stage and validate provider files
    Files-->>Service: Publish directory and return provider ID
    alt Added ID
        Service->>SQLite: Append provider to saved order
    else ID already in order
        Note over Service: Preserve provider position
    end
    Service-->>Settings: Reload order and status
```

The ZIP uses the [Lyrics Plugins archive layout and limits](../lyrics-plugins/README.md#zip-layout-and-api-v1).
The [artist artwork file store](../../Airmedy/Infrastructure/Artwork/FileArtistArtworkPluginStore.swift)
publishes validated files into `<data directory>/plugins/artist-artwork/<id>/`.
It rejects duplicate installed IDs and revalidates files when listing providers.
The [SQLite settings adapter](../../Airmedy/Infrastructure/SQLite/SQLiteArtistArtworkPlugins.swift)
stores an ordered list of distinct provider IDs and their enabled flags.
The first ID has highest priority. Older lists containing only IDs load
with each provider enabled.

For example, if `backup` is disabled, dragging it above `example` saves the
new position and keeps it disabled. Searching `backup` through the service
returns an empty result before loading Lua or calling MusicBrainz. If its
files go missing, reinstalling its ZIP restores the files at the saved
position with the same enabled flag. Uninstalling removes its files and
preference. New providers start enabled.

Wikimedia ships in the app bundle. Settings includes it at the end of an
existing order and saves its position when the order changes. The ID
`wikimedia` is reserved for the built-in. It can be reordered, and its
files are managed by the app bundle.

The service serializes management operations. File publication and the
SQLite write are separate. A failed write after installation triggers cleanup
of the published files. A failed write after removal leaves a missing entry
that can be uninstalled again.

## Lua API v1

`plugin.json` declares the provider identity and its permitted Lua HTTP destinations. The optional `version` field is a nonblank release string displayed after the provider type in Settings. Omission or `null` leaves the version hidden. Optional `homepage` displays an external link in Settings for HTTP(S) URLs with a host and no credentials; invalid URLs leave the plugin usable. This link does not grant Lua network access.

```json
{
  "api_version": 1,
  "type": "artist_artwork_provider",
  "id": "example",
  "name": "Example Artwork",
  "version": "1.0.0",
  "entry": "main.lua",
  "allowed_hosts": ["example.com"],
  "requires_musicbrainz": false,
  "rate_limits": {
    "example.com": { "min_interval_ms": 1000 }
  }
}
```

`rate_limits` is optional. Each key must be an exact host in `allowed_hosts`.
`min_interval_ms` is a positive integer. In this example Airmedy spaces
request starts to `example.com` by at least one second for this plugin,
including across concurrent searches, fresh Lua states, and redirect hops.
Each plugin and host has its own limit. The state lives in memory for the
app session. Waits count toward the HTTP request and Lua deadlines, and cancellation
interrupts a wait. For example, if a plugin requests a 60-second interval
and searches again after one second, its GET fails before sending when the
next permitted start exceeds its deadline. Unlisted hosts have no
plugin-declared interval. The MusicBrainz middleware uses its own queue.

`main.lua` must return a table with a callable `search` field. The query has
an optional trimmed `artist_name` and an optional lowercase UUID string
`musicbrainz_artist_id`. At least one must be supplied. A provider can use
the MBID for an identity-specific lookup or the name for a text search.

`requires_musicbrainz` is an optional Boolean and defaults to `false`.
With `true`, the service runs the [MusicBrainz artwork lookup](../musicbrainz/README.md#artist-artwork)
before invoking Lua. Each resolved artist gets a separate `search` call in
candidate order with the canonical name, MBID and, when available,
`disambiguation` and `wikidata_id`. An empty lookup returns an empty result.
An upstream error or cancellation ends the search.

Each result requires nonempty strings `artist_name`, `external_id`,
`image_url` and `source_url`. The external ID is scoped to the provider, such
as a person ID or MBID. Both URLs must be absolute HTTPS URLs with a host and
without credentials or a port. Use the source page to preserve attribution
and provenance. Optional `musicbrainz_artist_id` and `disambiguation` fields
can identify artists with the same name.

This offline example returns one result for `{artist_name = "Example Artist"}`
and a clean miss for other queries. The image can live on a separate host,
since the returned URL is data and the plugin host policy applies to Lua requests.

```lua
return {
    search = function(query)
        if query.artist_name ~= "Example Artist" then return {} end
        return {{
            artist_name = "Example Artist",
            external_id = "12345",
            image_url = "https://images.example.com/artist.jpg",
            source_url = "https://example.com/person/12345"
        }}
    end
}
```

Return a dense array of at most 50 candidates in provider order. A Lua error,
invalid array or invalid row fails the call. Query names and result fields
are limited to 8 KiB each.

The [Lua provider](../../Airmedy/Infrastructure/Artwork/LuaArtistArtworkProvider.swift)
runs each validation or search in a fresh sandbox with a 64 MiB memory cap.
Validation has a one-second budget and is offline. Search has a 12-second
budget. During search, `host.installation_id` contains a random UUID stored in
`plugins/artist-artwork/.installation-id` under the app data directory.
All artwork providers see the same UUID across launches. A different app
data directory or the lyrics plugin root has its own UUID. For example, a
provider can include the UUID in its own request header. Offline validation
uses the placeholder UUID.

Inside `search`, `host.request(method, url, body?, headers?)` requires HTTPS.
The adapter checks the exact declared host for every request and GET redirect.
Cancellation also stops an active request. [Shared HTTP contract and limits](../lyrics-plugins/README.md#lua-host-and-network-access)

## Wikimedia

```mermaid
sequenceDiagram
    participant Caller
    participant Artwork as ArtistArtworkPluginService
    participant MB as MusicBrainzService
    participant Lua as Wikimedia Lua
    participant WD as Wikidata
    participant Commons as Wikimedia Commons
    Caller->>Artwork: Search Wikimedia by name or MBID
    Artwork->>MB: Resolve artists and URL relations
    MB-->>Artwork: Artists in candidate order
    loop Each resolved artist
        Artwork->>Lua: Canonical artist and optional QID
        opt QID available
            Lua->>WD: Read P18 claims
            Lua->>Commons: Resolve file thumbnail and source page
        end
        Lua-->>Artwork: Image candidate or empty array
    end
    Artwork-->>Caller: Candidates in order
```

For example, a MusicBrainz artist with QID `Q333` can have a preferred
`Missing.jpg` and a normal `Artist + photo.jpg` in P18. If Commons marks
the preferred file as missing, the provider asks for a 500 px thumbnail of
the normal file. It returns at most one image per MBID with `Q333` as the
external ID, the Commons thumbnail as the image URL, and the Commons file
page as the source. Deprecated claims and unavailable references are
skipped. Other HTTP errors, Action API errors and malformed JSON fail the
search.

## Manual search

The Artist Details image editor prefills the artist's name and lets the user
edit it. Clicking **Search** queries enabled providers in their saved order,
independently of the automatic fetch switch. For example, an alias can return
multiple identities and images for the user to compare. If the first provider
fails, later providers can still contribute results. The grid shows the display
name from the plugin manifest below each image and loads thumbnails as they
come into view using the provider's image host rules.
Closing the dialog cancels pending work. Starting another search cancels the
previous search and its thumbnail loads. Selecting a result changes the draft.
Saving commits it as [manual artwork](../artwork/README.md#selecting-an-artwork-key).

## Automatic lookup

Settings → Integrations → Artist Artwork includes **Automatically fetch
missing artist artwork**, which defaults to off for new and upgraded
libraries. The switch is independent of provider order and enablement.
For example, turning it off leaves saved images visible and stops new
automatic provider calls. A provider call already underway may finish.
Work skipped while off does not consume the artist's automatic lookup.

Artist Details starts the app-scoped [lookup](../../Airmedy/Application/Artwork/ArtistArtworkLookup.swift)
by library artist ID independently of loading artist data. Browsing or
filtering Artists only reads saved artwork. When a lookup saves an image,
the visible row refreshes its thumbnail. The lookup returns existing keys
immediately and shares pending requests for the same ID. At most two
artists can be in flight. A queued request is removed when its last detail
closes. A running lookup can finish after the user opens another artist.
App shutdown cancels and drains the lookups.

For example, if the first enabled provider errors and the second returns
one identity with a matching normalized name, the second provider's first
valid image wins. Results with different names are skipped. Multiple
identities with the same name within a provider cause the lookup to try
the next provider. A failed download or invalid image leaves later images
and providers eligible.

The optional `image_hosts` manifest field lists exact HTTPS hosts for
image downloads and redirects. It defaults to `allowed_hosts`
and does not grant Lua requests access to additional hosts. For example,
Wikimedia can return thumbnails from `thumb.wikimedia.org` or
`upload.wikimedia.org`. Its manifest permits both for image downloads.
Downloads have a 10-second limit, a four-redirect limit, and an 8 MiB size
cap before cache validation.

Migration V013 stores a completion flag on the artist row. On success,
SQLite saves the online key, provider ID, and source URL with the flag in
one conditional update. If artwork appeared or the artist was removed while
the request was running, its data is left alone. Exhausting the enabled
providers also saves completion, including when they all fail. For example,
reopening the app after an empty search leaves the placeholder visible
without triggering another search. With every provider disabled, or when
the lookup is cancelled before committing, the artist remains eligible.

Debug builds log provider request and response summaries under
`artist-artwork`. For example, a plugin HTTP 429 records the host, status,
byte count and elapsed time. Image downloads log the same transfer details.
MusicBrainz network requests use the `musicbrainz` category. Each provider or
HTTP call includes a `request_id` shared by its request and its response or
failure. The logs omit URL paths and query strings, request headers and
response bodies.
Opening Artist Details also logs the library artist ID and whether the
lookup was skipped, queued, joined or cancelled before a provider call.

## Verification

[ArtistArtworkPluginTests](../../AirmedyTests/ArtistArtworkPluginTests.swift)
uses a v10 database, temporary ZIPs and controlled HTTP responses to exercise
migration, persistence, failure recovery and the native Lua interface.
[ArtistArtworkPluginsUITests](../../AirmedyUITests/ArtistArtworkPluginsUITests.swift)
covers ZIP installation, both reorder interactions, relaunch and removal
confirmation. Run `LyricsPluginTests` when changing the shared runtime or file
handling. To exercise the bundled plugin against the live APIs, run
`ArtistArtworkPluginTests/testWikimediaLiveSearch` with
`TEST_RUNNER_AIRMEDY_TEST_WIKIMEDIA_LIVE=1`.

[ArtistArtworkLookupTests](../../AirmedyTests/ArtistArtworkLookupTests.swift)
uses a V012 database and controlled providers to check fallback, deduplication
and persistence. The artwork UI journey controls when a local fixture
download completes to check that artist data is usable first and both
artwork surfaces update in place.
