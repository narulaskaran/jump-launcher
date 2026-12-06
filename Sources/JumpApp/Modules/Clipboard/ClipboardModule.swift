import AppKit
import CryptoKit
import Foundation
import JumpCore
import SwiftUI

@MainActor
@Observable
final class ClipboardModule: JumpModule {
    let id = "clipboard"
    let displayName = "Clipboard History"

    var isEnabled: Bool = true

    let database: JumpDatabase
    let blobStore: BlobStore
    let keychain: KeychainKeyStore
    let preferences: PreferencesStore
    let iconCache: IconCache

    private(set) var keychainStatusDescription = "Checking keychain…"
    private(set) var pasteboardStatusDescription = "Monitoring pasteboard"
    private(set) var needsKeyReset = false
    private(set) var needsKeyRetry = false
    private(set) var recordCount = 0
    private(set) var databaseRecoveredFromCorruption = false

    private(set) var searchSummaries: [ClipboardSummary] = []

    private var derivedKeys: DerivedClipboardKeys?
    private var searchIndexLoaded = false
    private var pasteboardMonitor: PasteboardMonitor?
    private var retentionTask: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?

    private static let textBlobThreshold = 16 * 1024

    private enum ActionID {
        static let open = "open"
    }

    private enum ScreenID {
        static let history = "history"
    }

    init(
        database: JumpDatabase,
        blobStore: BlobStore,
        keychain: KeychainKeyStore,
        preferences: PreferencesStore,
        iconCache: IconCache
    ) {
        self.database = database
        self.blobStore = blobStore
        self.keychain = keychain
        self.preferences = preferences
        self.iconCache = iconCache
    }

    var requiredPermissions: [PermissionKind] { [.pasteboard] }

