import Foundation
import os

/// One place for log output. Goes to the unified log (Console.app, subsystem
/// `dev.screenshotter`) and to stderr, so it shows up when the binary is run
/// from a terminal.
enum Log {
    private static let logger = Logger(subsystem: "dev.screenshotter", category: "app")

    static func info(_ message: String) {
        logger.info("\(message, privacy: .public)")
        FileHandle.standardError.write(Data("[Screenshotter] \(message)\n".utf8))
    }

    static func milliseconds(since start: CFAbsoluteTime) -> String {
        String(format: "%.0f ms", (CFAbsoluteTimeGetCurrent() - start) * 1000)
    }
}
