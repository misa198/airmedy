import CryptoKit
import Network
import XCTest
@testable import Airmedy

/// Ports desktop `pairing/service_test.go` and `mobilesync/service_test.go` regression cases.
final class MobileSyncTests: XCTestCase {
    private let crypto = CryptoKitSyncCrypto()
    private let mobileID = "11111111-1111-4111-8111-111111111111"

    // MARK: Pairing

    func testPairingKeyMigratesToKeychainAndKeepsExistingIdentity() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let item = SystemKeychainItem(service: "misa198.airmedy.pairing.test.\(UUID())",
                                      account: "desktop-ed25519", label: "Airmedy mobile pairing test")
        addTeardownBlock { try item.delete() }
        defer { try? FileManager.default.removeItem(at: directory) }
        let legacy = FilePairingKeyStore(dataDirectory: directory)
        let key = crypto.generatePrivateKey()
        try await legacy.save(key)
        let store = try await makeStore()
        let identity = PairingIdentity(deviceID: UUID().uuidString.lowercased(), publicKey: try crypto.publicKey(for: key))
        try await store.savePairingIdentity(identity)
        try await store.saveTrustedDevice(TrustedMobileDevice(
            deviceID: mobileID, publicKey: Data(repeating: 2, count: 32),
            displayName: "Pixel", platform: "android", pairedAt: Date(), lastSeenAt: Date()))
        let keys = KeychainPairingKeyStore(item: item, dataDirectory: directory)
        let service = PairingService(repository: store, keys: keys, crypto: crypto, broker: FakeBroker(),
                                     advertiser: FakeAdvertiser(), network: FakeNetwork(),
                                     networkEvents: FakeNetworkEvents())
        await service.start()
        let status = await service.status()
        XCTAssertTrue(status.running)
        XCTAssertEqual(status.deviceID, identity.deviceID)
        XCTAssertEqual(status.publicKey, identity.publicKey)
        await service.shutdown()
        let oldKey = try await legacy.load()
        XCTAssertNil(oldKey)
        let reopened = KeychainPairingKeyStore(item: item, dataDirectory: directory)
        let restoredKey = try await reopened.load()
        XCTAssertEqual(restoredKey, key)
        let trusted = try await store.trustedDevice(id: mobileID)
        XCTAssertNotNil(trusted)

