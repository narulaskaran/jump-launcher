import Foundation

public enum PermissionKind: String, Hashable, Sendable, CaseIterable {
    case pasteboard
    case fullDiskAccess
    case automation
    case contacts
    case camera
    case microphone
    case accessibility
}

public struct SearchToken: Hashable, Sendable {
    public let generation: UInt64

    public init(generation: UInt64) {
        self.generation = generation
    }
}

public struct ModuleRoute: Hashable, Sendable {
    public let moduleID: String
    public let screenID: String
    public let payload: Data?

    public init(moduleID: String, screenID: String, payload: Data? = nil) {
        self.moduleID = moduleID
        self.screenID = screenID
        self.payload = payload
    }
}

public enum ItemIcon: Hashable, Sendable {
    case sfSymbol(String)
    case appBundlePath(String)
    case clipboardThumbnail(UUID)
}

public enum ActionRole: Hashable, Sendable {
    case normal
    case destructive
}

public enum ToastStyle: Hashable, Sendable {
    case info
    case success
    case error
}

public enum PasteboardPayload: Hashable, Sendable {
    case text(String)
    case png(Data)
}

public enum ActionOutcome: Hashable, Sendable {
    case none
    case dismiss
    case push(ModuleRoute)
    case pop
    case toast(String, ToastStyle, dismiss: Bool)
    case requireConfirmation(
        title: String,
        message: String,
        confirmLabel: String,
        moduleID: String,
        actionID: String,
        itemID: String
    )
}

public struct PaletteActionDescriptor: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let icon: String?
    public let shortcutHint: String?
    public let role: ActionRole
    public let requiresConfirmation: Bool

    public init(
        id: String,
        title: String,
        icon: String? = nil,
        shortcutHint: String? = nil,
        role: ActionRole = .normal,
        requiresConfirmation: Bool = false
    ) {
        self.id = id
        self.title = title
        self.icon = icon
        self.shortcutHint = shortcutHint
        self.role = role
        self.requiresConfirmation = requiresConfirmation
    }
}

public struct PaletteItem: Identifiable, Hashable, Sendable {
    public let id: String
    public let moduleID: String
    public let title: String
    public let subtitle: String?
    public let keywords: [String]
    public let icon: ItemIcon
    public let badge: String?
    public let matchScore: Int
    public let frecencyKey: String
    public let primaryActionID: String
    public let actions: [PaletteActionDescriptor]

    public init(
        id: String,
        moduleID: String,
        title: String,
        subtitle: String? = nil,
        keywords: [String] = [],
        icon: ItemIcon,
        badge: String? = nil,
        matchScore: Int = 0,
        frecencyKey: String,
        primaryActionID: String,
        actions: [PaletteActionDescriptor]
    ) {
        self.id = id
        self.moduleID = moduleID
        self.title = title
        self.subtitle = subtitle
        self.keywords = keywords
        self.icon = icon
        self.badge = badge
        self.matchScore = matchScore
        self.frecencyKey = frecencyKey
        self.primaryActionID = primaryActionID
        self.actions = actions
    }
}

public struct InlineResult: Identifiable, Hashable, Sendable {
    public let id: String
    public let moduleID: String
    public let expression: String
    public let formattedValue: String
    public let rawValue: String
    public let primaryActionID: String
    public let actions: [PaletteActionDescriptor]

    public init(
        id: String,
        moduleID: String,
        expression: String,
        formattedValue: String,
        rawValue: String,
        primaryActionID: String,
        actions: [PaletteActionDescriptor]
    ) {
        self.id = id
        self.moduleID = moduleID
        self.expression = expression
        self.formattedValue = formattedValue
        self.rawValue = rawValue
        self.primaryActionID = primaryActionID
        self.actions = actions
    }
}

public struct FrecencySnapshot: Hashable, Sendable {
    public let boostsByKey: [String: Int]
    public let topKeys: [String]

    public static let empty = FrecencySnapshot(boostsByKey: [:], topKeys: [])

    public init(boostsByKey: [String: Int], topKeys: [String]) {
        self.boostsByKey = boostsByKey
        self.topKeys = topKeys
    }
}

// MARK: - Clipboard Pure DTOs

public enum ClipboardItemKind: String, Hashable, Sendable, Codable {
    case text
    case image
}

