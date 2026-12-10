import Foundation
import Testing
@testable import HeyGendaKit

@Suite("Attachment copies for other apps (CTRL-13)")
struct OpenedCopiesTests {
    @Test func copiesLiveInOneFolderAndAreRemovedAtTheNextLaunch() throws {
        let src = FileManager.default.temporaryDirectory.appendingPathComponent("src-\(UUID().uuidString).txt")
        try Data("hello".utf8).write(to: src)
        defer { try? FileManager.default.removeItem(at: src) }
        let a = try OpenedCopies.copy(src, named: "notes.txt")
        let b = try OpenedCopies.copy(src, named: "notes.txt")
        #expect(a != b) // the same name twice never collides
        #expect(a.path.hasPrefix(OpenedCopies.folder.path) && b.path.hasPrefix(OpenedCopies.folder.path))
        #expect(a.lastPathComponent == "notes.txt")
        #expect(OpenedCopies.removeAll() >= 2)
        #expect(!FileManager.default.fileExists(atPath: a.path) && !FileManager.default.fileExists(atPath: b.path))
    }
}
