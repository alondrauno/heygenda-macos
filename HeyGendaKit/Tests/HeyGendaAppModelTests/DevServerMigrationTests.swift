import Foundation
import Testing
import HeyGendaKit
@testable import HeyGendaUI

/// Guest-to-account scenarios (AL1-SPEC-0011 MIG-01, 03, 04, 09, 12) on the real app model against the real backend
/// (heygenda-backend `cmd/devserver -grant-paid`), with disposable `@example.test` accounts (the backend refuses `.invalid`). Runs only when
/// HEYGENDA_DEVSERVER_URL and HEYGENDA_DEVSERVER_DIR are set (docs/TESTING.md); skipped otherwise. Takes about three
/// minutes: the server allows one sign-in code per address per minute.
@MainActor
@Suite("Integration: guest data and an account on the real backend", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["HEYGENDA_DEVSERVER_URL"] != nil))
struct DevServerMigrationTests {
    let base = URL(string: ProcessInfo.processInfo.environment["HEYGENDA_DEVSERVER_URL"] ?? "http://127.0.0.1:18080")!
    let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HEYGENDA_DEVSERVER_DIR"] ?? ".dev")

    func code(for email: String) throws -> String {
        let codes = try JSONValue.parse(Data(contentsOf: dir.appendingPathComponent("codes.json"))).object!
        return try #require(codes.object(email)?.string("code"))
    }

    func model(root: URL = AppModelHarness.folder()) -> AppModel {
        AppModel(root: root, environment: BuildEnvironment(name: "dev", fixedAPI: base, feedbackURL: nil, platform: "macos"),
                 secrets: MemorySecrets(), prefs: AppModelHarness.prefs(), features: .todoOnly(.session))
    }

    func signIn(_ m: AppModel, _ email: String) async throws {
        let challenge = try await m.startSignIn(email: email)
        try await m.verify(email: email, code: try code(for: email), challenge: challenge)
        try await Task.sleep(nanoseconds: 2_500_000_000) // the devserver grants the paid plan once a second
        await m.refreshAccount()
    }

    @Test func guestDataJoinsTheAccountReachesASecondDeviceAndNeverAnotherAccount() async throws {
        let tag = UUID().uuidString.prefix(8).lowercased()
        let emailA = "apple-mig-a-\(tag)@example.test", emailB = "apple-mig-b-\(tag)@example.test"
        let mac = model()

        // Guest data: a list in a group, a task with steps and a file, a repeating task completed once, a note, an event, a tag.
        let ws = mac.workspace
        let group = try ws.addGroup(name: "Home")
        let list = try ws.addList(name: "Errands", groupId: group.id)
        var task = try ws.addTask(title: "Renew passport", listId: list.id, due: CalendarDate("2026-12-20"))
        task.subtasks = [Subtask(title: "Photos")]
        ws.save(task)
        let file = Data("guest file \(tag)".utf8)
        let sha = try #require(try ws.attach(file, fileName: "outline.txt", to: task.id).sha256)
        var repeating = try ws.addTask(title: "Water plants", due: CalendarDate("2026-12-09"))
        repeating.recurrence = RecurrenceRule(frequency: .daily, anchor: CalendarDate("2026-12-09"))
        ws.save(repeating)
        ws.setCompleted(repeating.id, true)
        let note = ws.addNote(title: "Trip", body: "Packing")
        let start = Date().addingTimeInterval(86_400)
        let event = CalendarEvent.timed(title: "Flight", start: start, end: start.addingTimeInterval(3600))
        try ws.save(event)
        let travel = try ws.createTag(name: "Travel")
        try ws.assign(tagId: travel.id, objectType: "task", ref: task.id)
        let taskIds = Set(ws.tasks().map(\.id))

        // MIG-12: a wrong code changes nothing.
        let challenge = try await mac.startSignIn(email: emailA)
        await #expect(throws: APIError.self) { try await mac.verify(email: emailA, code: "000000", challenge: challenge) }
        #expect(!mac.api.signedIn && Set(mac.workspace.tasks().map(\.id)) == taskIds)

        // MIG-01/03: registering keeps everything and uploads nothing until the merge is chosen.
        try await mac.verify(email: emailA, code: try code(for: emailA), challenge: challenge)
        try await Task.sleep(nanoseconds: 2_500_000_000)
        await mac.refreshAccount()
        #expect(Set(mac.workspace.tasks().map(\.id)) == taskIds)
        #expect(mac.workspace.store.outbox().isEmpty, "nothing queued for the cloud before the merge")
        let spaceA = try #require(mac.session?.tenantId)

        // MIG-04: the explicit merge, confirmed on a second device.
        await mac.enableSync()
        #expect(mac.syncStatus.state == .synced, "\(mac.syncStatus.message ?? "")")
        try await Task.sleep(nanoseconds: 61_000_000_000) // one code per address per minute
        let phone = model()
        try await signIn(phone, emailA)
        #expect(phone.session?.tenantId == spaceA)
        await phone.enableSync()
        #expect(phone.syncStatus.state == .synced, "\(phone.syncStatus.message ?? "")")
        #expect(taskIds.isSubset(of: Set(phone.workspace.tasks().map(\.id))))
        #expect(phone.workspace.task(task.id)?.subtasks.map(\.title) == ["Photos"])
        #expect(phone.workspace.list(list.id)?.groupId == group.id)
        #expect(phone.workspace.note(note.id)?.body == "Packing")
        #expect(phone.workspace.event(event.id)?.title == "Flight")
        #expect(phone.workspace.tags(on: "task", task.id).map(\.name) == ["Travel"])
        #expect(phone.workspace.store.completions(taskId: repeating.id).count == 1, "history made before the account arrives")
        #expect(await phone.sync.downloadTaskFile(sha: sha))
        #expect(phone.workspace.blobData(.taskFile, sha) == file)
        #expect(!phone.workspace.tasks().contains { $0.title.hasSuffix("(conflict copy)") })

        // MIG-09: B on the same Mac sees nothing of A, and A's data never reaches B's space.
        await mac.signOut(removeData: false)
        #expect(mac.workspace.task(task.id) == nil)
        try await signIn(mac, emailB)
        let spaceB = try #require(mac.session?.tenantId)
        #expect(spaceB != spaceA)
        #expect(mac.workspace.task(task.id) == nil)
        await mac.enableSync()
        #expect(mac.syncStatus.state == .synced, "\(mac.syncStatus.message ?? "")")
        _ = try mac.workspace.addTask(title: "B's task")
        await mac.syncNow()
        #expect(!mac.workspace.tasks().contains { taskIds.contains($0.id) })

        // A's second device still sees only A's data, nothing of B.
        await phone.syncNow()
        #expect(!phone.workspace.tasks().contains { $0.title == "B's task" })

        // A back on the Mac: A's copy returns, nothing of B in it.
        await mac.signOut(removeData: true)
        try await Task.sleep(nanoseconds: 61_000_000_000)
        try await signIn(mac, emailA)
        #expect(taskIds.isSubset(of: Set(mac.workspace.tasks().map(\.id))))
        #expect(!mac.workspace.tasks().contains { $0.title == "B's task" })
        await mac.enableSync()
        #expect(mac.syncStatus.state == .synced)
        #expect(!mac.workspace.tasks().contains { $0.title.hasSuffix("(conflict copy)") }, "re-enabling makes no duplicates")
        await mac.signOut(removeData: true)
        await phone.signOut(removeData: true)
    }
}