public struct ClipboardSummary: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let kind: ClipboardItemKind
    public let previewText: String
    public let createdAt: Date
    public let lastUsedAt: Date
    public let sourceBundleID: String?
    public let byteSize: Int
    public let imageWidth: Int?
    public let imageHeight: Int?
    public let blobFilename: String?

    public init(
        id: UUID,
        kind: ClipboardItemKind,
        previewText: String,
        createdAt: Date,
        lastUsedAt: Date,
        sourceBundleID: String?,
        byteSize: Int,
        imageWidth: Int?,
        imageHeight: Int?,
        blobFilename: String?
    ) {
        self.id = id
        self.kind = kind
        self.previewText = previewText
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
        self.sourceBundleID = sourceBundleID
        self.byteSize = byteSize
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.blobFilename = blobFilename
    }

    public func with(lastUsedAt date: Date) -> ClipboardSummary {
        ClipboardSummary(
            id: id,
            kind: kind,
            previewText: previewText,
            createdAt: createdAt,
            lastUsedAt: date,
            sourceBundleID: sourceBundleID,
            byteSize: byteSize,
            imageWidth: imageWidth,
            imageHeight: imageHeight,
            blobFilename: blobFilename
        )
    }
}

public struct RetentionRecordInfo: Hashable, Sendable {
    public let id: UUID
    public let kind: ClipboardItemKind
    public let lastUsedAt: Date
    public let blobFilename: String?
    public let blobBytes: Int

    public init(
        id: UUID,
        kind: ClipboardItemKind,
        lastUsedAt: Date,
        blobFilename: String?,
        blobBytes: Int
    ) {
        self.id = id
        self.kind = kind
        self.lastUsedAt = lastUsedAt
        self.blobFilename = blobFilename
        self.blobBytes = blobBytes
    }
}

// MARK: - Scripts Pure DTOs

public enum ScriptOutputMode: String, Hashable, Sendable, Codable {
    case silent
    case toast
    case view
}

public struct ScriptArgumentSpec: Identifiable, Hashable, Sendable, Codable {
    public let index: Int
    public let label: String
    public let isOptional: Bool

    public var id: Int { index }

    public init(index: Int, label: String, isOptional: Bool) {
        self.index = index
        self.label = label
        self.isOptional = isOptional
    }
}

public struct ScriptDefinition: Identifiable, Hashable, Sendable, Codable {
    public let id: String
    public let fileURL: URL
    public let title: String
    public let subtitle: String?
    public let mode: ScriptOutputMode
    public let arguments: [ScriptArgumentSpec]
    public let requiresConfirmation: Bool
    public let iconName: String

    public init(
        id: String,
        fileURL: URL,
        title: String,
        subtitle: String?,
        mode: ScriptOutputMode,
        arguments: [ScriptArgumentSpec],
        requiresConfirmation: Bool,
        iconName: String
    ) {
        self.id = id
        self.fileURL = fileURL
        self.title = title
        self.subtitle = subtitle
        self.mode = mode
        self.arguments = arguments
        self.requiresConfirmation = requiresConfirmation
        self.iconName = iconName
    }
}

public struct SkippedScriptDiagnostic: Identifiable, Hashable, Sendable, Codable {
    public let id: String
    public let filename: String
    public let path: String
    public let reason: String

    public init(filename: String, path: String, reason: String) {
        self.id = path
        self.filename = filename
        self.path = path
        self.reason = reason
    }

    private enum CodingKeys: String, CodingKey {
        case filename
        case path
        case reason
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let filename = try container.decode(String.self, forKey: .filename)
        let path = try container.decode(String.self, forKey: .path)
        let reason = try container.decode(String.self, forKey: .reason)
        self.init(filename: filename, path: path, reason: reason)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(filename, forKey: .filename)
        try container.encode(path, forKey: .path)
        try container.encode(reason, forKey: .reason)
    }
}

public struct SettingsModuleRow: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let displayName: String
    public let isEnabled: Bool

    public init(id: String, displayName: String, isEnabled: Bool) {
        self.id = id
        self.displayName = displayName
        self.isEnabled = isEnabled
    }
}

// MARK: - App Discovery Pure DTOs

public struct DiscoveredAppBundle: Hashable, Sendable {
    public let bundleID: String
    public let displayName: String
    public let englishName: String?
    public let fileStem: String
    public let url: URL
    public let resolvedURL: URL
    public let shortVersion: String?
    public let keywords: [String]

    public init(
        bundleID: String,
        displayName: String,
        englishName: String?,
        fileStem: String,
        url: URL,
        resolvedURL: URL,
        shortVersion: String?,
        keywords: [String]
    ) {
        self.bundleID = bundleID
        self.displayName = displayName
        self.englishName = englishName
        self.fileStem = fileStem
        self.url = url
        self.resolvedURL = resolvedURL
        self.shortVersion = shortVersion
        self.keywords = keywords
    }
}
