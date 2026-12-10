import Foundation
import Testing
import HeyGendaKit
@testable import HeyGendaUI

/// Guest data, then an account (AL1-SPEC-0011 §9.3, MIG-01…14) on the Apple app model: the real sign-in
/// (`AppModel.verify` → `Partitions.select`), merge preview and `enableSync` → `SyncEngine.enable`, sign-out and account
/// switch, against `AccountsCloud` (several accounts and spaces, membership checks). Each test inspects the persisted
/// data and reopens the app model on the same folder where it matters.
///
/// MIG-14 does not apply: the Apple clients have no external mail or calendar provider connections (Mail and provider
/// calendars are Blocked, FEATURE-MAP), and Apple Contacts are read through the system permission, never stored here.
@MainActor
@Suite("Guest data and an account (AL1-SPEC-0011 MIG)", .serialized)
struct GuestMigrationTests {
    struct Device {
        let root: URL, prefs: UserDefaults, secrets: MemorySecrets
        var model: AppModel
    }

    static func device(_ cloud: AccountsCloud) -> Device {
        let root = AppModelHarness.folder(), prefs = AppModelHarness.prefs(), secrets = MemorySecrets()
        return Device(root: root, prefs: prefs, secrets: secrets, model: AppModelHarness.model(root: root, prefs: prefs, secrets: secrets, cloud: cloud))
    }

    /// The app closed and opened again on the same folder, preferences and Keychain.
    static func reopen(_ d: Device, _ cloud: AccountsCloud) -> AppModel {
        d.model.close() // the closed app no longer runs
        return AppModelHarness.model(root: d.root, prefs: d.prefs, secrets: d.secrets, cloud: cloud)
    }

    static func signIn(_ m: AppModel, _ email: String, code: String = "123456") async throws {
        let challenge = try await m.startSignIn(email: email)
        try await m.verify(email: email, code: code, challenge: challenge)
    }

    /// Ids of every live object per kind, as persisted.
    static func inventory(_ m: AppModel) -> [Kind: Set<String>] {
        var out: [Kind: Set<String>] = [:]
        let ws = m.workspace
        out[.task] = Set(ws.tasks().map(\.id)); out[.list] = Set(ws.lists().map(\.id)); out[.group] = Set(ws.groups().map(\.id))
        out[.note] = Set(ws.notes().map(\.id)); out[.noteFolder] = Set(ws.folders().map(\.id)); out[.event] = Set(ws.events().map(\.id))
        out[.tag] = Set(ws.tags().map(\.id)); out[.tagLink] = Set(ws.links().map(\.id))
        return out
    }

    struct Fixture { let list: String, group: String, task: String, repeating: String, note: String, event: String, tag: String, fileSha: String }

    /// Guest data in every module the Apple clients store: a group with a list, a task with steps, My Day, a reminder,
    /// a tag and a file; a repeating task completed once (history); a rich note in a folder linked to the task; an event.
    static func guestData(_ m: AppModel) throws -> Fixture {
        let ws = m.workspace
        let group = try ws.addGroup(name: "Home")
        let list = try ws.addList(name: "Errands", groupId: group.id)
        var task = try ws.addTask(title: "Renew passport", listId: list.id, myDay: true, due: CalendarDate("2026-12-20"))
        task.subtasks = [Subtask(title: "Photos"), Subtask(title: "Form")]
        task.reminders = [TaskReminder(at: LocalDateTime("2026-12-19T09:00:00")!)]
        ws.save(task)
        var repeating = try ws.addTask(title: "Water plants", due: CalendarDate("2026-12-09"))
        repeating.recurrence = RecurrenceRule(frequency: .daily, anchor: CalendarDate("2026-12-09"))
        ws.save(repeating)
        ws.setCompleted(repeating.id, true)
        let file = Data("guest attachment bytes".utf8)
        let attachment = try ws.attach(file, fileName: "outline.txt", to: task.id)
        let folder = try ws.addFolder(name: "Trips")
        let doc: JSONObject = ["type": "doc", "schemaVersion": 1, "content": [["type": "heading", "attrs": ["level": 2], "content": [["type": "text", "text": "Packing"]]]]]
        var note = ws.addNote(folderId: folder.id, title: "Trip", doc: doc, body: "Packing")
        note = ws.note(note.id)!
        ws.link(noteId: note.id, to: NoteLink(type: "task", id: task.id))
        let start = Instant.parse("2026-12-21T09:00:00Z")!
        let event = CalendarEvent.timed(title: "Flight", start: start, end: start.addingTimeInterval(7200))
        try ws.save(event)
        let tag = try ws.createTag(name: "Travel")
        try ws.assign(tagId: tag.id, objectType: "task", ref: task.id)
        m.reload()
        return Fixture(list: list.id, group: group.id, task: task.id, repeating: repeating.id, note: note.id, event: event.id, tag: tag.id, fileSha: attachment.sha256!)
    }

