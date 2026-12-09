import CryptoKit
import Foundation

/// Indexes on disk: one JSON file per video in Application Support, keyed by the file's
/// name, size and modification date, so a moved or renamed copy keeps its index and an
/// edited file gets a fresh one. No database.
public struct IndexStore: Sendable {
    public let folder: URL

    public init(folder: URL = IndexStore.defaultFolder) { self.folder = folder }

    public static var defaultFolder: URL {
        URL.applicationSupportDirectory
            .appending(path: "RewindMachine", directoryHint: .isDirectory)
            .appending(path: "Index", directoryHint: .isDirectory)
    }

    /// Stable for the same bytes at any path; changes when the file is edited.
    public static func key(for url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = values?.fileSize ?? 0
        let modified = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
        let text = "\(url.lastPathComponent)|\(size)|\(Int64(modified * 1000))"
        return SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private func file(_ key: String) -> URL { folder.appending(path: "\(key).json") }

    public func load(_ key: String) -> MediaIndex? {
        guard let data = try? Data(contentsOf: file(key)),
              let index = try? JSONDecoder().decode(MediaIndex.self, from: data),
              index.version == MediaIndex.currentVersion else { return nil }
        return index
    }

    public func save(_ index: MediaIndex) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(index).write(to: file(index.key), options: .atomic)
    }

    public func delete(_ key: String) {
        try? FileManager.default.removeItem(at: file(key))
    }
}
