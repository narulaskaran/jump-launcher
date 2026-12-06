import Foundation

/// Pure parser for Caffeine hours-based duration input (v1).
/// Future iteration will layer a small local LLM (Foundation Models / ANE)
/// in front of this for freeform phrases like "90 min" or "until 5:08pm".
public enum CaffeineDurationParser {
    public static let maxHours: Double = 168 // 7 days

    public enum ParseResult: Equatable, Sendable {
        case duration(seconds: TimeInterval, hours: Double)
        case indefinite
        case invalid(reason: String)
    }

    public static func parseHours(_ raw: String) -> ParseResult {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .invalid(reason: "Enter a number of hours (e.g. 0.5, 1, 2.5)")
        }
        let lowered = trimmed.lowercased()
        if lowered == "∞" || lowered == "inf" || lowered == "indefinite" || lowered == "forever" {
            return .indefinite
        }

        // Allow optional trailing "h", "hr", "hrs", "hour", "hours" for convenience.
        var numeric = lowered
        for suffix in ["hours", "hour", "hrs", "hr", "h"] {
            if numeric.hasSuffix(suffix) {
                numeric = String(numeric.dropLast(suffix.count))
                    .trimmingCharacters(in: .whitespaces)
                break
            }
        }

        guard let hours = Double(numeric), hours.isFinite else {
            return .invalid(reason: "Enter a valid number of hours (e.g. 1.5)")
        }
        guard hours > 0 else {
            return .invalid(reason: "Duration must be greater than 0 hours")
        }
        guard hours <= maxHours else {
            return .invalid(reason: "Maximum duration is 168 hours (7 days)")
        }

        let seconds = (hours * 3600.0).rounded()
        guard seconds >= 60 else {
            return .invalid(reason: "Minimum duration is 1 minute (0.02 hours)")
        }
        return .duration(seconds: seconds, hours: hours)
    }

    public static func formatDuration(seconds: TimeInterval) -> String {
        let totalMinutes = max(1, Int((seconds / 60.0).rounded()))
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours > 0 && minutes > 0 {
            return "\(hours)h \(minutes)m"
        }
        if hours > 0 {
            return hours == 1 ? "1 hour" : "\(hours) hours"
        }
        return "\(minutes)m"
    }
}
