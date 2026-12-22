import Foundation
import os

/// A short diagnostic log kept only on this phone. It leaves the phone only when the person chooses to
/// send or share it from Settings, Help, Debug Log.
///
/// Log what happened, never what a person typed or received: no message text,
/// names, handles, Recovery Key or tokens.
enum AppLog {
    static func info(_ category: String, _ message: @autoclosure () -> String) {
        write("INFO", category, message())
    }

    static func error(_ category: String, _ message: @autoclosure () -> String) {
        write("ERROR", category, message())
    }

    private static func write(_ level: String, _ category: String, _ message: String) {
        #if DEMO_DATA
        // Also shown in the Xcode console, in test builds only.
        Logger(subsystem: Bundle.main.bundleIdentifier ?? "WireDogMessenger", category: category)
            .log(level: level == "ERROR" ? .error : .default, "\(message, privacy: .public)")
        #endif
        LogStore.shared.append(level: level, category: category, message: message)
    }
}

/// One line per entry in a file that survives restarts, encrypted and left out of backups. The oldest half is dropped when
/// it fills up.
final class LogStore: @unchecked Sendable {
    /// When tests run, they log to a file of their own, so a test run on a phone doesn't fill the real log.
    static let shared: LogStore = {
        let testing = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        let file = testing ? FileManager.default.temporaryDirectory.appending(path: "tests-app.log")
                           : AppGroup.directory.appending(path: "Logs/app.log")
        return LogStore(file: file)
    }()

    private let file: URL
    private let maxBytes: Int
    private let vault: LocalVault
    private static let purpose = "app.log"
    /// All file access happens here.
    private let queue = DispatchQueue(label: "com.wiredog.messenger.log")
    private let timestamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS Z"
        return formatter
    }()

    init(file: URL, maxBytes: Int = 1_000_000, vault: LocalVault = .shared) {
        self.file = file
        self.maxBytes = maxBytes
        self.vault = vault
    }

    /// A safety net for text the app didn't write itself, such as a system error: takes out anything shaped like a web
    /// address, handle, IP address or identifier. Code that logs must still not pass names or anything a person typed, which
    /// no pattern can recognise.
    static func scrub(_ message: String) -> String {
        scrubbed.reduce(message) { $0.replacingOccurrences(of: $1.pattern, with: $1.with, options: .regularExpression) }
    }

    private static let scrubbed: [(pattern: String, with: String)] = [
        (#"[A-Za-z][A-Za-z0-9+.\-]*://[^\s,;"'{}()<>]+"#, "[url]"),
        (#"(?i)\b[a-z0-9_]{3,20}\.[bcdfghjkmnpqrstvwxz]{4}[0-9]{4}\b"#, "[handle]"),
        (#"(?i)[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"#, "[id]"),
        (#"\b(?:[0-9]{1,3}\.){3}[0-9]{1,3}\b"#, "[ip]"),
        (#"(?i)\b(?:(?:[0-9a-f]{1,4}:){4,7}[0-9a-f]{1,4}|[0-9a-f]{1,4}::[0-9a-f:]*)"#, "[ip]"),
        // Long runs with a digit in them: keys, tokens and IDs. Slashes are left out so that request paths stay readable.
        (#"(?<![A-Za-z0-9+_\-])(?=[A-Za-z+_\-]*[0-9])[A-Za-z0-9+_\-]{16,}"#, "[id]"),
    ]

    /// The log as it is, decrypted. Nil when it can't be read just now (before the phone's first unlock), so that it is
    /// left alone and not written over.
    private func contents() -> Data? {
        guard FileManager.default.fileExists(atPath: file.path) else { return Data() }
        guard let stored = try? Data(contentsOf: file) else { return nil }
        do { return try vault.open(stored, purpose: Self.purpose) }
        // Sealed under a key that is gone: start again.
        catch VaultError.unreadable { return Data() }
        catch { return nil }
    }

    func append(level: String, category: String, message: String) {
        let date = Date()
        queue.async { [self] in
            let flat = Self.scrub(message.components(separatedBy: .newlines).joined(separator: " "))
            let line = "\(timestamp.string(from: date)) \(level) [\(category)] \(flat)\n"
            guard var data = contents() else { return }
            data.append(Data(line.utf8))
            if data.count > maxBytes {
                let tail = data.suffix(maxBytes / 2)
                // Start at a whole line.
                data = Data(tail.drop { $0 != UInt8(ascii: "\n") }.dropFirst())
            }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            // A line that can't be sealed is dropped: it is never written in the clear.
            guard let sealed = try? vault.seal(data, purpose: Self.purpose),
                  (try? sealed.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil else { return }
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var url = file
            try? url.setResourceValues(values)
        }
    }

    /// Waits until everything logged so far is on disk. For a process that is about to be stopped, such as the notification extension.
    func flush() { queue.sync {} }

    /// Oldest first.
    func lines() -> [String] {
        queue.sync {
            let text = String(decoding: contents() ?? Data(), as: UTF8.self)
            return text.split(separator: "\n").map(String.init)
        }
    }

    func clear() {
        queue.sync { try? FileManager.default.removeItem(at: file) }
    }

    /// A dated copy for the share sheet. It is readable, because the person is sending it.
    func export() throws -> URL {
        let text = lines().joined(separator: "\n") + "\n"
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let copy = FileManager.default.temporaryDirectory
            .appending(path: "wiredog-logs-\(formatter.string(from: Date())).txt")
        try Data(text.utf8).write(to: copy, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return copy
    }
}
