import Foundation

/// Pure merge of module rows into the palette list.
public enum PaletteAggregator: Sendable {
    public static func merge(
        query: String,
        items: [PaletteItem],
        frecency: FrecencySnapshot,
        pinnedEmptyQueryIDs: [String],
        maxEmptyApps: Int = 8,
        maxEmptyScripts: Int = 3,
        limit: Int = 40
    ) -> [PaletteItem] {
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return emptyQuery(
                items: items,
                frecency: frecency,
                pinnedIDs: pinnedEmptyQueryIDs,
                maxApps: max(0, maxEmptyApps),
                maxScripts: max(0, maxEmptyScripts)
            )
        }
        return typedQuery(items: items, frecency: frecency, limit: max(0, limit))
    }

    /// Full browse list when user presses Down Arrow on the empty compact bar:
    /// pinned module options, all scripts, then all installed apps (frecency-first).
    public static func browseAll(
        items: [PaletteItem],
        frecency: FrecencySnapshot,
        pinnedIDs: [String]
    ) -> [PaletteItem] {
        var seen: Set<String> = []
        var result: [PaletteItem] = []
        result.reserveCapacity(items.count)

        func append(_ item: PaletteItem) {
            if seen.insert(item.id).inserted {
                result.append(item)
            }
        }

        var firstByID: [String: PaletteItem] = [:]
        firstByID.reserveCapacity(items.count)
        for item in items where firstByID[item.id] == nil {
            firstByID[item.id] = item
        }
        for id in pinnedIDs {
            if let item = firstByID[id] {
                append(item)
            }
        }

        for item in frecencyOrdered(items.filter { $0.moduleID == "scripts" }, frecency: frecency) {
            append(item)
        }

        for item in frecencyOrdered(items.filter { $0.moduleID == "apps" }, frecency: frecency) {
            append(item)
        }

        return result
    }

    private static func emptyQuery(
        items: [PaletteItem],
        frecency: FrecencySnapshot,
        pinnedIDs: [String],
        maxApps: Int,
        maxScripts: Int
    ) -> [PaletteItem] {
        var seen: Set<String> = []
        var result: [PaletteItem] = []
        result.reserveCapacity(maxApps + pinnedIDs.count + maxScripts)

        func append(_ item: PaletteItem) {
            if seen.insert(item.id).inserted {
                result.append(item)
            }
        }

        for item in frecencyOrdered(items.filter { $0.moduleID == "apps" }, frecency: frecency).prefix(maxApps) {
            append(item)
        }

        var firstByID: [String: PaletteItem] = [:]
        firstByID.reserveCapacity(items.count)
        for item in items where firstByID[item.id] == nil {
            firstByID[item.id] = item
        }
        for id in pinnedIDs {
            if let item = firstByID[id] {
                append(item)
            }
        }

        for item in frecencyOrdered(items.filter { $0.moduleID == "scripts" }, frecency: frecency).prefix(maxScripts) {
            append(item)
        }
        return result
    }

    private static func typedQuery(items: [PaletteItem], frecency: FrecencySnapshot, limit: Int) -> [PaletteItem] {
        var bestByID: [String: PaletteItem] = [:]
        var order: [String] = []
        bestByID.reserveCapacity(items.count)
        order.reserveCapacity(items.count)

        for item in items {
            if let existing = bestByID[item.id] {
                if item.matchScore > existing.matchScore {
                    bestByID[item.id] = item
                }
            } else {
                bestByID[item.id] = item
                order.append(item.id)
            }
        }

        struct Ranked {
            var item: PaletteItem
            var total: Int
        }

        var ranked: [Ranked] = []
        ranked.reserveCapacity(order.count)
        for id in order {
            guard let item = bestByID[id] else { continue }
            let boost = min(frecency.boostsByKey[item.frecencyKey] ?? 0, 200)
            ranked.append(Ranked(item: item, total: item.matchScore + boost))
        }

        ranked.sort { lhs, rhs in
            if lhs.total != rhs.total { return lhs.total > rhs.total }
            let leftPriority = modulePriority(lhs.item.moduleID)
            let rightPriority = modulePriority(rhs.item.moduleID)
            if leftPriority != rightPriority { return leftPriority < rightPriority }
            let title = lhs.item.title.localizedCaseInsensitiveCompare(rhs.item.title)
            if title != .orderedSame { return title == .orderedAscending }
            return lhs.item.id < rhs.item.id
        }

        if limit == 0 || ranked.isEmpty { return [] }
        return ranked.prefix(limit).map(\.item)
    }

    /// Lower is better. Unknown modules sort after the built-in set.
    private static func modulePriority(_ moduleID: String) -> Int {
        switch moduleID {
        case "apps": 0
        case "scripts": 1
        case "caffeine": 2
        case "clipboard": 3
        case "core": 4
        default: 5
        }
    }

    private static func frecencyOrdered(_ items: [PaletteItem], frecency: FrecencySnapshot) -> [PaletteItem] {
        var rank: [String: Int] = [:]
        rank.reserveCapacity(frecency.topKeys.count)
        for (index, key) in frecency.topKeys.enumerated() where rank[key] == nil {
            rank[key] = index
        }

        var unique: [PaletteItem] = []
        var seen: Set<String> = []
        unique.reserveCapacity(items.count)
        for item in items where seen.insert(item.id).inserted {
            unique.append(item)
        }

        unique.sort { lhs, rhs in
            let leftRank = rank[lhs.frecencyKey] ?? Int.max
            let rightRank = rank[rhs.frecencyKey] ?? Int.max
            if leftRank != rightRank { return leftRank < rightRank }
            let leftBoost = frecency.boostsByKey[lhs.frecencyKey] ?? 0
            let rightBoost = frecency.boostsByKey[rhs.frecencyKey] ?? 0
            if leftBoost != rightBoost { return leftBoost > rightBoost }
            let title = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
            if title != .orderedSame { return title == .orderedAscending }
            return lhs.id < rhs.id
        }
        return unique
    }
}
