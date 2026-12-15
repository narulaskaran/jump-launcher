import Foundation
import Observation

@MainActor
@Observable
final class PreferencesStore {
    private enum Keys {
        static let clipboardRetentionDays = "clipboardRetentionDays"
        static let clipboardMaxBlobMB = "clipboardMaxBlobMB"
        static let scriptsDirectoryPath = "scriptsDirectoryPath"
        static let disabledModuleIDs = "disabledModuleIDs"
        static let internalPasteboardToken = "internalPasteboardToken"
        static let hasDismissedSpotlightBanner = "hasDismissedSpotlightBanner"
        static let paletteThemeStyle = "PaletteThemeStyle"
        static let paletteAccentColor = "PaletteAccentColor"
    }

    private static let defaultScriptsPath = "~/.config/jump/scripts"

    @ObservationIgnored var onSettingsChange: (() -> Void)?
    @ObservationIgnored private var isReloading = false

    var clipboardRetentionDays: Int {
        didSet { saveSetting(clipboardRetentionDays, forKey: Keys.clipboardRetentionDays) }
    }

    var paletteThemeStyle: String {
        didSet { saveSetting(paletteThemeStyle, forKey: Keys.paletteThemeStyle) }
    }

    var paletteAccentColor: String {
        didSet { saveSetting(paletteAccentColor, forKey: Keys.paletteAccentColor) }
    }

    var clipboardMaxBlobMB: Int {
        didSet { saveSetting(clipboardMaxBlobMB, forKey: Keys.clipboardMaxBlobMB) }
    }

    var scriptsDirectoryPath: String {
        didSet { saveSetting(scriptsDirectoryPath, forKey: Keys.scriptsDirectoryPath) }
    }

    var disabledModuleIDs: Set<String> {
        didSet {
            guard !isReloading else { return }
            UserDefaults.standard.set(Array(disabledModuleIDs), forKey: Keys.disabledModuleIDs)
        }
    }

    private(set) var internalPasteboardToken: String

    var hasDismissedSpotlightBanner: Bool {
        didSet { UserDefaults.standard.set(hasDismissedSpotlightBanner, forKey: Keys.hasDismissedSpotlightBanner) }
    }

    init() {
        let defaults = UserDefaults.standard
        paletteThemeStyle = defaults.string(forKey: Keys.paletteThemeStyle) ?? "liquidGlass"
        paletteAccentColor = defaults.string(forKey: Keys.paletteAccentColor) ?? "system"
        clipboardRetentionDays = Self.integerDefault(Keys.clipboardRetentionDays, fallback: 30)
        clipboardMaxBlobMB = Self.integerDefault(Keys.clipboardMaxBlobMB, fallback: 500)
        scriptsDirectoryPath = defaults.string(forKey: Keys.scriptsDirectoryPath) ?? Self.defaultScriptsPath
        disabledModuleIDs = Set(defaults.stringArray(forKey: Keys.disabledModuleIDs) ?? [])
        if let token = defaults.string(forKey: Keys.internalPasteboardToken), !token.isEmpty {
            internalPasteboardToken = token
        } else {
            let token = UUID().uuidString
            internalPasteboardToken = token
            defaults.set(token, forKey: Keys.internalPasteboardToken)
        }
        hasDismissedSpotlightBanner = defaults.bool(forKey: Keys.hasDismissedSpotlightBanner)
    }

    func reloadFromDefaults() {
        let defaults = UserDefaults.standard
        // The other instance commits its writes before notifying us over the pipe.
        defaults.synchronize()
        isReloading = true
        defer { isReloading = false }
        applyDefault(defaults.string(forKey: Keys.paletteThemeStyle) ?? "liquidGlass", to: \.paletteThemeStyle)
        applyDefault(defaults.string(forKey: Keys.paletteAccentColor) ?? "system", to: \.paletteAccentColor)
        applyDefault(Self.integerDefault(Keys.clipboardRetentionDays, fallback: 30), to: \.clipboardRetentionDays)
        applyDefault(Self.integerDefault(Keys.clipboardMaxBlobMB, fallback: 500), to: \.clipboardMaxBlobMB)
        applyDefault(defaults.string(forKey: Keys.scriptsDirectoryPath) ?? Self.defaultScriptsPath, to: \.scriptsDirectoryPath)
        applyDefault(Set(defaults.stringArray(forKey: Keys.disabledModuleIDs) ?? []), to: \.disabledModuleIDs)
    }

    private static func integerDefault(_ key: String, fallback: Int) -> Int {
        let defaults = UserDefaults.standard
        return defaults.object(forKey: key) == nil ? fallback : defaults.integer(forKey: key)
    }

    private func applyDefault<Value: Equatable>(_ value: Value, to keyPath: ReferenceWritableKeyPath<PreferencesStore, Value>) {
        if self[keyPath: keyPath] != value {
            self[keyPath: keyPath] = value
        }
    }

    private func saveSetting(_ value: Any, forKey key: String) {
        guard !isReloading else { return }
        let defaults = UserDefaults.standard
        defaults.set(value, forKey: key)
        if let onSettingsChange {
            defaults.synchronize()
            onSettingsChange()
        }
    }

    func isModuleEnabled(_ id: String) -> Bool {
        if id == "messages" { return UserDefaults.standard.bool(forKey: "messagesEnabled") }
        return !disabledModuleIDs.contains(id)
    }

    func setModuleEnabled(_ enabled: Bool, id: String) {
        if id == "messages" {
            UserDefaults.standard.set(enabled, forKey: "messagesEnabled")
            return
        }
        if enabled {
            disabledModuleIDs.remove(id)
        } else {
            disabledModuleIDs.insert(id)
        }
    }
}
