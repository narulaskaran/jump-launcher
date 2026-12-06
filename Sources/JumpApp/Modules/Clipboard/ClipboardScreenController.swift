import AppKit
import Foundation
import JumpCore
import SwiftUI

@MainActor
@Observable
final class ClipboardScreenController: PaletteScreenController {
    let route: ModuleRoute
    let title = "Clipboard History"
    let searchPlaceholder = "Search clipboard history…"

    var searchQuery = "" {
        didSet { clampSelection() }
    }
    var selectedIndex = 0 {
        didSet {
            if selectedIndex != oldValue {
                scheduleDetailReload()
            }
        }
    }

    private let module: ClipboardModule
    private weak var paletteContext: (any PaletteContext)?

    private(set) var detailText: String?
    private(set) var detailImage: NSImage?
    private var detailLoadTask: Task<Void, Never>?
    private var detailSelectionGeneration: UInt64 = 0

    func handlesConfirmationAction(_ actionID: String) -> Bool {
        actionID == ActionID.confirmClearAll
    }

    private enum ActionID {
        static let copy = "copy"
        static let delete = "delete"
        static let clearAll = "clear-all"
        static let confirmClearAll = "confirm-clear-all"
    }

    init(module: ClipboardModule, route: ModuleRoute, paletteContext: any PaletteContext) {
        self.module = module
        self.route = route
        self.paletteContext = paletteContext
    }

    var rows: [PaletteItem] {
        let summaries = visibleSummaries()
        return summaries.enumerated().map { index, summary in
            PaletteItem(
                id: "clipboard:item:\(summary.id.uuidString)",
                moduleID: module.id,
                title: rowTitle(for: summary),
                subtitle: relativeTimestamp(summary.lastUsedAt),
                keywords: filterKeywords(for: summary),
                icon: summary.kind == .image
                    ? .clipboardThumbnail(summary.id)
                    : .sfSymbol("doc.text"),
                matchScore: 1000 - index,
                frecencyKey: "clipboard:\(summary.id.uuidString)",
                primaryActionID: ActionID.copy,
                actions: []
            )
        }
    }

    func actionsForSelectedRow() -> [PaletteActionDescriptor] {
        guard !rows.isEmpty else { return [] }
        return [
            PaletteActionDescriptor(
                id: ActionID.copy,
                title: "Copy",
                icon: "doc.on.doc",
                shortcutHint: "↵"
            ),
            PaletteActionDescriptor(
                id: ActionID.delete,
                title: "Delete Entry",
                icon: "trash",
                shortcutHint: "⌃X",
                role: .destructive
            ),
            PaletteActionDescriptor(
                id: ActionID.clearAll,
                title: "Clear All History",
                icon: "trash.fill",
                role: .destructive,
                requiresConfirmation: true
            ),
        ]
    }

    func performSelectedPrimary(context: any PaletteContext) async -> ActionOutcome {
        guard !rows.isEmpty else { return .none }
        return await performCopySelected(context: context)
    }

    func performAction(_ actionID: String, context: any PaletteContext) async -> ActionOutcome {
        switch actionID {
        case ActionID.copy:
            return await performCopySelected(context: context)
        case ActionID.delete:
            return await performDeleteSelected(context: context)
        case ActionID.clearAll:
            return .requireConfirmation(
                title: "Clear All Clipboard History?",
                message: "This permanently deletes every saved clipboard entry.",
                confirmLabel: "Clear All",
                moduleID: module.id,
                actionID: ActionID.confirmClearAll,
                itemID: ""
            )
        case ActionID.confirmClearAll:
            await module.clearHistory()
            clearDetail()
            clampSelection()
            context.showToast("Clipboard history cleared", style: .info)
            return .none
        default:
            return .none
        }
    }

    func handleKeyEquivalent(_ event: NSEvent, context: any PaletteContext) -> Bool {
        if KeyChord.matches(event, key: "x", modifiers: .control) {
            Task { _ = await performDeleteSelected(context: context) }
            return true
        }
        return false
    }

    func onDismiss() {
        detailLoadTask?.cancel()
        detailLoadTask = nil
        clearDetail()
    }

