import Foundation

enum BlobStoreError: Error, LocalizedError, Sendable {
    case invalidFilename(String)
    case writeFailed(underlying: Error)

    var errorDescription: String? {
        switch self {
        case .invalidFilename(let name):
            return "Invalid blob filename: \(name)"
        case .writeFailed(let underlying):
            return "Failed to write blob: \(underlying.localizedDescription)"
        }
    }
}

actor BlobStore {
    private let blobsDirectory: URL
    private let fileManager: FileManager

    init(blobsDirectory: URL, fileManager: FileManager = .default) {
        self.blobsDirectory = blobsDirectory
        self.fileManager = fileManager
        Self.ensureBlobsDirectory(at: blobsDirectory, fileManager: fileManager)
    }

    func writeBlob(data: Data, filename: String) throws {
        try validateFilename(filename)
        Self.ensureBlobsDirectory(at: blobsDirectory, fileManager: fileManager)

        let destination = blobsDirectory.appendingPathComponent(filename, isDirectory: false)
        let tempURL = blobsDirectory.appendingPathComponent(".tmp-\(UUID().uuidString)", isDirectory: false)

        do {
            try data.write(to: tempURL, options: .atomic)
            try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tempURL.path)
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: tempURL, to: destination)
        } catch {
            try? fileManager.removeItem(at: tempURL)
            throw BlobStoreError.writeFailed(underlying: error)
        }
    }

    func readBlob(filename: String) throws -> Data {
        try validateFilename(filename)
        let fileURL = blobsDirectory.appendingPathComponent(filename, isDirectory: false)
        return try Data(contentsOf: fileURL)
    }

    func deleteBlob(filename: String) {
        if filename.contains("/") || filename.contains("..") { return }
        let fileURL = blobsDirectory.appendingPathComponent(filename, isDirectory: false)
        try? fileManager.removeItem(at: fileURL)
    }

    func deleteAllBlobs() {
        guard let urls = try? fileManager.contentsOfDirectory(
            at: blobsDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        for url in urls where url.pathExtension == "enc" {
            try? fileManager.removeItem(at: url)
        }
    }

    func blobSize(filename: String) -> Int {
        if filename.contains("/") || filename.contains("..") { return 0 }
        let fileURL = blobsDirectory.appendingPathComponent(filename, isDirectory: false)
        let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey])
        return values?.fileSize ?? 0
    }

    func totalBlobBytes() -> Int {
        guard let urls = try? fileManager.contentsOfDirectory(
            at: blobsDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        return urls.reduce(into: 0) { total, url in
            guard url.pathExtension == "enc" else { return }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            total += size
        }
    }

    // MARK: - Private

    private func validateFilename(_ filename: String) throws {
        if filename.contains("/") || filename.contains("..") {
            throw BlobStoreError.invalidFilename(filename)
        }
    }

    private static func ensureBlobsDirectory(at url: URL, fileManager: FileManager) {
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) {
            if isDirectory.boolValue {
                try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            }
            return
        }
        try? fileManager.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }
}