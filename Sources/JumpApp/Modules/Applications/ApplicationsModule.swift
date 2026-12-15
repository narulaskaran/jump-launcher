import AppKit
import Foundation
import JumpCore

@MainActor
final class ApplicationsModule: JumpModule {
    let id = "apps"
    let displayName = "Applications"

    var isEnabled: Bool = true
    struct Shortcut {
        let action: PaletteActionDescriptor
        let route: ModuleRoute
    }
    var shortcuts: [String: Shortcut] = [:] {
        didSet { rebuildEmptyQueryCache() }
    }
    var onAppsUpdated: (() -> Void)?

    private let scanner = AppScanner()
    private var apps: [DiscoveredAppBundle] = []
    private var appsByID: [String: DiscoveredAppBundle] = [:]
    private var runningBundleIDs: Set<String> = []
    /// Empty-query rows (score 0, running badge + actions). Rebuilt only when
    /// `apps` or `runningBundleIDs` change — browse-all must not map the catalog again.
    private var cachedEmptyQueryItems: [PaletteItem] = []
    private var emptyQueryCacheReady = false
    private var launchObserver: NSObjectProtocol?
    private var terminateObserver: NSObjectProtocol?
    private var started = false
    private var catalogGeneration: UInt64 = 0

    private enum ActionID {
        static let open = "open"
        static let quit = "quit"
        static let forceQuit = "forceQuit"
        static let forceQuitConfirmed = "forceQuitConfirmed"
        static let restart = "restart"
        static let reveal = "reveal"
        static let copyPath = "copyPath"
    }

    private static let openAction = PaletteActionDescriptor(
        id: ActionID.open,
        title: "Open",
        icon: "arrow.up.forward.app",
        shortcutHint: "Return"
    )
    private static let quitAction = PaletteActionDescriptor(
        id: ActionID.quit,
        title: "Quit",
        icon: "xmark.circle"
    )
    private static let forceQuitAction = PaletteActionDescriptor(
        id: ActionID.forceQuit,
        title: "Force Quit",
        icon: "xmark.octagon",
        role: .destructive,
        requiresConfirmation: true
    )
    private static let restartAction = PaletteActionDescriptor(
        id: ActionID.restart,
        title: "Restart",
        icon: "arrow.clockwise"
    )
    private static let revealAction = PaletteActionDescriptor(
        id: ActionID.reveal,
        title: "Reveal in Finder",
        icon: "folder"
    )
    private static let copyPathAction = PaletteActionDescriptor(
        id: ActionID.copyPath,
        title: "Copy Path",
        icon: "doc.on.doc"
    )
    private static let idleActions: [PaletteActionDescriptor] = [
        openAction, revealAction, copyPathAction,
    ]
    private static let runningActions: [PaletteActionDescriptor] = [
        openAction, quitAction, forceQuitAction, restartAction, revealAction, copyPathAction,
    ]

    func start() async {
        started = true
        installRunningObservers()
        refreshRunningBundleIDs(notify: false)
        let generation = catalogGeneration
        scanner.start { [weak self] apps in
            Task { @MainActor in
                guard let self, self.started else { return }
                self.apply(apps)
            }
        }
        let apps = await scanner.rescan()
        guard started, generation == catalogGeneration else { return }
        apply(apps)
    }

    func stop() async {
        started = false
        catalogGeneration &+= 1
        removeRunningObservers()
        scanner.stop()
        cachedEmptyQueryItems = []
        emptyQueryCacheReady = false
    }

    func reloadApps() async -> Int {
        let generation = catalogGeneration
        refreshRunningBundleIDs(notify: false)
        let apps = await scanner.rescan()
        guard started, generation == catalogGeneration else { return apps.count }
        apply(apps)
        return apps.count
    }

