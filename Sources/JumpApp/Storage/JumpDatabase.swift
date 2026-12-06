import Foundation
import JumpCore
import SwiftData

// MARK: - Persistence DTOs (actor boundary)

struct ClipboardIngestDTO: Sendable {
    let id: UUID
    let kind: ClipboardItemKind
    let contentMAC: String
    let timestamp: Date
    let sourceBundleID: String?
    let byteSize: Int
    let imageWidth: Int?
    let imageHeight: Int?
    let encryptedPreview: Data
    let encryptedPayload: Data?
    let blobFilename: String?
    let encryptedThumbnail: Data?
}

struct EncryptedClipboardSummaryDTO: Sendable {
    let id: UUID
    let kind: ClipboardItemKind
    let encryptedPreview: Data
    let createdAt: Date
    let lastUsedAt: Date
    let sourceBundleID: String?
    let byteSize: Int
    let imageWidth: Int?
    let imageHeight: Int?
    let blobFilename: String?
}

struct EncryptedPayloadDTO: Sendable {
    let kind: ClipboardItemKind
    let encryptedPayload: Data?
    let blobFilename: String?
    let encryptedThumbnail: Data?
}

// MARK: - SwiftData models

@Model
final class ClipboardRecord {
    var id: UUID
    var kindRaw: String
    var contentMAC: String
    var createdAt: Date
    var lastUsedAt: Date
    var sourceBundleID: String?
    var byteSize: Int
    var imageWidth: Int?
    var imageHeight: Int?
    var encryptedPreview: Data
    var encryptedPayload: Data?
    var blobFilename: String?
    var encryptedThumbnail: Data?

    init(
        id: UUID,
        kindRaw: String,
        contentMAC: String,
        createdAt: Date,
        lastUsedAt: Date,
        sourceBundleID: String?,
        byteSize: Int,
        imageWidth: Int?,
        imageHeight: Int?,
        encryptedPreview: Data,
        encryptedPayload: Data?,
        blobFilename: String?,
        encryptedThumbnail: Data?
    ) {
        self.id = id
        self.kindRaw = kindRaw
        self.contentMAC = contentMAC
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
        self.sourceBundleID = sourceBundleID
        self.byteSize = byteSize
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.encryptedPreview = encryptedPreview
        self.encryptedPayload = encryptedPayload
        self.blobFilename = blobFilename
        self.encryptedThumbnail = encryptedThumbnail
    }
}

@Model
final class FrecencyRecord {
    var key: String
    var score: Double
    var lastUsedAt: Date

    init(key: String, score: Double, lastUsedAt: Date) {
        self.key = key
        self.score = score
        self.lastUsedAt = lastUsedAt
    }
}

// MARK: - Database actor

