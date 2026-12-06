import Foundation

/// Reads Jump script metadata from the first 30 lines of a script.
///
/// Recognized headers (leading `#`, optional space):
/// `# @jump.title`, `# @jump.subtitle`, `# @jump.mode` (`silent` | `toast` | `view`),
/// `# @jump.arg1`…`arg9` (`Label` or `?Label`), `# @jump.confirm` (`true` | `false`),
/// `# @jump.icon`. Missing headers fall back to the filename stem, `toast`, and `terminal`.
public enum ScriptHeaderParser: Sendable {
    public static func parse(content: String, fileURL: URL) -> ScriptDefinition {
        var title: String?
        var subtitle: String?
        var mode = ScriptOutputMode.toast
        var confirm = false
        var icon = "terminal"
        var arguments: [Int: ScriptArgumentSpec] = [:]

        let source: String
        if content.hasPrefix("\u{FEFF}") {
            source = String(content.dropFirst())
        } else {
            source = content
        }

        for line in source.components(separatedBy: .newlines).prefix(30) {
            guard let header = headerParts(line) else { continue }
            switch header.key {
            case "title":
                if !header.value.isEmpty { title = header.value }
            case "subtitle":
                subtitle = header.value.isEmpty ? nil : header.value
            case "mode":
                switch header.value.lowercased() {
                case "silent": mode = .silent
                case "toast": mode = .toast
                case "view": mode = .view
                default: break
                }
            case "confirm":
                switch header.value.lowercased() {
                case "true": confirm = true
                case "false": confirm = false
                default: break
                }
            case "icon":
                if !header.value.isEmpty { icon = header.value }
            default:
                if header.key.hasPrefix("arg"),
                   let number = Int(header.key.dropFirst(3)),
                   (1...9).contains(number),
                   let spec = argumentSpec(index: number, rawLabel: header.value) {
                    arguments[number] = spec
                }
            }
        }

        let stem = fileURL.deletingPathExtension().lastPathComponent
        let resolvedTitle = title ?? (stem.isEmpty ? fileURL.lastPathComponent : stem)
        let ordered = arguments.keys.sorted().compactMap { arguments[$0] }

        return ScriptDefinition(
            id: fileURL.path,
            fileURL: fileURL,
            title: resolvedTitle,
            subtitle: subtitle,
            mode: mode,
            arguments: ordered,
            requiresConfirmation: confirm,
            iconName: icon
        )
    }

    /// A shebang is `#!` at the start of the file, after an optional BOM.
    public static func hasShebang(_ content: String) -> Bool {
        var text = content
        if text.hasPrefix("\u{FEFF}") {
            text.removeFirst()
        }
        return text.hasPrefix("#!")
    }

    /// Aligns values with `specs` in array order. Trailing empty optional arguments are omitted.
    /// Missing values become empty strings. Values past the last spec are ignored.
    public static func resolveArguments(specs: [ScriptArgumentSpec], values: [String]) -> [String] {
        if specs.isEmpty { return [] }
        var resolved: [String] = []
        resolved.reserveCapacity(specs.count)
        for index in specs.indices {
            if index < values.count {
                resolved.append(values[index])
            } else {
                resolved.append("")
            }
        }
        var end = resolved.count
        while end > 0 {
            let spec = specs[end - 1]
            if spec.isOptional, resolved[end - 1].isEmpty {
                end -= 1
            } else {
                break
            }
        }
        return Array(resolved.prefix(end))
    }

    private static func headerParts(_ line: String) -> (key: String, value: String)? {
        var text = line.trimmingCharacters(in: .whitespaces)
        guard text.hasPrefix("#") else { return nil }
        text.removeFirst()
        text = text.trimmingCharacters(in: .whitespaces)
        let prefix = "@jump."
        guard text.hasPrefix(prefix) else { return nil }
        text.removeFirst(prefix.count)
        var key = ""
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            if character.isLetter || character.isNumber {
                key.append(character)
                index = text.index(after: index)
            } else {
                break
            }
        }
        if key.isEmpty { return nil }
        let value = text[index...].trimmingCharacters(in: .whitespaces)
        return (key.lowercased(), value)
    }

    private static func argumentSpec(index: Int, rawLabel: String) -> ScriptArgumentSpec? {
        let trimmed = rawLabel.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return nil }
        let optional = trimmed.hasPrefix("?")
        let label = (optional ? String(trimmed.dropFirst()) : trimmed)
            .trimmingCharacters(in: .whitespaces)
        if label.isEmpty { return nil }
        return ScriptArgumentSpec(index: index, label: label, isOptional: optional)
    }
}
