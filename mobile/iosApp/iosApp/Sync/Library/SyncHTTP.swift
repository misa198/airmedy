import CryptoKit
import Foundation
import SharedLogic

/// Signs desktop sync HTTP requests with the pairing key: Ed25519 over method, raw path, body
/// SHA-256, ISO-8601 timestamp and a fresh nonce, as the desktop's `authorize` expects.
struct SyncRequestSigner: Sendable {
    let identity: PairingIdentityStore

    func signedRequest(method: String, url: URL, mobileID: String, body: Data = Data(),
                       contentType: String? = nil, timeout: TimeInterval) throws -> URLRequest {
        guard try identity.mobileID() == mobileID else { throw SyncHTTPError.identityChanged }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let timestamp = formatter.string(from: Date())
        var nonce = Data(count: 32)
        guard nonce.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }) == errSecSuccess else {
            throw PairingIdentityError.randomUnavailable
        }
        let nonceText = nonce.base64URL
        let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? url.path
        let input = Data("\(method)\n\(path)\n\(body.sha256Hex)\n\(timestamp)\n\(nonceText)".utf8)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = method
        if !body.isEmpty || method != "GET" { request.httpBody = body }
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        request.setValue(mobileID, forHTTPHeaderField: "X-Airmedy-Mobile-ID")
        request.setValue(timestamp, forHTTPHeaderField: "X-Airmedy-Timestamp")
        request.setValue(nonceText, forHTTPHeaderField: "X-Airmedy-Nonce")
        request.setValue(try identity.sign(input).base64URL, forHTTPHeaderField: "X-Airmedy-Signature")
        return request
    }
}

enum SyncHTTPError: LocalizedError {
    case identityChanged
    case invalidURL
    case status(Int, String)
    case responseTooLarge
    case invalidResponse(String)

    var errorDescription: String? {
        switch self {
        case .identityChanged: "Pairing identity changed"
        case .invalidURL: "Invalid desktop sync URL"
        case .status(let code, let operation): "\(operation) failed (\(code))"
        case .responseTooLarge: "Reconciliation response is too large"
        case .invalidResponse(let reason): reason
        }
    }
}

/// Only plain HTTP on the LAN address the signed request names is accepted.
func desktopSyncURL(_ raw: String) -> URL? {
    guard let url = URL(string: raw), url.scheme == "http", url.host?.isEmpty == false else { return nil }
    return url
}

/// Concurrent asset pulls. They wait on the LAN and storage rather than the CPU, and the desktop
/// accepts up to 32 connections; the URL session allows the same number per host.
let syncDownloadParallelism = 6

func makeSyncURLSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.waitsForConnectivity = false
    configuration.timeoutIntervalForRequest = 60
    configuration.httpMaximumConnectionsPerHost = syncDownloadParallelism
    return URLSession(configuration: configuration)
}

/// Pulls the signed manifest and content-addressed assets over the desktop's sync HTTP server.
final class IOSLibrarySyncPuller: NSObject, LibrarySyncPuller, @unchecked Sendable {
    private let signer: SyncRequestSigner
    private let filesDirectory: URL
    private let session: URLSession

    init(identity: PairingIdentityStore, filesDirectory: URL, session: URLSession = makeSyncURLSession()) {
        signer = SyncRequestSigner(identity: identity)
        self.filesDirectory = filesDirectory
        self.session = session
    }

    func manifest(request: LibrarySyncRequest) async throws -> PulledManifest {
        guard let url = desktopSyncURL(request.manifestUrl) else { throw libraryPullError(LibrarySyncFailureTransport(reason: "Invalid desktop sync URL")) }
        let data = try await withAuthorizationRetry(operation: "Manifest download") {
            let urlRequest = try signer.signedRequest(method: "GET", url: url, mobileID: request.mobileId, timeout: 60)
            let (data, response) = try await session.data(for: urlRequest)
            return (data, response)
        }
        return PulledManifest(body: String(decoding: data, as: UTF8.self), sha256: data.sha256Hex)
    }

    func asset(request: LibrarySyncRequest, asset: LibrarySyncAsset) async throws -> PulledAsset {
        let base = request.manifestUrl.components(separatedBy: "/").dropLast().joined(separator: "/")
        guard let url = desktopSyncURL("\(base)/assets/\(asset.id)") else {
            throw libraryPullError(LibrarySyncFailureTransport(reason: "Invalid desktop sync URL"))
        }
        let relativePath = "\(IOSLibrarySyncStore.assetsDirectory)/\(asset.sha256)"
        let destination = filesDirectory.appendingPathComponent(relativePath)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let (downloaded, headerHash) = try await withAuthorizationRetry(operation: "Asset download") {
            let urlRequest = try signer.signedRequest(method: "GET", url: url, mobileID: request.mobileId, timeout: 60)
            let (temporary, response) = try await session.download(for: urlRequest)
            let http = response as? HTTPURLResponse
            if !(200..<300).contains(http?.statusCode ?? 0) { try? fileManager.removeItem(at: temporary) }
            let headerHash = http?.value(forHTTPHeaderField: "X-Airmedy-SHA256") ?? ""
            return ((temporary, headerHash), response)
        }
        defer { try? fileManager.removeItem(at: downloaded) }
        let (hash, size) = try fileDigest(downloaded)
        guard headerHash.caseInsensitiveCompare(asset.sha256) == .orderedSame,
              hash.caseInsensitiveCompare(asset.sha256) == .orderedSame, size == asset.size else {
            throw libraryPullError(LibrarySyncFailureHashMismatch.shared)
        }
        if fileManager.fileExists(atPath: destination.path) { try fileManager.removeItem(at: destination) }
        try fileManager.moveItem(at: downloaded, to: destination)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var excluded = destination
        try? excluded.setResourceValues(values)
        return PulledAsset(relativePath: relativePath, sha256: hash, size: size)
    }

