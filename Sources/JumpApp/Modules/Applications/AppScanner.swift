import CoreServices
import Foundation
import JumpCore

/// Discovers `.app` bundles off the main thread and watches the install roots with one `FSEventStream`.
///
/// The stream uses only `kFSEventStreamCreateFlagNoDefer` and `kFSEventStreamCreateFlagIgnoreSelf`,
/// so callbacks report the changed directory (C strings, not file-level events). A debounced rescan
/// runs when that directory is a watched root, a vendor folder, or anything inside an `.app`.
final class AppScanner: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.ksn.jump.app-scanner", qos: .utility)
    private let queueKey = DispatchSpecificKey<UInt8>()

    private var onUpdate: (@Sendable ([DiscoveredAppBundle]) -> Void)?
    private let directoryWatcher = FSEventDirectoryWatcher()
    private var watchedPaths: [String] = []
    private var watching = false
    private var stopped = false
    private var debounceWorkItem: DispatchWorkItem?
    private var scanning = false
    private var scanAgain = false
    private var scanGeneration: UInt64 = 0
    private var pendingPriority: TaskPriority = .utility
    private var latest: [DiscoveredAppBundle] = []
    private var waiters: [CheckedContinuation<[DiscoveredAppBundle], Never>] = []

    private static let streamLatency: CFTimeInterval = 1.0
    private static let eventDebounce: TimeInterval = 0.3

    init() {
        queue.setSpecific(key: queueKey, value: 1)
    }

    deinit {
        syncOnQueue {
            self.invalidateLocked()
        }
    }

    func start(onUpdate: @escaping @Sendable ([DiscoveredAppBundle]) -> Void) {
        queue.async { [self] in
            self.onUpdate = onUpdate
            self.stopped = false
            self.watching = true
            self.updateStreamIfNeeded()
        }
    }

    /// Invalidates and releases the `FSEventStream` before returning.
    func stop() {
        syncOnQueue {
            self.invalidateLocked()
        }
    }

    /// Re-reads every root. If `~/Applications` appeared after the stream was created, the stream is rebuilt.
    func rescan() async -> [DiscoveredAppBundle] {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard !self.stopped else {
                    continuation.resume(returning: self.latest)
                    return
                }
                self.waiters.append(continuation)
                self.requestScan(immediate: true)
            }
        }
    }

    // MARK: - Stream

    private func invalidateLocked() {
        stopped = true
        watching = false
        scanGeneration &+= 1
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        scanAgain = false
        scanning = false
        onUpdate = nil
        teardownStream()
        resumeWaiters(with: latest)
    }

    private func updateStreamIfNeeded() {
        guard watching, !stopped else { return }
        let desired = AppDiscovery.watchPaths()
        if desired == watchedPaths, directoryWatcher.isRunning { return }
        restartStream(paths: desired)
    }

    private func restartStream(paths: [String]) {
        teardownStream()
        guard !paths.isEmpty else { return }

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let flags = FSEventStreamEventFlags(kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagIgnoreSelf)
        guard directoryWatcher.restart(
            paths: paths,
            latency: Self.streamLatency,
            flags: flags,
            queue: queue,
            context: &context,
            callback: Self.fsEventCallback
        ) else {
            return
        }
        watchedPaths = paths
    }

    private func teardownStream() {
        directoryWatcher.stop()
        watchedPaths = []
    }

    private static let fsEventCallback: FSEventStreamCallback = { _, info, numEvents, eventPaths, eventFlags, _ in
        guard let info, numEvents > 0 else { return }
        let scanner = Unmanaged<AppScanner>.fromOpaque(info).takeUnretainedValue()
        scanner.handleEvents(count: numEvents, eventPaths: eventPaths, eventFlags: eventFlags)
    }

    /// Invoked on `queue` by FSEvents.
    private func handleEvents(
        count: Int,
        eventPaths: UnsafeMutableRawPointer,
        eventFlags: UnsafePointer<FSEventStreamEventFlags>
    ) {
        guard !stopped else { return }
        let paths = FSEventDirectoryWatcher.cStringEventPaths(from: eventPaths, count: count)
        let watched = watchedPaths
        for index in 0..<count {
            let flags = eventFlags[index]
            let path = AppDiscovery.normalize(paths[index])
            if AppDiscovery.eventShouldRescan(path: path, flags: flags, watchedPaths: watched) {
                requestScan(immediate: false)
                return
            }
        }
    }

    // MARK: - Scan scheduling

    private func requestScan(immediate: Bool) {
        pendingPriority = immediate ? .userInitiated : .utility
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        if immediate {
            beginScanIfIdle()
            return
        }
        let work = DispatchWorkItem { [weak self] in
            self?.debounceWorkItem = nil
            self?.beginScanIfIdle()
        }
        debounceWorkItem = work
        queue.asyncAfter(deadline: .now() + Self.eventDebounce, execute: work)
    }

    private func beginScanIfIdle() {
        guard !stopped else { return }
        if scanning {
            scanAgain = true
            return
        }
        scanning = true
        scanGeneration &+= 1
        let token = scanGeneration
        let priority = pendingPriority
        if watching {
            updateStreamIfNeeded()
        }
        Task.detached(priority: priority) { [weak self] in
            let apps = AppCanonicalizer.canonicalize(AppDiscovery.discover())
            self?.finishScan(apps, token: token)
        }
    }

    private func finishScan(_ apps: [DiscoveredAppBundle], token: UInt64) {
        queue.async { [self] in
            guard token == self.scanGeneration, !self.stopped else { return }
            self.scanning = false
            self.latest = apps
            let again = self.scanAgain
            self.scanAgain = false
            if again {
                self.beginScanIfIdle()
                return
            }
            if self.watching {
                self.updateStreamIfNeeded()
            }
            if self.waiters.isEmpty {
                self.onUpdate?(apps)
            } else {
                self.resumeWaiters(with: apps)
            }
        }
    }

    private func resumeWaiters(with apps: [DiscoveredAppBundle]) {
        let pending = waiters
        waiters = []
        for waiter in pending {
            waiter.resume(returning: apps)
        }
    }

    private func syncOnQueue(_ body: () -> Void) {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            body()
        } else {
            queue.sync(execute: body)
        }
    }
}

