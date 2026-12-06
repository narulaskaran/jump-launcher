import Foundation
import JumpCore
import Testing

private func record(
    _ id: Int,
    kind: ClipboardItemKind,
    ageDays: Double,
    blobBytes: Int,
    filename: String? = nil,
    now: Date
) -> RetentionRecordInfo {
    RetentionRecordInfo(
        id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", id))!,
        kind: kind,
        lastUsedAt: now.addingTimeInterval(-ageDays * 86_400),
        blobFilename: filename,
        blobBytes: blobBytes
    )
}

@Test func retentionPrunesExpiredRecordsBeforeBlobCap() {
    let now = Date(timeIntervalSince1970: 1_900_000_000)
    let megabyte = 1024 * 1024
    let expiredText = record(1, kind: .text, ageDays: 30, blobBytes: 0, now: now)
    let freshText = record(2, kind: .text, ageDays: 29.9, blobBytes: 0, now: now)
    let expiredImage = record(3, kind: .image, ageDays: 45, blobBytes: 400 * megabyte, filename: "old.enc", now: now)
    let olderImage = record(4, kind: .image, ageDays: 10, blobBytes: 200 * megabyte, filename: "older.enc", now: now)
    let newerImage = record(5, kind: .image, ageDays: 1, blobBytes: 200 * megabyte, filename: "newer.enc", now: now)
    let largeText = record(6, kind: .text, ageDays: 2, blobBytes: 20 * megabyte, filename: "text.enc", now: now)

    let prune = RetentionPolicy.recordsToPrune(
        [expiredText, freshText, expiredImage, olderImage, newerImage, largeText],
        now: now,
        retentionDays: 30,
        maxBlobBytes: 250 * megabyte
    )
    #expect(prune.contains(expiredText.id))
    #expect(prune.contains(expiredImage.id))
    #expect(prune.contains(olderImage.id))
    #expect(!prune.contains(freshText.id))
    #expect(!prune.contains(newerImage.id))
    #expect(!prune.contains(largeText.id))
}

@Test func retentionKeepsRecordsUnderTheCapAndEvictsOldestBlobFirst() {
    let now = Date(timeIntervalSince1970: 1_900_000_000)
    let cap = 500 * 1024 * 1024
    let within = [
        record(1, kind: .image, ageDays: 3, blobBytes: 200 * 1024 * 1024, filename: "a.enc", now: now),
        record(2, kind: .image, ageDays: 1, blobBytes: 200 * 1024 * 1024, filename: "b.enc", now: now),
        record(3, kind: .text, ageDays: 20, blobBytes: 0, now: now),
    ]
    #expect(RetentionPolicy.recordsToPrune(within, now: now, maxBlobBytes: cap).isEmpty)

    let over = within + [
        record(4, kind: .image, ageDays: 5, blobBytes: 150 * 1024 * 1024, filename: "c.enc", now: now),
    ]
    let prune = RetentionPolicy.recordsToPrune(over, now: now, maxBlobBytes: cap)
    #expect(prune.count == 1)
    #expect(prune.contains(over[3].id))

    let exactly = [
        record(8, kind: .image, ageDays: 1, blobBytes: cap, filename: "full.enc", now: now),
    ]
    #expect(RetentionPolicy.recordsToPrune(exactly, now: now, maxBlobBytes: cap).isEmpty)
}

@Test func retentionUsesInjectedClockAndDoesNotSizeEvictInlineText() {
    let now = Date(timeIntervalSince1970: 1_900_000_000)
    let inline = record(9, kind: .text, ageDays: 10, blobBytes: 0, now: now)
    let image = record(10, kind: .image, ageDays: 1, blobBytes: 10, filename: "i.enc", now: now)
    let prune = RetentionPolicy.recordsToPrune([inline, image], now: now, retentionDays: 30, maxBlobBytes: 0)
    #expect(prune == [image.id])

    let future = record(11, kind: .text, ageDays: -1, blobBytes: 0, now: now)
    #expect(RetentionPolicy.recordsToPrune([future], now: now, retentionDays: 0).isEmpty)
}
