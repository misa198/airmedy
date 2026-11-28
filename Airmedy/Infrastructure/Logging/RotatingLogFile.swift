import Darwin
import Foundation
import Synchronization
import zlib

nonisolated final class RotatingLogFile: Sendable {
    private struct State {
        var timer: (any DispatchSourceTimer)?
        var handle: FileHandle?
    }

    private static let day: TimeInterval = 86_400
    private let queue = DispatchQueue(label: "misa198.airmedy.log-file", qos: .utility)
    private let state = Mutex(State())
    private let directory: URL
    private let active: URL
    private let maxBytes: UInt64
    private let diagnostics = AppLog("logging")

    init(dataDirectory: URL, maxBytes: UInt64 = 10 * 1_024 * 1_024) {
        directory = dataDirectory.appendingPathComponent("logs", isDirectory: true)
        active = directory.appendingPathComponent("airmedy.log")
        self.maxBytes = maxBytes
    }

    func start() {
        queue.async { [self] in
            state.withLock { state in
                guard state.timer == nil else { return }
                let timer = DispatchSource.makeTimerSource(queue: queue)
                let seconds = Date.now.timeIntervalSince1970
                let midnight = (floor(seconds / Self.day) + 1) * Self.day
                timer.schedule(wallDeadline: .now() + (midnight - seconds), repeating: .seconds(Int(Self.day)))
                timer.setEventHandler { [weak self] in self?.rotate() }
                state.timer = timer
                timer.resume()
                do {
                    state.handle = try openActive()
                    maintainArchives()
                } catch {
                    diagnostics.error("Could not open app log", detail: error.localizedDescription)
                }
            }
        }
    }

    func append(level: String, category: String, message: String) {
        let timestamp = Date.now
        queue.async { [self] in
            state.withLock { state in
                guard state.timer != nil else { return }
                let line = "\(timestamp.ISO8601Format(.iso8601(timeZone: .gmt, includingFractionalSeconds: true))) level=\(level) category=\(category) msg=\(message.debugDescription)\n"
                let data = Data(line.utf8)
                do {
                    guard data.count <= maxBytes else { throw CocoaError(.fileWriteOutOfSpace) }
                    if state.handle == nil { state.handle = try openActive() }
                    if let size = try state.handle?.offset(), size + UInt64(data.count) > maxBytes {
                        try rotate(&state)
                    }
                    try state.handle?.write(contentsOf: data)
                } catch {
                    state.handle = nil
                    diagnostics.error("Could not write app log", detail: error.localizedDescription)
                }
            }
        }
    }

    func rotate() {
        queue.async { [self] in
            state.withLock { state in
                guard state.timer != nil else { return }
                do { try rotate(&state) }
                catch { diagnostics.error("Could not rotate app log", detail: error.localizedDescription) }
            }
        }
    }

    func finish() async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                state.withLock { state in
                    state.timer?.cancel()
                    state.timer = nil
                    state.handle = nil
                }
                continuation.resume()
            }
        }
    }

    private func openActive() throws -> FileHandle {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let attributes = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard attributes.isDirectory == true, attributes.isSymbolicLink == false else {
            throw CocoaError(.fileWriteUnknown)
        }
        let fd = open(active.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG else {
            throw CocoaError(.fileWriteUnknown)
        }
        try handle.seekToEnd()
        return handle
    }

    private func rotate(_ state: inout State) throws {
        let handle = try state.handle ?? openActive()
        if try handle.offset() > 0 {
            let formatter = archiveFormatter()
            let files = FileManager.default
            var stamp = Date.now
            var backup: URL
            repeat {
                backup = directory.appendingPathComponent("airmedy-\(formatter.string(from: stamp)).log")
                stamp += 0.001
            } while files.fileExists(atPath: backup.path) || files.fileExists(atPath: backup.appendingPathExtension("gz").path)
            state.handle = nil
            try handle.close()
            try files.moveItem(at: active, to: backup)
            state.handle = try openActive()
        } else {
            state.handle = handle
        }
        maintainArchives()
    }

    private func archiveFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH-mm-ss.SSS"
        return formatter
    }

    private func maintainArchives() {
        let files = FileManager.default
        let formatter = archiveFormatter()
        let cutoff = Date.now - 7 * Self.day
        do {
            let entries = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey])
            let entriesByDate = entries.compactMap { url -> (url: URL, timestamp: Date)? in
                let name = url.lastPathComponent.replacingOccurrences(of: #"(\.gz(\.tmp)?)$"#, with: "", options: .regularExpression)
                guard name.hasPrefix("airmedy-"), name.hasSuffix(".log"), name.count == 35,
                      (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                      let timestamp = formatter.date(from: String(name.dropFirst(8).dropLast(4))),
                      name == "airmedy-\(formatter.string(from: timestamp)).log" else { return nil }
                return (url, timestamp)
            }
            for entry in entriesByDate where entry.url.pathExtension == "tmp" {
                try? files.removeItem(at: entry.url)
            }
            let archives = Dictionary(grouping: entriesByDate.filter { $0.url.pathExtension != "tmp" }, by: \.timestamp)
            for (index, timestamp) in archives.keys.sorted(by: >).enumerated() {
                do {
                    let urls = archives[timestamp, default: []].map(\.url)
                    if index >= 7 || timestamp < cutoff {
                        for url in urls { try files.removeItem(at: url) }
                    } else if let source = urls.first(where: { $0.pathExtension == "log" }) {
                        try compress(source)
                    }
                } catch {
                    diagnostics.error("Could not maintain app log archive", detail: error.localizedDescription)
                }
            }
        } catch {
            diagnostics.error("Could not list app log archives", detail: error.localizedDescription)
        }
    }

    private func compress(_ source: URL) throws {
        let files = FileManager.default
        let destination = source.appendingPathExtension("gz")
        let temporary = destination.appendingPathExtension("tmp")
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { try? files.removeItem(at: temporary) }
        guard let output = gzdopen(fd, "wb") else {
            close(fd)
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            let input = try FileHandle(forReadingFrom: source)
            while let chunk = try input.read(upToCount: 64 * 1_024), !chunk.isEmpty {
                let written = chunk.withUnsafeBytes { gzwrite(output, $0.baseAddress, UInt32($0.count)) }
                guard written == chunk.count else { throw CocoaError(.fileWriteUnknown) }
            }
        } catch {
            gzclose(output)
            throw error
        }
        guard gzclose(output) == Z_OK else { throw CocoaError(.fileWriteUnknown) }
        guard rename(temporary.path, destination.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try files.removeItem(at: source)
    }
}