    func rootItems(for query: String) -> [PaletteItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            if !emptyQueryCacheReady {
                rebuildEmptyQueryCache()
            }
            return cachedEmptyQueryItems
        }
        return apps.compactMap { app in
            guard let score = FuzzyMatcher.score(
                query: trimmed,
                title: app.displayName,
                alternateNames: [app.englishName, app.fileStem].compactMap { $0 },
                keywords: app.keywords
            ) else {
                return nil
            }
            return makeItem(for: app, score: score)
        }
    }

    func perform(actionID: String, itemID: String, context: any PaletteContext) async -> ActionOutcome {
        guard let app = appsByID[itemID] else { return .none }
        if let shortcut = shortcuts[app.bundleID], shortcut.action.id == actionID {
            return .push(shortcut.route)
        }
        switch actionID {
        case ActionID.open:
            return await open(app, context: context)
        case ActionID.quit:
            return quit(app)
        case ActionID.forceQuit:
            return .requireConfirmation(
                title: "Force Quit \(app.displayName)?",
                message: "Unsaved changes may be lost.",
                confirmLabel: "Force Quit",
                moduleID: id,
                actionID: ActionID.forceQuitConfirmed,
                itemID: itemID
            )
        case ActionID.forceQuitConfirmed:
            return forceQuit(app)
        case ActionID.restart:
            return await restart(app, context: context)
        case ActionID.reveal:
            NSWorkspace.shared.activateFileViewerSelecting([app.url])
            return .dismiss
        case ActionID.copyPath:
            context.copyToPasteboard(.text(app.url.path(percentEncoded: false)), markInternal: true)
            return .toast("Copied path", .success, dismiss: true)
        default:
            return .none
        }
    }

    // MARK: - Items

    private func apply(_ apps: [DiscoveredAppBundle]) {
        self.apps = apps
        var indexed: [String: DiscoveredAppBundle] = [:]
        indexed.reserveCapacity(apps.count)
        for app in apps {
            indexed[identity(for: app)] = app
        }
        appsByID = indexed
        rebuildEmptyQueryCache()
        onAppsUpdated?()
    }

    /// One `PaletteItem` per app, including the running badge. Called from `apply`
    /// and when the running set changes — never from the browse-all keystroke.
    private func rebuildEmptyQueryCache() {
        if apps.isEmpty {
            cachedEmptyQueryItems = []
        } else {
            cachedEmptyQueryItems = apps.map { makeItem(for: $0, score: 0) }
        }
        emptyQueryCacheReady = true
    }

    private func makeItem(for app: DiscoveredAppBundle, score: Int) -> PaletteItem {
        let running = isRunning(app)
        let key = identity(for: app)
        var actions = running ? Self.runningActions : Self.idleActions
        if let shortcut = shortcuts[app.bundleID] { actions.insert(shortcut.action, at: 1) }
        return PaletteItem(
            id: key,
            moduleID: id,
            title: app.displayName,
            keywords: app.keywords,
            icon: .appBundlePath(app.url.path(percentEncoded: false)),
            badge: running ? "Running" : nil,
            matchScore: score,
            frecencyKey: key,
            primaryActionID: ActionID.open,
            actions: actions
        )
    }

    private func identity(for app: DiscoveredAppBundle) -> String {
        if app.bundleID.isEmpty {
            return "\(id):path:\(app.resolvedURL.path(percentEncoded: false))"
        }
        return "\(id):\(app.bundleID)"
    }

    private func isRunning(_ app: DiscoveredAppBundle) -> Bool {
        if !app.bundleID.isEmpty {
            return runningBundleIDs.contains(app.bundleID)
        }
        return runningApplication(matching: app) != nil
    }

    // MARK: - Actions

    private func open(_ app: DiscoveredAppBundle, context: any PaletteContext) async -> ActionOutcome {
        do {
            _ = try await NSWorkspace.shared.openApplication(at: app.url, configuration: .init())
        } catch {
            return .toast("Couldn't open \(app.displayName)", .error, dismiss: true)
        }
        context.recordFrecencyUse(key: identity(for: app))
        return .dismiss
    }

    private func quit(_ app: DiscoveredAppBundle) -> ActionOutcome {
        guard let running = runningApplication(matching: app), !running.isTerminated else {
            return .toast("\(app.displayName) is not running", .info, dismiss: true)
        }
        if running.terminate() {
            return .toast("Quit \(app.displayName)", .success, dismiss: true)
        }
        return .toast("\(app.displayName) needs your attention to quit", .info, dismiss: true)
    }

    private func forceQuit(_ app: DiscoveredAppBundle) -> ActionOutcome {
        guard let running = runningApplication(matching: app), !running.isTerminated else {
            return .toast("\(app.displayName) is not running", .info, dismiss: true)
        }
        running.forceTerminate()
        return .toast("Force quit \(app.displayName)", .info, dismiss: true)
    }

    private func restart(_ app: DiscoveredAppBundle, context: any PaletteContext) async -> ActionOutcome {
        guard let running = runningApplication(matching: app), !running.isTerminated else {
            return await open(app, context: context)
        }
        guard running.terminate() else {
            return .toast("\(app.displayName) refused Quit — save or dismiss dialog", .info, dismiss: true)
        }
        guard await waitUntilTerminated(running) else {
            return .toast("Timed out waiting for \(app.displayName) to quit", .error, dismiss: true)
        }
        do {
            _ = try await NSWorkspace.shared.openApplication(at: app.url, configuration: .init())
        } catch {
            return .toast("Couldn't reopen \(app.displayName)", .error, dismiss: true)
        }
        return .toast("Restarted \(app.displayName)", .success, dismiss: true)
    }

    private func runningApplication(matching app: DiscoveredAppBundle) -> NSRunningApplication? {
        let displayPath = app.url.path(percentEncoded: false)
        let resolvedPath = app.resolvedURL.path(percentEncoded: false)
        let matches = NSWorkspace.shared.runningApplications.filter { running in
            guard !running.isTerminated else { return false }
            if !app.bundleID.isEmpty, running.bundleIdentifier == app.bundleID {
                return true
            }
            guard let bundleURL = running.bundleURL else { return false }
            let path = bundleURL.path(percentEncoded: false)
            return path == displayPath || path == resolvedPath
        }
        guard !matches.isEmpty else { return nil }
        let regular = matches.filter { $0.activationPolicy == .regular }
        let pool = regular.isEmpty ? matches : regular
        if let frontmost = NSWorkspace.shared.frontmostApplication,
           let match = pool.first(where: { $0.processIdentifier == frontmost.processIdentifier }) {
            return match
        }
        return pool.first
    }

    /// Notification plus `isTerminated` polling, capped at 5 seconds. Does not relaunch on timeout.
    private func waitUntilTerminated(_ application: NSRunningApplication) async -> Bool {
        if application.isTerminated { return true }
        let pid = application.processIdentifier
        return await withCheckedContinuation { continuation in
            let gate = TerminationGate(continuation)
            let center = NSWorkspace.shared.notificationCenter
            let token = center.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification,
                object: nil,
                queue: .main
            ) { notification in
                let quitting = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard quitting?.processIdentifier == pid else { return }
                gate.resume(true)
            }
            Task { @MainActor in
                defer { center.removeObserver(token) }
                let deadline = ContinuousClock.now + .seconds(5)
                while ContinuousClock.now < deadline {
                    if application.isTerminated {
                        gate.resume(true)
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                gate.resume(application.isTerminated)
            }
        }
    }

    // MARK: - Running apps

    private func installRunningObservers() {
        guard launchObserver == nil, terminateObserver == nil else { return }
        let center = NSWorkspace.shared.notificationCenter
        launchObserver = center.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshRunningBundleIDs(notify: true)
            }
        }
        terminateObserver = center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshRunningBundleIDs(notify: true)
            }
        }
    }

    private func removeRunningObservers() {
        let center = NSWorkspace.shared.notificationCenter
        if let launchObserver {
            center.removeObserver(launchObserver)
            self.launchObserver = nil
        }
        if let terminateObserver {
            center.removeObserver(terminateObserver)
            self.terminateObserver = nil
        }
    }

    private func refreshRunningBundleIDs(notify: Bool) {
        var updated: Set<String> = []
        updated.reserveCapacity(runningBundleIDs.count)
        for application in NSWorkspace.shared.runningApplications {
            guard !application.isTerminated, let bundleID = application.bundleIdentifier, !bundleID.isEmpty else {
                continue
            }
            updated.insert(bundleID)
        }
        guard updated != runningBundleIDs else { return }
        runningBundleIDs = updated
        rebuildEmptyQueryCache()
        if notify {
            onAppsUpdated?()
        }
    }
}

private final class TerminationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?

    init(_ continuation: CheckedContinuation<Bool, Never>) {
        self.continuation = continuation
    }

    func resume(_ value: Bool) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: value)
    }
}
