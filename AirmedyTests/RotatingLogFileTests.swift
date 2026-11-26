import XCTest
import zlib
@testable import Airmedy

final class RotatingLogFileTests: XCTestCase {
    func testAppLogRotatesAndGzipsWhenNextRecordExceedsSizeLimit() async throws {
        let dataDirectory = try makeDataDirectory()
        defer { try? FileManager.default.removeItem(at: dataDirectory) }
        let writer = RotatingLogFile(dataDirectory: dataDirectory, maxBytes: 240)
        let log = AppLog("test", file: writer)
        writer.start()
        log.info("first \(String(repeating: "a", count: 110))")
        log.error("second", detail: "private-detail")
        log.warning("third\nline \(String(repeating: "b", count: 65))")
        await writer.finish()

        let logs = dataDirectory.appendingPathComponent("logs")
        let archives = try FileManager.default.contentsOfDirectory(atPath: logs.path).filter { $0.hasSuffix(".log.gz") }
        let archive = try XCTUnwrap(archives.first)
        XCTAssertEqual(archives.count, 1)
        let old = try readGzip(logs.appendingPathComponent(archive))
        let current = try String(contentsOf: logs.appendingPathComponent("airmedy.log"), encoding: .utf8)
        XCTAssertTrue(old.contains("level=INFO category=test msg=\"first"))
        XCTAssertTrue(old.contains("level=ERROR category=test msg=\"second\""))
        XCTAssertFalse(old.contains("private-detail"))
        XCTAssertTrue(current.contains("level=WARN category=test msg=\"third\\nline"))
    }

    func testRotationAndStartupKeepSevenRecentArchivesAndIgnoreOtherFiles() async throws {
        let files = FileManager.default
        let dataDirectory = try makeDataDirectory()
        defer { try? files.removeItem(at: dataDirectory) }
        let logs = dataDirectory.appendingPathComponent("logs")
        try files.createDirectory(at: logs, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH-mm-ss.SSS"
        let recent = (1...7).map { Date.now - Double($0 * 60) }
        let old = Date.now - 8 * 86_400
        for timestamp in recent + [old] {
            try Data().write(to: logs.appendingPathComponent("airmedy-\(formatter.string(from: timestamp)).log.gz"))
        }
        let unrelated = logs.appendingPathComponent("airmedy-custom.log.gz")
        try Data("keep".utf8).write(to: unrelated)

        let writer = RotatingLogFile(dataDirectory: dataDirectory)
        let log = AppLog("test", file: writer)
        writer.start()
        log.info("before scheduled rotation")
        writer.rotate()
        log.debugSink?("after scheduled rotation")
        await writer.finish()

        let names = try files.contentsOfDirectory(atPath: logs.path)
        XCTAssertEqual(names.filter { $0 != unrelated.lastPathComponent && $0.hasSuffix(".log.gz") }.count, 7)
        XCTAssertFalse(names.contains("airmedy-\(formatter.string(from: old)).log.gz"))
        XCTAssertFalse(names.contains("airmedy-\(formatter.string(from: try XCTUnwrap(recent.last))).log.gz"))
        XCTAssertTrue(names.contains(unrelated.lastPathComponent))
        let current = try String(contentsOf: logs.appendingPathComponent("airmedy.log"), encoding: .utf8)
        XCTAssertFalse(current.contains("before scheduled rotation"))
        #if DEBUG
        XCTAssertTrue(current.contains("level=DEBUG category=test msg=\"after scheduled rotation\""))
        #endif
    }

    private func makeDataDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func readGzip(_ url: URL) throws -> String {
        let file = try XCTUnwrap(gzopen(url.path, "rb"))
        defer { gzclose(file) }
        let bytes = try FileHandle(forReadingFrom: url).read(upToCount: 2)
        XCTAssertEqual(bytes, Data([0x1f, 0x8b]))
        var buffer = [UInt8](repeating: 0, count: 1024)
        let count = buffer.withUnsafeMutableBytes { gzread(file, $0.baseAddress, UInt32($0.count)) }
        XCTAssertGreaterThan(count, 0)
        return String(decoding: buffer.prefix(max(0, Int(count))), as: UTF8.self)
    }
}
