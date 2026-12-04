# Mobile pairing and library sync

Pairing establishes trust between a Mac and an Android device. The app-scoped `PairingService` owns desktop approval and broker lifetime. `MobileLibrarySyncService` uses the paired identities to copy a Mac library selection to Android for offline playback. It owns preparation, the live HTTP snapshot and desktop progress. SQLite stores plan history and receipts. Android owns the downloaded files and activates the new mirror in Room. [Mac composition](../../Airmedy/App/AppBootstrap.swift) · [Sync service](../../Airmedy/Application/MobileSync/MobileLibrarySyncService.swift) · [Android mirror](../../mobile/androidApp/src/main/kotlin/me/misa198/airmedy/sync/SyncDatabase.kt) · [Mobile setup](../../mobile/README.md)

## Pairing

### Identity and key ownership

Pairing and library sync share the embedded MQTT broker and each device's Ed25519 identity. The Mac stores its private key in a generic password item through `/usr/bin/security`, so replacing the app leaves the Keychain caller unchanged. Release uses service `misa198.airmedy.mobile-pairing`, Debug uses `misa198.airmedy-dev.mobile-pairing`, and both use account `desktop-ed25519`. Other processes running as the same macOS user can invoke the same tool to read the key. SQLite stores the Mac UUID and public key in `pairing_identity` and each approved Android UUID and public key in `paired_mobile_devices`. Android keeps its UUID and Ed25519 seed in Pairing DataStore, with the seed encrypted using an AES-GCM key from Android Keystore. The same DataStore holds one approved desktop binding with the desktop UUID, public key, name and QR endpoint, plus the last verified route for that desktop. Each device signs with its own private key and verifies peer messages with the peer's public key. [Mac key store](../../Airmedy/Infrastructure/MobileSync/KeychainPairingKeyStore.swift) · [SQLite trust records](../../Airmedy/Infrastructure/SQLite/SQLiteMobileSync.swift) · [Android pairing preferences](../../mobile/androidApp/src/main/kotlin/me/misa198/airmedy/pairing/PairingPreferences.kt)

On upgrade, the Mac imports the existing `mobile-pairing/desktop-ed25519` file and removes it only after reading back identical bytes from Keychain. For example, a paired Pixel keeps trusting the same desktop public key after upgrade. If the keys differ or Keychain access fails, pairing reports a failure and keeps the file. An older build that still expects the file cannot read the migrated key. Test hosts with an explicit database URL still use a file under their test data directory.

If the Mac key is missing and a trusted device still exists, pairing startup fails and preserves the trust records. Once the trust table is empty, the service can adopt a new key while keeping its stored desktop UUID. Pairing startup failure leaves the player available and Settings offers Retry. [Identity loading](../../Airmedy/Application/MobileSync/PairingService.swift) · [Mobile Devices settings](../../Airmedy/Presentation/Settings/MobileDevicesSettingsView.swift) · [Missing-key tests](../../AirmedyTests/MobileSyncTests.swift)

### First pairing from a QR code or link

The Mac shows the QR and copyable link in Settings › Mobile Devices. Android opens the QR or link in Sync Settings. Both carry an `airmedy://pair/v2` URI with `host`, `port`, `desktop_id`, `desktop_name` and `public_key`. Android requires an IPv4 address, a valid port, a lowercase desktop UUID and a 32-byte public key. Omitted `desktop_name` defaults to `Airmedy Desktop`. A phone with a saved desktop binding must unpair before starting another pairing. [Mac settings](../../Airmedy/Presentation/Settings/MobileDevicesSettingsView.swift) · [Android link entry point](../../mobile/androidApp/src/main/kotlin/me/misa198/airmedy/MainActivity.kt) · [QR parser](../../mobile/sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/pairing/PairingProtocol.kt) · [Android pairing use case](../../mobile/sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/pairing/MobilePairingUseCase.kt)

```mermaid
sequenceDiagram
    autonumber
    actor U as Android user
    participant A as MobilePairingUseCase
    participant B as Mac MQTT broker
    participant P as PairingService
    actor D as Mac user
    U->>A: Scan QR or open pairing link
    A->>B: Connect and subscribe to response topic
    A->>B: Publish signed pair.request
    B->>P: Deliver request
    P->>P: Verify request and record pending approval
    P-->>D: Display device name and key fingerprint
    alt Approved
        D->>P: Approve
        P->>P: Save trusted mobile in SQLite
        P->>B: Publish signed approved response
        B-->>A: Deliver pair.response
        A->>A: Verify response and save desktop binding
        A-->>U: Show paired desktop
    else Rejected or pending request expires
        opt User rejects before expiration
            D->>P: Reject
        end
        P->>B: Publish signed rejected or expired response
        B-->>A: Deliver pair.response
        A-->>U: Report rejection or expiration
    end
```

