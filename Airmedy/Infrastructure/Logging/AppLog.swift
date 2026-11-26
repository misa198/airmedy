import OSLog

/// App-wide logging under one subsystem. The single switch for log levels:
/// `debug` and its message evaluation are compiled out of Release. The file
/// receives public messages only, with private details left to Unified Logging.
nonisolated struct AppLog: Sendable {
    static let subsystem = "misa198.airmedy"
    private let logger: Logger
    private let category: String
    private let file: RotatingLogFile?

    init(_ category: String, file: RotatingLogFile? = nil) {
        self.category = category
        self.file = file
        logger = Logger(subsystem: Self.subsystem, category: category)
    }

    func debug(_ message: @autoclosure () -> String) {
        #if DEBUG
        let text = message()
        writeDebug(text)
        #endif
    }

    /// Debug sink for injected `trace` closures. Nil in Release, so a caller's
    /// `trace?(…)` never evaluates its message.
    var debugSink: (@Sendable (String) -> Void)? {
        #if DEBUG
        { message in writeDebug(message) }
        #else
        nil
        #endif
    }

    #if DEBUG
    private func writeDebug(_ message: String) {
        logger.debug("\(message, privacy: .public)")
        file?.append(level: "DEBUG", category: category, message: message)
    }
    #endif

    func info(_ message: String) {
        logger.info("\(message, privacy: .public)")
        file?.append(level: "INFO", category: category, message: message)
    }

    func warning(_ message: String) {
        logger.warning("\(message, privacy: .public)")
        file?.append(level: "WARN", category: category, message: message)
    }

    func error(_ message: String) {
        logger.error("\(message, privacy: .public)")
        file?.append(level: "ERROR", category: category, message: message)
    }

    func error(_ message: String, detail: String) {
        logger.error("\(message, privacy: .public) detail=\(detail, privacy: .private)")
        file?.append(level: "ERROR", category: category, message: message)
    }
}