    func start() async {
        await refreshKeychainState(startCaptureIfReady: true)
        recordCount = await database.clipboardRecordCount()

        retentionTask?.cancel()
        retentionTask = Task(priority: .utility) { [weak self] in
            await self?.runRetentionPrune()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(86_400))
                guard !Task.isCancelled else { break }
                await self?.runRetentionPrune()
            }
        }

        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                Task { await self.refreshKeychainState(startCaptureIfReady: true) }
            }
        }
    }

    func stop() async {
        retentionTask?.cancel()
        retentionTask = nil
        pasteboardMonitor?.stop()
        pasteboardMonitor = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
    }

    func rootItems(for query: String) -> [PaletteItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            guard let score = FuzzyMatcher.score(
                query: trimmed,
                title: "Clipboard History",
                keywords: ["clip", "paste", "history", "clipboard"]
            ) else {
                return []
            }
            return [makeRootItem(matchScore: score)]
        }
        return [makeRootItem(matchScore: 500)]
    }

    func perform(actionID: String, itemID: String, context: any PaletteContext) async -> ActionOutcome {
        switch actionID {
        case ActionID.open:
            await ensureSearchIndexLoaded()
            return .push(ModuleRoute(moduleID: id, screenID: ScreenID.history))
        default:
            return .none
        }
    }

    func makeScreenController(
        route: ModuleRoute,
        context: any PaletteContext
    ) -> (any PaletteScreenController)? {
        guard route.screenID == ScreenID.history else { return nil }
        return ClipboardScreenController(module: self, route: route, paletteContext: context)
    }

    func handlePaletteDidHide() {
        iconCache.purgeTransientThumbnails()
        searchSummaries.removeAll(keepingCapacity: false)
        searchIndexLoaded = false
    }

    func makeSettingsView() -> AnyView? {
        AnyView(ClipboardModuleSettingsView(
            recordCount: recordCount,
            keychainStatus: keychainStatusDescription,
            pasteboardStatus: pasteboardStatusDescription,
            needsKeyRetry: needsKeyRetry,
            needsKeyReset: needsKeyReset,
            databaseRecoveredFromCorruption: databaseRecoveredFromCorruption,
            retry: { Task { await self.retryKeychainAccess() } },
            reset: { Task { await self.resetClipboardHistoryAndKey() } },
            clear: { Task { await self.clearHistory() } }
        ))
    }

    // MARK: - Public API for screen / settings

    func ensureSearchIndexLoaded() async {
        if derivedKeys == nil && !needsKeyReset {
            await refreshKeychainState(startCaptureIfReady: true)
        }
        guard !searchIndexLoaded else { return }
        guard let keys = derivedKeys else { return }
        do {
            let encrypted = try await database.fetchEncryptedPreviews()
            var summaries: [ClipboardSummary] = []
            summaries.reserveCapacity(encrypted.count)
            for row in encrypted {
                if let summary = Self.decryptSummary(row, keys: keys) {
                    summaries.append(summary)
                }
            }
            searchSummaries = summaries
            searchIndexLoaded = true
        } catch {
            // Keep index unloaded; screen will show empty until retry.
        }
    }

    func decryptedThumbnailPNG(for recordID: UUID) async -> Data? {
        guard let keys = derivedKeys else { return nil }
        guard let encrypted = try? await database.loadEncryptedPayload(id: recordID),
              let thumb = encrypted.encryptedThumbnail
        else {
            return nil
        }
        return try? ClipboardCipher.open(
            thumb,
            using: keys.payloadKey,
            recordID: recordID,
            kind: encrypted.kind,
            field: "thumb"
        )
    }

    func resolvePayload(for recordID: UUID) async -> PasteboardPayload? {
        guard let keys = derivedKeys else { return nil }
        do {
            guard let encrypted = try await database.loadEncryptedPayload(id: recordID) else {
                return nil
            }
            var sealedBlob: Data?
            if let filename = encrypted.blobFilename {
                sealedBlob = try await blobStore.readBlob(filename: filename)
            }
            let blob = sealedBlob
            let keysCopy = keys
            return try await Task.detached(priority: .userInitiated) {
                try Self.decryptPayload(
                    encrypted,
                    recordID: recordID,
                    keys: keysCopy,
                    sealedBlob: blob
                )
            }.value
        } catch {
            return nil
        }
    }

    func markDatabaseRecoveredFromCorruption() {
        databaseRecoveredFromCorruption = true
    }

    func resolvePreviewText(for recordID: UUID) async -> String? {
        if let cached = searchSummaries.first(where: { $0.id == recordID }) {
            return cached.previewText
        }
        return nil
    }

    func bumpRecordUse(_ recordID: UUID, at date: Date = Date()) async {
        try? await database.bumpLastUsed(id: recordID, at: date)
        guard let existing = searchSummaries.first(where: { $0.id == recordID }) else { return }
        upsertAndSortSummary(existing, lastUsedAt: date)
    }

    func deleteRecord(_ recordID: UUID) async {
        if let blob = try? await database.deleteClipboardRecord(id: recordID) {
            await blobStore.deleteBlob(filename: blob)
        }
        searchSummaries.removeAll { $0.id == recordID }
        recordCount = await database.clipboardRecordCount()
    }

    func clearHistory() async {
        try? await database.deleteAllClipboardRecords()
        await blobStore.deleteAllBlobs()
        searchSummaries = []
        recordCount = 0
    }

    func retryKeychainAccess() async {
        await refreshKeychainState(startCaptureIfReady: true)
    }

    func resetClipboardHistoryAndKey() async {
        do {
            _ = try keychain.resetAndCreateNewKey()
            try await database.deleteAllClipboardRecords()
            await blobStore.deleteAllBlobs()
            derivedKeys = nil
            searchSummaries = []
            searchIndexLoaded = false
            needsKeyReset = false
            needsKeyRetry = false
            recordCount = 0
            await refreshKeychainState(startCaptureIfReady: true)
        } catch {
            keychainStatusDescription = "Failed to reset clipboard key"
        }
    }

    // MARK: - Keychain & capture

    private func refreshKeychainState(startCaptureIfReady: Bool) async {
        let hasRecords = await database.hasAnyClipboardRecords()
        let state = keychain.loadOrCreateKey(hasExistingEncryptedRecords: hasRecords)
        switch state {
        case .ready(let key):
            derivedKeys = DerivedClipboardKeys(masterKey: key)
            keychainStatusDescription = "Encryption key available"
            needsKeyReset = false
            needsKeyRetry = false
            if startCaptureIfReady && !needsKeyReset {
                startPasteboardMonitorIfNeeded()
            }
        case .locked:
            derivedKeys = nil
            keychainStatusDescription = "Keychain locked — unlock to resume capture"
            needsKeyRetry = true
            needsKeyReset = false
            pasteboardMonitor?.stop()
        case .aclDenied:
            derivedKeys = nil
            keychainStatusDescription = "Keychain access required — use Retry Access"
            needsKeyRetry = true
            needsKeyReset = false
            pasteboardMonitor?.stop()
        case .missingKeyWithExistingData:
            derivedKeys = nil
            keychainStatusDescription = "Missing encryption key for existing history"
            needsKeyReset = true
            needsKeyRetry = false
            pasteboardMonitor?.stop()
        case .error(let status):
            derivedKeys = nil
            keychainStatusDescription = "Keychain error (\(status))"
            needsKeyRetry = true
            pasteboardMonitor?.stop()
        }
    }

    private func startPasteboardMonitorIfNeeded() {
        guard derivedKeys != nil, !needsKeyReset else { return }

        if pasteboardMonitor == nil {
            let token = preferences.internalPasteboardToken
            pasteboardMonitor = PasteboardMonitor(
                internalToken: token,
                onCapture: { [weak self] capture in
                    Task { @MainActor [weak self] in
                        await self?.handlePasteboardCapture(capture)
                    }
                },
                onStatusChange: { [weak self] status in
                    Task { @MainActor [weak self] in
                        self?.applyPasteboardStatus(status)
                    }
                }
            )
            pasteboardMonitor?.start()
        } else {
            pasteboardMonitor?.updateInternalToken(preferences.internalPasteboardToken)
            pasteboardMonitor?.resumeAfterKeychainUnlock()
        }
    }

    private func applyPasteboardStatus(_ status: PasteboardMonitorStatus) {
        switch status {
        case .active:
            pasteboardStatusDescription = "Monitoring pasteboard"
        case .denied:
            pasteboardStatusDescription = "Pasteboard access denied — check Privacy & Security settings"
        case .pausedReadFailure:
            pasteboardStatusDescription = "Pasteboard access paused — grant access in Privacy settings"
        }
    }

    private func handlePasteboardCapture(_ capture: PasteboardCapture) async {
        guard let keys = derivedKeys, !needsKeyReset else { return }

        do {
            let prepared = try prepareIngest(from: capture, keys: keys)
            let result = try await database.ingestClipboard(prepared.dto)
            if !result.wasDuplicate, let pending = prepared.pendingBlob {
                do {
                    try await blobStore.writeBlob(data: pending.data, filename: pending.filename)
                } catch {
                    // Roll back DB row if encrypted blob write fails so no orphan pointer remains.
                    _ = try? await database.deleteClipboardRecord(id: result.recordID)
                    throw error
                }
            }
            recordCount = await database.clipboardRecordCount()

            let dto = prepared.dto
            if searchIndexLoaded, let summary = Self.decryptSummary(
                EncryptedClipboardSummaryDTO(
                    id: dto.id,
                    kind: dto.kind,
                    encryptedPreview: dto.encryptedPreview,
                    createdAt: dto.timestamp,
                    lastUsedAt: dto.timestamp,
                    sourceBundleID: dto.sourceBundleID,
                    byteSize: dto.byteSize,
                    imageWidth: dto.imageWidth,
                    imageHeight: dto.imageHeight,
                    blobFilename: dto.blobFilename
                ),
                keys: keys
            ) {
                if result.wasDuplicate {
                    if let row = searchSummaries.first(where: { $0.id == result.recordID }) {
                        upsertAndSortSummary(row, lastUsedAt: prepared.dto.timestamp)
                    }
                } else {
                    upsertAndSortSummary(summary)
                }
            }
        } catch {
            // Skip capture on encryption/persistence errors.
        }
    }

    /// Inserts `updated`, or copies the stored row and stamps `lastUsedAt`, then sorts newest-first.
    private func upsertAndSortSummary(_ updated: ClipboardSummary, lastUsedAt: Date? = nil) {
        let usedAt = lastUsedAt ?? updated.lastUsedAt
        if let index = searchSummaries.firstIndex(where: { $0.id == updated.id }) {
            searchSummaries[index] = searchSummaries[index].with(lastUsedAt: usedAt)
        } else {
            // Insert at the front so a stable sort keeps this row ahead of equal timestamps.
            searchSummaries.insert(updated, at: 0)
        }
        searchSummaries.sort { $0.lastUsedAt > $1.lastUsedAt }
    }

    private struct PreparedIngest {
        let dto: ClipboardIngestDTO
        let pendingBlob: (filename: String, data: Data)?
    }

    private func prepareIngest(
        from capture: PasteboardCapture,
        keys: DerivedClipboardKeys
    ) throws -> PreparedIngest {
        let recordID = UUID()
        let timestamp = capture.capturedAt
        let source = capture.sourceBundleID

        switch capture.content {
        case .text(let string):
            let normalized = ContentHasher.normalizeText(string)
            let mac = ContentHasher.computeTextMAC(normalized, using: keys.dedupKey)
            let previewPlain = ContentHasher.makePreview(normalized)
            let previewData = try ClipboardCipher.seal(
                Data(previewPlain.utf8),
                using: keys.payloadKey,
                recordID: recordID,
                kind: .text,
                field: "preview"
            )
            let payloadBytes = Data(normalized.utf8)
            let byteSize = payloadBytes.count

            if payloadBytes.count > Self.textBlobThreshold {
                let sealed = try ClipboardCipher.seal(
                    payloadBytes,
                    using: keys.payloadKey,
                    recordID: recordID,
                    kind: .text,
                    field: "blob"
                )
                let filename = "\(recordID.uuidString).enc"
                let dto = ClipboardIngestDTO(
                    id: recordID,
                    kind: .text,
                    contentMAC: mac,
                    timestamp: timestamp,
                    sourceBundleID: source,
                    byteSize: byteSize,
                    imageWidth: nil,
                    imageHeight: nil,
                    encryptedPreview: previewData,
                    encryptedPayload: nil,
                    blobFilename: filename,
                    encryptedThumbnail: nil
                )
                return PreparedIngest(dto: dto, pendingBlob: (filename, sealed))
            }

            let sealedPayload = try ClipboardCipher.seal(
                payloadBytes,
                using: keys.payloadKey,
                recordID: recordID,
                kind: .text,
                field: "payload"
            )
            let dto = ClipboardIngestDTO(
                id: recordID,
                kind: .text,
                contentMAC: mac,
                timestamp: timestamp,
                sourceBundleID: source,
                byteSize: byteSize,
                imageWidth: nil,
                imageHeight: nil,
                encryptedPreview: previewData,
                encryptedPayload: sealedPayload,
                blobFilename: nil,
                encryptedThumbnail: nil
            )
            return PreparedIngest(dto: dto, pendingBlob: nil)

        case .image(let png, let width, let height, let thumbnailPNG):
            let mac = ContentHasher.computeMAC(data: png, using: keys.dedupKey)
            let previewData = try ClipboardCipher.seal(
                Data("image".utf8),
                using: keys.payloadKey,
                recordID: recordID,
                kind: .image,
                field: "preview"
            )
            let sealedBlob = try ClipboardCipher.seal(
                png,
                using: keys.payloadKey,
                recordID: recordID,
                kind: .image,
                field: "blob"
            )
            let filename = "\(recordID.uuidString).enc"

            let sealedThumb = try ClipboardCipher.seal(
                thumbnailPNG,
                using: keys.payloadKey,
                recordID: recordID,
                kind: .image,
                field: "thumb"
            )

            let dto = ClipboardIngestDTO(
                id: recordID,
                kind: .image,
                contentMAC: mac,
                timestamp: timestamp,
                sourceBundleID: source,
                byteSize: png.count,
                imageWidth: width,
                imageHeight: height,
                encryptedPreview: previewData,
                encryptedPayload: nil,
                blobFilename: filename,
                encryptedThumbnail: sealedThumb
            )
            return PreparedIngest(dto: dto, pendingBlob: (filename, sealedBlob))
        }
    }

    private func runRetentionPrune() async {
        let maxBytes = max(0, preferences.clipboardMaxBlobMB) * 1024 * 1024
        let days = preferences.clipboardRetentionDays
        do {
            let infos = try await database.fetchRetentionInfos()
            let pruneIDs = RetentionPolicy.recordsToPrune(
                infos,
                now: Date(),
                retentionDays: days,
                maxBlobBytes: maxBytes
            )
            guard !pruneIDs.isEmpty else { return }
            let blobs = try await database.deleteClipboardRecords(ids: pruneIDs)
            for name in blobs {
                await blobStore.deleteBlob(filename: name)
            }
            searchSummaries.removeAll { pruneIDs.contains($0.id) }
            recordCount = await database.clipboardRecordCount()
        } catch {
            // Best-effort retention.
        }
    }

    private func makeRootItem(matchScore: Int) -> PaletteItem {
        PaletteItem(
            id: "\(id):open",
            moduleID: id,
            title: "Clipboard History",
            keywords: ["clip", "paste", "history", "clipboard"],
            icon: .sfSymbol("doc.on.clipboard"),
            matchScore: matchScore,
            frecencyKey: "\(id):open",
            primaryActionID: ActionID.open,
            actions: []
        )
    }

    // MARK: - Crypto helpers

    nonisolated private static func decryptSummary(
        _ dto: EncryptedClipboardSummaryDTO,
        keys: DerivedClipboardKeys
    ) -> ClipboardSummary? {
        guard let previewData = try? ClipboardCipher.open(
            dto.encryptedPreview,
            using: keys.payloadKey,
            recordID: dto.id,
            kind: dto.kind,
            field: "preview"
        ),
            let preview = String(data: previewData, encoding: .utf8)
        else {
            return nil
        }
        let displayPreview = dto.kind == .image ? "image" : preview
        return ClipboardSummary(
            id: dto.id,
            kind: dto.kind,
            previewText: displayPreview,
            createdAt: dto.createdAt,
            lastUsedAt: dto.lastUsedAt,
            sourceBundleID: dto.sourceBundleID,
            byteSize: dto.byteSize,
            imageWidth: dto.imageWidth,
            imageHeight: dto.imageHeight,
            blobFilename: dto.blobFilename
        )
    }

    nonisolated private static func decryptPayload(
        _ dto: EncryptedPayloadDTO,
        recordID: UUID,
        keys: DerivedClipboardKeys,
        sealedBlob: Data?
    ) throws -> PasteboardPayload {
        let plaintext: Data
        if let inline = dto.encryptedPayload {
            plaintext = try ClipboardCipher.open(
                inline,
                using: keys.payloadKey,
                recordID: recordID,
                kind: dto.kind,
                field: "payload"
            )
        } else if let sealed = sealedBlob {
            plaintext = try ClipboardCipher.open(
                sealed,
                using: keys.payloadKey,
                recordID: recordID,
                kind: dto.kind,
                field: "blob"
            )
        } else {
            throw ClipboardCryptoError.sealFailed
        }

        switch dto.kind {
        case .text:
            guard let text = String(data: plaintext, encoding: .utf8) else {
                throw ClipboardCryptoError.sealFailed
            }
            return .text(text)
        case .image:
            return .png(plaintext)
        }
    }
}

// MARK: - Settings UI