    func makeBodyView() -> AnyView {
        AnyView(
            ClipboardHistoryBodyView(controller: self, module: module)
                .task { [weak self] in
                    guard let self else { return }
                    await self.module.ensureSearchIndexLoaded()
                    self.scheduleDetailReload()
                }
        )
    }

    // MARK: - Detail state for SwiftUI

    var selectedSummary: ClipboardSummary? {
        let summaries = visibleSummaries()
        guard summaries.indices.contains(selectedIndex) else { return nil }
        return summaries[selectedIndex]
    }

    var showsEmptyFilterState: Bool {
        !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && visibleSummaries().isEmpty
    }

    var bannerMessage: String? {
        if module.needsKeyReset {
            return "Clipboard history is encrypted with a missing key. Reset history in Settings to resume."
        }
        if module.needsKeyRetry {
            return module.keychainStatusDescription
        }
        if module.pasteboardStatusDescription.lowercased().contains("denied")
            || module.pasteboardStatusDescription.lowercased().contains("paused")
        {
            return module.pasteboardStatusDescription
        }
        return nil
    }

    // MARK: - Filtering

    /// One filtered snapshot shared by `rows`, selection, clamping, and the list.
    @ObservationIgnored private var visibleSummaryCache = VisibleSummaryCache()

    private struct VisibleSummaryCache {
        var query: String?
        var source: [ClipboardSummary] = []
        var visible: [ClipboardSummary] = []
    }

    fileprivate func visibleSummaries() -> [ClipboardSummary] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = module.searchSummaries
        if visibleSummaryCache.query == query, visibleSummaryCache.source == source {
            return visibleSummaryCache.visible
        }
        let visible = Self.filterSummaries(source, query: query)
        visibleSummaryCache = VisibleSummaryCache(query: query, source: source, visible: visible)
        return visible
    }

    private static func filterSummaries(_ source: [ClipboardSummary], query: String) -> [ClipboardSummary] {
        let all = source.sorted { $0.lastUsedAt > $1.lastUsedAt }
        guard !query.isEmpty else { return all }
        let folded = query.lowercased()
        return all.filter { summary in
            if summary.previewText.lowercased().contains(folded) { return true }
            if summary.kind == .image, "image".contains(folded) { return true }
            if let bundle = summary.sourceBundleID?.lowercased(), bundle.contains(folded) { return true }
            if let w = summary.imageWidth, let h = summary.imageHeight {
                let dim = "\(w)×\(h)"
                if dim.lowercased().contains(folded) { return true }
            }
            return false
        }
    }

    private func filterKeywords(for summary: ClipboardSummary) -> [String] {
        var keys = [summary.previewText]
        if summary.kind == .image { keys.append("image") }
        if let bundle = summary.sourceBundleID { keys.append(bundle) }
        if let w = summary.imageWidth, let h = summary.imageHeight {
            keys.append("\(w)x\(h)")
        }
        return keys
    }

    private func rowTitle(for summary: ClipboardSummary) -> String {
        switch summary.kind {
        case .text:
            let line = summary.previewText.replacingOccurrences(of: "\n", with: " ")
            return line.isEmpty ? "Text" : line
        case .image:
            return "Image"
        }
    }

    private func relativeTimestamp(_ date: Date) -> String {
        Self.formatRelativeTimestamp(date)
    }

    static func formatRelativeTimestamp(_ date: Date) -> String {
        relativeFormatter.localizedString(for: date, relativeTo: Date())
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    private func clampSelection() {
        let count = visibleSummaries().count
        if count == 0 {
            selectedIndex = 0
            clearDetail()
            return
        }
        if selectedIndex >= count {
            selectedIndex = max(0, count - 1)
        }
    }

    private static let maxRenderedDetailCharacters = 16_384

    private func scheduleDetailReload() {
        detailLoadTask?.cancel()
        detailSelectionGeneration &+= 1
        let expectedGen = detailSelectionGeneration
        guard let summary = selectedSummary else {
            clearDetail()
            return
        }
        detailLoadTask = Task { [weak self] in
            // Brief debounce so rapid ↑/↓ navigation doesn't launch concurrent
            // decrypt + image-decode bursts for skipped rows.
            try? await Task.sleep(for: .milliseconds(35))
            guard let self, !Task.isCancelled, self.detailSelectionGeneration == expectedGen else { return }
            if summary.kind == .text {
                self.detailImage = nil
                if let payload = await self.module.resolvePayload(for: summary.id),
                   !Task.isCancelled,
                   self.detailSelectionGeneration == expectedGen,
                   case .text(let text) = payload
                {
                    if text.count > Self.maxRenderedDetailCharacters {
                        let prefix = text.prefix(Self.maxRenderedDetailCharacters)
                        self.detailText = "\(prefix)\n\n… (preview truncated — Return copies full text)"
                    } else {
                        self.detailText = text
                    }
                }
            } else {
                self.detailText = nil
                if let payload = await self.module.resolvePayload(for: summary.id),
                   !Task.isCancelled,
                   self.detailSelectionGeneration == expectedGen,
                   case .png(let data) = payload
                {
                    let cgImage: CGImage? = await Task.detached(priority: .userInitiated) {
                        autoreleasepool {
                            let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
                            guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
                                return nil
                            }
                            let options: [CFString: Any] = [
                                kCGImageSourceCreateThumbnailFromImageAlways: true,
                                kCGImageSourceCreateThumbnailWithTransform: true,
                                kCGImageSourceThumbnailMaxPixelSize: 720,
                                kCGImageSourceShouldCacheImmediately: true,
                            ]
                            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
                        }
                    }.value
                    guard !Task.isCancelled, self.detailSelectionGeneration == expectedGen else { return }
                    if let cgImage {
                        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                        image.cacheMode = .never
                        self.detailImage = image
                    }
                }
            }
        }
    }

    private func clearDetail() {
        detailText = nil
        detailImage = nil
    }

    private func selectedRecordID() -> UUID? {
        selectedSummary?.id
    }

    private func performCopySelected(context: any PaletteContext) async -> ActionOutcome {
        guard let recordID = selectedRecordID() else { return .none }
        guard let payload = await module.resolvePayload(for: recordID) else {
            context.showToast("Could not decrypt entry", style: .error)
            return .none
        }
        context.copyToPasteboard(payload, markInternal: true)
        await module.bumpRecordUse(recordID)
        return .toast("Copied", .success, dismiss: true)
    }

    private func performDeleteSelected(context: any PaletteContext) async -> ActionOutcome {
        guard let recordID = selectedRecordID() else { return .none }
        await module.deleteRecord(recordID)
        clampSelection()
        scheduleDetailReload()
        context.showToast("Entry deleted", style: .info)
        return .none
    }
}