@ModelActor
actor JumpDatabase {
    static func open(storeURL: URL) throws -> (database: JumpDatabase, recoveredFromCorruption: Bool) {
        var recovered = false
        let schema = Schema([ClipboardRecord.self, FrecencyRecord.self])
        let configuration = ModelConfiguration(url: storeURL)

        let container: ModelContainer
        do {
            container = try ModelContainer(for: schema, configurations: configuration)
        } catch {
            try moveCorruptStoreFiles(around: storeURL)
            recovered = true
            container = try ModelContainer(for: schema, configurations: configuration)
        }

        return (JumpDatabase(modelContainer: container), recovered)
    }

    // MARK: Clipboard queries

    func hasAnyClipboardRecords() -> Bool {
        var descriptor = FetchDescriptor<ClipboardRecord>()
        descriptor.fetchLimit = 1
        return ((try? modelContext.fetchCount(descriptor)) ?? 0) > 0
    }

    func clipboardRecordCount() -> Int {
        (try? modelContext.fetchCount(FetchDescriptor<ClipboardRecord>())) ?? 0
    }

    func ingestClipboard(_ dto: ClipboardIngestDTO) throws -> (recordID: UUID, wasDuplicate: Bool) {
        let mac = dto.contentMAC
        var descriptor = FetchDescriptor<ClipboardRecord>(
            predicate: #Predicate { $0.contentMAC == mac }
        )
        descriptor.fetchLimit = 1

        if let existing = try modelContext.fetch(descriptor).first {
            existing.lastUsedAt = dto.timestamp
            try modelContext.save()
            return (existing.id, true)
        }

        let record = ClipboardRecord(
            id: dto.id,
            kindRaw: dto.kind.rawValue,
            contentMAC: dto.contentMAC,
            createdAt: dto.timestamp,
            lastUsedAt: dto.timestamp,
            sourceBundleID: dto.sourceBundleID,
            byteSize: dto.byteSize,
            imageWidth: dto.imageWidth,
            imageHeight: dto.imageHeight,
            encryptedPreview: dto.encryptedPreview,
            encryptedPayload: dto.encryptedPayload,
            blobFilename: dto.blobFilename,
            encryptedThumbnail: dto.encryptedThumbnail
        )
        modelContext.insert(record)
        try modelContext.save()
        return (dto.id, false)
    }

    func fetchEncryptedPreviews() throws -> [EncryptedClipboardSummaryDTO] {
        let descriptor = FetchDescriptor<ClipboardRecord>(
            sortBy: [SortDescriptor(\.lastUsedAt, order: .reverse)]
        )
        let records = try modelContext.fetch(descriptor)
        return records.map { row in
            EncryptedClipboardSummaryDTO(
                id: row.id,
                kind: ClipboardItemKind(rawValue: row.kindRaw) ?? .text,
                encryptedPreview: row.encryptedPreview,
                createdAt: row.createdAt,
                lastUsedAt: row.lastUsedAt,
                sourceBundleID: row.sourceBundleID,
                byteSize: row.byteSize,
                imageWidth: row.imageWidth,
                imageHeight: row.imageHeight,
                blobFilename: row.blobFilename
            )
        }
    }

    func loadEncryptedPayload(id: UUID) throws -> EncryptedPayloadDTO? {
        var descriptor = FetchDescriptor<ClipboardRecord>(
            predicate: #Predicate { $0.id == id }
        )
        descriptor.fetchLimit = 1
        guard let row = try modelContext.fetch(descriptor).first else { return nil }
        return EncryptedPayloadDTO(
            kind: ClipboardItemKind(rawValue: row.kindRaw) ?? .text,
            encryptedPayload: row.encryptedPayload,
            blobFilename: row.blobFilename,
            encryptedThumbnail: row.encryptedThumbnail
        )
    }

    func bumpLastUsed(id: UUID, at date: Date) throws {
        var descriptor = FetchDescriptor<ClipboardRecord>(
            predicate: #Predicate { $0.id == id }
        )
        descriptor.fetchLimit = 1
        guard let row = try modelContext.fetch(descriptor).first else { return }
        row.lastUsedAt = date
        try modelContext.save()
    }

    func deleteClipboardRecord(id: UUID) throws -> String? {
        var descriptor = FetchDescriptor<ClipboardRecord>(
            predicate: #Predicate { $0.id == id }
        )
        descriptor.fetchLimit = 1
        guard let row = try modelContext.fetch(descriptor).first else { return nil }
        let blob = row.blobFilename
        modelContext.delete(row)
        try modelContext.save()
        return blob
    }

    func deleteAllClipboardRecords() throws {
        try modelContext.delete(model: ClipboardRecord.self)
        try modelContext.save()
    }

    func fetchRetentionInfos() throws -> [RetentionRecordInfo] {
        let records = try modelContext.fetch(FetchDescriptor<ClipboardRecord>())
        return records.map { row in
            let kind = ClipboardItemKind(rawValue: row.kindRaw) ?? .text
            let blobBytes = row.blobFilename != nil ? max(0, row.byteSize) : 0
            return RetentionRecordInfo(
                id: row.id,
                kind: kind,
                lastUsedAt: row.lastUsedAt,
                blobFilename: row.blobFilename,
                blobBytes: blobBytes
            )
        }
    }

    func deleteClipboardRecords(ids: Set<UUID>) throws -> [String] {
        guard !ids.isEmpty else { return [] }
        let all = try modelContext.fetch(FetchDescriptor<ClipboardRecord>())
        var blobNames: [String] = []
        for row in all where ids.contains(row.id) {
            if let name = row.blobFilename {
                blobNames.append(name)
            }
            modelContext.delete(row)
        }
        try modelContext.save()
        return blobNames
    }

    // MARK: Frecency

    func recordFrecencyUse(key: String, now: Date) throws -> FrecencySnapshot {
        var descriptor = FetchDescriptor<FrecencyRecord>(
            predicate: #Predicate { $0.key == key }
        )
        descriptor.fetchLimit = 1

        if let existing = try modelContext.fetch(descriptor).first {
            existing.score = FrecencyScorer.updatedScore(
                previousScore: existing.score,
                lastUsedAt: existing.lastUsedAt,
                now: now
            )
            existing.lastUsedAt = now
        } else {
            modelContext.insert(
                FrecencyRecord(key: key, score: 1, lastUsedAt: now)
            )
        }
        try modelContext.save()
        return try loadFrecencySnapshot(now: now)
    }

    func loadFrecencySnapshot(now: Date) throws -> FrecencySnapshot {
        let rows = try modelContext.fetch(FetchDescriptor<FrecencyRecord>())
        let entries = rows.map { (key: $0.key, score: $0.score, lastUsedAt: $0.lastUsedAt) }
        return FrecencyScorer.snapshot(entries: entries, now: now)
    }

    // MARK: Corrupt store recovery

    private static func moveCorruptStoreFiles(around storeURL: URL) throws {
        let parent = storeURL.deletingLastPathComponent()
        let baseName = storeURL.lastPathComponent
        let stamp = ISO8601DateFormatter().string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
        let corruptPrefix = "\(baseName).corrupt.\(stamp)"

        let contents = (try? FileManager.default.contentsOfDirectory(
            at: parent,
            includingPropertiesForKeys: nil
        )) ?? []

        for url in contents {
            let name = url.lastPathComponent
            if name == baseName || name.hasPrefix("\(baseName)-") {
                let dest = parent.appendingPathComponent("\(corruptPrefix).\(name)")
                if FileManager.default.fileExists(atPath: dest.path) {
                    try? FileManager.default.removeItem(at: dest)
                }
                try FileManager.default.moveItem(at: url, to: dest)
            }
        }
    }
}