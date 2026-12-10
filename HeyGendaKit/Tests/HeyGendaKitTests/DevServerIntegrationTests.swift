import Foundation
import Testing
@testable import HeyGendaKit

/// End-to-end against the real backend (heygenda-backend `cmd/devserver`), two devices of one disposable account.
/// Runs only when HEYGENDA_DEVSERVER_URL and HEYGENDA_DEVSERVER_DIR are set (see docs/TESTING.md); skipped otherwise.
@Suite("Integration: real backend devserver", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["HEYGENDA_DEVSERVER_URL"] != nil))
struct DevServerIntegrationTests {
    let base = URL(string: ProcessInfo.processInfo.environment["HEYGENDA_DEVSERVER_URL"] ?? "http://127.0.0.1:18080")!
    let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HEYGENDA_DEVSERVER_DIR"] ?? ".dev")

    func code(for email: String) throws -> String {
        let codes = try JSONValue.parse(Data(contentsOf: dir.appendingPathComponent("codes.json"))).object!
        return try #require(codes.object(email)?.string("code"))
    }

    func device(_ email: String, platform: String) async throws -> (Workspace, SyncEngine, APIClient) {
        let store = try Store(directory: nil)
        store.postsChanges = false
        let ws = Workspace(store: store)
        let api = APIClient(baseURLs: [base], secrets: MemorySecrets(), platform: platform)
        let challenge = try await api.startSignIn(email: email)
        try await api.verify(email: email, code: try code(for: email), challengeId: challenge.id, deviceName: "Integration \(platform)")
        let space = try await api.personalSpace()
        try await Task.sleep(nanoseconds: 2_500_000_000) // the devserver grants the paid plan once a second
        let sync = SyncEngine(workspace: ws, api: api)
        let status = await sync.enable(tenantId: space.id)
        #expect(status.state == .synced, "\(status.message ?? "")")
        return (ws, sync, api)
    }

    @Test func twoDevicesConvergeWithConflictsKeptAndCompletionHistory() async throws {
        let email = "apple-it-\(UUID().uuidString.prefix(8).lowercased())@example.test"
        let (phone, phoneSync, _) = try await device(email, platform: "ios")
        // a fresh sign-in code for the second device (the server allows one request per 60 s per address)
        try await Task.sleep(nanoseconds: 61_000_000_000)
        let (mac, macSync, macApi) = try await device(email, platform: "macos")

        // To-do with steps, repeat and reminders; a rich note with a table; an event; a tag on the task
        var task = try phone.addTask(title: "Renew passport", due: CalendarDate("2026-12-01"))
        task.subtasks = [Subtask(title: "Photos"), Subtask(title: "Form")]
        task.recurrence = RecurrenceRule(frequency: .yearly, anchor: CalendarDate("2026-12-01"))
        task.reminders = [TaskReminder(at: LocalDateTime("2026-11-30T09:00:00")!)]
        phone.save(task)
        let doc: JSONObject = ["type": "doc", "schemaVersion": 1, "content": [
            ["type": "heading", "attrs": ["level": 2], "content": [["type": "text", "text": "Packing"]]],
            ["type": "table", "content": [["type": "tableRow", "content": [["type": "tableCell", "attrs": ["colspan": 1, "rowspan": 1], "content": [["type": "paragraph"]]]]]]],
            ["type": "someFutureNode", "attrs": ["kept": true]],
        ]]
        let note = phone.addNote(title: "Trip", doc: doc, body: "Packing")
        let start = Date().addingTimeInterval(86_400)
        let event = CalendarEvent.timed(title: "Flight", start: start, end: start.addingTimeInterval(7200))
        try phone.save(event)
        let tag = try phone.createTag(name: "Travel")
        try phone.assign(tagId: tag.id, objectType: "task", ref: task.id)
        #expect(await phoneSync.syncNow().state == .synced)

        #expect(await macSync.syncNow().state == .synced)
        let macTask = try #require(mac.task(task.id))
        #expect(macTask.subtasks.map(\.title) == ["Photos", "Form"])
        #expect(macTask.recurrence?.frequency == .yearly)
        #expect(mac.note(note.id)?.doc.map(JSONValue.object) == .object(doc)) // unknown nodes kept, unchanged
        #expect(mac.event(event.id)?.title == "Flight")
        #expect(mac.tags(on: "task", task.id).map(\.name) == ["Travel"])

        // both edit the same note offline: the server copy wins the id, the other is a conflict copy
        var a = phone.note(note.id)!; a.body = "Packing\nsocks"; phone.save(a)
        var b = mac.note(note.id)!; b.body = "Packing\ncharger"; mac.save(b)
        #expect(await phoneSync.syncNow().state == .synced)
        #expect(await macSync.syncNow().state == .synced)
        #expect(mac.note(note.id)?.body == "Packing\nsocks")
        #expect(mac.notes().contains { $0.title.hasSuffix("(conflict copy)") && $0.body == "Packing\ncharger" })
        #expect(!mac.store.syncIssues().isEmpty)

        // completing a repeating task moves it on both devices and records history once
        mac.setCompleted(task.id, true)
        #expect(await macSync.syncNow().state == .synced)
        #expect(await phoneSync.syncNow().state == .synced)
        #expect(phone.task(task.id)?.dueDate == CalendarDate("2027-12-01"))
        #expect(phone.store.completions(taskId: task.id).count == 1)

        // deletes travel
        phone.deleteEvent(event.id)
        #expect(await phoneSync.syncNow().state == .synced)
        #expect(await macSync.syncNow().state == .synced)
        #expect(mac.event(event.id) == nil)

        // sign-out ends the session on the server
        await macApi.signOut()
        #expect(!macApi.signedIn)
    }