For example, when a new Pixel requests pairing, its signed request proves possession of the supplied key. The Mac user sees the device name and fingerprint and supplies the approval that commits trust. A request signed with a different key for an existing mobile UUID also requires approval. The Mac ignores malformed, stale and invalidly signed requests. Pending requests expire after two minutes, resolved request IDs are remembered for ten minutes, and Android waits up to 135 seconds after publishing. If the Mac commits approval and Android misses the response, Android can send a new request. The same mobile UUID and public key receive automatic approval, with `lastSeenAt` refreshed. [Mac request and approval handling](../../Airmedy/Application/MobileSync/PairingService.swift) · [Pairing policy](../../Airmedy/Domain/MobileSync/MobilePairing.swift) · [Android MQTT exchange](../../mobile/androidApp/src/main/kotlin/me/misa198/airmedy/pairing/HiveMqPairingTransport.kt)

### Pairing v2 messages

| Message | MQTT topic | Fields |
| --- | --- | --- |
| `pair.request` | `airmedy/pairing/v2/<desktop-id>/request` | `version`, `type`, `request_id`, `desktop_id`, `desktop_public_key`, `mobile_id`, `mobile_name`, `mobile_platform`, `mobile_public_key`, `nonce`, `issued_at`, `signature` |
| `pair.response` | `airmedy/pairing/v2/<desktop-id>/response/<mobile-id>` | `version`, `type`, `request_id`, `decision`, `desktop_id`, `desktop_nonce`, `issued_at`, `signature` |

Pairing signs a binary stream starting with `airmedy.mobile-pairing.request.v2` or `airmedy.mobile-pairing.response.v2`, then the version byte and message type. Strings and byte arrays have big-endian 16-bit length prefixes. `issued_at` is a big-endian signed 64-bit Unix millisecond timestamp, checked within five minutes on each receiving side. JSON uses unpadded base64url for 32-byte public keys and nonces and 64-byte signatures. The response signature covers the decision, both device IDs and keys, and both nonces. Android reconstructs it using the original request and the desktop key from the QR. [Swift signing stream](../../Airmedy/Application/MobileSync/PairingProtocol.swift) · [Kotlin signing stream](../../mobile/sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/pairing/PairingProtocol.kt) · [Response validation](../../mobile/sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/pairing/MobilePairingUseCase.kt)

For example, Android sends a `pair.request` with request ID `bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb`. After approval, the Mac echoes that ID and supplies its own nonce. The example uses placeholders for binary data and a timestamp within the pairing attempt. A response with a different request ID leaves Android unpaired even if the desktop ID matches. [Android pairing fixture](../../mobile/sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/pairing/MobilePairingUseCaseTest.kt)

```json
{
  "version": 2,
  "type": "pair.response",
  "request_id": "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb",
  "decision": "approved",
  "desktop_id": "01234567-89ab-cdef-0123-456789abcdef",
  "desktop_nonce": "<32-byte nonce, base64url>",
  "issued_at": 1795395723000,
  "signature": "<64-byte desktop signature, base64url>"
}
```

### Reconnect when the Mac address changes

Reconnection needs no user action. While its broker runs, the Mac keeps an `_airmedy-pair._tcp` Bonjour record registered with the fixed instance name `Airmedy`. TXT v2 carries `v=2`, `ip`, `port` and `id`. The record never carries the desktop UUID, a key or authorization. The `id` token is `base64url(SHA-256("airmedy-discovery-v1" ‖ desktop public key)[0..<16])` without padding, so only a device holding the public key from the QR can match it. The address is the first ordinary LAN IPv4 route (no VPN or link-local). Mobile Devices settings shows the discovery state instead of a Broadcast control. [Mac advertiser](../../Airmedy/Infrastructure/MobileSync/LocalNetwork.swift) · [Token](../../Airmedy/Application/MobileSync/PairingProtocol.swift) · [Mobile Devices settings](../../Airmedy/Presentation/Settings/MobileDevicesSettingsView.swift)

