import Foundation
import Security

/// Keeps the system security tool as the caller so Keychain access survives app replacement.
nonisolated struct SystemKeychainItem: Sendable {
    let service: String
    let account: String
    let label: String

    private static let itemNotFound = Int32(UInt8(truncatingIfNeeded: errSecItemNotFound))
    private static let duplicateItem = Int32(UInt8(truncatingIfNeeded: errSecDuplicateItem))

    func load() throws -> Data? {
        let (status, output) = try run(["find-generic-password", "-s", service, "-a", account, "-w"])
        if status == Self.itemNotFound { return nil }
        guard status == 0 else { throw Self.error(status) }
        let encoded = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .newlines)
        guard let data = Data(base64Encoded: encoded) else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }

    func save(_ data: Data, replace: Bool) throws {
        // The interactive command keeps the credential out of the process arguments.
        guard [service, account].allSatisfy({ $0.range(of: #"\A[A-Za-z0-9.-]+\z"#, options: .regularExpression) != nil }),
              label.range(of: #"\A[A-Za-z0-9. -]+\z"#, options: .regularExpression) != nil else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let update = replace ? "-U " : ""
        let command = Data("add-generic-password \(update)-s \(service) -a \(account) -l \"\(label)\" -w \(data.base64EncodedString())\n".utf8)
        guard command.count < 4096 else { throw CocoaError(.fileWriteUnknown) }
        let (status, _) = try run(["-i"], input: command)
        if status == Self.duplicateItem { throw CocoaError(.fileWriteFileExists) }
        guard status == 0 else { throw Self.error(status) }
    }

    func delete() throws {
        let (status, _) = try run(["delete-generic-password", "-s", service, "-a", account])
        guard status == 0 || status == Self.itemNotFound else { throw Self.error(status) }
    }

    private func run(_ arguments: [String], input: Data? = nil) throws -> (Int32, Data) {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = arguments
        process.standardError = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        let stdin = Pipe()
        if input != nil {
            process.standardInput = stdin
        } else {
            process.standardInput = FileHandle.nullDevice
        }
        try process.run()
        if let input {
            defer { try? stdin.fileHandleForWriting.close() }
            try stdin.fileHandleForWriting.write(contentsOf: input)
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, data)
    }

    private static func error(_ status: Int32) -> Error {
        NSError(domain: "Airmedy.Keychain", code: Int(status))
    }
}
