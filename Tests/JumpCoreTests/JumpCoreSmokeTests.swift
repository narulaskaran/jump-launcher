import Foundation
import JumpCore
import Testing

@Test func aggregatorBrowseAllShowsPinnedScriptsAndAllAppsWithoutCap() {
    var items: [PaletteItem] = [
        PaletteItem(id: "clipboard:open", moduleID: "clipboard", title: "Clipboard History", icon: .sfSymbol("doc"), frecencyKey: "clipboard:open", primaryActionID: "open", actions: []),
        PaletteItem(id: "caffeine:toggle", moduleID: "caffeine", title: "Caffeine", icon: .sfSymbol("cup"), frecencyKey: "caffeine:toggle", primaryActionID: "toggle", actions: []),
        PaletteItem(id: "core:settings", moduleID: "core", title: "Jump Settings", icon: .sfSymbol("gear"), frecencyKey: "core:settings", primaryActionID: "settings", actions: []),
        PaletteItem(id: "scripts:s1", moduleID: "scripts", title: "Deploy", icon: .sfSymbol("terminal"), frecencyKey: "scripts:s1", primaryActionID: "run", actions: []),
    ]
    for i in 1...15 {
        items.append(PaletteItem(id: "apps:a\(i)", moduleID: "apps", title: "App \(String(format: "%02d", i))", icon: .sfSymbol("app"), frecencyKey: "apps:a\(i)", primaryActionID: "open", actions: []))
    }
    let merged = PaletteAggregator.browseAll(
        items: items,
        frecency: FrecencySnapshot(boostsByKey: ["apps:a12": 100], topKeys: ["apps:a12"]),
        pinnedIDs: ["clipboard:open", "caffeine:toggle", "core:settings"]
    )
    #expect(merged.count == 19)
    #expect(merged[0].id == "clipboard:open")
    #expect(merged[1].id == "caffeine:toggle")
    #expect(merged[2].id == "core:settings")
    #expect(merged[3].id == "scripts:s1")
    #expect(merged[4].id == "apps:a12")
}

@Test func clipboardSummaryWithLastUsedAtUpdatesOnlyThatField() {
    let created = Date(timeIntervalSinceReferenceDate: 100)
    let used = Date(timeIntervalSinceReferenceDate: 200)
    let bumped = Date(timeIntervalSinceReferenceDate: 300)
    let original = ClipboardSummary(
        id: UUID(uuidString: "A1B2C3D4-E5F6-7890-ABCD-EF1234567890")!,
        kind: .text,
        previewText: "hello",
        createdAt: created,
        lastUsedAt: used,
        sourceBundleID: "com.example.app",
        byteSize: 5,
        imageWidth: nil,
        imageHeight: nil,
        blobFilename: nil
    )
    let updated = original.with(lastUsedAt: bumped)
    #expect(updated.lastUsedAt == bumped)
    #expect(updated.id == original.id)
    #expect(updated.kind == original.kind)
    #expect(updated.previewText == original.previewText)
    #expect(updated.createdAt == original.createdAt)
    #expect(updated.sourceBundleID == original.sourceBundleID)
    #expect(updated.byteSize == original.byteSize)
    #expect(updated.imageWidth == original.imageWidth)
    #expect(updated.imageHeight == original.imageHeight)
    #expect(updated.blobFilename == original.blobFilename)
}
