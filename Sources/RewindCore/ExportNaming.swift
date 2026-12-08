import Foundation

/// Where an exported clip is written. Exporting must never overwrite a different
/// clip's file, even when two clips share a name.
public enum ExportNaming {
    /// A clip name made safe for a file name. Empty names become "Clip".
    public static func baseName(for name: String) -> String {
        let cleaned = name
            .components(separatedBy: CharacterSet(charactersIn: "/:"))
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // A leading dot would make the file hidden in Finder.
        let visible = String(cleaned.drop { $0 == "." })
        return visible.isEmpty ? "Clip" : visible
    }

    /// `Name.mov`, or `Name 2.mov`, `Name 3.mov`… when the name is taken.
    /// Re-exporting a clip whose name hasn't changed reuses (replaces) its own file.
    public static func destination(
        for clip: Clip,
        in folder: URL,
        isTaken: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> URL {
        let base = baseName(for: clip.name)
        let first = folder.appending(path: "\(base).mov")
        if let own = clip.exportedURL, own.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL {
            let stem = own.deletingPathExtension().lastPathComponent
            if stem == base || (stem.hasPrefix(base + " ") && Int(stem.dropFirst(base.count + 1)) != nil) {
                return own
            }
        }
        var candidate = first
        var n = 2
        while isTaken(candidate) {
            candidate = folder.appending(path: "\(base) \(n).mov")
            n += 1
        }
        return candidate
    }
}