// MARK: - SwiftUI

private struct ClipboardHistoryBodyView: View {
    @Bindable var controller: ClipboardScreenController
    let module: ClipboardModule
    @Namespace private var selectionNamespace
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            if let banner = controller.bannerMessage {
                bannerView(banner)
            }

            if controller.showsEmptyFilterState {
                emptyFilterView
            } else {
                HStack(spacing: 0) {
                    listPane
                    Rectangle()
                        .fill(Color(nsColor: PaletteTheme.divider))
                        .frame(width: 1)
                        .padding(.vertical, 10)
                    detailPane
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var listPane: some View {
        let summaries = controller.visibleSummaries()
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(Array(summaries.enumerated()), id: \.element.id) { index, summary in
                        ClipboardRowView(
                            summary: summary,
                            module: module,
                            isSelected: index == controller.selectedIndex,
                            selectionNamespace: selectionNamespace
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            PaletteMotion.animateSelection { controller.selectedIndex = index }
                        }
                        .id(summary.id)
                    }
                }
                .padding(.horizontal, PaletteTheme.rowHorizontalInset)
                .padding(.vertical, 8)
            }
            .frame(width: 290)
            .onChange(of: controller.selectedIndex) { _, newValue in
                guard summaries.indices.contains(newValue) else { return }
                proxy.scrollTo(summaries[newValue].id, anchor: .center)
            }
        }
    }

    private var detailPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let summary = controller.selectedSummary {
                previewView(summary)
                metadataView(summary)
            } else {
                Text("Select an entry")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func previewView(_ summary: ClipboardSummary) -> some View {
        switch summary.kind {
        case .text:
            ScrollView {
                Text(controller.detailText ?? summary.previewText)
                    .font(.system(size: 12.5, design: .monospaced))
                    .lineSpacing(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(previewCard)
        case .image:
            ZStack {
                if let image = controller.detailImage {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .padding(10)
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(previewCard)
        }
    }

    private var previewCard: some View {
        let dark = colorScheme == .dark
        return RoundedRectangle(cornerRadius: PaletteTheme.rowCornerRadius, style: .continuous)
            .fill(dark ? Color.black.opacity(0.22) : Color(nsColor: PaletteTheme.badgeFill).opacity(0.7))
            .overlay {
                RoundedRectangle(cornerRadius: PaletteTheme.rowCornerRadius, style: .continuous)
                    .strokeBorder(Color(nsColor: PaletteTheme.divider), lineWidth: 1)
            }
    }

    /// Compact pills under the preview: kind, size, dimensions, source app, age.
    private func metadataView(_ summary: ClipboardSummary) -> some View {
        let size = ByteCountFormatter.string(fromByteCount: Int64(summary.byteSize), countStyle: .file)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                MetadataPill(
                    symbol: summary.kind == .text ? "text.alignleft" : "photo",
                    text: summary.kind == .text ? "Text" : "Image",
                    accent: true
                )
                MetadataPill(symbol: "internaldrive", text: size)
                if let w = summary.imageWidth, let h = summary.imageHeight {
                    MetadataPill(symbol: "aspectratio", text: "\(w) × \(h)")
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                if let bundle = summary.sourceBundleID {
                    MetadataPill(symbol: "app.badge", text: Self.appName(forBundleID: bundle))
                }
                MetadataPill(symbol: "clock", text: controller.relativeTimestampPublic(summary.lastUsedAt))
                Spacer(minLength: 0)
            }
        }
    }

    /// Friendly app name for a bundle ID; falls back to the raw ID.
    private static func appName(forBundleID bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return bundleID
        }
        return FileManager.default.displayName(atPath: url.path)
            .replacingOccurrences(of: ".app", with: "")
    }

    private func bannerView(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.12))
    }

    private var emptyFilterView: some View {
        VStack(spacing: 8) {
            Text("No matching clipboard items")
                .font(.headline)
            Text("Try a different search term.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}

private struct ClipboardRowView: View {
    let summary: ClipboardSummary
    let module: ClipboardModule
    let isSelected: Bool
    let selectionNamespace: Namespace.ID

    var body: some View {
        HStack(spacing: 10) {
            thumbnail
                .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(titleLine)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(relative)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(minHeight: 44)
        .background(PaletteSelectionBackground(isSelected: isSelected, namespace: selectionNamespace))
    }

    private var titleLine: String {
        switch summary.kind {
        case .text:
            return summary.previewText.replacingOccurrences(of: "\n", with: " ")
        case .image:
            return "Image"
        }
    }

    private var relative: String {
        ClipboardScreenController.formatRelativeTimestamp(summary.lastUsedAt)
    }

    @ViewBuilder
    private var thumbnail: some View {
        if summary.kind == .image {
            ClipboardThumbnailView(recordID: summary.id, module: module)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        } else {
            AccentGlyphTile(symbol: "text.alignleft")
        }
    }
}

private struct ClipboardThumbnailView: View {
    let recordID: UUID
    let module: ClipboardModule
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: "photo")
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: recordID) {
            guard !Task.isCancelled else { return }
            let data = await module.decryptedThumbnailPNG(for: recordID)
            guard !Task.isCancelled else { return }
            if let img = module.iconCache.thumbnail(for: recordID, pngDataProvider: { data }) {
                image = img
            }
        }
        .onDisappear {
            image = nil
        }
    }
}

// MARK: - Controller helpers exposed to views

extension ClipboardScreenController {
    fileprivate func relativeTimestampPublic(_ date: Date) -> String {
        relativeTimestamp(date)
    }
}
/// Small rounded metadata chip used in the clipboard detail pane.
private struct MetadataPill: View {
    var symbol: String
    var text: String
    var accent = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let tint = PaletteTheme.accentSwiftUI
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(accent ? tint : Color.secondary)
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(accent ? Color.primary : Color.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(
            Capsule(style: .continuous)
                .fill(accent ? tint.opacity(colorScheme == .dark ? 0.22 : 0.13) : Color(nsColor: PaletteTheme.badgeFill))
        )
    }
}