        do {
            try await reopened.save(crypto.generatePrivateKey())
            XCTFail("Saving another key must not overwrite the pairing identity")
        } catch CocoaError.fileWriteFileExists {}
    }

    func testPairingKeyMigrationPreservesFileWhenKeychainHasDifferentKey() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let item = SystemKeychainItem(service: "misa198.airmedy.pairing.test.\(UUID())",
                                      account: "desktop-ed25519", label: "Airmedy mobile pairing test")
        addTeardownBlock { try item.delete() }
        defer { try? FileManager.default.removeItem(at: directory) }
        let legacy = FilePairingKeyStore(dataDirectory: directory)
        let key = crypto.generatePrivateKey()
        let keychainKey = crypto.generatePrivateKey()
        let keys = KeychainPairingKeyStore(item: item, dataDirectory: directory)
        try await legacy.save(key)
        try await keys.save(keychainKey)

        do {
            _ = try await keys.load()
            XCTFail("Migration must refuse conflicting keys")
        } catch PairingError.keyMismatch {}

        let retainedKey = try await legacy.load()
        XCTAssertEqual(retainedKey, key)
        XCTAssertEqual(try item.load(), keychainKey)
    }

    func testPairingKeyFilePersistsPrivatelyWithoutOverwriting() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let keys = FilePairingKeyStore(dataDirectory: directory)
        let missing = try await keys.load()
        XCTAssertNil(missing)

        let key = crypto.generatePrivateKey()
        try await keys.save(key)
        do {
            try await keys.save(crypto.generatePrivateKey())
            XCTFail("Overwriting an existing key must fail")
        } catch CocoaError.fileWriteFileExists {}

        let reopened = FilePairingKeyStore(dataDirectory: directory)
        let restored = try await reopened.load()
        XCTAssertEqual(restored, key)
        let folder = directory.appendingPathComponent("mobile-pairing")
        let file = folder.appendingPathComponent("desktop-ed25519")
        for (url, mode) in [(folder, 0o700), (file, 0o600)] {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            XCTAssertEqual(attributes[.posixPermissions] as? Int, mode)
        }
    }

    func testMissingPairingKeyPreservesTrustUntilDevicesAreRemoved() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try await makeStore()
        let identity = PairingIdentity(deviceID: UUID().uuidString.lowercased(), publicKey: Data(repeating: 1, count: 32))
        try await store.savePairingIdentity(identity)
        let device = TrustedMobileDevice(deviceID: mobileID, publicKey: Data(repeating: 2, count: 32),
                                         displayName: "Pixel", platform: "android", pairedAt: Date(), lastSeenAt: Date())
        try await store.saveTrustedDevice(device)
        let keys = FilePairingKeyStore(dataDirectory: directory)
        let service = PairingService(repository: store, keys: keys, crypto: crypto, broker: FakeBroker(),
                                     advertiser: FakeAdvertiser(), network: FakeNetwork(),
                                     networkEvents: FakeNetworkEvents())
        await service.start()
        let unavailable = await service.status()
        XCTAssertFalse(unavailable.running)
        let missing = try await keys.load()
        XCTAssertNil(missing)
        let previous = try await store.pairingIdentity()
        XCTAssertEqual(previous, identity)
        let trusted = try await store.trustedDevice(id: mobileID)
        XCTAssertEqual(trusted?.publicKey, device.publicKey)

        try await service.revoke(deviceID: mobileID)
        try await service.retry()
        let key = try await keys.load()
        let expectedKey = try crypto.publicKey(for: XCTUnwrap(key))
        let recovered = try await store.pairingIdentity()
        XCTAssertEqual(recovered, PairingIdentity(deviceID: identity.deviceID, publicKey: expectedKey))
        await service.shutdown()
    }

    func testPairingClassifiesVPNAndLinkLocalAddressesForQR() throws {
        let status = PairingStatus(running: true, port: 1883, deviceID: UUID().uuidString.lowercased(),
                                   publicKey: Data(repeating: 1, count: 32))
        let routes: [(ip: String, name: String, pointToPoint: Bool, hint: LocalNetworkAddress.Kind?, kind: LocalNetworkAddress.Kind)] = [
            ("192.168.1.10", "en1", false, .wifi, .wifi),
            ("10.8.0.2", "utun7", false, nil, .vpn),
            ("10.8.0.3", "fixture0", true, nil, .vpn),
            ("169.254.1.10", "en9", false, .ethernet, .linkLocal)
        ]
        for route in routes {
            XCTAssertEqual(SystemNetworkAddresses.classify(ip: route.ip, interface: route.name,
                                                           pointToPoint: route.pointToPoint, hint: route.hint), route.kind)
            let uri = try XCTUnwrap(status.pairingURI(host: route.ip))
            XCTAssertTrue(uri.hasPrefix("airmedy://pair/v2?"))
            let query = URLComponents(string: uri)?.queryItems
            XCTAssertEqual(query?.first(where: { $0.name == "host" })?.value, route.ip)
        }
    }

    func testPairingAcceptPersistsDeviceSignsResponseAndAutoApprovesSameKey() async throws {
        let store = try await makeStore()
        let broker = FakeBroker()
        let service = PairingService(repository: store, keys: MemoryKeys(), crypto: crypto, broker: broker,
                                     advertiser: FakeAdvertiser(), network: FakeNetwork(),
                                     networkEvents: FakeNetworkEvents())
        await service.start()
        let status = await service.status()
        XCTAssertTrue(status.running)
        XCTAssertNotNil(status.pairingURI(host: "192.168.1.10"))
        let events = await service.updates()
        let mobile = Curve25519.Signing.PrivateKey()

        let request = try signedPairingRequest(mobile, status: status, requestID: UUID().uuidString.lowercased())
        await service.handleRequest(request.payload)
        var iterator = events.makeAsyncIterator()
        guard case .request(let pending)? = await iterator.next() else { return XCTFail("Expected a pending request") }
        XCTAssertEqual(pending.displayName, "Pixel")
        XCTAssertEqual(pending.fingerprint.count, 29)

        try await service.respond(requestID: pending.requestID, accepted: true)
        let saved = try await store.trustedDevice(id: mobileID)
        XCTAssertEqual(saved?.publicKey, mobile.publicKey.rawRepresentation)
        let lastPublished = await broker.published.last
        let response = try XCTUnwrap(lastPublished)
        XCTAssertEqual(response.0, PairingProtocol.responseTopic(desktopID: status.deviceID, mobileID: mobileID))
        let json = try XCTUnwrap(SyncJSONObject(response.1))
        XCTAssertEqual(json.string("decision"), "approved")
        let input = try XCTUnwrap(PairingProtocol.responseSigningInput(
            requestID: pending.requestID, decision: .approved, desktopID: status.deviceID, desktopPublicKey: status.publicKey,
            request: request.request, desktopNonce: try XCTUnwrap(Base64URL.decode(json.string("desktop_nonce") ?? "", length: 32)),
            issuedAt: try XCTUnwrap(json.int("issued_at"))))
        XCTAssertTrue(crypto.verify(try XCTUnwrap(Base64URL.decode(json.string("signature") ?? "")), message: input,
                                    publicKey: status.publicKey))

        // A saved key is approved without prompting; a replayed request ID is ignored.
        let count = await broker.published.count
        let again = try signedPairingRequest(mobile, status: status, requestID: UUID().uuidString.lowercased())
        await service.handleRequest(again.payload)
        await service.handleRequest(again.payload)
        let published = await broker.published
        XCTAssertEqual(published.count, count + 1)
        XCTAssertEqual(SyncJSONObject(published.last!.1)?.string("decision"), "approved")
        let pendingRequests = await service.pendingRequests()
        XCTAssertTrue(pendingRequests.isEmpty)
        await service.shutdown()
    }

    func testPairingIgnoresForgedAndExpiredRequests() async throws {
        let store = try await makeStore()
        let service = PairingService(repository: store, keys: MemoryKeys(), crypto: crypto, broker: FakeBroker(),
                                     advertiser: FakeAdvertiser(), network: FakeNetwork(),
                                     networkEvents: FakeNetworkEvents())
        await service.start()
        let status = await service.status()
        let mobile = Curve25519.Signing.PrivateKey()
        var forged = try signedPairingRequest(mobile, status: status, requestID: UUID().uuidString.lowercased())
        forged.request.mobileName = "Other"
        await service.handleRequest(encode(forged.request))
        let expired = try signedPairingRequest(mobile, status: status, requestID: UUID().uuidString.lowercased(),
                                               issuedAt: Date().addingTimeInterval(-301))
        await service.handleRequest(expired.payload)
        // v1 apps must not pair with the v2 protocol.
        let legacy = try signedPairingRequest(mobile, status: status, requestID: UUID().uuidString.lowercased())
        await service.handleRequest(encode(legacy.request, version: 1))
        let pending = await service.pendingRequests()
        XCTAssertTrue(pending.isEmpty)
        await service.shutdown()
    }

    func testPairingIdentityAdoptsEarlierDesktopListeningSource() async throws {
        let (store, db) = try await makeStoreWithConnection(tracks: ["t"])
        try await store.recordSession(ListeningSession(id: "s", trackID: "t", startedAt: Date(timeIntervalSinceNow: -60),
                                                       endedAt: Date(), listenedSeconds: 30, qualifiedPlay: false))
        try await store.savePairingIdentity(PairingIdentity(deviceID: "desk", publicKey: Data(repeating: 1, count: 32)))
        try await store.recordSession(ListeningSession(id: "s2", trackID: "t", startedAt: Date(timeIntervalSinceNow: -60),
                                                       endedAt: Date(), listenedSeconds: 30, qualifiedPlay: false))
        XCTAssertEqual(try db.rows("SELECT DISTINCT source_device_id AS s FROM listening_sessions").map { $0["s"]!.string }, ["desk"])
        XCTAssertEqual(try db.rows("SELECT DISTINCT source_device_id AS s FROM daily_track_listening_stats").map { $0["s"]!.string }, ["desk"])
    }

    func testListeningValidationNamesTheBrokenRow() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let nowMS: Int64 = 1_800_000_000_000
        var snapshot = ListeningSyncSnapshot(reconciliationID: "r")
        snapshot.sessions = [ListeningSyncSession(id: "s", sourceDeviceID: "m", trackID: "t", startedAt: nowMS - 1000,
                                                  endedAt: nowMS, listenedSeconds: 1, qualifiedPlay: false)]
        XCTAssertNil(snapshot.validationFailure(now: now))
        XCTAssertTrue(snapshot.isValid(now: now))

        var future = snapshot
        future.sessions[0].endedAt = nowMS + 301_000
        XCTAssertEqual(future.validationFailure(now: now), "session[0]: ended_at \(nowMS + 301_000) after now \(nowMS + 300_000)")
        XCTAssertFalse(future.isValid(now: now))

        var attempt = snapshot
        attempt.attempts = [ListeningSyncAttempt(id: "a", sourceDeviceID: "m", trackID: "t", startedAt: nowMS - 1000,
                                                 endedAt: nowMS, startPositionMS: 0, listenedSeconds: 1, endReason: "")]
        XCTAssertEqual(attempt.validationFailure(now: now), "attempt[0]: end_reason ''")

        var daily = snapshot
        daily.dailyAttempts = [DailyPlaybackAttemptStat(sourceDeviceID: "m", localDate: "2027-01-15", attempts: 1,
                                                        completed: 1, skipped: 1, stopped: 0, listenedSeconds: 3)]
        XCTAssertEqual(daily.validationFailure(now: now),
                       "daily_attempt[0] 2027-01-15: more ended than attempts 1, completed 1, skipped 1, stopped 0, listened_seconds 3")
    }

    // MARK: Wire contracts

    func testSignedJSONMatchesMobileEncoding() {
        XCTAssertEqual(MobileSyncProtocol.listeningJSON(ListeningSyncSnapshot(reconciliationID: "r"), signature: "").encoded,
                       #"{"version":1,"reconciliation_id":"r","sessions":[],"attempts":[],"daily_tracks":[],"daily_attempts":[],"signature":""}"#)
        let request = MobileSyncProtocol.syncRequest(planID: "p", desktopID: "d", mobileID: "m",
                                                     manifestURL: "http://10.0.0.2:5/mobile-sync/v1/plans/p/manifest",
                                                     manifestHash: "h", issuedAt: 7, signature: "")
        XCTAssertEqual(request.encoded, #"{"version":1,"type":"library.sync.request","plan_id":"p","desktop_id":"d","mobile_id":"m","manifest_url":"http://10.0.0.2:5/mobile-sync/v1/plans/p/manifest","manifest_hash":"h","issued_at":7,"signature":""}"#)
        XCTAssertEqual(SyncJSON.string("a\"b\\c\n\u{01}é/").encoded, #""a\"b\\c\n\u0001é/""#)
        XCTAssertEqual(MobileSyncProtocol.parseTimestamp("2026-11-23T01:02:03.123456789Z")?.timeIntervalSince1970 ?? 0,
                       1_795_395_723.123456789, accuracy: 0.000_001)
        XCTAssertNotNil(MobileSyncProtocol.parseTimestamp("2026-11-23T08:02:03+07:00"))
        XCTAssertNil(MobileSyncProtocol.parseTimestamp("2026-11-23 01:02:03Z"))
    }

    /// Desktop `TestRejectsInvalidStorageErrorReceipts`.
    func testReceiptShapeRules() {
        func receipt(_ fields: String) -> MobileSyncProtocol.Receipt? {
            MobileSyncProtocol.decodeReceipt(Data(#"{"version":1,"type":"library.sync.receipt","plan_id":"p","mobile_id":"m","issued_at":1,"signature":"s",\#(fields)}"#.utf8))
        }
        XCTAssertNotNil(receipt(#""asset_id":"audio:t","complete":false"#))
        XCTAssertNotNil(receipt(#""asset_id":"","complete":true"#))
        XCTAssertNil(receipt(#""asset_id":"","complete":false"#))
        XCTAssertNotNil(receipt(#""asset_id":"","complete":false,"error_code":"insufficient_storage","required_bytes":0,"available_bytes":0"#))
        XCTAssertNil(receipt(#""asset_id":"","complete":false,"error_code":"insufficient_storage","required_bytes":1"#))
        XCTAssertNil(receipt(#""asset_id":"","complete":true,"error_code":"insufficient_storage","required_bytes":1,"available_bytes":0"#))
        XCTAssertNil(receipt(#""asset_id":"a","complete":false,"error_code":"insufficient_storage","required_bytes":1,"available_bytes":0"#))
        XCTAssertNil(receipt(#""asset_id":"","complete":false,"error_code":"other","required_bytes":1,"available_bytes":0"#))
        XCTAssertNil(receipt(#""asset_id":"","complete":false,"error_code":"insufficient_storage","required_bytes":-1,"available_bytes":0"#))
        XCTAssertNil(receipt(#""asset_id":"a","complete":false,"required_bytes":1"#))
        XCTAssertEqual(receipt(#""asset_id":"","complete":false,"error_code":"insufficient_storage","required_bytes":2,"available_bytes":1"#)?
            .signingInput, Data(#"{"version":1,"type":"library.sync.receipt","plan_id":"p","mobile_id":"m","asset_id":"","complete":false,"error_code":"insufficient_storage","required_bytes":2,"available_bytes":1,"issued_at":1,"signature":""}"#.utf8))
    }

    func testPlaylistScopePolicy() {
        let scope = MobileSyncScope(kind: .playlists, selectedIDs: ["a"])
        func mutation(_ id: String, _ operation: String, name: String? = nil) -> PlaylistMutation {
            PlaylistMutation(mutationID: UUID().uuidString, playlistID: id, operation: operation, updatedAt: 1, name: name)
        }
        XCTAssertTrue(MobilePlaylistSyncPolicy.mutationInScope(scope, mutation("a", "UPDATE")))
        XCTAssertFalse(MobilePlaylistSyncPolicy.mutationInScope(scope, mutation("b", "UPDATE")))
        XCTAssertFalse(MobilePlaylistSyncPolicy.mutationInScope(MobileSyncScope(kind: .artists, selectedIDs: ["x"]), mutation("a", "UPDATE")))
        XCTAssertTrue(MobilePlaylistSyncPolicy.mutationInScope(MobileSyncScope(kind: .artists, selectedIDs: ["x"]),
                                                               mutation(Playlist.favoritesID, "SET_ARTWORK")))
        let created = UUID().uuidString.lowercased()
        let expanded = MobilePlaylistSyncPolicy.expand(scope, with: [mutation(created, "CREATE", name: "New"),
                                                                    mutation(UUID().uuidString.lowercased(), "CREATE")])
        XCTAssertEqual(expanded.selectedIDs, ["a", created].sorted())
        XCTAssertTrue(MobileSyncScope(kind: .albums, selectedIDs: ["b", "a"]).sameSelection(as: MobileSyncScope(kind: .albums, selectedIDs: ["a", "b"])))
    }

    // MARK: Mutations

    /// Desktop `TestPlaylistMutationTerminalStatusesAndDurableLedger` and move/favorite cases.
    func testPlaylistMutationsUseLedgerWatermarkAndScope() async throws {
        let (store, db) = try await makeStoreWithConnection(tracks: ["a", "b", "c"])
        try await pair(store)
        let all = PlaylistMutationContext(deviceID: mobileID, scope: .all, uploadedArtwork: [:], now: Date())
        func mutation(_ number: Int, _ operation: String, playlist: String = "playlist", at: Int64, track: String? = nil,
                      previous: String? = nil, next: String? = nil) -> PlaylistMutation {
            PlaylistMutation(mutationID: String(format: "00000000-0000-4000-8000-%012d", number), playlistID: playlist,
                             operation: operation, updatedAt: at, name: "Playlist", trackID: track,
                             previousTrackID: previous, nextTrackID: next)
        }
        let create = mutation(1, "CREATE", at: 100)
        var status = try await store.applyPlaylistMutation(create, context: all)
        XCTAssertEqual(status, .applied)
        status = try await store.applyPlaylistMutation(create, context: all)
        XCTAssertEqual(status, .duplicate)
        status = try await store.applyPlaylistMutation(mutation(2, "UPDATE", at: 99), context: all)
        XCTAssertEqual(status, .stale)
        let other = PlaylistMutationContext(deviceID: mobileID, scope: MobileSyncScope(kind: .playlists, selectedIDs: ["other"]),
                                            uploadedArtwork: [:], now: Date())
        status = try await store.applyPlaylistMutation(mutation(3, "UPDATE", at: 101), context: other)
        XCTAssertEqual(status, .scopeConflict)
        status = try await store.applyPlaylistMutation(mutation(4, "UNKNOWN", at: 102), context: all)
        XCTAssertEqual(status, .rejected)
        for (index, track) in ["a", "b", "c"].enumerated() {
            status = try await store.applyPlaylistMutation(mutation(10 + index, "ADD_TRACK", at: Int64(110 + index), track: track), context: all)
            XCTAssertEqual(status, .applied)
        }
        status = try await store.applyPlaylistMutation(mutation(20, "ADD_TRACK", at: 120, track: "missing"), context: all)
        XCTAssertEqual(status, .rejected)
        status = try await store.applyPlaylistMutation(mutation(21, "MOVE_TRACK", at: 121, track: "c", next: "a"), context: all)
        XCTAssertEqual(status, .applied)
        let order = try await store.playlistTracks(id: "playlist", limit: nil).map(\.id)
        XCTAssertEqual(order, ["c", "a", "b"])
        status = try await store.applyPlaylistMutation(mutation(22, "SET_ARTWORK", at: 122), context: all)
        XCTAssertEqual(status, .rejected)
        status = try await store.applyPlaylistMutation(mutation(23, "DELETE", at: 123), context: all)
        XCTAssertEqual(status, .applied)
        // The DELETE watermark keeps an older CREATE from resurrecting the playlist.
        status = try await store.applyPlaylistMutation(mutation(24, "CREATE", at: 110), context: all)
        XCTAssertEqual(status, .stale)
        let deleted = try await store.playlist(id: "playlist")
        XCTAssertNil(deleted)
        XCTAssertEqual(try db.rows("SELECT result FROM mobile_playlist_mutation_ledger WHERE mutation_id=?",
                                   values: [.text(create.mutationID)]).first?["result"]?.string, "applied")
        // Favorites only accepts artwork edits and smart playlists are never edited.
        status = try await store.applyPlaylistMutation(mutation(25, "UPDATE", playlist: Playlist.favoritesID, at: 130), context: all)
        XCTAssertEqual(status, .rejected)

        var favorite = PlaylistMutation(mutationID: "00000000-0000-4000-8000-000000000100", playlistID: Playlist.favoritesID,
                                        operation: "SET_FAVORITE", updatedAt: Int64(Date().timeIntervalSince1970 * 1000) + 1_000,
                                        trackID: "a", isFavorite: true)
        status = try await store.applyFavoriteMutation(favorite, deviceID: mobileID, now: Date())
        XCTAssertEqual(status, .applied)
        XCTAssertEqual(try db.rows("SELECT is_favorite FROM tracks WHERE id='a'").first?["is_favorite"]?.integer, 1)
        status = try await store.applyFavoriteMutation(favorite, deviceID: mobileID, now: Date())
        XCTAssertEqual(status, .duplicate)
        favorite.mutationID = "00000000-0000-4000-8000-000000000101"
        favorite.updatedAt -= 1
        favorite.isFavorite = false
        status = try await store.applyFavoriteMutation(favorite, deviceID: mobileID, now: Date())
        XCTAssertEqual(status, .stale)
        favorite.mutationID = "00000000-0000-4000-8000-000000000102"
        favorite.updatedAt = 1
        favorite.trackID = "b"
        status = try await store.applyFavoriteMutation(favorite, deviceID: mobileID, now: Date())
        XCTAssertEqual(status, .stale, "A desktop track update after the mobile edit wins")
    }

    // MARK: Library sync

    func testSyncPublishesSignedPlanServesAuthenticatedAssetsAndCompletes() async throws {
        let (store, _) = try await makeStoreWithConnection(tracks: [])
        let folder = try temporaryDirectory()
        let audio = folder.appendingPathComponent("song.flac")
        try Data("audio bytes".utf8).write(to: audio)
        try Data("[1000,500](1000,500,0)Hello".utf8).write(to: folder.appendingPathComponent("song.yrc"))
        let files = NativeLibraryFiles()
        try await store.addFolder(try await files.select(folder), replacing: [])
        var track = Track(id: "track-1", path: audio.path, title: "Song", sortTitle: "Song", releaseDate: "2024-05",
                          originalDate: "1999", duration: 120)
        track.albumID = "album-1"
        try await store.persist(TrackImport(track: track,
                                            album: Album(id: "album-1", title: "Album", sortTitle: "Album",
                                                         normalizationKey: "album", releaseDate: "2024-05", originalDate: "1999"),
                                            artists: [Artist(id: "artist-1", name: "Artist", normalizationKey: "artist", sortName: "Artist")],
                                            albumArtists: [], genres: [], composers: [], lyrics: ""))
        let desktopKey = Curve25519.Signing.PrivateKey()
        let keys = MemoryKeys(desktopKey.rawRepresentation)
        try await store.savePairingIdentity(PairingIdentity(deviceID: "22222222-2222-4222-8222-222222222222",
                                                            publicKey: desktopKey.publicKey.rawRepresentation))
        let mobile = Curve25519.Signing.PrivateKey()
        try await pair(store, key: mobile.publicKey.rawRepresentation)

        let broker = FakeBroker(extendedLyrics: true)
        let server = FakeServer()
        let service = MobileLibrarySyncService(
            repository: store, pairing: store, keys: keys, crypto: crypto, broker: broker, server: server,
            files: NativeMobileSyncFiles(files: files, artwork: DiskArtworkCache(directory: folder.appendingPathComponent("artwork")),
                                         artworkDirectory: folder.appendingPathComponent("artwork")),
            lyrics: lyricsService(store, files: files))
        try await service.start()
        // The mobile answers reconciliation immediately with no pending mutations.
        await broker.setOnPublish { [mobileID, crypto] topic, payload in
            guard topic.hasPrefix("airmedy/playlist-sync/"), let request = SyncJSONObject(payload) else { return }
            var result = MobileSyncProtocol.ReconciliationResult(reconciliationID: request.string("reconciliation_id") ?? "",
                                                                 mobileID: mobileID, results: [],
                                                                 issuedAt: Int64(Date().timeIntervalSince1970 * 1000), signature: "")
            result.signature = Base64URL.encode(try! crypto.sign(result.signingInput, privateKey: mobile.rawRepresentation))
            var fields = result.signingInput
            fields = Data(String(decoding: fields, as: UTF8.self).replacingOccurrences(of: #""signature":"""#,
                                                                                      with: #""signature":"\#(result.signature)""#).utf8)
            await service.handleReconciliationResult(fields)
        }

        let plan = try await service.sync(deviceID: mobileID, scope: .all, host: "192.168.1.10", replace: false)
        XCTAssertEqual(plan.status, .active)
        XCTAssertEqual(plan.total, 1)
        let publishedMessages = await broker.published
        let requestPayload = try XCTUnwrap(publishedMessages.last { $0.0.hasPrefix("airmedy/library-sync/") }?.1)
        let request = try XCTUnwrap(SyncJSONObject(requestPayload))
        let unsigned = String(decoding: requestPayload, as: UTF8.self)
            .replacingOccurrences(of: #""signature":"\#(request.string("signature")!)""#, with: #""signature":"""#)
        XCTAssertTrue(crypto.verify(try XCTUnwrap(Base64URL.decode(request.string("signature")!)), message: Data(unsigned.utf8),
                                    publicKey: desktopKey.publicKey.rawRepresentation))
        let path = try XCTUnwrap(URL(string: try XCTUnwrap(request.string("manifest_url")))?.path)
        XCTAssertEqual(request.string("manifest_url"), "http://192.168.1.10:8080\(path)")

        let registered = await server.handler
        let handler = try XCTUnwrap(registered)
        guard case .data(200, _, _, let manifestBody) = await handler(signed(mobile, "GET", path, nonce: "1")) else {
            return XCTFail("Expected the manifest")
        }
        XCTAssertEqual(HexDigest.string(crypto.sha256(manifestBody)), plan.manifestHash)
        let manifest = try XCTUnwrap(SyncJSONObject(manifestBody, maxBytes: 1 << 24))
        XCTAssertEqual(manifest.keys, ["version", "plan_id", "revision", "library_analysis_enabled", "scope", "tracks",
                                       "playlists", "lyrics", "analysis", "assets"])
        let document = try XCTUnwrap(manifest.objects("tracks")?.first)
        XCTAssertEqual(document.string("release_date"), "2024-05")
        XCTAssertEqual(document.string("original_date"), "1999")
        XCTAssertFalse(document.has("year"))
        XCTAssertFalse(document.has("path"))
        XCTAssertEqual(document.object("album")?.string("release_date"), "2024-05")
        XCTAssertEqual(document.objects("artists")?.first?.string("name"), "Artist")
        XCTAssertNotNil(ISO8601DateFormatter.fractional.date(from: document.string("created_at") ?? ""))
        let lyric = try XCTUnwrap(manifest.object("lyrics")?.object("track-1"))
        XCTAssertEqual(lyric.string("content"), "[1000,500](1000,500,0)Hello")
        XCTAssertEqual(lyric.string("format"), "YRC")
        XCTAssertEqual(lyric.string("source"), "local-yrc")
        XCTAssertNotNil(lyric.object("meta"))
        XCTAssertFalse(lyric.has("meta_source"))
        XCTAssertEqual(manifest.objects("playlists")?.first?.object("playlist")?.string("id"), Playlist.favoritesID)

        // Reusing a nonce, a wrong method or a foreign key is unauthorized.
        if case .error(401) = await handler(signed(mobile, "GET", path, nonce: "1")) {} else { XCTFail("Nonce replay") }
        if case .error(401) = await handler(signed(Curve25519.Signing.PrivateKey(), "GET", path, nonce: "2")) {} else { XCTFail("Foreign key") }
        var tampered = signed(mobile, "GET", path, nonce: "3")
        tampered = SyncHTTPRequest(method: "POST", path: tampered.path, headers: tampered.headers, body: tampered.body)
        if case .error(401) = await handler(tampered) {} else { XCTFail("Method is signed") }

        let assetPath = path.replacingOccurrences(of: "/manifest", with: "/assets/audio:track-1")
        guard case .asset(let headers, let reader) = await handler(signed(mobile, "GET", assetPath, nonce: "4")) else {
            return XCTFail("Expected the audio asset")
        }
        let bytes = try await reader.read(upTo: 1024)
        await reader.close()
        XCTAssertEqual(bytes, Data("audio bytes".utf8))
        XCTAssertTrue(headers.contains { $0.0 == "X-Airmedy-SHA256" && $0.1 == HexDigest.string(crypto.sha256(bytes)) })

        let updates = await service.updates()
        await service.handleReceipt(try Self.signedReceipt(mobile, mobileID: mobileID, planID: plan.id,
                                                            assetID: "audio:track-1", complete: false))
        await service.handleReceipt(try Self.signedReceipt(mobile, mobileID: mobileID, planID: plan.id,
                                                            assetID: "", complete: true))
        var iterator = updates.makeAsyncIterator()
        let progressed = await iterator.next()
        XCTAssertEqual(progressed?.completed, 1)
        let completed = await iterator.next()
        XCTAssertEqual(completed?.status, .complete)
        XCTAssertNotNil(completed?.lastCompletedAt)
        if case .error(404) = await handler(signed(mobile, "GET", path, nonce: "5")) {} else { XCTFail("A finished plan is unavailable") }

        // The plan did not survive a restart as active.
        let restarted = try await store.latestSyncPlan(deviceID: mobileID)
        XCTAssertEqual(restarted?.status, .complete)
        await service.shutdown()
    }

    func testFastEmptySyncDoesNotPublishStaleActivePlanAfterCompletion() async throws {
        let (service, broker, _) = try await makePreparingService()
        await answerReconciliation(service, broker: broker) { [mobileID] payload in
            guard let planID = SyncJSONObject(payload)?.string("plan_id") else { return }
            let receipt = try! Self.signedReceipt(Self.reconcilingMobile, mobileID: mobileID, planID: planID,
                                                  assetID: "", complete: true)
            await service.handleReceipt(receipt)
        }
        let updates = await service.updates()

        let plan = try await service.sync(deviceID: mobileID, scope: .all, host: "192.168.1.10", replace: false)
        XCTAssertEqual(plan.total, 0)
        XCTAssertEqual(plan.status, .complete)
        XCTAssertNotNil(plan.lastCompletedAt)

        await service.shutdown()
        var iterator = updates.makeAsyncIterator()
        let completed = await iterator.next()
        XCTAssertEqual(completed, plan)
        let stale = await iterator.next()
        XCTAssertNil(stale)
    }

    func testCancelledPreparationAfterReconciliationNotifiesTheMobile() async throws {
        let (service, broker, desktopKey) = try await makePreparingService()
        // Cancel while the desktop waits for the reconciliation result.
        await broker.setOnPublish { [mobileID] topic, _ in
            guard topic.hasPrefix("airmedy/playlist-sync/") else { return }
            Task { try? await service.cancel(deviceID: mobileID) }
        }
        do {
            _ = try await service.sync(deviceID: mobileID, scope: .all, host: "192.168.1.10", replace: false)
            XCTFail("A cancelled Sync must not return a plan")
        } catch {}
        try assertAbort(await broker.published, reason: "cancelled", desktopKey: desktopKey)
    }

    func testFailedPreparationAfterReconciliationNotifiesTheMobile() async throws {
        let (service, broker, desktopKey) = try await makePreparingService()
        await answerReconciliation(service, broker: broker)
        await broker.failPublishes(withPrefix: MobileSyncProtocol.requestTopic(desktopID: Self.desktopID, mobileID: mobileID))
        do {
            _ = try await service.sync(deviceID: mobileID, scope: .all, host: "192.168.1.10", replace: false)
            XCTFail("The plan announcement failed")
        } catch {}
        try assertAbort(await broker.published, reason: "failed", desktopKey: desktopKey)
    }

    func testPreparationRejectedBeforeReconciliationSendsNoAbort() async throws {
        let (service, broker, _) = try await makePreparingService(paired: false)
        do {
            _ = try await service.sync(deviceID: mobileID, scope: .all, host: "192.168.1.10", replace: false)
            XCTFail("An untrusted device cannot sync")
        } catch {}
        let published = await broker.published
        XCTAssertTrue(published.isEmpty)
    }

    private static let desktopID = "22222222-2222-4222-8222-222222222222"
    private static let reconcilingMobile = Curve25519.Signing.PrivateKey()

    private func makePreparingService(paired: Bool = true) async throws
        -> (MobileLibrarySyncService, FakeBroker, Curve25519.Signing.PrivateKey) {
        let (store, _) = try await makeStoreWithConnection(tracks: [])
        let desktopKey = Curve25519.Signing.PrivateKey()
        try await store.savePairingIdentity(PairingIdentity(deviceID: Self.desktopID, publicKey: desktopKey.publicKey.rawRepresentation))
        if paired { try await pair(store, key: Self.reconcilingMobile.publicKey.rawRepresentation) }
        let broker = FakeBroker()
        let folder = try temporaryDirectory()
        let service = MobileLibrarySyncService(
            repository: store, pairing: store, keys: MemoryKeys(desktopKey.rawRepresentation), crypto: crypto, broker: broker,
            server: FakeServer(),
            files: NativeMobileSyncFiles(files: NativeLibraryFiles(), artwork: DiskArtworkCache(directory: folder),
                                         artworkDirectory: folder),
            lyrics: lyricsService(store, files: NativeLibraryFiles()))
        try await service.start()
        return (service, broker, desktopKey)
    }

    /// The mobile answers reconciliation immediately with no pending mutations.
    private func answerReconciliation(_ service: MobileLibrarySyncService, broker: FakeBroker,
                                      onPlan: @escaping @Sendable (Data) async -> Void = { _ in }) async {
        let mobile = Self.reconcilingMobile
        await broker.setOnPublish { [mobileID, crypto] topic, payload in
            if topic == MobileSyncProtocol.requestTopic(desktopID: Self.desktopID, mobileID: mobileID) {
                await onPlan(payload)
                return
            }
            guard topic.hasPrefix("airmedy/playlist-sync/"), let request = SyncJSONObject(payload) else { return }
            var result = MobileSyncProtocol.ReconciliationResult(reconciliationID: request.string("reconciliation_id") ?? "",
                                                                 mobileID: mobileID, results: [],
                                                                 issuedAt: Int64(Date().timeIntervalSince1970 * 1000), signature: "")
            result.signature = Base64URL.encode(try! crypto.sign(result.signingInput, privateKey: mobile.rawRepresentation))
            let signed = Data(String(decoding: result.signingInput, as: UTF8.self)
                .replacingOccurrences(of: #""signature":"""#, with: #""signature":"\#(result.signature)""#).utf8)
            await service.handleReconciliationResult(signed)
        }
    }

    private func assertAbort(_ published: [(String, Data)], reason: String, desktopKey: Curve25519.Signing.PrivateKey,
                             file: StaticString = #filePath, line: UInt = #line) throws {
        let topic = MobileSyncProtocol.abortTopic(desktopID: Self.desktopID, mobileID: mobileID)
        let payload = try XCTUnwrap(published.last { $0.0 == topic }?.1, "No abort notice", file: file, line: line)
        let json = try XCTUnwrap(SyncJSONObject(payload), file: file, line: line)
        XCTAssertEqual(json.keys, ["version", "type", "desktop_id", "mobile_id", "reason", "issued_at", "signature"], file: file, line: line)
        XCTAssertEqual(json.string("type"), "library.sync.aborted", file: file, line: line)
        XCTAssertEqual(json.string("reason"), reason, file: file, line: line)
        XCTAssertEqual(json.string("mobile_id"), mobileID, file: file, line: line)
        let signature = try XCTUnwrap(json.string("signature"), file: file, line: line)
        let unsigned = String(decoding: payload, as: UTF8.self)
            .replacingOccurrences(of: #""signature":"\#(signature)""#, with: #""signature":"""#)
        XCTAssertTrue(crypto.verify(try XCTUnwrap(Base64URL.decode(signature)), message: Data(unsigned.utf8),
                                    publicKey: desktopKey.publicKey.rawRepresentation), file: file, line: line)
    }

    func testStorageReceiptSupersedesPlanAndCancelIsIdempotent() async throws {
        let (store, _) = try await makeStoreWithConnection(tracks: [])
        let mobile = Curve25519.Signing.PrivateKey()
        try await pair(store, key: mobile.publicKey.rawRepresentation)
        let plan = MobileSyncPlan(id: "plan", deviceID: mobileID, scope: .all, manifestHash: "h", status: .active, completed: 0,
                                  total: 3, createdAt: Date(), updatedAt: Date())
        try await store.saveSyncPlan(plan)
        let service = MobileLibrarySyncService(
            repository: store, pairing: store, keys: MemoryKeys(), crypto: crypto, broker: FakeBroker(), server: FakeServer(),
            files: NativeMobileSyncFiles(files: NativeLibraryFiles(), artwork: DiskArtworkCache(directory: try temporaryDirectory()),
                                         artworkDirectory: try temporaryDirectory()),
            lyrics: lyricsService(store, files: NativeLibraryFiles()))
        await service.handleReceipt(try Self.signedReceipt(mobile, mobileID: mobileID, planID: "plan", assetID: "",
                                                            complete: false, storage: (required: 10, available: 4)))
        let current = try await service.status(deviceID: mobileID)
        XCTAssertEqual(current?.status, .superseded)
        XCTAssertEqual(current?.storageShortfall, MobileSyncStorageShortfall(requiredBytes: 10, availableBytes: 4))
        let cancelled = try await service.cancel(deviceID: mobileID)
        XCTAssertEqual(cancelled?.status, .superseded)

        try await store.saveSyncPlan(MobileSyncPlan(id: "next", deviceID: mobileID, scope: .all, manifestHash: "h", status: .active,
                                                    completed: 0, total: 1, createdAt: Date(), updatedAt: Date().addingTimeInterval(5)))
        try await service.start()
        let persisted = try await store.latestSyncPlan(deviceID: mobileID)
        XCTAssertEqual(persisted?.status, .superseded, "Desktop restart supersedes interrupted plans")
    }

    // MARK: Transport adapters

    func testBrokerEnforcesSyncClientACLAndRoutesMessages() async throws {
        let desktopID = "22222222-2222-4222-8222-222222222222"
        let broker = MQTTSyncBroker(local: Self.desktopPeer)
        let connections = EventLog()
        let port = try await broker.start(desktopID: desktopID, preferredPort: 0) { id, event in
            Task { await connections.append(id, event) }
        }
        let received = ConnectionLog()
        try await broker.subscribe(MobileSyncProtocol.receiptFilter(desktopID: desktopID)) { payload in
            Task { await received.append(String(decoding: payload, as: UTF8.self), true) }
        }
        let client = try await RawMQTTClient(port: port)
        let requestTopic = MobileSyncProtocol.requestTopic(desktopID: desktopID, mobileID: mobileID)
        var peer = Self.mobilePeer
        peer.supportsExtendedLyrics = true
        try await client.send(RawMQTTClient.connect(clientID: MobilePairingPolicy.syncClientID(desktopID: desktopID, mobileID: mobileID),
                                                    userName: MobileSyncHello.encode(peer)))
        try await expectRead(client, 4, Data([0x20, 0x02, 0x00, 0x00]))
        let extendedLyrics = await broker.supportsExtendedLyrics(deviceID: mobileID)
        XCTAssertTrue(extendedLyrics)
        try await client.send(RawMQTTClient.subscribe(id: 7, topics: [requestTopic, "airmedy/library-sync/v1/\(desktopID)/other/request"]))
        try await expectRead(client, 6, Data([0x90, 0x04, 0x00, 0x07, 0x01, 0x80]))
        // A client may read only its own preparation-abort notices.
        try await client.send(RawMQTTClient.subscribe(id: 8, topics: [
            MobileSyncProtocol.abortTopic(desktopID: desktopID, mobileID: mobileID),
            MobileSyncProtocol.abortTopic(desktopID: desktopID, mobileID: "33333333-3333-4333-8333-333333333333"),
        ]))
        try await expectRead(client, 6, Data([0x90, 0x04, 0x00, 0x08, 0x01, 0x80]))

        try await broker.publish(topic: requestTopic, payload: Data("plan".utf8))
        let delivered = try await client.read(2 + 2 + requestTopic.utf8.count + 2 + 4)
        XCTAssertEqual(delivered.first, 0x32)
        XCTAssertEqual(delivered.suffix(4), Data("plan".utf8))

        try await client.send(RawMQTTClient.publish(topic: PairingProtocol.requestTopic(desktopID: desktopID), payload: "forbidden", id: 1))
        try await expectRead(client, 4, Data([0x40, 0x02, 0x00, 0x01]))
        try await client.send(RawMQTTClient.publish(topic: "airmedy/library-sync/v1/\(desktopID)/\(mobileID)/receipt", payload: "ok", id: 2))
        try await expectRead(client, 4, Data([0x40, 0x02, 0x00, 0x02]))
        try await Task.sleep(for: .milliseconds(100))
        let messages = await received.entries.map(\.0)
        XCTAssertEqual(messages, ["ok"])

        await broker.disconnect(deviceID: mobileID)
        try await Task.sleep(for: .milliseconds(100))
        let events = await connections.entries
        XCTAssertEqual(events.map(\.1), [.connected(peer), .disconnected])
        let disconnectedExtendedLyrics = await broker.supportsExtendedLyrics(deviceID: mobileID)
        XCTAssertFalse(disconnectedExtendedLyrics)
        XCTAssertEqual(Set(events.map(\.0)), [mobileID])
        client.cancel()
        await broker.stop()
        XCTAssertTrue(MQTTSyncBroker.matches("a/+/c", "a/b/c"))
        XCTAssertFalse(MQTTSyncBroker.matches("a/+/c", "a/b/d/c"))
    }

    func testBrokerRefusesIncompatibleSyncSessionsWithoutEvictingTheLiveOne() async throws {
        let desktopID = "22222222-2222-4222-8222-222222222222"
        let broker = MQTTSyncBroker(local: Self.desktopPeer)
        let events = EventLog()
        let port = try await broker.start(desktopID: desktopID, preferredPort: 0) { id, event in
            Task { await events.append(id, event) }
        }
        let clientID = MobilePairingPolicy.syncClientID(desktopID: desktopID, mobileID: mobileID)
        let live = try await RawMQTTClient(port: port)
        try await live.send(RawMQTTClient.connect(clientID: clientID, userName: MobileSyncHello.encode(Self.mobilePeer)))
        try await expectRead(live, 4, Data([0x20, 0x02, 0x00, 0x00]))

        // A build without a declaration predates the check: the phone must update.
        let legacy = try await RawMQTTClient(port: port)
        try await legacy.send(RawMQTTClient.connect(clientID: clientID))
        try await expectRead(legacy, 4, Data([0x20, 0x02, 0x00, 0x01]))
        // A phone that only speaks a newer sync protocol, or requires a newer desktop build, needs a desktop update.
        var newer = Self.mobilePeer
        newer.appVersion = "9.0"
        newer.syncProtocols = 2...2
        let ahead = try await RawMQTTClient(port: port)
        try await ahead.send(RawMQTTClient.connect(clientID: clientID, userName: MobileSyncHello.encode(newer)))
        try await expectRead(ahead, 4, Data([0x20, 0x02, 0x00, 0x03]))
        var strict = Self.mobilePeer
        strict.minimumPeerBuild = Self.desktopPeer.build + 1
        let blocked = try await RawMQTTClient(port: port)
        try await blocked.send(RawMQTTClient.connect(clientID: clientID, userName: MobileSyncHello.encode(strict)))
        try await expectRead(blocked, 4, Data([0x20, 0x02, 0x00, 0x03]))

        // The refused attempts did not take over the compatible session.
        try await live.send(Data([0xC0, 0x00]))
        try await expectRead(live, 2, Data([0xD0, 0x00]))
        try await Task.sleep(for: .milliseconds(100))
        let logged = await events.entries
        XCTAssertEqual(Set(logged.map(\.0)), [mobileID])
        // Callbacks hop through tasks, so compare without relying on their order.
        let expected: [SyncConnectionEvent] = [.connected(Self.mobilePeer), .refused(.mobileOutdated, appVersion: nil),
                                               .refused(.desktopOutdated, appVersion: "9.0"),
                                               .refused(.desktopOutdated, appVersion: Self.mobilePeer.appVersion)]
        XCTAssertEqual(logged.map { "\($0.1)" }.sorted(), expected.map { "\($0)" }.sorted())
        for client in [live, legacy, ahead, blocked] { client.cancel() }
        await broker.stop()
    }

    func testSyncHelloRoundTripsAndDecidesWhichSideMustUpdate() {
        XCTAssertEqual(MobileSyncHello.decode(MobileSyncHello.encode(Self.mobilePeer)), Self.mobilePeer)
        var extended = Self.mobilePeer
        extended.supportsExtendedLyrics = true
        XCTAssertEqual(MobileSyncHello.decode(MobileSyncHello.encode(extended)), extended)
        XCTAssertEqual(MobileSyncHello.decode("airmedy-sync;build=13;sync=1-1;min_peer_build=0;app=1.3.0;lyrics=extended"),
                       extended)
        XCTAssertEqual(MobileSyncHello.decode("airmedy-sync;app=1.3.0;sync=1-2;build=13;future=x"),
                       MobileSyncPeerVersion(appVersion: "1.3.0", build: 13, syncProtocols: 1...2, minimumPeerBuild: 0))
        for invalid in [nil, "", "mqtt;build=1;sync=1-1", "airmedy-sync;sync=1-1", "airmedy-sync;build=1",
                        "airmedy-sync;build=-1;sync=1-1", "airmedy-sync;build=1;sync=0-1", "airmedy-sync;build=1;sync=2-1",
                        "airmedy-sync;build=1;sync=1-1;build=2", "airmedy-sync;build=1;sync=1-1;oops"] {
            XCTAssertNil(MobileSyncHello.decode(invalid), invalid ?? "nil")
        }

        let desktop = Self.desktopPeer
        func check(_ mobile: MobileSyncPeerVersion?, _ expected: MobileSyncIncompatibility?, line: UInt = #line) {
            XCTAssertEqual(MobileSyncPeerVersion.incompatibility(desktop: desktop, mobile: mobile), expected, line: line)
        }
        check(Self.mobilePeer, nil)
        check(nil, .mobileOutdated)
        var peer = Self.mobilePeer
        peer.syncProtocols = 1...3
        check(peer, nil)
        var oldDesktop = desktop
        oldDesktop.minimumPeerBuild = 14
        XCTAssertEqual(MobileSyncPeerVersion.incompatibility(desktop: oldDesktop, mobile: Self.mobilePeer), .mobileOutdated)
        var newerDesktop = desktop
        newerDesktop.syncProtocols = 2...3
        XCTAssertEqual(MobileSyncPeerVersion.incompatibility(desktop: newerDesktop, mobile: Self.mobilePeer), .mobileOutdated)
        peer = Self.mobilePeer
        peer.syncProtocols = 2...2
        check(peer, .desktopOutdated)
        peer = Self.mobilePeer
        peer.minimumPeerBuild = desktop.build + 1
        check(peer, .desktopOutdated)
    }

    func testRefusedSessionKeepsTheDeviceTrustedAndClearsOnTheNextCompatibleSession() async throws {
        let store = try await makeStore()
        let broker = FakeBroker()
        let service = PairingService(repository: store, keys: MemoryKeys(), crypto: crypto, broker: broker,
                                     advertiser: FakeAdvertiser(), network: FakeNetwork(),
                                     networkEvents: FakeNetworkEvents())
        await service.start()
        try await store.saveTrustedDevice(TrustedMobileDevice(
            deviceID: mobileID, publicKey: Data(repeating: 3, count: 32), displayName: "Pixel", platform: "Android",
            pairedAt: Date(), lastSeenAt: Date()))

        await broker.emit(mobileID, .refused(.mobileOutdated, appVersion: "1.2.0"))
        var device = try await waitForDevice(service) { $0.incompatibility != nil }
        XCTAssertEqual(device.incompatibility, .mobileOutdated)
        XCTAssertEqual(device.appVersion, "1.2.0")
        XCTAssertFalse(device.online)

        await broker.emit(mobileID, .connected(Self.mobilePeer))
        device = try await waitForDevice(service) { $0.online }
        XCTAssertNil(device.incompatibility)
        XCTAssertEqual(device.appVersion, Self.mobilePeer.appVersion)
        let trusted = try await store.trustedDevice(id: mobileID)
        XCTAssertNotNil(trusted)
        await service.shutdown()
    }

    // MARK: Discovery

    func testDiscoveryTokenMatchesSharedVector() {
        let publicKey = Data(1...32)
        XCTAssertEqual(PairingProtocol.discoveryToken(publicKey: publicKey) { crypto.sha256($0) }, "sVZFeF7W7y4HnuxJO_bLbA")
    }

    func testDiscoveryAdvertisesTokenWhileBrokerRunsAndWithdrawsOnShutdown() async throws {
        let advertiser = FakeAdvertiser()
        let service = PairingService(repository: try await makeStore(), keys: MemoryKeys(), crypto: crypto,
                                     broker: FakeBroker(), advertiser: advertiser, network: FakeNetwork(),
                                     networkEvents: FakeNetworkEvents())
        await service.start()
        let status = await service.status()
        XCTAssertEqual(status.discovery, .active)
        let token = PairingProtocol.discoveryToken(publicKey: status.publicKey) { crypto.sha256($0) }
        let calls = await advertiser.calls
        XCTAssertEqual(calls, [.advertise(token: token, port: 1883)])
        XCTAssertFalse(token.contains(status.deviceID))

        await service.shutdown()
        let advertising = await advertiser.isAdvertising
        XCTAssertFalse(advertising)
        let stopped = await service.status()
        XCTAssertEqual(stopped.discovery, .inactive)
    }

    func testDiscoveryReRegistersAfterPathChangeAndPausesWhileAsleep() async throws {
        let advertiser = FakeAdvertiser()
        let service = PairingService(repository: try await makeStore(), keys: MemoryKeys(), crypto: crypto,
                                     broker: FakeBroker(), advertiser: advertiser, network: FakeNetwork(),
                                     networkEvents: FakeNetworkEvents(), refreshDelay: .milliseconds(1))
        await service.start()

        // A burst of path changes registers once after it settles.
        await service.handle(.pathChanged)
        await service.handle(.pathChanged)
        try await waitForAdvertiser(advertiser) { await $0.advertiseCount == 2 }

        await service.handle(.willSleep)
        let asleep = await advertiser.isAdvertising
        XCTAssertFalse(asleep)
        var status = await service.status()
        XCTAssertEqual(status.discovery, .suspended)
        // Path changes while asleep never re-register for a sleep proxy.
        await service.handle(.pathChanged)
        try await Task.sleep(for: .milliseconds(50))
        let stillAsleep = await advertiser.isAdvertising
        XCTAssertFalse(stillAsleep)

        await service.handle(.didWake)
        let awake = await advertiser.isAdvertising
        XCTAssertTrue(awake)
        status = await service.status()
        XCTAssertEqual(status.discovery, .active)
        await service.shutdown()
    }

    func testDiscoveryFailureIsRecoverableByRetryAndNetworkChange() async throws {
        let advertiser = FakeAdvertiser()
        await advertiser.setFailing(true)
        let service = PairingService(repository: try await makeStore(), keys: MemoryKeys(), crypto: crypto,
                                     broker: FakeBroker(), advertiser: advertiser, network: FakeNetwork(),
                                     networkEvents: FakeNetworkEvents(), refreshDelay: .milliseconds(1))
        await service.start()
        var status = await service.status()
        XCTAssertTrue(status.running)
        XCTAssertEqual(status.discovery, .unavailable)

        await advertiser.setFailing(false)
        try await service.retry()
        status = await service.status()
        XCTAssertEqual(status.discovery, .active)

        await advertiser.setFailing(true)
        await service.handle(.pathChanged)
        try await waitForService(service) { $0.discovery == .unavailable }
        await advertiser.setFailing(false)
        await service.handle(.pathChanged)
        try await waitForService(service) { $0.discovery == .active }
        await service.shutdown()
    }

    func testPathChangeClosesSessionsOnVanishedAddresses() async throws {
        let broker = FakeBroker()
        let service = PairingService(repository: try await makeStore(), keys: MemoryKeys(), crypto: crypto,
                                     broker: broker, advertiser: FakeAdvertiser(), network: FakeNetwork(),
                                     networkEvents: FakeNetworkEvents(), refreshDelay: .milliseconds(1))
        await service.start()
        await service.handle(.pathChanged)
        for _ in 0..<100 where await broker.reachabilityChecks.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let checks = await broker.reachabilityChecks
        XCTAssertEqual(checks, [["192.168.1.10"]])
        await service.shutdown()
    }

    func testBrokerReadsLocalIPv4IncludingMappedIPv6() {
        let port = NWEndpoint.Port(rawValue: 1883)!
        XCTAssertEqual(MQTTSyncBroker.localIPv4(.hostPort(host: .ipv4(IPv4Address("192.168.1.10")!), port: port)), "192.168.1.10")
        XCTAssertEqual(MQTTSyncBroker.localIPv4(.hostPort(host: .ipv6(IPv6Address("::ffff:10.0.0.7")!), port: port)), "10.0.0.7")
        XCTAssertNil(MQTTSyncBroker.localIPv4(.hostPort(host: .ipv6(IPv6Address("fe80::1")!), port: port)))
        XCTAssertNil(MQTTSyncBroker.localIPv4(nil))
    }

    private func waitForAdvertiser(_ advertiser: FakeAdvertiser,
                                   until condition: (FakeAdvertiser) async -> Bool) async throws {
        for _ in 0..<100 {
            if await condition(advertiser) { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for the advertiser")
        throw CancellationError()
    }

    private func waitForService(_ service: PairingService, until condition: (PairingStatus) -> Bool) async throws {
        for _ in 0..<100 {
            if condition(await service.status()) { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for the discovery state")
        throw CancellationError()
    }

    private func waitForDevice(_ service: PairingService,
                               until condition: (TrustedMobileDevice) -> Bool) async throws -> TrustedMobileDevice {
        for _ in 0..<100 {
            if let device = try await service.trustedDevices().first(where: { $0.deviceID == mobileID }), condition(device) {
                return device
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for the device state")
        throw CancellationError()
    }

    private static let desktopPeer = MobileSyncPeerVersion(appVersion: "1.0.0", build: 5, syncProtocols: 1...1,
                                                           minimumPeerBuild: 0)
    private static let mobilePeer = MobileSyncPeerVersion(appVersion: "1.3.0", build: 13, syncProtocols: 1...1,
                                                          minimumPeerBuild: 0)

    func testHTTPServerStreamsAssetsAndBoundsRequests() async throws {
        let server = NWSyncHTTPServer()
        let file = try temporaryDirectory().appendingPathComponent("asset.bin")
        let content = Data((0..<600_000).map { UInt8($0 % 251) })
        try content.write(to: file)
        let files = NativeMobileSyncFiles(files: NativeLibraryFiles(), artwork: DiskArtworkCache(directory: file.deletingLastPathComponent()),
                                          artworkDirectory: file.deletingLastPathComponent())
        let port = try await server.start { request in
            if request.path == "/asset", let reader = try? await files.open(path: file.path, folder: nil) {
                return .asset(headers: [("ETag", "e")], reader: reader)
            }
            return .data(status: 200, contentType: "application/json", headers: [],
                         body: Data("\(request.method) \(request.path) \(request.body.count)".utf8))
        }
        defer { Task { await server.stop() } }
        let base = URL(string: "http://127.0.0.1:\(port)")!
        let (asset, response) = try await URLSession.shared.data(from: base.appendingPathComponent("asset"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "ETag"), "e")
        XCTAssertEqual(asset, content)
        var post = URLRequest(url: base.appendingPathComponent("mobile-sync/v1/x"))
        post.httpMethod = "POST"
        post.httpBody = Data("{}".utf8)
        let (echo, _) = try await URLSession.shared.data(for: post)
        XCTAssertEqual(String(decoding: echo, as: UTF8.self), "POST /mobile-sync/v1/x 2")
    }

    // MARK: Fixtures

    private func expectRead(_ client: RawMQTTClient, _ count: Int, _ expected: Data,
                            file: StaticString = #filePath, line: UInt = #line) async throws {
        let data = try await client.read(count)
        XCTAssertEqual(data, expected, file: file, line: line)
    }

    private struct PairingFixture {
        var request: PairingProtocol.Request
        let payload: Data
    }

    private func signedPairingRequest(_ key: Curve25519.Signing.PrivateKey, status: PairingStatus, requestID: String,
                                      issuedAt: Date = Date()) throws -> PairingFixture {
        var request = PairingProtocol.Request(
            requestID: requestID, desktopID: status.deviceID, desktopPublicKey: Base64URL.encode(status.publicKey),
            mobileID: mobileID, mobileName: "Pixel", mobilePlatform: "Android",
            mobilePublicKey: Base64URL.encode(key.publicKey.rawRepresentation), nonce: Base64URL.encode(crypto.randomBytes(32)),
            issuedAt: Int64(issuedAt.timeIntervalSince1970 * 1000), signature: "")
        request.signature = Base64URL.encode(try key.signature(for: try XCTUnwrap(PairingProtocol.requestSigningInput(request))))
        return PairingFixture(request: request, payload: encode(request))
    }

    private func encode(_ request: PairingProtocol.Request, version: Int = PairingProtocol.version) -> Data {
        SyncJSON.object([("version", .int(version)), ("type", .string("pair.request")), ("request_id", .string(request.requestID)),
                         ("desktop_id", .string(request.desktopID)), ("desktop_public_key", .string(request.desktopPublicKey)),
                         ("mobile_id", .string(request.mobileID)), ("mobile_name", .string(request.mobileName)),
                         ("mobile_platform", .string(request.mobilePlatform)), ("mobile_public_key", .string(request.mobilePublicKey)),
                         ("nonce", .string(request.nonce)), ("issued_at", .int(request.issuedAt)),
                         ("signature", .string(request.signature))]).data
    }

    private func signed(_ key: Curve25519.Signing.PrivateKey, _ method: String, _ path: String, nonce: String,
                        body: Data = Data()) -> SyncHTTPRequest {
        // Android signs `ISO_INSTANT` (RFC 3339 with `Z`).
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let timestamp = formatter.string(from: Date())
        let input = MobileSyncProtocol.httpSigningInput(method: method, path: path, bodyHash: HexDigest.string(crypto.sha256(body)),
                                                        timestamp: timestamp, nonce: nonce)
        return SyncHTTPRequest(method: method, path: path, headers: [
            "x-airmedy-mobile-id": mobileID, "x-airmedy-timestamp": timestamp, "x-airmedy-nonce": nonce,
            "x-airmedy-signature": Base64URL.encode(try! key.signature(for: input)),
        ], body: body)
    }

    private static func signedReceipt(_ key: Curve25519.Signing.PrivateKey, mobileID: String, planID: String,
                                      assetID: String, complete: Bool,
                                      storage: (required: Int64, available: Int64)? = nil) throws -> Data {
        var receipt = MobileSyncProtocol.Receipt(planID: planID, mobileID: mobileID, assetID: assetID, complete: complete,
                                                 errorCode: storage == nil ? nil : "insufficient_storage",
                                                 requiredBytes: storage?.required, availableBytes: storage?.available,
                                                 issuedAt: Int64(Date().timeIntervalSince1970 * 1000), signature: "")
        receipt.signature = Base64URL.encode(try key.signature(for: receipt.signingInput))
        return Data(String(decoding: receipt.signingInput, as: UTF8.self)
            .replacingOccurrences(of: #""signature":"""#, with: #""signature":"\#(receipt.signature)""#).utf8)
    }

    private func pair(_ store: SQLiteStore, key: Data = Data(repeating: 9, count: 32)) async throws {
        try await store.saveTrustedDevice(TrustedMobileDevice(deviceID: mobileID, publicKey: key, displayName: "Pixel",
                                                              platform: "Android", pairedAt: Date(), lastSeenAt: Date()))
    }

    private func lyricsService(_ store: SQLiteStore, files: NativeLibraryFiles) -> LyricsService {
        LyricsService(repository: store, localFiles: FileLocalLyricsStore(files: files), files: files,
                      providers: LyricsProviderLookup(store: NoPlugins(), preferences: { LyricsPluginPreferences(providers: [], formats: LyricsPluginPreferences.defaultFormats) }),
                      parser: NativeLyricsContentParser())
    }

    private func makeStore() async throws -> SQLiteStore { try await makeStoreWithConnection(tracks: []).0 }

    private func makeStoreWithConnection(tracks: [String]) async throws -> (SQLiteStore, SQLiteConnection) {
        let url = try temporaryDirectory().appendingPathComponent("sync.sqlite")
        let store = SQLiteStore()
        try await store.open(url: url)
        let db = try SQLiteConnection(url: url)
        let now = SQLiteStore.timestamp()
        for id in tracks {
            try db.run("INSERT INTO tracks (id,path,title,sort_title,mtime,created_at,updated_at) VALUES (?,?,?,?,0,?,?)",
                       values: [.text(id), .text("/Music/\(id).mp3"), .text(id), .text(id), .text(now), .text(now)])
        }
        return (store, db)
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory.resolvingSymlinksInPath()
    }
}

// MARK: Test doubles

private extension ISO8601DateFormatter {
    static var fractional: ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }
}

private actor FakeBroker: SyncBroker {
    let extendedLyrics: Bool

    init(extendedLyrics: Bool = false) { self.extendedLyrics = extendedLyrics }

    func supportsExtendedLyrics(deviceID: String) -> Bool { extendedLyrics }

    private(set) var published: [(String, Data)] = []
    private var onPublish: (@Sendable (String, Data) async -> Void)?
    private var running = false
    private var failingPrefix: String?

    func failPublishes(withPrefix prefix: String) { failingPrefix = prefix }
    func setOnPublish(_ handler: @escaping @Sendable (String, Data) async -> Void) { onPublish = handler }
    private var onConnection: (@Sendable (String, SyncConnectionEvent) -> Void)?

    func start(desktopID: String, preferredPort: Int, onConnection: @escaping @Sendable (String, SyncConnectionEvent) -> Void) -> Int {
        running = true
        self.onConnection = onConnection
        return 1883
    }
    func emit(_ deviceID: String, _ event: SyncConnectionEvent) { onConnection?(deviceID, event) }
    func stop() { running = false }
    func isRunning() -> Bool { running }
    func disconnect(deviceID: String) {}
    private(set) var reachabilityChecks: [Set<String>] = []
    func closeSessions(unreachableFrom localAddresses: Set<String>) { reachabilityChecks.append(localAddresses) }
    func publish(topic: String, payload: Data) async throws {
        if let failingPrefix, topic.hasPrefix(failingPrefix) { throw PairingError.unavailable }
        published.append((topic, payload))
        await onPublish?(topic, payload)
    }
    func subscribe(_ filter: String, handler: @escaping @Sendable (Data) -> Void) {}
}

private actor FakeServer: SyncHTTPServer {
    private(set) var handler: (@Sendable (SyncHTTPRequest) async -> SyncHTTPResponse)?
    func start(handler: @escaping @Sendable (SyncHTTPRequest) async -> SyncHTTPResponse) -> Int {
        self.handler = handler
        return 8080
    }
    func stop() {}
}

private actor MemoryKeys: PairingKeyStore {
    private var key: Data?
    init(_ key: Data? = nil) { self.key = key }
    func load() -> Data? { key }
    func save(_ privateKey: Data) { key = privateKey }
}

private actor FakeAdvertiser: PairingAdvertiser {
    enum Call: Equatable { case advertise(token: String, port: Int), stop }
    private(set) var calls: [Call] = []
    private var failing = false

    func setFailing(_ value: Bool) { failing = value }
    var isAdvertising: Bool {
        guard case .advertise? = calls.last else { return false }
        return true
    }
    var advertiseCount: Int { calls.filter { $0 != .stop }.count }

    func advertise(token: String, port: Int) async throws {
        if failing {
            calls.append(.stop)
            throw PairingError.broadcastUnavailable
        }
        calls.append(.advertise(token: token, port: port))
    }
    func stopAdvertising() async { calls.append(.stop) }
}

/// Events are driven through `PairingService.handle(_:)`; the stream itself stays open and silent.
private struct FakeNetworkEvents: LocalNetworkEvents {
    func events() -> AsyncStream<LocalNetworkEvent> { AsyncStream { _ in } }
}

private struct FakeNetwork: LocalNetworkAddresses {
    func addresses() async -> [LocalNetworkAddress] { [LocalNetworkAddress(ip: "192.168.1.10", interface: "en0", kind: .wifi)] }
}

private struct NoPlugins: LyricsPluginStore {
    func inspect(id: String) async -> LyricsPluginInspection {
        LyricsPluginInspection(plugin: LyricsPlugin(id: id, name: id, bundled: false, status: .missing, error: "missing"))
    }
    func install(archive: URL) async throws -> String { throw LyricsPluginError("unsupported") }
    func remove(id: String) async throws {}
}

private actor ConnectionLog {
    private(set) var entries: [(String, Bool)] = []
    func append(_ value: String, _ flag: Bool) { entries.append((value, flag)) }
}

private actor EventLog {
    private(set) var entries: [(String, SyncConnectionEvent)] = []
    func append(_ deviceID: String, _ event: SyncConnectionEvent) { entries.append((deviceID, event)) }
}

/// A minimal MQTT 3.1.1 client over loopback for broker interoperability checks.
private final class RawMQTTClient: Sendable {
    private let connection: NWConnection

    init(port: Int) async throws {
        connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(port))!, using: .tcp)
        let once = ResumeOnce()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: if once.claim() { continuation.resume() }
                case .failed(let error), .waiting(let error): if once.claim() { continuation.resume(throwing: error) }
                default: break
                }
            }
            connection.start(queue: .global())
        }
    }

    func cancel() { connection.cancel() }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    func read(_ count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: data ?? Data()) }
            }
        }
    }

    static func connect(clientID: String, userName: String? = nil) -> Data {
        packet(0x10, string("MQTT") + Data([4, userName == nil ? 0x02 : 0x82, 0, 60]) + string(clientID)
               + (userName.map(string) ?? Data()))
    }

    static func subscribe(id: UInt16, topics: [String]) -> Data {
        packet(0x82, Data([UInt8(id >> 8), UInt8(id & 0xFF)]) + topics.reduce(Data()) { $0 + string($1) + Data([1]) })
    }

    static func publish(topic: String, payload: String, id: UInt16) -> Data {
        packet(0x32, string(topic) + Data([UInt8(id >> 8), UInt8(id & 0xFF)]) + Data(payload.utf8))
    }

    private static func string(_ value: String) -> Data {
        Data([UInt8(value.utf8.count >> 8), UInt8(value.utf8.count & 0xFF)]) + Data(value.utf8)
    }

    private static func packet(_ header: UInt8, _ body: Data) -> Data {
        var data = Data([header])
        var length = body.count
        repeat {
            var byte = UInt8(length % 128)
            length /= 128
            if length > 0 { byte |= 0x80 }
            data.append(byte)
        } while length > 0
        return data + body
    }
}
