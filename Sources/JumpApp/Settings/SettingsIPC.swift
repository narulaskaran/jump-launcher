import Foundation
import JumpCore

struct SettingsSnapshot: Codable, Sendable {
    var hotKeyRegistered: Bool
    var hotKeyErrorCode: Int32?
    var spotlightConflict: Bool
    var clipboardPasteboardStatus: String
    var clipboardKeychainStatus: String
    var clipboardCount: Int
    var clipboardNeedsKeyRetry: Bool
    var clipboardNeedsKeyReset: Bool
    var clipboardRecoveredFromCorruption: Bool
    var skippedScripts: [SkippedScriptDiagnostic]
    var signingSummary: String
    var footprintMB: Double
    var moduleRows: [SettingsModuleRow]
}

enum ParentToSettingsMessage: Codable, Sendable {
    case snapshot(SettingsSnapshot)
    case focus
}

enum SettingsToParentMessage: Codable, Sendable {
    case ready
    case requestSnapshot
    case preferencesDidChange
    case toggleModule(id: String, enabled: Bool)
    case testHotKey
    case openSpotlightSettings
    case reloadScripts
    case openScriptsFolder
    case clearClipboardHistory
    case resetClipboardKey
    case retryClipboardKeychain
}
