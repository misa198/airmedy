# MusicBrainz

`AppBootstrap` owns one MusicBrainz service for the macOS app. Callers can ask
it to match an Artist or a Track's recording. Creating the service makes no
network requests. [Composition](../../Airmedy/App/AppBootstrap.swift) ·
[Matching](../../Airmedy/Application/MusicBrainz/MusicBrainzService.swift)

```mermaid
flowchart LR
    Caller --> Service[MusicBrainz service]
    Service --> Cache[SQLite response cache]
    Service -->|Cache miss| Pool[Shared request queue]
    Pool --> API[MusicBrainz API]
```

## Matching

Recording lookup uses the Recording MBID first, then ISRC, then title and
track artist. An Artist MBID can narrow recording search to the credited
artist. Artist lookup uses the Artist MBID when available and searches by
name or alias otherwise. When an identifier returns no result, the service
tries the next query for which it has enough metadata.

An MBID can match directly when the caller's metadata does not conflict.
An ISRC can match only when it yields a single recording with matching
title and artist credit. Name searches return ranked candidates. For
example, a query for "Song" puts a recording titled "Song" before "Song
(Live)", even when the live recording has a higher search score. Recording
ranking also uses artist credit, album title and duration when present. An
empty search returns `notFound`. Invalid input, decoding failures and HTTP
errors follow the throwing path.

## Artist artwork

The [artist artwork plugin service](../artist-artwork-plugins/README.md#lua-api-v1)
uses a dedicated artist lookup when a manifest declares
`requires_musicbrainz`. A supplied MBID limits the lookup to that artist.
A name search considers up to five results, placing case-insensitive exact
names first and preserving the search order within each group. For example,
results named `Band (Tribute)`, `BAND` and `Band` are looked up in the order
`BAND`, `Band`, `Band (Tribute)`.

Each artist lookup requests URL relations. A `wikidata` relation with a
Wikidata host and a valid `/wiki/Q…` path can supply a QID. The lookup uses
the same cache and request pool as recording and artist matching. The
library keeps its local artist IDs.

## Response cache

Migration V012 adds `musicbrainz_cache`. A normalized API path and its
sorted query parameters identify each response. Valid responses with results
are cached indefinitely. Migration V014 removes the expiry from existing
positive responses that are still in SQLite, including entries past their
former expiry. A valid empty search or a lookup HTTP 404 is cached for
24 hours. For example, a repeat search with no results during that window
returns `notFound` without a network request. Failures such as HTTP 503
propagate to the caller and leave the cache empty for that request. Cache
read and write failures are logged, and a valid network response can still
be returned. Artist and Track records keep their local identities. The
cache holds API responses independently of any caller's match decision.
[SQLite adapter](../../Airmedy/Infrastructure/SQLite/SQLiteMusicBrainzCache.swift)

## App-wide rate limiting

`AppBootstrap` creates one `MusicBrainzService`, which owns one
`MusicBrainzRequestPool` for Artist and Recording lookups, searches, and
fallback requests. The pool sends one request at a time. Before each send,
it waits until the next allowed start on a monotonic clock, then sets the
next start to 1,100 ms after the current start. If an Artist request starts
at 0 ms and finishes at 200 ms, a queued Recording request starts at
1,100 ms or later. This spacing caps sustained traffic at about 0.91
requests per second per app process. MusicBrainz applies its own average
limit of one request per second per source IP.
[Request pool implementation](../../Airmedy/Application/MusicBrainz/MusicBrainzRequestPool.swift) ·
[App composition](../../Airmedy/App/AppBootstrap.swift) ·
[MusicBrainz rate policy](https://musicbrainz.org/doc/MusicBrainz_API/Rate_Limiting)

HTTP 429 and 503 allow one retry of the same GET in the shared queue. For
example, a 503 with `Retry-After: 3` delays the retry for at least three
seconds. Without that header, the ordinary 1,100 ms spacing applies. If the
second response also fails, its status returns to the caller and any valid
`Retry-After` still delays the next queued request. Cache hits bypass the
queue, and concurrent callers of the same request share the attempt and retry.
Canceling a caller releases its wait while shared work can finish and
populate the cache. On shutdown, the app cancels and drains pending work
before SQLite closes.

## Verification

The focused MusicBrainz suite exercises matching, cached misses and expiry,
the V011 upgrade, concurrent calls, cancellation, and a single rate limit
across Artist and Recording requests. It uses a temporary SQLite database
and controlled HTTP responses. [MusicBrainz tests](../../AirmedyTests/MusicBrainzTests.swift)
