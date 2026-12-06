import JumpCore
import Testing

private func paletteItem(
    id: String,
    moduleID: String,
    title: String,
    matchScore: Int = 0,
    frecencyKey: String? = nil
) -> PaletteItem {
    PaletteItem(
        id: id,
        moduleID: moduleID,
        title: title,
        icon: .sfSymbol("app"),
        matchScore: matchScore,
        frecencyKey: frecencyKey ?? id,
        primaryActionID: "open",
        actions: []
    )
}

@Test func aggregatorEmptyQueryOrdersAppsPinsAndScripts() {
    let items = [
        paletteItem(id: "apps:z", moduleID: "apps", title: "Zed", frecencyKey: "z"),
        paletteItem(id: "apps:a", moduleID: "apps", title: "Alpha", frecencyKey: "a"),
        paletteItem(id: "apps:m", moduleID: "apps", title: "Mid", frecencyKey: "m"),
        paletteItem(id: "clipboard:root", moduleID: "clipboard", title: "Clipboard History"),
        paletteItem(id: "caffeine:root", moduleID: "caffeine", title: "Caffeine", matchScore: 999),
        paletteItem(id: "scripts:new", moduleID: "scripts", title: "New Script", frecencyKey: "script-new"),
        paletteItem(id: "scripts:old", moduleID: "scripts", title: "Old Script", frecencyKey: "script-old"),
        paletteItem(id: "core:settings", moduleID: "core", title: "Jump Settings"),
    ]
    let frecency = FrecencySnapshot(
        boostsByKey: ["z": 10, "a": 50, "m": 20, "script-old": 5, "script-new": 40],
        topKeys: ["z", "m", "a", "script-new", "script-old"]
    )
    let merged = PaletteAggregator.merge(
        query: "",
        items: items,
        frecency: frecency,
        pinnedEmptyQueryIDs: ["clipboard:root", "caffeine:root"],
        maxEmptyApps: 2,
        maxEmptyScripts: 1
    )
    #expect(merged.map(\.id) == ["apps:z", "apps:m", "clipboard:root", "caffeine:root", "scripts:new"])
}

@Test func aggregatorEmptyQueryDedupesPinnedRowsAndWhitespace() {
    let shared = paletteItem(id: "apps:safari", moduleID: "apps", title: "Safari", frecencyKey: "safari")
    let script = paletteItem(id: "scripts:ship", moduleID: "scripts", title: "Ship", frecencyKey: "ship")
    let frecency = FrecencySnapshot(boostsByKey: ["safari": 10, "ship": 10], topKeys: ["safari", "ship"])
    let merged = PaletteAggregator.merge(
        query: "   \n",
        items: [shared, script, shared],
        frecency: frecency,
        pinnedEmptyQueryIDs: ["apps:safari", "missing", "scripts:ship", "scripts:ship"]
    )
    #expect(merged.map(\.id) == ["apps:safari", "scripts:ship"])
}

@Test func aggregatorTypedQueryAddsCappedFrecencyAndSorts() {
    let weakButFrequent = paletteItem(id: "apps:frequent", moduleID: "apps", title: "Frequent", matchScore: 100, frecencyKey: "frequent")
    let strong = paletteItem(id: "apps:exact", moduleID: "apps", title: "Exact", matchScore: 900, frecencyKey: "exact")
    let boostedPastCap = paletteItem(id: "scripts:capped", moduleID: "scripts", title: "Capped", matchScore: 0, frecencyKey: "capped")
    let medium = paletteItem(id: "core:medium", moduleID: "core", title: "Medium", matchScore: 250, frecencyKey: "medium")
    let frecency = FrecencySnapshot(
        boostsByKey: ["frequent": 200, "exact": 0, "capped": 5_000, "medium": 0],
        topKeys: ["frequent", "capped"]
    )
    let merged = PaletteAggregator.merge(
        query: "saf",
        items: [weakButFrequent, strong, boostedPastCap, medium],
        frecency: frecency,
        pinnedEmptyQueryIDs: ["clipboard:root"]
    )
    #expect(merged.map(\.id) == ["apps:exact", "apps:frequent", "core:medium", "scripts:capped"])
}

@Test func aggregatorTieBreaksByModulePriorityThenTitle() {
    let items = [
        paletteItem(id: "core:b", moduleID: "core", title: "Alpha", matchScore: 100),
        paletteItem(id: "clipboard:b", moduleID: "clipboard", title: "Alpha", matchScore: 100),
        paletteItem(id: "caffeine:b", moduleID: "caffeine", title: "Alpha", matchScore: 100),
        paletteItem(id: "scripts:b", moduleID: "scripts", title: "Alpha", matchScore: 100),
        paletteItem(id: "apps:z", moduleID: "apps", title: "Zebra", matchScore: 100),
        paletteItem(id: "apps:a", moduleID: "apps", title: "alpha", matchScore: 100),
        paletteItem(id: "other:a", moduleID: "other", title: "Alpha", matchScore: 100),
    ]
    let merged = PaletteAggregator.merge(
        query: "a",
        items: items,
        frecency: .empty,
        pinnedEmptyQueryIDs: []
    )
    #expect(merged.map(\.id) == [
        "apps:a",
        "apps:z",
        "scripts:b",
        "caffeine:b",
        "clipboard:b",
        "core:b",
        "other:a",
    ])
}

@Test func aggregatorDedupesByIDKeepingHigherMatchScoreAndHonorsLimit() {
    let low = paletteItem(id: "apps:safari", moduleID: "apps", title: "Safari", matchScore: 10)
    let high = paletteItem(id: "apps:safari", moduleID: "apps", title: "Safari", matchScore: 80)
    var items = [low, high]
    for index in 0..<50 {
        items.append(paletteItem(id: "apps:\(index)", moduleID: "apps", title: "App \(index)", matchScore: index))
    }
    let merged = PaletteAggregator.merge(
        query: "app",
        items: items,
        frecency: .empty,
        pinnedEmptyQueryIDs: [],
        limit: 40
    )
    #expect(merged.count == 40)
    #expect(merged[0].id == "apps:safari")
    #expect(merged[0].matchScore == 80)
    #expect(merged.map(\.matchScore) == merged.map(\.matchScore).sorted(by: >))
}
