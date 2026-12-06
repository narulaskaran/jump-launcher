import Foundation

/// Bundle-id dedup for discovered apps.
///
/// Preference order when several copies share a bundle id:
/// 1. User-facing path outside `/System` (includes a symlink whose displayed path is outside `/System`)
/// 2. Highest numeric `shortVersion`
/// 3. Shallowest user-facing path, then shallowest resolved path
///
/// Bundles nested inside another `.app` are dropped. An empty bundle id falls back to the resolved path.
public enum AppCanonicalizer: Sendable {
    public static func canonicalize(_ apps: [DiscoveredAppBundle]) -> [DiscoveredAppBundle] {
        var order: [String] = []
        var best: [String: DiscoveredAppBundle] = [:]
        order.reserveCapacity(apps.count)
        best.reserveCapacity(apps.count)

        for app in apps {
            if isNested(app) { continue }
            let key = groupKey(app)
            if let current = best[key] {
                if prefers(app, over: current) {
                    best[key] = app
                }
            } else {
                best[key] = app
                order.append(key)
            }
        }
        return order.compactMap { best[$0] }
    }

    /// Numeric compare. Missing versions are lower than any version. Missing trailing components count as zero (`1.2` == `1.2.0`).
    public static func compareVersions(_ lhs: String?, _ rhs: String?) -> ComparisonResult {
        let left = versionComponents(lhs)
        let right = versionComponents(rhs)
        let count = max(left.count, right.count)
        if count == 0 { return .orderedSame }
        for index in 0..<count {
            let a = index < left.count ? left[index] : 0
            let b = index < right.count ? right[index] : 0
            if a < b { return .orderedAscending }
            if a > b { return .orderedDescending }
        }
        return .orderedSame
    }

    private static func prefers(_ candidate: DiscoveredAppBundle, over current: DiscoveredAppBundle) -> Bool {
        let candidateUser = !isSystemPath(candidate.url)
        let currentUser = !isSystemPath(current.url)
        if candidateUser != currentUser { return candidateUser }

        let version = compareVersions(candidate.shortVersion, current.shortVersion)
        if version != .orderedSame { return version == .orderedDescending }

        let candidateDepth = depth(candidate.url)
        let currentDepth = depth(current.url)
        if candidateDepth != currentDepth { return candidateDepth < currentDepth }

        let candidateResolved = depth(candidate.resolvedURL)
        let currentResolved = depth(current.resolvedURL)
        if candidateResolved != currentResolved { return candidateResolved < currentResolved }
        return false
    }

    private static func groupKey(_ app: DiscoveredAppBundle) -> String {
        if !app.bundleID.isEmpty {
            return "id:\(app.bundleID)"
        }
        return "path:\(normalizedPath(app.resolvedURL))"
    }

    private static func isNested(_ app: DiscoveredAppBundle) -> Bool {
        isNestedApp(app.url) || isNestedApp(app.resolvedURL)
    }

    private static func isNestedApp(_ url: URL) -> Bool {
        var appComponents = 0
        for part in pathParts(url) {
            if part.lowercased().hasSuffix(".app") {
                appComponents += 1
                if appComponents > 1 { return true }
            }
        }
        return false
    }

    private static func isSystemPath(_ url: URL) -> Bool {
        let path = normalizedPath(url)
        return path == "/System" || path.hasPrefix("/System/")
    }

    private static func depth(_ url: URL) -> Int {
        pathParts(url).count
    }

    private static func pathParts(_ url: URL) -> [Substring] {
        normalizedPath(url).split(separator: "/")
    }

    private static func normalizedPath(_ url: URL) -> String {
        var path = url.standardizedFileURL.path
        if path.count > 1, path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    /// Pulls ASCII integer runs out of a version string (`1.10.0b2` → `[1, 10, 0, 2]`).
    private static func versionComponents(_ version: String?) -> [Int] {
        guard let version, !version.isEmpty else { return [] }
        var components: [Int] = []
        var current: Int?
        for scalar in version.unicodeScalars {
            let isDigit = scalar.value >= 48 && scalar.value <= 57
            if isDigit {
                let digit = Int(scalar.value - 48)
                if let existing = current {
                    if existing > (Int.max - digit) / 10 {
                        current = Int.max
                    } else {
                        current = existing * 10 + digit
                    }
                } else {
                    current = digit
                }
            } else if let existing = current {
                components.append(existing)
                current = nil
            }
        }
        if let current {
            components.append(current)
        }
        return components
    }
}