/// Filesystem walk for the standard application roots. Never enters an `.app` bundle.
private enum AppDiscovery {
    private static let applicationsPath = "/Applications"
    private static let systemApplicationsPath = "/System/Applications"
    private static let utilitiesPath = "/System/Applications/Utilities"
    private static let cryptexPath = "/System/Volumes/Preboot/Cryptexes/App/System/Applications"
    private static let finderPath = "/System/Library/CoreServices/Finder.app"
    private static let genericBundleLabels: Set<String> = ["com", "org", "net", "io", "edu", "me", "co", "app", "dev"]
    private static let rescanFlags: FSEventStreamEventFlags = {
        FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs)
            | FSEventStreamEventFlags(kFSEventStreamEventFlagUserDropped)
            | FSEventStreamEventFlags(kFSEventStreamEventFlagKernelDropped)
            | FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged)
            | FSEventStreamEventFlags(kFSEventStreamEventFlagHistoryDone)
            | FSEventStreamEventFlags(kFSEventStreamEventFlagMount)
            | FSEventStreamEventFlags(kFSEventStreamEventFlagUnmount)
    }()

    static func watchPaths() -> [String] {
        var paths: [String] = []
        if directoryExists(atPath: applicationsPath) {
            paths.append(applicationsPath)
        }
        if directoryExists(atPath: systemApplicationsPath) {
            paths.append(systemApplicationsPath)
        }
        let home = homeApplicationsPath()
        if directoryExists(atPath: home) {
            paths.append(home)
        }
        return paths
    }

    static func discover() -> [DiscoveredAppBundle] {
        var found: [DiscoveredAppBundle] = []
        found.reserveCapacity(128)
        collect(URL(fileURLWithPath: applicationsPath, isDirectory: true), includeVendorFolders: true, into: &found)
        collect(URL(fileURLWithPath: systemApplicationsPath, isDirectory: true), includeVendorFolders: false, into: &found)
        collect(URL(fileURLWithPath: utilitiesPath, isDirectory: true), includeVendorFolders: false, into: &found)
        let home = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true)
        if directoryExists(home) {
            collect(home, includeVendorFolders: true, into: &found)
        }
        let cryptex = URL(fileURLWithPath: cryptexPath, isDirectory: true)
        if directoryExists(cryptex) {
            collect(cryptex, includeVendorFolders: false, into: &found)
        }
        let finder = URL(fileURLWithPath: finderPath, isDirectory: true)
        if directoryExists(finder) {
            found.append(makeBundle(at: finder))
        }
        return found
    }

    static func eventShouldRescan(path: String, flags: FSEventStreamEventFlags, watchedPaths: [String]) -> Bool {
        if flags & rescanFlags != 0 { return true }
        if path.isEmpty || path == "/" { return flags != 0 }
        if pathContainsAppBundle(path) { return true }
        if watchedPaths.contains(path) { return true }
        if path == utilitiesPath { return true }
        let home = homeApplicationsPath()
        if isImmediateChild(path, of: applicationsPath) { return true }
        if isImmediateChild(path, of: home) { return true }
        if isImmediateChild(path, of: utilitiesPath) { return true }
        return false
    }

    static func normalize(_ path: String) -> String {
        guard path.count > 1, path.hasSuffix("/") else { return path }
        return String(path.dropLast())
    }

    private static func collect(_ directory: URL, includeVendorFolders: Bool, into found: inout [DiscoveredAppBundle]) {
        guard directoryExists(directory) else { return }
        for child in childURLs(of: directory) {
            if isAppBundle(child) {
                found.append(makeBundle(at: child))
                continue
            }
            guard includeVendorFolders, isVendorDirectory(child) else { continue }
            for nested in childURLs(of: child) where isAppBundle(nested) {
                found.append(makeBundle(at: nested))
            }
        }
    }

    private static func makeBundle(at url: URL) -> DiscoveredAppBundle {
        autoreleasepool {
            let resolved = url.resolvingSymlinksInPath()
            let (bundleRoot, info) = readBundleInfo(url: url, resolved: resolved)
            let bundleID = nonempty(info["CFBundleIdentifier"]) ?? ""
            let displayName = localizedDisplayName(for: url)
            let english = englishName(bundleRoot: bundleRoot, info: info).map(strippingAppSuffix)
            let version = nonempty(info["CFBundleShortVersionString"])
            return DiscoveredAppBundle(
                bundleID: bundleID,
                displayName: displayName,
                englishName: english,
                fileStem: url.deletingPathExtension().lastPathComponent,
                url: url,
                resolvedURL: resolved,
                shortVersion: version,
                keywords: keywords(bundleID: bundleID)
            )
        }
    }

    /// Reads `Info.plist` directly without constructing `Foundation.Bundle` /
    /// `CFBundle`, which would permanently cache every scanned app's Info.plist
    /// and resource directory table inside CoreFoundation's global bundle table.
    private static func readBundleInfo(url: URL, resolved: URL) -> (root: URL, info: [String: Any]) {
        for candidate in [url, resolved] {
            if let info = readPlistDictionary(at: candidate.appendingPathComponent("Contents/Info.plist")) {
                return (candidate, info)
            }
            if let info = readPlistDictionary(at: candidate.appendingPathComponent("Info.plist")) {
                return (candidate, info)
            }
        }
        return (url, [:])
    }

    private static func readPlistDictionary(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
    }

    private static func localizedDisplayName(for url: URL) -> String {
        var name = FileManager.default.displayName(atPath: url.path(percentEncoded: false))
        name = strippingAppSuffix(name)
        if name.isEmpty {
            return url.deletingPathExtension().lastPathComponent
        }
        return name
    }

    /// English `CFBundleDisplayName` / `CFBundleName`, then the development-region Info.plist.
    private static func englishName(bundleRoot: URL, info: [String: Any]) -> String? {
        for localization in ["en", "English", "en_US", "en-US"] {
            if let name = stringsName(bundleRoot: bundleRoot, localization: localization) {
                return name
            }
        }
        if let name = nonempty(info["CFBundleDisplayName"]) { return name }
        return nonempty(info["CFBundleName"])
    }

    private static func stringsName(bundleRoot: URL, localization: String) -> String? {
        let relativePaths = [
            "Contents/Resources/\(localization).lproj/InfoPlist.strings",
            "\(localization).lproj/InfoPlist.strings"
        ]
        for relative in relativePaths {
            let url = bundleRoot.appendingPathComponent(relative)
            guard let dictionary = readStringsDictionary(at: url) else { continue }
            if let name = nonempty(dictionary["CFBundleDisplayName"]) { return name }
            if let name = nonempty(dictionary["CFBundleName"]) { return name }
        }
        return nil
    }

    private static func readStringsDictionary(at url: URL) -> [String: Any]? {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
            return nil
        }
        return NSDictionary(contentsOf: url) as? [String: Any]
    }

    /// Bundle-id keywords without the leading reverse-DNS label (`com.apple.Safari` → `apple`, `safari`).
    private static func keywords(bundleID: String) -> [String] {
        let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var parts = trimmed.split(separator: ".").map(String.init)
        if let first = parts.first, genericBundleLabels.contains(first.lowercased()) {
            parts.removeFirst()
        }
        var result: [String] = []
        var seen = Set<String>()
        func append(_ raw: String) {
            let word = raw.lowercased()
            guard word.count >= 2, seen.insert(word).inserted else { return }
            result.append(word)
        }
        if parts.count >= 2 {
            append(parts.joined(separator: "."))
        }
        for part in parts {
            append(part)
        }
        return result
    }

    private static func childURLs(of directory: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        )) ?? []
    }

    private static func isAppBundle(_ url: URL) -> Bool {
        url.lastPathComponent.lowercased().hasSuffix(".app")
    }

    /// A real directory that is not itself an app bundle. Symlinks are followed, but not into an `.app`.
    private static func isVendorDirectory(_ url: URL) -> Bool {
        if isAppBundle(url) { return false }
        let resolved = url.resolvingSymlinksInPath()
        if isAppBundle(resolved) { return false }
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { return true }
        return (try? resolved.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }

    private static func pathContainsAppBundle(_ path: String) -> Bool {
        path.split(separator: "/").contains { $0.lowercased().hasSuffix(".app") }
    }

    private static func isImmediateChild(_ path: String, of parent: String) -> Bool {
        let prefix = parent.hasSuffix("/") ? parent : parent + "/"
        guard path.hasPrefix(prefix) else { return false }
        return !path.dropFirst(prefix.count).contains("/")
    }

    private static func homeApplicationsPath() -> String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true)
            .path(percentEncoded: false)
    }

    private static func directoryExists(_ url: URL) -> Bool {
        directoryExists(atPath: url.path(percentEncoded: false))
    }

    private static func directoryExists(atPath path: String) -> Bool {
        var isDirectory = ObjCBool(false)
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private static func strippingAppSuffix(_ name: String) -> String {
        guard name.count > 4, name.lowercased().hasSuffix(".app") else { return name }
        return String(name.dropLast(4))
    }

    private static func nonempty(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
