import Foundation
import JumpCore
import Testing

@Test func frecencyUseAddsOneWithoutDecayWhenClockDoesNotMove() {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    #expect(FrecencyScorer.updatedScore(previousScore: 5, lastUsedAt: now, now: now) == 6)
    #expect(FrecencyScorer.updatedScore(previousScore: 0, lastUsedAt: nil, now: now) == 1)
    #expect(FrecencyScorer.updatedScore(previousScore: 4, lastUsedAt: nil, now: now) == 5)
}

@Test func frecencyDecaysExponentially() {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let previous = 80.0
    let step: TimeInterval = 123_456
    let once = FrecencyScorer.updatedScore(
        previousScore: previous,
        lastUsedAt: now,
        now: now.addingTimeInterval(step)
    ) - 1
    let twice = FrecencyScorer.updatedScore(
        previousScore: previous,
        lastUsedAt: now,
        now: now.addingTimeInterval(step * 2)
    ) - 1
    #expect(abs(twice - (once * once / previous)) < 1e-6)
    #expect(once < previous)
    #expect(twice < once)

    let faded = FrecencyScorer.updatedScore(
        previousScore: 100,
        lastUsedAt: now,
        now: now.addingTimeInterval(86_400 * 365 * 20)
    )
    #expect(abs(faded - 1) < 0.01)
}

@Test func frecencyIgnoresNegativeScoresAndFutureTimestamps() {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    #expect(FrecencyScorer.updatedScore(previousScore: -8, lastUsedAt: now, now: now) == 1)
    #expect(
        FrecencyScorer.updatedScore(
            previousScore: 3,
            lastUsedAt: now.addingTimeInterval(500),
            now: now
        ) == 4
    )
}

@Test func frecencyBoostIsBoundedAndFavorsRecentRepeatedUse() {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let recent = FrecencyScorer.boost(score: 10, lastUsedAt: now, now: now)
    let older = FrecencyScorer.boost(score: 10, lastUsedAt: now.addingTimeInterval(-86_400 * 30), now: now)
    let higher = FrecencyScorer.boost(score: 40, lastUsedAt: now, now: now)
    let zero = FrecencyScorer.boost(score: 0, lastUsedAt: now, now: now)
    let saturated = FrecencyScorer.boost(score: 10_000, lastUsedAt: now, now: now)
    #expect(recent > older)
    #expect(higher >= recent)
    #expect(zero == 0)
    #expect(saturated == 200)
    #expect(recent <= 200)
    #expect(older >= 0)
    #expect(recent > 0)
}

@Test func frecencySnapshotOrdersByDecayedScore() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let snapshot = FrecencyScorer.snapshot(
        entries: [
            (key: "old", score: 20, lastUsedAt: now.addingTimeInterval(-86_400 * 60)),
            (key: "fresh", score: 4, lastUsedAt: now),
            (key: "fresh", score: 1, lastUsedAt: now.addingTimeInterval(-86_400)),
            (key: "mid", score: 4, lastUsedAt: now.addingTimeInterval(-86_400 * 7)),
        ],
        now: now
    )
    #expect(snapshot.topKeys == ["fresh", "mid", "old"])
    #expect(snapshot.boostsByKey["fresh"]! >= snapshot.boostsByKey["mid"]!)
    #expect(snapshot.boostsByKey["mid"]! >= snapshot.boostsByKey["old"]!)
    #expect(snapshot.boostsByKey.values.allSatisfy { (0...200).contains($0) })
}

@Test func frecencySnapshotBreaksTiesByKey() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let snapshot = FrecencyScorer.snapshot(
        entries: [
            (key: "b", score: 3, lastUsedAt: now),
            (key: "a", score: 3, lastUsedAt: now),
        ],
        now: now
    )
    #expect(snapshot.topKeys == ["a", "b"])
    #expect(snapshot.boostsByKey["a"] == snapshot.boostsByKey["b"])
}
