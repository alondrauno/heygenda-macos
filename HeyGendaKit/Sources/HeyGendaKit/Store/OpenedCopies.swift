import Foundation

/// Copies of attachments made only so another app can open them (AL1-SPEC-0020 CTRL-13, like Windows CTRL13-03).
/// They live under one folder in the app's temporary directory, so they never mix with other temporary files, and are
/// removed at the next launch: the viewer has had the file, and nothing of a task stays behind outside the app's store.
public enum OpenedCopies {
    public static var folder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("heygenda-open", isDirectory: true) }

    /// A fresh copy of `source` named `fileName` (already sanitised), in its own subfolder so names never collide.
    public static func copy(_ source: URL, named fileName: String) throws -> URL {
        let dir = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent(fileName)
        try FileManager.default.copyItem(at: source, to: target)
        return target
    }

    /// Removes every copy made before; called once at launch. Returns how many entries were removed.
    @discardableResult
    public static func removeAll(in root: URL = folder) -> Int {
        let entries = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        for entry in entries { try? FileManager.default.removeItem(at: entry) }
        return entries.count
    }
}