    static func hasNoConflictCopies(_ m: AppModel) -> Bool {
        !m.workspace.tasks().contains { $0.title.hasSuffix("(conflict copy)") } && !m.workspace.notes().contains { $0.title.hasSuffix("(conflict copy)") }
    }

    // MARK: - MIG-01, MIG-04, MIG-11

    /// MIG-01 (new account), MIG-04 (explicit merge, a second device confirms), MIG-11 (no analytics anywhere).
    @Test func mig01_04_11_guestDataJoinsANewAccountAndReachesASecondDevice() async throws {
        let cloud = AccountsCloud()
        let (_, personal) = cloud.account("maya@example.invalid")
        let d = Self.device(cloud)
        let m = d.model
        let f = try Self.guestData(m)
        let before = Self.inventory(m)

        try await Self.signIn(m, "maya@example.invalid")
        #expect(Self.inventory(m) == before, "signing in replaces nothing")
        #expect(m.workspace.blobData(.taskFile, f.fileSha) == Data("guest attachment bytes".utf8))
        #expect(cloud.calls { _, _, c in c.contains("/v1/sync/") } == 0, "nothing uploaded before the merge is chosen")
        let preview = await m.mergePreview()
        #expect(preview.localTasks == 2 && preview.localNotes == 1 && preview.localEvents == 1)

        await m.enableSync()
        #expect(m.syncStatus.state == .synced, "\(m.syncStatus.message ?? "")")
        #expect(Self.inventory(m) == before)
        for (kind, ids) in before { for id in ids { #expect(cloud.space(personal).records[kind.rawValue + "/" + id] != nil, "\(kind) \(id) in the cloud") } }
        #expect(cloud.space(personal).files[f.fileSha] == Data("guest attachment bytes".utf8))
        #expect(Set(cloud.creates(in: personal)).count == cloud.creates(in: personal).count, "each object created once")

        // Reopened: the same data.
        let reopened = Self.reopen(d, cloud)
        #expect(Self.inventory(reopened) == before)

        // A second device of the account.
        let phone = Self.device(cloud).model
        try await Self.signIn(phone, "maya@example.invalid")
        await phone.enableSync()
        #expect(phone.syncStatus.state == .synced)
        let task = try #require(phone.workspace.task(f.task))
        #expect(task.subtasks.map(\.title) == ["Photos", "Form"] && task.listId == f.list && task.reminders.count == 1)
        #expect(phone.workspace.list(f.list)?.groupId == f.group)
        #expect(phone.workspace.task(f.repeating)?.dueDate == CalendarDate("2026-12-10"))
        #expect(phone.workspace.store.completions(taskId: f.repeating).count == 1)
        #expect(phone.workspace.note(f.note)?.links.contains { $0.id == f.task } == true)
        #expect(phone.workspace.event(f.event)?.title == "Flight")
        #expect(phone.workspace.tags(on: "task", f.task).map(\.id) == [f.tag])
        #expect(await phone.sync.downloadTaskFile(sha: f.fileSha))
        #expect(phone.workspace.blobData(.taskFile, f.fileSha) == Data("guest attachment bytes".utf8))
        #expect(Self.hasNoConflictCopies(phone) && Self.hasNoConflictCopies(m))

        // MIG-11: the Apple clients have no telemetry; the migration asked nothing of an analytics service.
        #expect(cloud.calls { _, _, c in c.contains("telemetry") || c.contains("analytics") } == 0)
    }

    // MARK: - MIG-02

    @Test func mig02_guestDataAndAnExistingAccountsCloudDataAreBothKept() async throws {
        let cloud = AccountsCloud()
        let (_, personal) = cloud.account("sam@example.invalid")
        // The account already has data from another device.
        let other = Self.device(cloud).model
        try await Self.signIn(other, "sam@example.invalid")
        await other.enableSync()
        let cloudTask = try other.workspace.addTask(title: "From the other device")
        await other.syncNow()
        let cloudDefault = try #require(other.workspace.lists().first { $0.isDefault })

        let d = Self.device(cloud)
        let guestTask = try d.model.workspace.addTask(title: "Guest task")
        try await Self.signIn(d.model, "sam@example.invalid")
        await d.model.enableSync()
        #expect(d.model.syncStatus.state == .synced)
        #expect(d.model.workspace.task(cloudTask.id)?.title == "From the other device")
        #expect(d.model.workspace.task(guestTask.id)?.title == "Guest task")
        #expect(d.model.workspace.task(guestTask.id)?.listId == cloudDefault.id, "the guest default list merges into the account's")
        #expect(d.model.workspace.lists().filter(\.isDefault).count == 1)
        await other.syncNow()
        #expect(other.workspace.task(guestTask.id)?.title == "Guest task")
        #expect(cloud.live(personal, "task").count == 2)
        #expect(Self.hasNoConflictCopies(d.model) && Self.hasNoConflictCopies(other))
    }

    // MARK: - MIG-03

    @Test func mig03_localOnlyAfterRegistrationAndAFreePlanUploadNothing() async throws {
        let cloud = AccountsCloud()
        let (_, personal) = cloud.account("lea@example.invalid")
        cloud.space(personal).paid = false
        let d = Self.device(cloud)
        let f = try Self.guestData(d.model)
        let before = Self.inventory(d.model)
        try await Self.signIn(d.model, "lea@example.invalid")
        // Local only: nothing sent.
        #expect(cloud.calls { _, _, c in c.contains("/v1/sync/") || c.hasPrefix("PUT /v1/task-files") } == 0)
        #expect(!d.model.canAddFiles, "a Free space offers no new files")
        // Cloud Sync on a Free plan: refused, everything stays.
        await d.model.enableSync()
        #expect(d.model.syncStatus.state == .planRequired)
        #expect(cloud.space(personal).records.isEmpty && cloud.space(personal).files.isEmpty)
        #expect(Self.inventory(Self.reopen(d, cloud)) == before)
        #expect(Self.reopen(d, cloud).workspace.blobData(.taskFile, f.fileSha) != nil)
    }

    // MARK: - MIG-05

    @Test func mig05_anIdCollisionWithDifferentContentKeepsBothVersions() async throws {
        let cloud = AccountsCloud()
        let (_, personal) = cloud.account("ana@example.invalid")
        let d = Self.device(cloud)
        let mine = try d.model.workspace.addTask(title: "Mine")
        // The cloud has a different object under the same id (e.g. the same export imported elsewhere and edited).
        var theirs = mine.json
        theirs["title"] = "Theirs"
        theirs["createdUtc"] = "2025-01-01T00:00:00Z"
        cloud.remoteWrite(personal, "task", theirs)
        try await Self.signIn(d.model, "ana@example.invalid")
        await d.model.enableSync()
        let titles = Set(d.model.workspace.tasks().map(\.title))
        #expect(titles.contains("Theirs") && titles.contains("Mine (conflict copy)"), "\(titles)")
        #expect(!d.model.workspace.store.syncIssues().isEmpty)
        #expect(Set(cloud.live(personal, "task").compactMap { $0.string("title") }) == ["Theirs", "Mine (conflict copy)"])
    }

    // MARK: - MIG-06, MIG-07, MIG-08

    @Test func mig06_anOutageMidMergeKeepsEverythingAndResumesOnce() async throws {
        let cloud = AccountsCloud()
        let (_, personal) = cloud.account("noa@example.invalid")
        let d = Self.device(cloud)
        let f = try Self.guestData(d.model)
        let before = Self.inventory(d.model)
        try await Self.signIn(d.model, "noa@example.invalid")

        // Network outage while the merge starts.
        cloud.offline = true
        await d.model.enableSync()
        #expect(d.model.syncStatus.state == .offline)
        #expect(Self.inventory(d.model) == before)

        // An interrupted attachment upload.
        cloud.offline = false
        cloud.filesBusy = true
        await d.model.syncNow()
        #expect(d.model.syncStatus.state == .errorRetryable)
        #expect(cloud.space(personal).records["task/\(f.task)"] == nil, "a task never goes up before its file")

        // Server rejection while sending.
        cloud.filesBusy = false
        cloud.pushFails = true
        await d.model.syncNow()
        #expect(d.model.syncStatus.state == .errorRetryable)
        #expect(!d.model.workspace.store.outbox().isEmpty, "the queue is kept")

        // The app is closed mid-way and opened again: the queue survives, the merge completes once.
        cloud.pushFails = false
        let reopened = Self.reopen(d, cloud)
        #expect(Self.inventory(reopened) == before)
        await reopened.syncNow()
        #expect(reopened.syncStatus.state == .synced, "\(reopened.syncStatus.message ?? "")")
        #expect(cloud.space(personal).files[f.fileSha] != nil)
        for (kind, ids) in before { for id in ids { #expect(cloud.space(personal).records[kind.rawValue + "/" + id] != nil) } }
        let creates = cloud.creates(in: personal)
        #expect(Set(creates).count == creates.count, "no object created twice")
        #expect(Self.hasNoConflictCopies(reopened))
    }

    /// MIG-06 (found on Apple): the server applied a batch but the answer was lost, and an item was edited before the
    /// retry. Before the fix, the retry's create met "already exists" and made a "(conflict copy)" of the user's own task.
    @Test func mig06_aLostAnswerThenAnEditMakesNoDuplicate() async throws {
        let cloud = AccountsCloud()
        let (_, personal) = cloud.account("ivo@example.invalid")
        let d = Self.device(cloud)
        let task = try d.model.workspace.addTask(title: "Draft")
        let list = try d.model.workspace.addList(name: "Ideas")
        try await Self.signIn(d.model, "ivo@example.invalid")
        cloud.dropNextPushResponse = true
        await d.model.enableSync()
        #expect(d.model.syncStatus.state == .offline)
        #expect(cloud.space(personal).records["task/\(task.id)"] != nil, "the server did apply it")
        var edited = d.model.workspace.task(task.id)!
        edited.title = "Draft, edited before the retry"
        d.model.workspace.save(edited)
        var renamed = d.model.workspace.list(list.id)!
        renamed.name = "Ideas, renamed"
        d.model.workspace.save(renamed)

        await d.model.syncNow()
        #expect(d.model.syncStatus.state == .synced)
        #expect(d.model.workspace.tasks().map(\.title) == ["Draft, edited before the retry"])
        #expect(d.model.workspace.store.syncIssues().isEmpty)
        #expect(cloud.live(personal, "task").compactMap { $0.string("title") } == ["Draft, edited before the retry"])
        #expect(cloud.space(personal).records["list/\(list.id)"]?.obj.string("name") == "Ideas, renamed", "the rename is not lost")
    }

    /// A scheduled sync and "Sync now" at the same moment (seen on the iOS Simulator after a restart): the runs do not
    /// overlap, nothing is created twice and both report the finished state.
    @Test func overlappingSyncRunsSendTheQueueOnce() async throws {
        let cloud = AccountsCloud()
        let (_, personal) = cloud.account("ari@example.invalid")
        let d = Self.device(cloud)
        let before = Self.inventory(try { _ = try Self.guestData(d.model); return d.model }())
        try await Self.signIn(d.model, "ari@example.invalid")
        cloud.offline = true
        await d.model.enableSync()
        cloud.offline = false
        let reopened = Self.reopen(d, cloud)
        async let a: Void = reopened.syncNow()
        async let b: Void = reopened.syncNow()
        async let c: Void = reopened.syncNow()
        _ = await (a, b, c)
        #expect(reopened.syncStatus.state == .synced, "\(reopened.syncStatus.message ?? "")")
        #expect(Self.inventory(reopened) == before)
        let creates = cloud.creates(in: personal)
        #expect(Set(creates).count == creates.count, "no object created twice")
        #expect(reopened.workspace.store.outbox().isEmpty)
    }

    @Test func mig07_repeatingTheMergeOrRestartingAfterSuccessCreatesNothingTwice() async throws {
        let cloud = AccountsCloud()
        let (_, personal) = cloud.account("eli@example.invalid")
        let d = Self.device(cloud)
        _ = try Self.guestData(d.model)
        try await Self.signIn(d.model, "eli@example.invalid")
        await d.model.enableSync()
        let first = cloud.creates(in: personal)
        await d.model.enableSync() // the merge requested again
        let reopened = Self.reopen(d, cloud)
        await reopened.syncNow()
        await reopened.enableSync()
        #expect(cloud.creates(in: personal) == first)
        #expect(Self.hasNoConflictCopies(reopened))
        // Signing in again on the same device (a repeated callback) finds the same partition and data.
        try await Self.signIn(reopened, "eli@example.invalid")
        await reopened.enableSync()
        #expect(cloud.creates(in: personal) == first)
        #expect(reopened.workspace.tasks().count == 2)
    }

    @Test func mig08_thePlanEndingMidMergeDeletesNothingAndKeepsTheQueue() async throws {
        let cloud = AccountsCloud()
        let (_, personal) = cloud.account("ola@example.invalid")
        let d = Self.device(cloud)
        try await Self.signIn(d.model, "ola@example.invalid")
        await d.model.enableSync()
        for i in 0..<5 { _ = try d.model.workspace.addTask(title: "After the plan check \(i)") }
        cloud.space(personal).paid = false
        await d.model.syncNow()
        #expect(d.model.syncStatus.state == .planRequired)
        #expect(d.model.syncStatus.message?.contains("stays on this device") == true)
        #expect(d.model.workspace.tasks().count == 5)
        #expect(d.model.workspace.store.outbox().count >= 5)
        cloud.space(personal).paid = true
        await d.model.syncNow()
        #expect(d.model.syncStatus.state == .synced)
        #expect(cloud.live(personal, "task").count == 5)
    }

    // MARK: - MIG-09

    @Test func mig09_anotherAccountNeverSeesOrSyncsTheFirstAccountsData() async throws {
        let cloud = AccountsCloud()
        let (userA, spaceA) = cloud.account("a@example.invalid")
        let (userB, spaceB) = cloud.account("b@example.invalid")
        let d = Self.device(cloud)
        let mine = try d.model.workspace.addTask(title: "A's task")
        try await Self.signIn(d.model, "a@example.invalid")
        await d.model.enableSync()
        #expect(cloud.space(spaceA).records["task/\(mine.id)"] != nil)

        await d.model.signOut(removeData: false)
        #expect(d.model.workspace.task(mine.id) == nil, "signed out: A's copy is not shown")
        #expect(Self.reopen(d, cloud).workspace.task(mine.id) == nil)

        try await Self.signIn(d.model, "b@example.invalid")
        #expect(d.model.workspace.task(mine.id) == nil, "B sees nothing of A")
        await d.model.enableSync()
        _ = try d.model.workspace.addTask(title: "B's task")
        await d.model.syncNow()
        #expect(cloud.space(spaceB).records["task/\(mine.id)"] == nil)
        #expect(cloud.live(spaceB, "task").compactMap { $0.string("title") } == ["B's task"])
        #expect(cloud.calls { u, t, _ in u == userB && t == spaceA } == 0, "nothing of A's space asked as B")
        #expect(cloud.calls { u, t, _ in u == userA && t == spaceB } == 0)

        // A comes back: A's data, A's space, nothing of B.
        await d.model.signOut(removeData: false)
        try await Self.signIn(d.model, "a@example.invalid")
        #expect(d.model.workspace.task(mine.id)?.title == "A's task")
        #expect(!d.model.workspace.tasks().contains { $0.title == "B's task" })
    }

    /// MIG-09 (found on Apple): the session and the partition registry are saved at different moments. An app stopped
    /// in between opened one account's data under the other's session and synced it into that account's space.
    @Test func mig09_aSessionAndPartitionOutOfStepNeverMixAccounts() async throws {
        let cloud = AccountsCloud()
        _ = cloud.account("a@example.invalid")
        let (_, spaceB) = cloud.account("b@example.invalid")
        let d = Self.device(cloud)
        let mine = try d.model.workspace.addTask(title: "A's task")
        try await Self.signIn(d.model, "a@example.invalid")
        await d.model.enableSync()

        // Stopped after the session was forgotten, before the partition was switched: opened signed out.
        d.secrets.set(nil, for: "refresh_token"); d.secrets.set(nil, for: "session")
        let signedOut = Self.reopen(d, cloud)
        #expect(signedOut.workspace.task(mine.id) == nil, "signed out, A's data is not shown")

        // Stopped after B's session was saved, before B's partition was chosen: opened as B.
        let b = Self.device(cloud)
        try await Self.signIn(b.model, "b@example.invalid")
        await b.model.enableSync()
        d.secrets.set(b.secrets.get("refresh_token"), for: "refresh_token")
        d.secrets.set(b.secrets.get("session"), for: "session")
        let asB = Self.reopen(d, cloud)
        #expect(asB.workspace.task(mine.id) == nil, "B's session never opens A's data")
        await asB.syncNow()
        #expect(cloud.space(spaceB).records["task/\(mine.id)"] == nil, "A's data never synced into B's space")
    }

    // MARK: - MIG-10

    @Test func mig10_theMergeGoesToThePersonalSpaceNeverAFamilySpaceListedFirst() async throws {
        let cloud = AccountsCloud()
        let (_, personal) = cloud.account("kim@example.invalid", familyFirst: "t-family")
        let d = Self.device(cloud)
        let t = try d.model.workspace.addTask(title: "Private")
        try await Self.signIn(d.model, "kim@example.invalid")
        #expect(d.model.session?.tenantId == personal)
        await d.model.enableSync()
        #expect(cloud.space(personal).records["task/\(t.id)"] != nil)
        #expect(cloud.space("t-family").records.isEmpty)
        #expect(cloud.calls { _, tenant, _ in tenant == "t-family" } == 0)
    }

    // MARK: - MIG-12

    @Test func mig12_aWrongCodeOrAnAbandonedSignInChangesNothing() async throws {
        let cloud = AccountsCloud()
        cloud.account("zoe@example.invalid")
        let d = Self.device(cloud)
        let f = try Self.guestData(d.model)
        let before = Self.inventory(d.model)
        let partition = d.model.partitions.active
        await #expect(throws: APIError.self) { try await Self.signIn(d.model, "zoe@example.invalid", code: "000000") }
        #expect(!d.model.api.signedIn && d.model.session == nil)
        #expect(d.model.partitions.active == partition)
        _ = try await d.model.startSignIn(email: "zoe@example.invalid") // abandoned: the code is never entered
        let reopened = Self.reopen(d, cloud)
        #expect(Self.inventory(reopened) == before && reopened.partitions.active == partition)
        #expect(reopened.workspace.blobData(.taskFile, f.fileSha) != nil)
        #expect(reopened.canAddFiles)
    }

    // MARK: - MIG-13

    @Test func mig13_aLargeGuestDatasetWithOfflineEditsMergesOnce() async throws {
        let cloud = AccountsCloud()
        let (_, personal) = cloud.account("max@example.invalid")
        let d = Self.device(cloud)
        let ids = try (0..<600).map { try d.model.workspace.addTask(title: "Guest task \($0)").id }
        try await Self.signIn(d.model, "max@example.invalid")
        cloud.offline = true
        await d.model.enableSync()
        // Edits while the association is pending.
        var edited = d.model.workspace.task(ids[7])!
        edited.title = "Edited offline"
        d.model.workspace.save(edited)
        _ = try d.model.workspace.addTask(title: "Added offline")
        cloud.offline = false
        await d.model.syncNow()
        #expect(d.model.syncStatus.state == .synced)
        let creates = cloud.creates(in: personal).filter { $0.hasPrefix("task/") }
        #expect(creates.count == 601 && Set(creates).count == 601)
        #expect(cloud.space(personal).records["task/\(ids[7])"]?.obj.string("title") == "Edited offline")
        #expect(cloud.pushes.allSatisfy { $0.mutations.count <= 100 })
        #expect(d.model.workspace.store.outbox().isEmpty)
    }
}