    /// Shared lists (AL1-SPEC-0010 §3) between two disposable accounts: invite, preview, join, tick, comment, offline
    /// copy with a queued tick, an edit conflict, roles, mute, email preferences, leave and delete.
    @Test func sharedListsBetweenTwoAccounts() async throws {
        func signIn(_ email: String) async throws -> (APIClient, SharedListsRepository) {
            let api = APIClient(baseURLs: [base], secrets: MemorySecrets(), platform: "macos")
            let challenge = try await api.startSignIn(email: email)
            try await api.verify(email: email, code: try code(for: email), challengeId: challenge.id, deviceName: "Integration shared")
            let store = try Store(directory: nil)
            store.postsChanges = false
            return (api, SharedListsRepository(api: api, store: store, account: api.session!.userId))
        }
        let suffix = UUID().uuidString.prefix(8).lowercased()
        let ownerEmail = "apple-sl-owner-\(suffix)@example.com", guestEmail = "apple-sl-guest-\(suffix)@example.com"
        let (_, owner) = try await signIn(ownerEmail)
        let (guestApi, guest) = try await signIn(guestEmail)

        let list = try await owner.create(name: "Groceries \(suffix)", mode: .collaborative)
        #expect(list.role == .owner)
        try await owner.invite(list.id, email: guestEmail, role: .participant)
        let invites = try #require(try await owner.refresh(list.id)).invites
        #expect(invites.map(\.email) == [guestEmail])

        let codes = try JSONValue.parse(Data(contentsOf: dir.appendingPathComponent("codes.json"))).object!
        let token = try #require(codes.object(guestEmail)?.string("list_invite"))
        #expect(SharedListRules.inviteToken(from: URL(string: "heygenda://shared/join#\(token)")!) == token)
        // Another account cannot use it.
        await #expect(throws: APIError.self) { try await owner.preview(token: token) }
        let preview = try await guest.preview(token: token)
        #expect(preview.mode == .collaborative && preview.role == .participant)
        let joined = try await guest.accept(token: token)
        #expect(joined.id == list.id && joined.role == .participant)
        await #expect(throws: APIError.self) { _ = try await guest.accept(token: token) } // single use

        await owner.addTask(to: list, title: "Milk")
        let ownerCopy = try #require(try await owner.refresh(list.id))
        let milk = try #require(ownerCopy.tasks.first { $0.title == "Milk" })
        #expect(await owner.pendingCount() == 0)

        // The participant ticks and comments; viewers' rules are the server's.
        await guest.setState(list.id, taskId: milk.id, state: .completed)
        await guest.addComment(list.id, taskId: milk.id, text: "Got it")
        #expect(await guest.pendingCount() == 0)
        #expect(await guest.notices().isEmpty)
        let seen = try #require(try await owner.refresh(list.id))
        #expect(seen.tasks.first { $0.id == milk.id }?.state == .completed)
        #expect(seen.progress?.completed == 1)
        let thread = try await owner.refreshThread(list.id, taskId: milk.id, thread: nil)
        #expect(thread.map(\.body) == ["Got it"])

        // A participant cannot write instructions: refused, said plainly.
        let guestCopy = try #require(try await guest.refresh(list.id))
        do {
            try await guest.updateTask(list.id, task: guestCopy.tasks[0], content: ["title": "Oat milk"], assignee: nil)
            Issue.record("a participant edited instructions")
        } catch { #expect(SharedListRules.message(for: error) == "Your role in this list does not allow this.") }

        // An edit against an old version conflicts and overwrites nothing.
        try await owner.updateTask(list.id, task: milk, content: ["title": "Whole milk"], assignee: nil)
        await #expect(throws: APIError.self) { try await owner.updateTask(list.id, task: milk, content: ["title": "Oat milk"], assignee: nil) }
        #expect(await owner.cached(list.id)?.tasks.first { $0.id == milk.id }?.title == "Whole milk")

        // Offline on the guest: the copy opens and a tick waits, then replays.
        guestApi.baseURLs = [URL(string: "http://127.0.0.1:9")!]
        await guest.setState(list.id, taskId: milk.id, state: .notStarted)
        #expect(await guest.pendingCount() == 1)
        #expect(try await guest.refresh(list.id)?.tasks.first?.state == .notStarted)
        guestApi.baseURLs = [base]
        await guest.replayQueue()
        #expect(await guest.pendingCount() == 0)

        // Mute, email preferences, roles.
        try await guest.setMuted(list.id, true)
        #expect(try await guest.refreshLists().first { $0.id == list.id }?.muted == true)
        var prefs = try await guest.notificationPrefs()
        prefs.digest = .weekly
        prefs.timeZone = "Europe/Madrid"
        #expect(try await guest.saveNotificationPrefs(prefs).digest == .weekly)
        let guestId = guestApi.session!.userId
        try await owner.api.setSharedMember(list.id, userId: guestId, role: .viewer)
        #expect(try await guest.refresh(list.id)?.list.role == .viewer)

        // The owner cannot leave before a transfer; the guest leaves; then the owner deletes the list.
        do { try await owner.leave(list.id, myUserId: owner.account); Issue.record("the owner left") }
        catch { #expect((error as? APIError)?.code == "OWNERSHIP_TRANSFER_REQUIRED") }
        try await guest.leave(list.id, myUserId: guestId)
        #expect(try await guest.refreshLists().contains { $0.id == list.id } == false)
        try await owner.delete(list.id)
        #expect(try await owner.refreshLists().contains { $0.id == list.id } == false)
    }
}
