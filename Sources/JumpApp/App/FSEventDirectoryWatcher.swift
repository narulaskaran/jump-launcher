import CoreServices
import Foundation

/// Owns one `FSEventStream`: create, bind a dispatch queue, start, and tear down.
///
/// Callers supply stream flags and the callback. Path encoding in the callback depends on flags:
/// without `kFSEventStreamCreateFlagUseCFTypes`, `eventPaths` is C-string pointers; with `UseCFTypes`,
/// paths are `CFString`/`NSString` objects — do not assume C strings.
final class FSEventDirectoryWatcher: @unchecked Sendable {
    private var stream: FSEventStreamRef?

    var isRunning: Bool { stream != nil }

    /// Stops and releases any existing stream, then creates and starts a new one.
    /// - Returns: `true` if the stream started successfully.
    @discardableResult
    func restart(
        paths: [String],
        sinceWhen: FSEventStreamEventId = FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
        latency: CFTimeInterval,
        flags: FSEventStreamEventFlags,
        queue: DispatchQueue,
        context: inout FSEventStreamContext,
        callback: @escaping FSEventStreamCallback
    ) -> Bool {
        stop()
        guard !paths.isEmpty else { return false }

        guard let created = FSEventStreamCreate(
            nil,
            callback,
            &context,
            paths as CFArray,
            sinceWhen,
            latency,
            flags
        ) else {
            return false
        }

        FSEventStreamSetDispatchQueue(created, queue)
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            return false
        }

        stream = created
        return true
    }

    func stop() {
        guard let existing = stream else { return }
        stream = nil
        FSEventStreamStop(existing)
        FSEventStreamInvalidate(existing)
        FSEventStreamRelease(existing)
    }

    // MARK: - Event path decoding

    /// Paths when the stream was created without `kFSEventStreamCreateFlagUseCFTypes` (`char **`).
    static func cStringEventPaths(from eventPaths: UnsafeMutableRawPointer, count: Int) -> [String] {
        let base = eventPaths.assumingMemoryBound(to: UnsafePointer<CChar>?.self)
        return (0..<count).map { index in
            if let cString = base[index] {
                return String(cString: cString)
            }
            return ""
        }
    }

    /// Paths when the stream was created with `kFSEventStreamCreateFlagUseCFTypes` (`CFArray` of `CFString`).
    static func cfTypeEventPaths(from eventPaths: UnsafeMutableRawPointer) -> [String] {
        Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as? [String] ?? []
    }
}