import Darwin
import Foundation

/// A lock that holds across processes: the app and the notification extension. Only one at a time may read the
/// encryption state, use it and save it; otherwise one would overwrite the other's changes, or read the same
/// message twice, which breaks the conversation. Keep what is done inside short, and never wait on the network.
struct FileLock {
    let url: URL

    func exclusively<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let descriptor = open(url.path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }
}