`PairingService` owns the record's lifetime:

- **Broker start or Retry.** Registers the record. A failure (no LAN address or registration error) shows Not discoverable with Retry and does not affect the broker.
- **Network path change.** Once changes settle for about a second, closes sync sessions accepted on a local IPv4 address the Mac no longer has, so those devices show Offline at once, then re-registers so `ip` follows the current address.
- **Sleep.** Withdraws the record so a Bonjour Sleep Proxy never wakes the Mac for Android. Wake re-registers it.
- **Shutdown.** Withdraws the record.

[Discovery lifecycle](../../Airmedy/Application/MobileSync/PairingService.swift) · [Network and power events](../../Airmedy/Infrastructure/MobileSync/LocalNetwork.swift)

Android reconnects only while the app is visible. Triggers are app start or foreground, default-network availability or address change, loss of a connected session and opening Sync Settings. After about 750 ms of quiet, Android tries the last route on which the desktop accepted a session, falling back to the QR route, with one attempt and no background retries. In parallel it browses DNS-SD for at most 15 seconds. It accepts a valid IPv4 route only when `v=2`, the token matches the stored desktop key and the TXT and service ports agree, and then connects with retries. A connected session stops discovery and retries. Android uses a 15-second MQTT keep-alive, so a peer that vanishes without closing the connection shows Offline within about 30 seconds on either side; the Mac broker drops a session after 1.5 keep-alive intervals. While visible, Android closes its session as soon as the default network it used is lost or replaced and then reconnects on the new one, unless a foreground transfer owns the session. Hiding the app stops discovery. An open session stays open for 5 minutes in the background, then closes so MQTT keep-alives stop waking the radio. It stays open without a time limit while a foreground sync runs, a playlist reconciliation is handled or the Mac prepares a plan. When that hold ends in the background, the full 5-minute timeout starts again. A closed session reconnects when the app returns to the foreground. Each connected route is stored as the verified route for that desktop, apart from the QR endpoint, and Unpair clears it. Android 17 and newer require Local Network permission for pairing and reconnection. Removing permission stops LAN work and preserves pairing and offline music. Android builds from before TXT v2 cannot use the record and still reconnect through the QR route. [Android discovery](../../mobile/androidApp/src/main/kotlin/me/misa198/airmedy/pairing/TrustedDesktopDiscovery.kt) · [Android connection state](../../mobile/androidApp/src/main/kotlin/me/misa198/airmedy/SyncViewModel.kt) · [Verified route](../../mobile/androidApp/src/main/kotlin/me/misa198/airmedy/pairing/PairingPreferences.kt) · [Android permission behavior](../../mobile/README.md)

```mermaid
sequenceDiagram
    participant P as PairingService
    participant A as Android app and MQTT client
    participant B as Mac MQTT broker
    P-->>A: Keep Bonjour record registered (re-registered on network change)
    Note over A: Foreground or network change while offline
    A->>B: Try last verified route (else QR route) once
    A->>A: Browse _airmedy-pair._tcp for up to 15 s and match token
    A->>B: Connect at the discovered endpoint with sync hello
    B-->>P: Report compatible session
    P->>P: Check current trust and mark device online
    A->>A: Stop discovery and store verified route
```

### Revoke a trusted device

Revoking a Pixel in Mac Settings removes its trust record before disconnecting its MQTT session. The Mac then cancels any sync work for that device. Later HTTP requests from the old binding fail authorization with `401`. The Android binding and downloaded mirror stay on the phone. To pair again, explicitly Unpair in Android Sync Settings and scan a fresh QR. Android Unpair stops the sync service, clears the mirror and removes the desktop binding while preserving the Android UUID and signing key. Android Unpair is local, so if the Mac still trusts that same UUID and key, the next pairing request can be auto-approved. [Mac revocation](../../Airmedy/Application/MobileSync/PairingService.swift) · [Sync cancellation wiring](../../Airmedy/App/AppBootstrap.swift) · [HTTP authorization](../../Airmedy/Application/MobileSync/MobileLibrarySyncService.swift) · [Android Unpair](../../mobile/androidApp/src/main/kotlin/me/misa198/airmedy/SyncViewModel.kt) · [Android mirror cleanup](../../mobile/androidApp/src/main/kotlin/me/misa198/airmedy/MainActivity.kt)

