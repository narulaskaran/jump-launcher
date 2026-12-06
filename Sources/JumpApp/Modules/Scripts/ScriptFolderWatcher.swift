import CoreServices
import Darwin
import Foundation
import JumpCore

struct ScriptScanResult: Sendable {
    let scripts: [ScriptDefinition]
    let diagnostics: [SkippedScriptDiagnostic]
}

/// Watches a scripts directory, validates entries, and parses Jump headers off the main thread.
final class ScriptFolderWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.ksn.jump.script-folder-watcher", qos: .utility)
    private let lock = NSLock()

    private var directoryURL: URL
    private var canonicalDirectoryPath: String
    private let directoryWatcher = FSEventDirectoryWatcher()
    private var debounceWorkItem: DispatchWorkItem?
    private var lastKnownDirectoryModification: Date?
    private var scanCompletionHandler: (@MainActor (ScriptScanResult) -> Void)?

    private static let debounceInterval: TimeInterval = 0.3
    private static let headerMaxBytes = 8 * 1024
    private static let headerMaxLines = 30

    private static let readmeFilename = "README.md"
    private static let readmeBody = """
    # Jump Scripts

    Place executable scripts in this folder. Each script must start with a `#!` shebang and be marked executable (`chmod +x`).

    ## Header comments (first 30 lines)

    Use `# @jump.*` metadata in the script header:

    | Header | Description |
    | --- | --- |
    | `# @jump.title` | Display title (defaults to filename) |
    | `# @jump.subtitle` | Optional subtitle |
    | `# @jump.mode` | `silent`, `toast` (default), or `view` |
    | `# @jump.arg1` … `# @jump.arg9` | Argument labels; prefix with `?` for optional, e.g. `# @jump.arg1 ?Branch` |
    | `# @jump.confirm` | `true` or `false` — ask before running |
    | `# @jump.icon` | SF Symbol name (default `terminal`) |

    Scripts should be non-interactive (stdin is not available at runtime).
    """

    init(initialDirectory: URL) {
        let expanded = Self.expandedURL(initialDirectory)
        directoryURL = expanded
        canonicalDirectoryPath = PathContainment.canonicalPath(for: expanded)
    }

    func setScanCompletionHandler(_ handler: (@MainActor (ScriptScanResult) -> Void)?) {
        lock.lock()
        scanCompletionHandler = handler
        lock.unlock()
    }

    func updateDirectory(_ url: URL) {
        queue.async { [self] in
            let expanded = Self.expandedURL(url)
            directoryURL = expanded
            canonicalDirectoryPath = PathContainment.canonicalPath(for: expanded)
            restartStreamLocked()
        }
    }

    func ensureDirectoryAndReadme() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                defer { continuation.resume() }
                let fileManager = FileManager.default
                try? fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
                let entries = (try? fileManager.contentsOfDirectory(
                    at: directoryURL,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                )) ?? []
                let hasUserScript = entries.contains { url in
                    let name = url.lastPathComponent
                    if name.hasPrefix(".") { return false }
                    if url.hasDirectoryPath { return false }
                    let lower = name.lowercased()
                    if lower.hasSuffix(".md") || lower.hasSuffix(".txt") { return false }
                    return true
                }
                guard !hasUserScript else { return }
                let readme = directoryURL.appendingPathComponent(Self.readmeFilename)
                if !fileManager.fileExists(atPath: readme.path) {
                    try? Self.readmeBody.write(to: readme, atomically: true, encoding: .utf8)
                }
            }
        }
    }

    func start() {
        queue.async { [self] in
            restartStreamLocked()
        }
    }

    func stop() {
        queue.async { [self] in
            debounceWorkItem?.cancel()
            debounceWorkItem = nil
            directoryWatcher.stop()
        }
    }

    func scan() async -> ScriptScanResult {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                let result = performScan()
                continuation.resume(returning: result)
            }
        }
    }

    @discardableResult
    func refreshIfModified() async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            queue.async { [self] in
                guard let current = directoryModificationDate() else {
                    continuation.resume(returning: false)
                    return
                }
                if let last = lastKnownDirectoryModification, current <= last {
                    continuation.resume(returning: false)
                    return
                }
                let result = performScan()
                lastKnownDirectoryModification = current
                dispatchScanResult(result)
                continuation.resume(returning: true)
            }
        }
    }

    // MARK: - FSEvents

    private func restartStreamLocked() {
        let path = directoryURL.path
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let flags = FSEventStreamEventFlags(
            kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagUseCFTypes
                | kFSEventStreamCreateFlagIgnoreSelf
        )
        directoryWatcher.restart(
            paths: [path],
            latency: Self.debounceInterval,
            flags: flags,
            queue: queue,
            context: &context,
            callback: ScriptFolderWatcher.fsEventCallback
        )
    }

    private static let fsEventCallback: FSEventStreamCallback = { _, clientInfo, _, _, _, _ in
        guard let clientInfo else { return }
        let watcher = Unmanaged<ScriptFolderWatcher>.fromOpaque(clientInfo).takeUnretainedValue()
        watcher.scheduleDebouncedScan()
    }

    private func scheduleDebouncedScan() {
        debounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let result = performScan()
            if let mtime = directoryModificationDate() {
                lastKnownDirectoryModification = mtime
            }
            dispatchScanResult(result)
        }
        debounceWorkItem = work
        queue.asyncAfter(deadline: .now() + Self.debounceInterval, execute: work)
    }

    private func dispatchScanResult(_ result: ScriptScanResult) {
        lock.lock()
        let handler = scanCompletionHandler
        lock.unlock()
        guard let handler else { return }
        Task { @MainActor in
            handler(result)
        }
    }

    // MARK: - Scan

    private func performScan() -> ScriptScanResult {
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        canonicalDirectoryPath = PathContainment.canonicalPath(for: directoryURL)

        let entries = (try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        var scripts: [ScriptDefinition] = []
        var diagnostics: [SkippedScriptDiagnostic] = []
        scripts.reserveCapacity(entries.count)

        for fileURL in entries {
            let name = fileURL.lastPathComponent
            if name.hasPrefix(".") { continue }
            if fileURL.hasDirectoryPath { continue }
            let lower = name.lowercased()
            if lower.hasSuffix(".md") || lower.hasSuffix(".txt") { continue }

            let path = fileURL.path

            if (try? fileURL.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                let resolved = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
                if !PathContainment.isPath(resolved, containedInCanonical: canonicalDirectoryPath) {
                    diagnostics.append(
                        SkippedScriptDiagnostic(
                            filename: name,
                            path: path,
                            reason: "Symlink escapes scripts directory"
                        )
                    )
                    continue
                }
            } else if !PathContainment.isPath(path, containedInCanonical: canonicalDirectoryPath) {
                continue
            }

            guard access(path, X_OK) == 0 else {
                diagnostics.append(
                    SkippedScriptDiagnostic(
                        filename: name,
                        path: path,
                        reason: "Not executable — run chmod +x"
                    )
                )
                continue
            }

            guard let headerContent = readHeaderContent(at: fileURL) else {
                diagnostics.append(
                    SkippedScriptDiagnostic(
                        filename: name,
                        path: path,
                        reason: "Missing #! shebang"
                    )
                )
                continue
            }

            if !ScriptHeaderParser.hasShebang(headerContent) {
                diagnostics.append(
                    SkippedScriptDiagnostic(
                        filename: name,
                        path: path,
                        reason: "Missing #! shebang"
                    )
                )
                continue
            }

            scripts.append(ScriptHeaderParser.parse(content: headerContent, fileURL: fileURL))
        }

        scripts.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        diagnostics.sort { $0.filename.localizedCaseInsensitiveCompare($1.filename) == .orderedAscending }

        if let mtime = directoryModificationDate() {
            lastKnownDirectoryModification = mtime
        }

        return ScriptScanResult(scripts: scripts, diagnostics: diagnostics)
    }

    private func readHeaderContent(at url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: Self.headerMaxBytes)) ?? Data()
        guard !data.isEmpty else { return "" }
        let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        let lines = text.components(separatedBy: .newlines).prefix(Self.headerMaxLines)
        return lines.joined(separator: "\n")
    }

    private func directoryModificationDate() -> Date? {
        try? FileManager.default.attributesOfItem(atPath: directoryURL.path)[.modificationDate] as? Date
    }

  // MARK: - Path helpers

    private static func expandedURL(_ url: URL) -> URL {
        URL(fileURLWithPath: (url.path as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
    }

    static func directoryURL(fromPreferences path: String) -> URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
    }
}