    /// One retry after 401, so a nonce or clock hiccup does not fail a long transfer;
    /// 404 means the desktop superseded the plan.
    private func withAuthorizationRetry<T>(operation: String,
                                           _ attempt: () async throws -> (T, URLResponse)) async throws -> T {
        for index in 0..<2 {
            let value: T
            let response: URLResponse
            do {
                (value, response) = try await attempt()
            } catch let error as NSError where error.domain == NSURLErrorDomain {
                throw libraryPullError(LibrarySyncFailureTransport(reason: error.localizedDescription))
            }
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            switch code {
            case 200..<300: return value
            case 401 where index == 0: continue
            case 401: throw libraryPullError(LibrarySyncFailureTransport(reason: "Desktop rejected sync credentials"))
            case 404: throw libraryPullError(LibrarySyncFailureSuperseded.shared)
            default: throw libraryPullError(LibrarySyncFailureTransport(reason: "\(operation) failed (\(code))"))
            }
        }
        throw libraryPullError(LibrarySyncFailureTransport(reason: "Desktop rejected sync credentials"))
    }

    private func fileDigest(_ url: URL) throws -> (String, Int64) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var size: Int64 = 0
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: chunk)
            size += Int64(chunk.count)
        }
        return (hasher.finalize().hexString, size)
    }
}

/// HTTP adapter for the short-lived, plan-independent reconciliation session: uploads pending
/// playlist edits, then exchanges listening history with the desktop and verifies its signature.
final class IOSPlaylistReconciliationTransport: NSObject, PlaylistReconciliationTransport, @unchecked Sendable {
    private let signer: SyncRequestSigner
    private let identity: PairingIdentityStore
    private let store: IOSLibrarySyncStore
    private let session: URLSession

    static let listeningRetention: TimeInterval = 180 * 24 * 60 * 60
    static let maxResponseBytes = 32 * 1024 * 1024

    init(identity: PairingIdentityStore, store: IOSLibrarySyncStore, session: URLSession = makeSyncURLSession()) {
        signer = SyncRequestSigner(identity: identity)
        self.identity = identity
        self.store = store
        self.session = session
    }

    func upload(request: PlaylistReconciliationRequest, mutations: [PlaylistMutation],
                desktop: PairedDesktop) async throws -> [PlaylistMutationResult] {
        let wire = SyncWireJson.shared
        for mutation in mutations where mutation.operation == .setArtwork {
            guard let hash = mutation.payload.artworkSha256,
                  let artwork = try await store.stagedPlaylistArtwork(sha256: hash) else {
                throw LibraryStoreError.invalidAsset
            }
            let bytes = try Data(contentsOf: store.filesDirectory.appendingPathComponent(artwork.relativePath))
            guard bytes.count == artwork.size, bytes.sha256Hex == hash else { throw LibraryStoreError.invalidAsset }
            _ = try await perform("PUT", request.artworkUrl + "/" + hash, request.mobileId, bytes,
                                  contentType: artwork.mime, operation: "Playlist artwork upload")
        }
        let batch = wire.encodeMutationBatch(reconciliationId: request.reconciliationId, mutations: mutations)
        let body = try await perform("POST", request.batchUrl, request.mobileId, Data(batch.utf8), operation: "Playlist mutation upload")
        guard let results = wire.decodeMutationResults(body: String(decoding: body, as: UTF8.self)) else {
            throw SyncHTTPError.invalidResponse("Invalid playlist mutation results")
        }
        let since = Int64((Date().timeIntervalSince1970 - Self.listeningRetention) * 1000)
        let snapshot = try await store.listeningSnapshot(reconciliationId: request.reconciliationId, sinceMs: since)
        let listeningBody = Data(wire.encodeListeningSnapshot(snapshot: snapshot).utf8)
        let response = try await perform("POST", request.listeningUrl, request.mobileId, listeningBody, operation: "Listening sync")
        guard let merged = wire.decodeListeningSnapshot(body: String(decoding: response, as: UTF8.self)),
              merged.version == 1, merged.reconciliationId == request.reconciliationId else {
            throw SyncHTTPError.invalidResponse("Invalid listening sync response")
        }
        guard let signature = Data(base64URL: merged.signature), signature.count == 64,
              identity.verify(publicKey: Data(kotlin: desktop.publicKey),
                              input: Data(kotlin: ListeningSyncProtocol.shared.signingInput(snapshot: merged)),
                              signature: signature) else {
            throw SyncHTTPError.invalidResponse("Invalid listening sync signature")
        }
        try await store.mergeListeningSnapshot(snapshot: merged)
        return results
    }

    private func perform(_ method: String, _ rawURL: String, _ mobileID: String, _ body: Data,
                         contentType: String = "application/json", operation: String) async throws -> Data {
        guard let url = desktopSyncURL(rawURL) else { throw SyncHTTPError.invalidURL }
        let request = try signer.signedRequest(method: method, url: url, mobileID: mobileID, body: body,
                                               contentType: contentType, timeout: 30)
        let (data, response) = try await session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw SyncHTTPError.status(code, operation) }
        guard data.count <= Self.maxResponseBytes else { throw SyncHTTPError.responseTooLarge }
        return data
    }
}
