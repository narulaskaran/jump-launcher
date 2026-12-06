import Foundation
import ServiceManagement

/// Manages Launch at Login for release builds of Jump.
/// Prefers Apple's `SMAppService.mainApp`, and automatically falls back to a standard
/// per-user LaunchAgent (`~/Library/LaunchAgents/com.ksn.jump.plist`) if macOS rejects
/// `SMAppService` for a locally-signed non-notarized build.
@MainActor
enum LaunchAtLoginManager {
    enum State: Equatable {
        case enabledSMAppService
        case enabledLaunchAgent
        case requiresApproval
        case disabled
    }

    private static let agentLabel = "com.ksn.jump.login"

    static var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(agentLabel).plist")
    }

    static var currentState: State {
        let smStatus = SMAppService.mainApp.status
        if smStatus == .enabled {
            return .enabledSMAppService
        }
        if FileManager.default.fileExists(atPath: launchAgentURL.path) {
            return .enabledLaunchAgent
        }
        if smStatus == .requiresApproval {
            return .requiresApproval
        }
        return .disabled
    }

    static var isEnabled: Bool {
        switch currentState {
        case .enabledSMAppService, .enabledLaunchAgent:
            return true
        case .requiresApproval, .disabled:
            return false
        }
    }

    static func setEnabled(_ enabled: Bool) throws {
        guard !AppPaths.isDevChannel else { return }
        if enabled {
            try enable()
        } else {
            try disable()
        }
    }

    private static func enable() throws {
        // Try native SMAppService first.
        do {
            if SMAppService.mainApp.status != .enabled {
                try SMAppService.mainApp.register()
            }
            let status = SMAppService.mainApp.status
            if status == .enabled || status == .requiresApproval {
                // Clean up fallback agent if SMAppService took ownership.
                try? FileManager.default.removeItem(at: launchAgentURL)
                return
            }
        } catch {
            // Fall through to per-user LaunchAgent fallback for locally-signed builds.
        }

        try writeLaunchAgent()
    }

    private static func disable() throws {
        let smStatus = SMAppService.mainApp.status
        if smStatus == .enabled || smStatus == .requiresApproval {
            try? SMAppService.mainApp.unregister()
        }
        if FileManager.default.fileExists(atPath: launchAgentURL.path) {
            try FileManager.default.removeItem(at: launchAgentURL)
        }
    }

    private static func writeLaunchAgent() throws {
        let dir = launchAgentURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let executablePath = Bundle.main.executableURL?.path ?? "/Applications/Jump.app/Contents/MacOS/Jump"
        let plist: [String: Any] = [
            "Label": agentLabel,
            "AssociatedBundleIdentifiers": [AppPaths.bundleIdentifier],
            "ProgramArguments": [executablePath],
            "RunAtLoad": true,
            "KeepAlive": false,
            "ProcessType": "Interactive",
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: launchAgentURL, options: .atomic)
    }
}
