import Foundation

enum AppPaths {
    private static let devBundleID = "com.ksn.jump.dev"

    static var bundleIdentifier: String {
        if let id = Bundle.main.bundleIdentifier, !id.isEmpty {
            return id
        }
        return devBundleID
    }

    static var isValidBundle: Bool {
        guard let id = Bundle.main.bundleIdentifier, !id.isEmpty else { return false }
        return true
    }

    static var isDevChannel: Bool {
        bundleIdentifier == devBundleID
    }

    private static var applicationSupportFolderName: String {
        isDevChannel ? "Jump-Dev" : "Jump"
    }

    static var appSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent(applicationSupportFolderName, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var storeURL: URL {
        appSupportDirectory.appendingPathComponent("Jump.store", isDirectory: false)
    }

    static var blobsDirectory: URL {
        let dir = appSupportDirectory.appendingPathComponent("blobs", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } else {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: dir.path
            )
        }
        return dir
    }

    static var defaultScriptsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/jump/scripts", isDirectory: true)
    }

    static var keychainService: String {
        "\(bundleIdentifier).clipboard-key"
    }
}