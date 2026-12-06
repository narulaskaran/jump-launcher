import Foundation
import JumpCore
import Testing

private func app(
    bundleID: String,
    name: String = "App",
    path: String,
    resolved: String? = nil,
    version: String? = nil
) -> DiscoveredAppBundle {
    let url = URL(fileURLWithPath: path)
    let resolvedURL = URL(fileURLWithPath: resolved ?? path)
    return DiscoveredAppBundle(
        bundleID: bundleID,
        displayName: name,
        englishName: name,
        fileStem: url.deletingPathExtension().lastPathComponent,
        url: url,
        resolvedURL: resolvedURL,
        shortVersion: version,
        keywords: []
    )
}

@Test func canonicalizerPrefersUserPathOverHigherSystemVersion() {
    let system = app(
        bundleID: "com.example.Foo",
        path: "/System/Applications/Foo.app",
        version: "9.0"
    )
    let user = app(
        bundleID: "com.example.Foo",
        path: "/Applications/Foo.app",
        version: "1.0"
    )
    let result = AppCanonicalizer.canonicalize([system, user])
    #expect(result.count == 1)
    #expect(result[0].url.path == "/Applications/Foo.app")
}

@Test func canonicalizerPrefersHigherVersionThenShallowerPath() {
    let oldShallow = app(bundleID: "com.example.Foo", path: "/Applications/Foo.app", version: "1.0")
    let newDeep = app(bundleID: "com.example.Foo", path: "/Applications/Vendor/Foo.app", version: "2.0")
    #expect(AppCanonicalizer.canonicalize([oldShallow, newDeep])[0].shortVersion == "2.0")

    let deep = app(bundleID: "com.example.Bar", path: "/Applications/Vendor/Bar.app", version: "1.2.0")
    let shallow = app(bundleID: "com.example.Bar", path: "/Applications/Bar.app", version: "1.2")
    #expect(AppCanonicalizer.canonicalize([deep, shallow])[0].url.path == "/Applications/Bar.app")
}

@Test func canonicalizerResolvesSymlinkToCryptexAsSameApp() {
    let cryptexPath = "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"
    let cryptex = app(bundleID: "com.apple.Safari", name: "Safari", path: cryptexPath, version: "26.0")
    let symlink = app(
        bundleID: "com.apple.Safari",
        name: "Safari",
        path: "/Applications/Safari.app",
        resolved: cryptexPath,
        version: "26.0"
    )
    let result = AppCanonicalizer.canonicalize([cryptex, symlink])
    #expect(result.count == 1)
    #expect(result[0].url.path == "/Applications/Safari.app")
}

@Test func canonicalizerDropsNestedAppBundles() {
    let main = app(bundleID: "com.example.Electron", path: "/Applications/Electron.app", version: "1.0")
    let helper = app(
        bundleID: "com.example.Electron.helper",
        path: "/Applications/Electron.app/Contents/Frameworks/Helper.app",
        version: "1.0"
    )
    let linkedHelper = app(
        bundleID: "com.example.Electron.helper2",
        path: "/Applications/Helper.app",
        resolved: "/Applications/Electron.app/Contents/Helpers/Helper.app"
    )
    let other = app(bundleID: "com.example.Notes", path: "/System/Applications/Notes.app")
    let result = AppCanonicalizer.canonicalize([helper, main, linkedHelper, other])
    #expect(result.map(\.bundleID) == ["com.example.Electron", "com.example.Notes"])
}

@Test func canonicalizerKeepsDistinctBundleIDsAndDedupesEmptyIDsByResolvedPath() {
    let first = app(bundleID: "com.example.One", path: "/Applications/One.app")
    let second = app(bundleID: "com.example.Two", path: "/Applications/Two.app")
    #expect(AppCanonicalizer.canonicalize([second, first]).map(\.bundleID) == ["com.example.Two", "com.example.One"])

    let shared = "/Applications/Loose.app"
    let a = app(bundleID: "", path: "/Applications/Alias.app", resolved: shared)
    let b = app(bundleID: "", path: shared, resolved: shared)
    let c = app(bundleID: "", path: "/Applications/Other.app", resolved: "/Applications/Other.app")
    let result = AppCanonicalizer.canonicalize([a, b, c])
    #expect(result.count == 2)
    #expect(result[0].url.path == "/Applications/Alias.app")
    #expect(result[1].url.path == "/Applications/Other.app")
}

@Test func canonicalizerComparesNumericVersions() {
    #expect(AppCanonicalizer.compareVersions("1.10", "1.9") == .orderedDescending)
    #expect(AppCanonicalizer.compareVersions("1.2", "1.2.0") == .orderedSame)
    #expect(AppCanonicalizer.compareVersions("1.2.1", "1.2") == .orderedDescending)
    #expect(AppCanonicalizer.compareVersions(nil, "1.0") == .orderedAscending)
    #expect(AppCanonicalizer.compareVersions("1.0", nil) == .orderedDescending)
    #expect(AppCanonicalizer.compareVersions(nil, nil) == .orderedSame)
    #expect(AppCanonicalizer.compareVersions("", "1") == .orderedAscending)
    #expect(AppCanonicalizer.compareVersions("v2.0.0", "2") == .orderedSame)
    #expect(AppCanonicalizer.compareVersions("1.0b2", "1.0b10") == .orderedAscending)
}
