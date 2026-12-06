import AppKit
import Foundation

/// Shared path canonicalization & symlink containment check used by ScriptFolderWatcher and ScriptRunner.
enum PathContainment {
    static func canonicalPath(for url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    static func isPath(_ candidate: String, containedInCanonical base: String) -> Bool {
        let normalized = URL(fileURLWithPath: candidate).resolvingSymlinksInPath().standardizedFileURL.path
        if normalized == base { return true }
        let prefix = base.hasSuffix("/") ? base : base + "/"
        return normalized.hasPrefix(prefix)
    }
}

/// Shared Caps-Lock-safe key chord matching across palette, clipboard, and script output views.
enum KeyChord {
    private static let relevantModifiers: NSEvent.ModifierFlags = [.command, .control, .option, .shift]

    static func matches(
        _ event: NSEvent,
        key: String,
        modifiers: NSEvent.ModifierFlags
    ) -> Bool {
        let active = event.modifierFlags.intersection(relevantModifiers)
        guard active == modifiers else { return false }
        return event.charactersIgnoringModifiers?.lowercased() == key.lowercased()
    }
}

extension Collection {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
