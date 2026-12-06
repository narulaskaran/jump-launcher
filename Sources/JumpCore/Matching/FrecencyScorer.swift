import Foundation

/// Exponential-decay frecency. The stored `score` is the value as of `lastUsedAt`;
/// reads decay it forward to the injected `now` without mutating storage.
///
/// A use applies one half-life of decay since the previous use, then adds `1`.
/// The half-life is 14 days. Boosts saturate in `0...200`.
public enum FrecencyScorer: Sendable {
    private static let halfLife: TimeInterval = 14 * 24 * 60 * 60
    /// Decay scale for the saturating boost curve. One recent use is a small boost;
    /// repeated recent use approaches 200.
    private static let boostScale = 8.0

    public static func updatedScore(previousScore: Double, lastUsedAt: Date?, now: Date) -> Double {
        let updated = decayed(previousScore, lastUsedAt: lastUsedAt, now: now) + 1
        if updated.isFinite, updated > 0 { return updated }
        return 1
    }

    /// Integer bonus applied on top of a match score. Always in `0...200`.
    public static func boost(score: Double, lastUsedAt: Date, now: Date) -> Int {
        let value = decayed(score, lastUsedAt: lastUsedAt, now: now)
        if value <= 0 || !value.isFinite { return 0 }
        let scaled = 200.0 * (1.0 - exp(-value / boostScale))
        if !scaled.isFinite || scaled <= 0 { return 0 }
        return min(200, max(0, Int(scaled.rounded())))
    }

    /// Decayed boosts plus keys ordered by decayed score (descending), ties broken by key.
    public static func snapshot(
        entries: [(key: String, score: Double, lastUsedAt: Date)],
        now: Date
    ) -> FrecencySnapshot {
        struct Ranked {
            var decayed: Double
            var boost: Int
        }

        var best: [String: Ranked] = [:]
        best.reserveCapacity(entries.count)
        for entry in entries {
            let decayedScore = decayed(entry.score, lastUsedAt: entry.lastUsedAt, now: now)
            let boostValue = boost(score: entry.score, lastUsedAt: entry.lastUsedAt, now: now)
            if let existing = best[entry.key] {
                let betterScore = decayedScore > existing.decayed
                let sameScoreHigherBoost = decayedScore == existing.decayed && boostValue > existing.boost
                if betterScore || sameScoreHigherBoost {
                    best[entry.key] = Ranked(decayed: decayedScore, boost: boostValue)
                }
            } else {
                best[entry.key] = Ranked(decayed: decayedScore, boost: boostValue)
            }
        }

        let ordered = best.sorted { lhs, rhs in
            if lhs.value.decayed != rhs.value.decayed {
                return lhs.value.decayed > rhs.value.decayed
            }
            return lhs.key < rhs.key
        }

        var boosts: [String: Int] = [:]
        boosts.reserveCapacity(ordered.count)
        var topKeys: [String] = []
        topKeys.reserveCapacity(ordered.count)
        for (key, ranked) in ordered {
            boosts[key] = ranked.boost
            topKeys.append(key)
        }
        return FrecencySnapshot(boostsByKey: boosts, topKeys: topKeys)
    }

    /// Score as of `now`. A missing or future timestamp does not decay or amplify.
    private static func decayed(_ score: Double, lastUsedAt: Date?, now: Date) -> Double {
        let baseline = score.isFinite ? max(0, score) : 0
        guard let lastUsedAt else { return baseline }
        let elapsed = now.timeIntervalSince(lastUsedAt)
        if !elapsed.isFinite || elapsed <= 0 { return baseline }
        let factor = exp(-log(2) * elapsed / halfLife)
        let value = baseline * factor
        return value.isFinite ? max(0, value) : 0
    }
}
