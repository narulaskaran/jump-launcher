import AppKit
import Foundation
import JumpCore
import SwiftUI

@MainActor
public protocol PaletteContext: AnyObject {
    var isPresentingModal: Bool { get set }
    func screenHeightChanged()
    func dismiss()
    func push(_ route: ModuleRoute)
    func pop()
    func showToast(_ message: String, style: ToastStyle)
    func showPersistentHUD(_ message: String, token: UUID)
    func dismissPersistentHUD(token: UUID)
    func copyToPasteboard(_ content: PasteboardPayload, markInternal: Bool)
    func recordFrecencyUse(key: String)
    func openSettings()
    func reloadApplications() async -> Int
    func reloadScripts() async -> Int
    func requestPaletteRefresh()
}

@MainActor
public protocol PaletteScreenController: AnyObject {
    var route: ModuleRoute { get }
    var title: String { get }
    var searchPlaceholder: String? { get }
    /// Footer label for Return on this screen (e.g. "Start"). `nil` shows "Open".
    var primaryActionHint: String? { get }
    /// Panel height while this screen is on top. `nil` uses the expanded height.
    var preferredPanelHeight: CGFloat? { get }
    var searchQuery: String { get set }
    var rows: [PaletteItem] { get }
    var selectedIndex: Int { get set }

    func actionsForSelectedRow() -> [PaletteActionDescriptor]
    func performSelectedPrimary(context: any PaletteContext) async -> ActionOutcome
    func performAction(_ actionID: String, context: any PaletteContext) async -> ActionOutcome
    func handlesConfirmationAction(_ actionID: String) -> Bool
    func handleKeyEquivalent(_ event: NSEvent, context: any PaletteContext) -> Bool
    func onDismiss()
    func makeBodyView() -> AnyView
}

public extension PaletteScreenController {
    var searchPlaceholder: String? { nil }
    var primaryActionHint: String? { nil }
    var preferredPanelHeight: CGFloat? { nil }
    var rows: [PaletteItem] { [] }
    func actionsForSelectedRow() -> [PaletteActionDescriptor] { [] }
    func handlesConfirmationAction(_ actionID: String) -> Bool { false }
    func handleKeyEquivalent(_ event: NSEvent, context: any PaletteContext) -> Bool { false }
    func onDismiss() {}
}

@MainActor
public protocol JumpModule: AnyObject {
    var id: String { get }
    var displayName: String { get }
    var isEnabled: Bool { get set }
    var requiredPermissions: [PermissionKind] { get }

    func start() async
    func stop() async

    /// Fast synchronous root search (< 5 ms). Never performs disk or network I/O.
    func rootItems(for query: String) -> [PaletteItem]

    /// Optional async stream for future I/O-backed modules (File Search, LLM, iMessage).
    func asyncRootUpdates(for query: String, token: SearchToken) -> AsyncStream<[PaletteItem]>?

    /// Optional instant inline banner result (e.g. Calculator).
    func inlineResult(for query: String) -> InlineResult?

    /// Action dispatch by value ID (zero closures in PaletteItem).
    func perform(actionID: String, itemID: String, context: any PaletteContext) async -> ActionOutcome

    /// Optional pushed sub-screen controller.
    func makeScreenController(route: ModuleRoute, context: any PaletteContext) -> (any PaletteScreenController)?

    /// Optional module-specific Settings UI.
    func makeSettingsView() -> AnyView?

    /// Called when the palette hides so modules can purge transient decoded caches.
    func handlePaletteDidHide()
}

public extension JumpModule {
    var requiredPermissions: [PermissionKind] { [] }
    func asyncRootUpdates(for query: String, token: SearchToken) -> AsyncStream<[PaletteItem]>? { nil }
    func inlineResult(for query: String) -> InlineResult? { nil }
    func makeScreenController(route: ModuleRoute, context: any PaletteContext) -> (any PaletteScreenController)? { nil }
    func makeSettingsView() -> AnyView? { nil }
    func handlePaletteDidHide() {}
}

@MainActor
public final class ModuleRegistry {
    public private(set) var modules: [any JumpModule] = []
    private var byID: [String: any JumpModule] = [:]

    public init() {}

    public func register(_ module: any JumpModule) {
        guard byID[module.id] == nil else { return }
        modules.append(module)
        byID[module.id] = module
    }

    public func module(for id: String) -> (any JumpModule)? {
        byID[id]
    }

    public var enabledModules: [any JumpModule] {
        modules.filter(\.isEnabled)
    }

    public func startEnabledModules() async {
        for module in enabledModules {
            await module.start()
        }
    }

    public func stopAllModules() async {
        for module in modules {
            await module.stop()
        }
    }

    public func setEnabled(_ enabled: Bool, for moduleID: String) async {
        guard let module = byID[moduleID], module.isEnabled != enabled else { return }
        module.isEnabled = enabled
        if enabled {
            await module.start()
        } else {
            await module.stop()
        }
    }

    public func notifyPaletteDidHide() {
        for module in enabledModules {
            module.handlePaletteDidHide()
        }
    }
}
