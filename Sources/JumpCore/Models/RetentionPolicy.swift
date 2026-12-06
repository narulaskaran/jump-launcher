import Foundation

/// Clipboard retention: drop records older than the TTL, then drop the oldest
/// image and blob records until the remaining blob bytes fit under the cap.
public enum RetentionPolicy: Sendable {
    public static func recordsToPrune(
        _ records: [RetentionRecordInfo],
        now: Date,
        retentionDays: Int = 30,
        maxBlobBytes: Int = 500 * 1024 * 1024
    ) -> Set<UUID> {
        let days = max(0, retentionDays)
        let cap = max(0, maxBlobBytes)
        let ttl = TimeInterval(days) * 86_400

        var prune: Set<UUID> = []
        prune.reserveCapacity(records.count)
        for record in records where now.timeIntervalSince(record.lastUsedAt) >= ttl {
            prune.insert(record.id)
        }

        let survivors = records.filter { !prune.contains($0.id) }
        var total = survivors.reduce(0) { $0 + max(0, $1.blobBytes) }
        if total <= cap { return prune }

        var candidates = survivors.filter { isEvictableBlob($0) }
        candidates.sort { lhs, rhs in
            if lhs.lastUsedAt != rhs.lastUsedAt { return lhs.lastUsedAt < rhs.lastUsedAt }
            if lhs.blobBytes != rhs.blobBytes { return lhs.blobBytes > rhs.blobBytes }
            return lhs.id.uuidString < rhs.id.uuidString
        }

        for candidate in candidates {
            if total <= cap { break }
            prune.insert(candidate.id)
            total -= max(0, candidate.blobBytes)
        }
        return prune
    }

    /// Any row that occupies blob storage, including images and large text payloads.
    /// Inline text with zero blob bytes is removed only by the TTL pass.
    private static func isEvictableBlob(_ record: RetentionRecordInfo) -> Bool {
        record.blobBytes > 0
    }
}