```mermaid
sequenceDiagram
    autonumber
    actor U as Mac user
    participant P as PairingService
    participant S as SQLite
    participant B as Mac MQTT broker
    participant A as Android MQTT client
    participant L as MobileLibrarySyncService
    U->>P: Revoke device
    P->>S: Delete trusted mobile record
    P->>B: Disconnect device session
    B-->>A: Close session if connected
    P->>L: Cancel device sync work
    P-->>U: Publish updated trusted devices
    opt Android reconnects with the old binding
        A->>B: Open compatible MQTT session
        B-->>P: Report session
        P->>S: Look up current trust
        S-->>P: Device absent
        P->>B: Disconnect device session
    end
```

[Library sync](#sync-architecture) uses the established device identities. The transfer checks current trust and uses the paired keys for [wire authorization](#wire-authorization-and-acknowledgements).

## Sync architecture

```mermaid
flowchart LR
    Mac["Mac sync service"] -->|"Signed requests"| Broker["Embedded MQTT broker"]
    Broker -->|"Requests"| Android["Android sync client"]
    Android -->|"Signed results and receipts"| Broker
    Broker -->|"Results and receipts"| Mac
    Android -->|"Signed HTTP pulls and uploads"| HTTP["Mac sync HTTP server"]
    HTTP -->|"Authorize request and resolve snapshot"| Mac
    Mac -->|"Persist plans and receipts"| SQLite["Mac SQLite"]
    Android -->|"Stage assets and activate mirror"| Room["Android Room and local files"]
```

For example, an asset receipt updates Mac progress for the active plan. The
Android client can still be staging files at that point. It activates the
mirror in Room before sending the completion receipt that completes the Mac
plan.
[Mac sync service](../../Airmedy/Application/MobileSync/MobileLibrarySyncService.swift) ·
[MQTT broker](../../Airmedy/Infrastructure/MobileSync/MQTTSyncBroker.swift) ·
[Android transfer](../../mobile/sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/sync/LibrarySync.kt) ·
[Android mirror](../../mobile/androidApp/src/main/kotlin/me/misa198/airmedy/sync/SyncDatabase.kt)

## Scope and snapshot identity

In Settings › Mobile Devices, the Sync screen restores the last plan’s selection and shows progress from the service’s update stream. The model enables Sync when the device is online, a local address is available, the selection is valid for the UI and no transfer or preparation is in progress. The service checks trust and normalizes the selected IDs before reconciliation and again afterward. [Sync screen model](../../Airmedy/Presentation/Settings/MobileLibrarySyncView.swift) · [Scope and plan](../../Airmedy/Domain/MobileSync/MobileLibrarySync.swift) · [SQLite selection](../../Airmedy/Infrastructure/SQLite/SQLiteMobileSync.swift)

| Scope kind | Tracks selected | Playlists included in addition to Favorites |
| --- | --- | --- |
| `all` | Every library track. `selected_ids` is empty. | All regular and smart playlists. |
| `artists` | Tracks credited to any selected track artist or album artist. | None. |
| `albums` | Tracks on selected albums, ordered within each album by disc and track number. | None. |
| `genres` | Tracks linked to any selected genre. | None. |
| `playlists` | Tracks in selected manual playlists, deduplicated in selected playlist ID and membership order. | The selected manual playlists. |

Scope uses sorted, unique library IDs. Favorites is included in every manifest, with membership derived from the track favorite flag. Every playlist's ordered `track_ids` is filtered to the transferred tracks. Android stages incoming playlists together with its local playlist edits. [SQLite export](../../Airmedy/Infrastructure/SQLite/SQLiteMobileSync.swift) · [Android staging](../../mobile/androidApp/src/main/kotlin/me/misa198/airmedy/sync/SyncDatabase.kt)

Each plan has a new `plan_id`. Its manifest declares `version`, `plan_id`, `revision`, `scope` (`kind` and `selected_ids`), `tracks`, `playlists`, `lyrics`, `analysis`, `library_analysis_enabled` and `assets`. `revision` hashes the manifest with an empty revision field. The signed `manifest_hash` hashes the final bytes that Android receives. Track and album documents preserve `release_date` and `original_date` as partial dates, with empty values for unknown dates. Lyrics and analysis are keyed by track ID, and Android uses `library_analysis_enabled` to gate Mood Radio. Asset entries carry `id`, `kind`, `sha256` and byte `size`. An `audio:<track-id>` or `artwork:<key>` resolves through the active snapshot on the Mac. Desktop paths stay on the Mac. [Snapshot creation](../../Airmedy/Application/MobileSync/MobileLibrarySyncService.swift) · [Date rules](../metadata/README.md) · [Android manifest model](../../mobile/sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/sync/LibrarySync.kt)

## From Sync to an active Android library

Every Sync starts with reconciliation, even when Android has no pending playlist edits. Android can use a `dataSync` foreground service to keep its app-owned MQTT session awake while the Mac prepares the plan. The Mac waits up to 30 seconds for the signed reconciliation result. Android’s foreground wait for a plan can last up to 10 minutes and also ends on session loss or reconciliation failure. When the plan arrives, the foreground service takes over the transfer and returns the borrowed session to the app after the transfer. If preparation fails or is cancelled after the reconciliation request, the Mac publishes a signed `library.sync.aborted` best effort. Android verifies it and ends the wait at once instead of waiting for the 10-minute limit. [Android entry point](../../mobile/androidApp/src/main/kotlin/me/misa198/airmedy/MainActivity.kt) · [Foreground service](../../mobile/androidApp/src/main/kotlin/me/misa198/airmedy/sync/LibrarySyncService.kt) · [Mac preparation](../../Airmedy/Application/MobileSync/MobileLibrarySyncService.swift)

```mermaid
sequenceDiagram
    autonumber
    actor U as Mac user
    participant M as MobileLibrarySyncService
    participant A as Android sync client
    participant R as Android Room mirror
    U->>M: Sync selected scope
    M->>A: MQTT signed reconciliation request
    opt Pending playlist covers
        A->>M: HTTP upload covers
    end
    A->>M: HTTP submit playlist mutations
    M-->>A: Per-mutation outcomes
    A->>M: HTTP submit listening history
    M-->>A: Signed merged history
    A->>M: MQTT signed reconciliation result
    M->>M: Build snapshot and save active plan in SQLite
    M->>A: MQTT signed plan request
    A->>M: HTTP fetch manifest
    M-->>A: Manifest bytes
    A->>A: Verify manifest and check capacity
    alt Insufficient storage
        A->>M: MQTT signed storage receipt
        M->>M: Supersede plan and publish byte shortfall
    else Enough storage
        A->>R: Stage manifest and link cached content
        loop Each batch of assets
            opt Content missing
                A->>M: HTTP fetch missing content
                M-->>A: Asset bytes and digest header
                A->>R: Verify and stage files
            end
            A->>M: MQTT signed receipt for each asset ID
        end
        A->>R: Activate mirror in one transaction, then clean up
        A->>M: MQTT signed completion receipt
        M->>M: Mark plan complete and publish progress
    end
```

Reconciliation runs before the library snapshot so accepted edits can appear in that transfer. Android uploads covers before the mutation batch. The Mac commits edits with the mutation ledger and conflict watermark, so a retried mutation ID can return `duplicate` without applying the edit twice. Mutations respect the selected playlist scope, with separate rules for track Favorites and Favorites artwork. A valid mobile playlist creation can expand an explicit playlist selection. Listening exchange is device-wide. The Mac imports only rows owned by the authenticated Android ID, then returns a signed merged history. It rejects the whole submission when an owned row breaks a validation rule, such as ending more than five minutes after the Mac's clock, and logs the first broken row. The mobile clients send only raw sessions and attempts with a positive start, an end no earlier than the start, and an end no later than the device's current time. Rows recorded while the device clock was set ahead stay local, so they cannot block sync. Android publishes the signed reconciliation result before acknowledging the mutation outcomes in Room. These exchanges can commit before the library transfer begins. [Scope rules](../../Airmedy/Domain/MobileSync/MobileLibrarySync.swift) · [SQLite reconciliation](../../Airmedy/Infrastructure/SQLite/SQLiteMobileSync.swift) · [Android reconciliation coordinator](../../mobile/sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/sync/PlaylistSync.kt) · [Android reconciliation transport](../../mobile/androidApp/src/main/kotlin/me/misa198/airmedy/sync/AndroidPlaylistReconciliation.kt)

## Wire authorization and acknowledgements

The embedded MQTT broker checks compatibility at CONNECT. The hello carries build and protocol range information and can require a minimum peer build. A refused incompatible session leaves the device paired. After a compatible connection, `PairingService` checks current trust before marking the device online. Topic ACLs bind the session to the desktop and mobile IDs in its client ID. Android advertises `lyrics=extended` in the CONNECT user name. For that session the Mac can include SPL, YRC, QRC, LYL, LYS and LQE under their original format identifiers. For example, a selected `Song.yrc` arrives as `"format":"YRC"` with source `local-yrc`. With an older client, the Mac selects a legacy-compatible source and sends SPL as LRC. Older desktops ignore the capability field. Signed sync messages and HTTP requests are verified separately with the paired keys. [Broker](../../Airmedy/Infrastructure/MobileSync/MQTTSyncBroker.swift) · [Pairing service](../../Airmedy/Application/MobileSync/PairingService.swift) · [Android MQTT session](../../mobile/androidApp/src/main/kotlin/me/misa198/airmedy/pairing/HiveMqSyncSession.kt)

| Surface | v1 contract |
| --- | --- |
| Plan announcement | Mac publishes `library.sync.request` on `airmedy/library-sync/v1/<desktop-id>/<mobile-id>/request`. Signed field order is `version`, `type`, `plan_id`, `desktop_id`, `mobile_id`, `manifest_url`, `manifest_hash`, `issued_at`, `signature`. |
| Preparation abort | Mac publishes `library.sync.aborted` on the same topic prefix with `/aborted` when preparation fails or is cancelled between the reconciliation request and the plan announcement. Signed field order is `version`, `type`, `desktop_id`, `mobile_id`, `reason` (`failed` or `cancelled`), `issued_at`, `signature`. Android accepts it only from the paired desktop key within 5 minutes of its clock. A sync client may read only its own `/aborted` topic. Android builds that do not subscribe keep waiting until their own limit. |
| Transfer receipts | Android publishes `library.sync.receipt` on the same topic prefix with `/receipt`. Signed field order is `version`, `type`, `plan_id`, `mobile_id`, `asset_id`, `complete`, optional `error_code`, `required_bytes`, `available_bytes`, then `issued_at`, `signature`. Progress names an asset with `complete: false`. Completion uses an empty `asset_id` and `complete: true`. A storage receipt uses an empty `asset_id`, `complete: false`, `insufficient_storage` and both byte counts. |
| Reconciliation | `airmedy/playlist-sync/v1/<desktop-id>/<mobile-id>/request` and `/result` carry signed messages tied to a `reconciliation_id`. Signed HTTP requests use the reconciliation endpoints for covers, mutations and listening. |
| HTTP pulls | `GET /mobile-sync/v1/plans/<plan-id>/manifest` or `/mobile-sync/v1/plans/<plan-id>/assets/<asset-id>` resolves only for the authenticated device's current active plan. The asset digest is returned in `X-Airmedy-SHA256`. Android checks the header, downloaded bytes and size before staging the file. |

Signed MQTT JSON uses compact field order and an empty `signature` when computing the Ed25519 signature, then encodes the signature as unpadded base64url. `issued_at` is Unix milliseconds and is checked against a five-minute clock window. HTTP uses `X-Airmedy-Mobile-ID`, `X-Airmedy-Timestamp`, `X-Airmedy-Nonce` and `X-Airmedy-Signature`. The signing input joins the method, escaped path, lowercase SHA-256 body hash, RFC 3339 timestamp and nonce with newlines. The Mac checks current trust and timestamp freshness and rejects nonce reuse within its per-device replay window. [Swift wire encoding](../../Airmedy/Application/MobileSync/MobileSyncProtocol.swift) · [Kotlin wire encoding](../../mobile/sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/sync/LibrarySync.kt) · [HTTP puller](../../mobile/androidApp/src/main/kotlin/me/misa198/airmedy/sync/AndroidLibrarySyncPuller.kt)

The Mac counts distinct asset IDs per active plan in SQLite. Duplicate asset receipts leave progress unchanged, and receipts for an earlier plan cannot advance its replacement. Only a matching completion receipt marks the Mac plan complete, including for a plan with zero assets. Android sends it after activation and cleanup. If that publish fails, Android may already have activated the mirror while the Mac still has an unfinished plan. [Receipt handling](../../Airmedy/Application/MobileSync/MobileLibrarySyncService.swift) · [SQLite receipt storage](../../Airmedy/Infrastructure/SQLite/SQLiteMobileSync.swift) · [Android activation order](../../mobile/sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/sync/LibrarySync.kt)

### v1 contract example

A Mac exports one track, `track-1`, from the selected album `album-1`. The identifiers are shortened for readability. Values in angle brackets are placeholders. Both sides use compact JSON with `signature` set to `""` as the MQTT signing input.

#### Announce the plan

After reconciliation, the Mac publishes on `airmedy/library-sync/v1/desktop-1/mobile-1/request`.

```json
{
  "version": 1,
  "type": "library.sync.request",
  "plan_id": "plan-1",
  "desktop_id": "desktop-1",
  "mobile_id": "mobile-1",
  "manifest_url": "http://192.168.1.10:8080/mobile-sync/v1/plans/plan-1/manifest",
  "manifest_hash": "<sha256 of the complete manifest bytes>",
  "issued_at": 1795395723000,
  "signature": "<desktop signature>"
}
```

#### Verify the manifest and pull the asset

Android verifies the manifest against `manifest_hash`. This excerpt shows the selected album and the manifest's only asset, using the 11-byte fixture `audio bytes` from the Mac sync test.

```json
{
  "scope": {
    "kind": "albums",
    "selected_ids": ["album-1"]
  },
  "assets": [
    {
      "id": "audio:track-1",
      "kind": "audio",
      "sha256": "ef71589075ccf9332917b0d8d711d1a8d205560f96842f9221de70e6c29454e0",
      "size": 11
    }
  ]
}
```

If the content is missing locally, Android signs the following HTTP input with its paired key, using the exact escaped path and no trailing newline. The third line is the hash of the empty GET body. The request sends the timestamp, fresh nonce and signature in the HTTP headers above. Android checks the returned `X-Airmedy-SHA256`, the hash of the body and the byte count against the manifest entry.

```text
GET
/mobile-sync/v1/plans/plan-1/assets/audio:track-1
e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855
2026-11-23T01:02:04Z
<fresh nonce>
```

#### Report progress and completion

Android publishes both receipts on `airmedy/library-sync/v1/desktop-1/mobile-1/receipt`. The asset receipt advances Mac progress to 1 of 1.

```json
{
  "version": 1,
  "type": "library.sync.receipt",
  "plan_id": "plan-1",
  "mobile_id": "mobile-1",
  "asset_id": "audio:track-1",
  "complete": false,
  "issued_at": 1795395725000,
  "signature": "<mobile signature>"
}
```

After activating the Room mirror and running cleanup, Android sends the final receipt with an empty `asset_id`. The Mac marks the plan complete.

```json
{
  "version": 1,
  "type": "library.sync.receipt",
  "plan_id": "plan-1",
  "mobile_id": "mobile-1",
  "asset_id": "",
  "complete": true,
  "issued_at": 1795395726000,
  "signature": "<mobile signature>"
}
```

#### Report insufficient storage

If the capacity check finds zero bytes available for the missing asset, Android sends this receipt before staging the manifest. The Mac supersedes the plan and shows the shortfall. [Mac wire and transfer tests](../../AirmedyTests/MobileSyncTests.swift) · [Android protocol tests](../../mobile/sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/sync/LibrarySyncProtocolTest.kt)

```json
{
  "version": 1,
  "type": "library.sync.receipt",
  "plan_id": "plan-1",
  "mobile_id": "mobile-1",
  "asset_id": "",
  "complete": false,
  "error_code": "insufficient_storage",
  "required_bytes": 11,
  "available_bytes": 0,
  "issued_at": 1795395724000,
  "signature": "<mobile signature>"
}
```

## Cancellation, storage and retry

- **Mac cancellation.** Cancel stops preparation and supersedes the active plan. Losing the trusted MQTT session or revoking the device invokes the same cleanup. Revocation removes trust before disconnecting the session. Subsequent HTTP requests need current trust and an active snapshot. Android treats an HTTP `404` during a pull as superseded. A Mac restart supersedes persisted active plans because the live snapshots were process-local. [App wiring](../../Airmedy/App/AppBootstrap.swift) · [Mac sync service](../../Airmedy/Application/MobileSync/MobileLibrarySyncService.swift) · [Pairing service](../../Airmedy/Application/MobileSync/PairingService.swift) · [Android puller](../../mobile/androidApp/src/main/kotlin/me/misa198/airmedy/sync/AndroidLibrarySyncPuller.kt)
- **Android interruption.** Losing Local Network permission stops active sync and preserves downloaded music and pairing. Unpairing from Android stops the service and clears the mirror. An interruption before Room activation can leave staged, verified assets available for reuse while the previous mirror remains active. Activation requires every asset, switches the active plan in a Room transaction and is followed by cleanup of stale rows and unreferenced files. On successful sync, Android stops playback and clears the queue if the current track was removed. [Android cancellation entry points](../../mobile/androidApp/src/main/kotlin/me/misa198/airmedy/MainActivity.kt) · [Foreground service](../../mobile/androidApp/src/main/kotlin/me/misa198/airmedy/sync/LibrarySyncService.kt) · [Room transaction](../../mobile/androidApp/src/main/kotlin/me/misa198/airmedy/sync/SyncDatabase.kt)
- **Capacity and retry.** Android counts each missing `(sha256, size)` once and compares the total with allocatable bytes before staging. A signed storage shortfall supersedes the plan and surfaces required and available bytes on the Mac. A retry from the Mac reconciles again and creates a fresh plan, even for the same scope. Replacing an active plan with a different scope at the service boundary requires explicit `replace`. Android can reuse verified files referenced by active or staged records when the digest and size match. [Android coordinator](../../mobile/sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/sync/LibrarySync.kt) · [Room asset reuse](../../mobile/androidApp/src/main/kotlin/me/misa198/airmedy/sync/SyncDatabase.kt) · [Mac plan replacement](../../Airmedy/Application/MobileSync/MobileLibrarySyncService.swift)

## Verification

`MobileSyncTests` covers private key persistence, missing-key handling with existing trust, signed approval, same-key auto-approval and rejection of forged or stale requests. Android's `MobilePairingUseCaseTest` covers v2 QR parsing, request topics and persistence after approval with a test identity provider. `MobileSyncTests` also covers discovery registration, re-registration after path changes, sleep withdrawal, recoverable advertise failures and the shared token vector. `PairingBroadcastResolverTest` covers matching and malformed TXT v2 records, and `DiscoveryTokenTest` checks the Android token against the same vector. `MobileSyncTests` checks that a path change closes sessions on vanished addresses. `DefaultNetworkTrackerTest` checks default-network loss detection. `SyncViewModelTest` covers foreground and network triggers, closing the session on network loss, coalescing, the bounded discovery window, verified-route preference, reconnection after session loss, the background idle timeout and the holds that pause it. For pairing changes, verify first approval, rejection, reconnection after an address change (including Mac sleep and wake) and revocation with a supported Android client. [Mac pairing tests](../../AirmedyTests/MobileSyncTests.swift) · [Android pairing tests](../../mobile/sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/pairing/MobilePairingUseCaseTest.kt) · [Android discovery tests](../../mobile/sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/pairing/PairingBroadcastResolverTest.kt)

`MobileSyncTests` exercises signed JSON, scope rules, the SQLite mutation ledger, plan and receipt handling, broker ACLs and compatibility, and HTTP streaming. It also checks that a cancelled or failed preparation after reconciliation sends a signed abort notice and that an earlier rejection sends none. Android's `LibrarySyncProtocolTest` checks wire encoding, abort verification, activation before completion, duplicate content reuse and failed batches. `LibrarySyncServiceTest` and `SyncAssetCacheTest` cover foreground service behavior and cache reuse at the Android boundary. [Mac tests](../../AirmedyTests/MobileSyncTests.swift) · [Android protocol tests](../../mobile/sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/sync/LibrarySyncProtocolTest.kt) · [Android service tests](../../mobile/androidApp/src/test/kotlin/me/misa198/airmedy/sync/LibrarySyncServiceTest.kt) · [Android cache tests](../../mobile/androidApp/src/test/kotlin/me/misa198/airmedy/sync/SyncAssetCacheTest.kt)

For a runtime protocol change, verify against a supported Android client on the LAN. Exercise a narrowed scope, interruption before activation, fresh-plan retry with cached assets, insufficient storage and revoked trust. Check the activated offline library on Android and the corresponding terminal status on the Mac. [Verification guide](../../.agents/skills/airmedy-verify/references/VERIFICATION.md)
