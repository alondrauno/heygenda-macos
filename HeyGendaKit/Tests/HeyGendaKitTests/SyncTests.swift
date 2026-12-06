import CryptoKit
import Foundation
import Testing
@testable import HeyGendaKit

/// A small in-memory cloud with the /v1/sync semantics of the backend (versions, base_version conflicts, tombstones,
/// change feed with cursors, idempotent receipts). Used to test the client rules of ADR 0005 without a network.
final class FakeCloud: HTTPTransport, @unchecked Sendable {
    struct Rec { var obj: JSONObject; var version: Int64; var deleted: Bool }
    var records: [String: Rec] = [:] // "kind/id"
    var log: [(seq: Int, kind: String, id: String)] = []
    var receipts: [String: JSONObject] = [:]
    var completions: [JSONObject] = []
    var floor = 0
    var offline = false
    var tenantGone = false
    var pushes: [[JSONObject]] = []
    let lock = NSLock()

    func key(_ k: String, _ id: String) -> String { k + "/" + id }

    func envelope(_ kind: String, _ r: Rec) -> JSONObject {
        ["id": r.obj["id"]!, "version": .int(r.version), "schema_version": 1, "updated_at": "2026-11-21T10:00:00Z", kind: .object(r.obj)]
    }

    /// A change made by "another device".
    func remoteWrite(_ kind: String, _ obj: JSONObject) {
        let k = key(kind, obj.string("id")!)
        let v = (records[k]?.version ?? 0) + 1
        records[k] = Rec(obj: obj, version: v, deleted: false)
        log.append((log.count + 1, kind, obj.string("id")!))
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try lock.withLock { try handle(request) }
    }

    private func reply(_ req: URLRequest, _ status: Int, _ body: JSONObject) -> (Data, HTTPURLResponse) {
        (JSONValue.object(body).data(), HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    private func handle(_ req: URLRequest) throws -> (Data, HTTPURLResponse) {
        if offline { throw URLError(.notConnectedToInternet) }
        let comps = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)!
        let q = Dictionary(uniqueKeysWithValues: (comps.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        if tenantGone, req.value(forHTTPHeaderField: "X-Tenant-ID") != nil {
            return reply(req, 404, ["error": ["code": "TENANT_NOT_FOUND", "message": "Not found", "request_id": "r"]])
        }
        switch (req.httpMethod!, comps.path) {
        case ("POST", "/v1/auth/refresh"):
            return reply(req, 200, ["access_token": "at", "access_token_expires_at": "2099-01-01T00:00:00Z", "refresh_token": "a1r_new", "token_type": "Bearer"])
        case ("GET", "/v1/sync/bootstrap"):
            var items: [JSONValue] = []
            for (k, r) in records.sorted(by: { $0.key < $1.key }) where !r.deleted {
                let kind = String(k.split(separator: "/")[0])
                items.append(["resource_type": .string(kind), "action": "upsert", "resource_id": r.obj["id"]!, "record": .object(envelope(kind, r))])
            }
            for c in completions { items.append(["resource_type": "completion", "action": "upsert", "resource_id": c["id"]!, "record": .object(c)]) }
            return reply(req, 200, ["items": .array(items), "cursor": .string("c\(log.count)")])
        case ("GET", "/v1/sync/changes"):
            let at = Int(q["cursor"]!.dropFirst()) ?? 0
            if at < floor { return reply(req, 410, ["error": ["code": "CURSOR_EXPIRED", "message": "expired", "request_id": "r"]]) }
            var changes: [JSONValue] = []
            for e in log where e.seq > at {
                let r = records[key(e.kind, e.id)]!
                changes.append(r.deleted
                    ? ["resource_type": .string(e.kind), "action": "delete", "resource_id": .string(e.id), "version": .int(r.version), "sequence": .int(Int64(e.seq))]
                    : ["resource_type": .string(e.kind), "action": "upsert", "resource_id": .string(e.id), "record": .object(envelope(e.kind, r)), "sequence": .int(Int64(e.seq))])
            }
            return reply(req, 200, ["changes": .array(changes), "cursor": .string("c\(log.count)"), "has_more": false])
        case ("POST", "/v1/sync/push"):
            let body = try JSONValue.parse(req.httpBody!).object!
            let mutations = body.array("mutations")!.compactMap(\.object)
            pushes.append(mutations)
            return reply(req, 200, ["results": .array(mutations.map { .object(apply($0)) })])
        default:
            if req.httpMethod == "PUT" { return reply(req, 201, [:]) }
            return reply(req, 404, ["error": ["code": "NOT_FOUND", "message": "nope", "request_id": "r"]])
        }
    }

    private func apply(_ m: JSONObject) -> JSONObject {
        let mid = m.string("mutation_id")!
        if var r = receipts[mid] { r["replayed"] = true; return r }
        let kind = m.string("resource_type")!, id = m.string("resource_id")!, k = key(kind, id)
        var result: JSONObject = ["mutation_id": .string(mid)]
        let existing = records[k]
        switch m.string("action")! {
        case "create":
            if existing != nil {
                result["status"] = "conflict"; result["code"] = "ALREADY_EXISTS"
                result["current"] = .object(envelope(kind, existing!))
                return result
            }
            remoteWrite(kind, m.object("resource")!)
        case "patch":
            guard let existing, !existing.deleted else {
                result["status"] = "conflict"; result["code"] = "NOT_FOUND"; result["current_deleted"] = true; return result
            }
            if existing.version != m.int("base_version") {
                result["status"] = "conflict"; result["code"] = "VERSION_CONFLICT"; result["current"] = .object(envelope(kind, existing)); return result
            }
            var obj = existing.obj
            for (key, value) in m.object("changes")! { if value.isNull { obj.removeValue(forKey: key) } else { obj[key] = value } }
            remoteWrite(kind, obj)
            if let c = m.object("append_completion") { completions.append(c) }
        default:
            guard let existing, !existing.deleted else { result["status"] = "conflict"; result["code"] = "NOT_FOUND"; result["current_deleted"] = true; return result }
            if existing.version != m.int("base_version") {
                result["status"] = "conflict"; result["code"] = "VERSION_CONFLICT"; result["current"] = .object(envelope(kind, existing)); return result
            }
            records[k] = Rec(obj: existing.obj, version: existing.version + 1, deleted: true)
            log.append((log.count + 1, kind, id))
            result["status"] = "applied"; receipts[mid] = result
            return result
        }
        result["status"] = "applied"
        result["record"] = .object(envelope(kind, records[k]!))
        receipts[mid] = result
        return result
    }
}

/// The fake cloud plus the note-picture endpoint, recording every picture request (T20).
final class PictureCloud: HTTPTransport, @unchecked Sendable {
    let base: FakeCloud
    var pictures: [String: Data] = [:]
    private(set) var requested: [String] = []
    let lock = NSLock()
    init(_ base: FakeCloud) { self.base = base }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let path = request.url!.path
        guard request.httpMethod == "GET", path.hasPrefix("/v1/note-assets/") else { return try await base.send(request) }
        let sha = String(path.dropFirst("/v1/note-assets/".count))
        let data: Data? = lock.withLock { requested.append(sha); return pictures[sha] }
        return (data ?? Data(), HTTPURLResponse(url: request.url!, statusCode: data == nil ? 404 : 200, httpVersion: nil, headerFields: nil)!)
    }
}

func signedInDevice(_ cloud: FakeCloud) throws -> (Workspace, SyncEngine, APIClient) {
    let ws = try memoryWorkspace()
    let secrets = MemorySecrets()
    let api = APIClient(baseURLs: [URL(string: "http://127.0.0.1:9")!], secrets: secrets, transport: cloud, platform: "macos")
    secrets.set("a1r_test", for: "refresh_token")
    api.session = SessionInfo(userId: "u1", email: "test@example.invalid", tenantId: nil, tenantName: nil, syncEnabled: false, deviceId: nil)
    return (ws, SyncEngine(workspace: ws, api: api), api)
}

@Suite("Cloud Sync (ADR 0005 client rules)", .serialized)
struct SyncTests {
    @Test func enableMergesAndPushesLocalItems() async throws {
        let cloud = FakeCloud()
        cloud.remoteWrite("list", TaskList(id: "cloud-default", name: "Tasks", position: 0, isDefault: true).json)
        let (ws, sync, _) = try signedInDevice(cloud)
        let localDefault = ws.ensureDefaultList()
        let t = try ws.addTask(title: "Offline task")
        let preview = await sync.preview()
        #expect(preview.localTasks == 1)
        let status = await sync.enable(tenantId: "space-1")
        #expect(status.state == .synced)
        // the never-synced local default list hands its tasks to the cloud default list
        #expect(ws.task(t.id)?.listId == "cloud-default")
        #expect(ws.list(localDefault.id) == nil)
        #expect(cloud.records["task/\(t.id)"]?.obj.string("listId") == "cloud-default")
        #expect(ws.store.outbox().isEmpty)
    }

    @Test func editsBecomeOnePatchWithRemovedFieldsAsNull() async throws {
        let cloud = FakeCloud()
        let (ws, sync, _) = try signedInDevice(cloud)
        await sync.enable(tenantId: "s")
        var t = try ws.addTask(title: "Plan trip", due: CalendarDate("2026-12-01"))
        await sync.syncNow()
        t = ws.task(t.id)!
        t.title = "Plan the trip"
        t.dueDate = nil
        ws.save(t)
        ws.toggleImportant(t.id)
        #expect(ws.store.outbox().count == 1) // coalesced
        await sync.syncNow()
        let patch = cloud.pushes.last!.first!
        #expect(patch.string("action") == "patch")
        let changes = patch.object("changes")!
        #expect(changes["dueDate"] == .null)
        #expect(changes["title"] == "Plan the trip")
        #expect(changes["important"] == true)
        #expect(cloud.records["task/\(t.id)"]?.obj["dueDate"] == nil)
    }

    @Test func createThenDeleteOfflineSendsNothing() async throws {
        let cloud = FakeCloud()
        let (ws, sync, _) = try signedInDevice(cloud)
        ws.ensureDefaultList()
        await sync.enable(tenantId: "s")
        let t = try ws.addTask(title: "Never mind")
        ws.deleteTask(t.id)
        cloud.pushes.removeAll()
        await sync.syncNow()
        #expect(cloud.pushes.isEmpty)
        #expect(ws.store.outbox().isEmpty)
        #expect(cloud.records["task/\(t.id)"] == nil)
    }

    @Test func conflictKeepsBothVersionsAndReportsAnIssue() async throws {
        let cloud = FakeCloud()
        let (ws, sync, _) = try signedInDevice(cloud)
        await sync.enable(tenantId: "s")
        let n = ws.addNote(title: "Packing", body: "socks")
        await sync.syncNow()
        // another device edits the note
        var remote = cloud.records["note/\(n.id)"]!.obj
        remote["body"] = "socks\nboots"
        cloud.remoteWrite("note", remote)
        // and this device edits it too, offline
        var mine = ws.note(n.id)!
        mine.body = "socks\ncharger"
        ws.save(mine)
        let status = await sync.syncNow()
        #expect(status.state == .synced)
        #expect(ws.note(n.id)?.body == "socks\nboots") // the cloud copy keeps the id
        let copy = try #require(ws.notes().first { $0.title.hasSuffix("(conflict copy)") })
        #expect(copy.body == "socks\ncharger")
        #expect(cloud.records["note/\(copy.id)"] != nil) // the copy was sent in the same run
        let issue = try #require(ws.store.syncIssues().first)
        #expect(issue.copyId == copy.id)
    }

    @Test func pullNeverOverwritesUnsentEdits() async throws {
        let cloud = FakeCloud()
        let (ws, sync, _) = try signedInDevice(cloud)
        await sync.enable(tenantId: "s")
        let t = try ws.addTask(title: "Mine")
        await sync.syncNow()
        cloud.offline = true
        var edit = ws.task(t.id)!
        edit.title = "Mine, edited offline"
        ws.save(edit)
        let offline = await sync.syncNow()
        #expect(offline.state == .offline)
        #expect(ws.store.outbox().count == 1) // the outbox is kept unchanged
        cloud.offline = false
        var remote = cloud.records["task/\(t.id)"]!.obj
        remote["notes"] = "from the web"
        cloud.remoteWrite("task", remote)
        await sync.syncNow()
        // the local edit was pushed and conflicted; the cloud copy is shown and the edit kept as a copy
        #expect(ws.task(t.id)?.notes == "from the web")
        #expect(ws.tasks().contains { $0.title == "Mine, edited offline (conflict copy)" })
    }

    @Test func remoteChangesAndDeletesArrive() async throws {
        let cloud = FakeCloud()
        let (ws, sync, _) = try signedInDevice(cloud)
        await sync.enable(tenantId: "s")
        let e = CalendarEvent.allDay(title: "Holiday", start: CalendarDate("2026-12-24")!, end: CalendarDate("2026-12-26")!)
        cloud.remoteWrite("event", e.json)
        await sync.syncNow()
        #expect(ws.event(e.id)?.title == "Holiday")
        let k = "event/\(e.id)"
        cloud.records[k]!.deleted = true
        cloud.records[k]!.version += 1
        cloud.log.append((cloud.log.count + 1, "event", e.id))
        await sync.syncNow()
        #expect(ws.event(e.id) == nil)
    }

    /// Todo-first desktop T20: while Notes is off on this device, notes keep arriving with the tasks (one change feed,
    /// nothing lost) but no picture of a note is requested, also on later syncs; once Notes is on, the waiting pictures
    /// are downloaded.
    @Test func notePicturesAreNotDownloadedWhileNotesIsOff() async throws {
        let base = FakeCloud()
        let cloud = PictureCloud(base)
        let ws = try memoryWorkspace()
        let secrets = MemorySecrets()
        let api = APIClient(baseURLs: [URL(string: "http://127.0.0.1:9")!], secrets: secrets, transport: cloud, platform: "macos")
        secrets.set("a1r_test", for: "refresh_token")
        api.session = SessionInfo(userId: "u1", email: "test@example.invalid", tenantId: nil, tenantName: nil, syncEnabled: false, deviceId: nil)
        let sync = SyncEngine(workspace: ws, api: api)
        await sync.setNotesActive(false)
        let picture = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + Array(repeating: UInt8(7), count: 64))
        let sha = SHA256.hash(data: picture).map { String(format: "%02x", $0) }.joined()
        cloud.pictures[sha] = picture
        var note = Note(title: "From the phone", body: "Hi")
        note.assets = [sha]
        base.remoteWrite("note", note.json)

        await sync.enable(tenantId: "s")
        await sync.syncNow()
        #expect(ws.note(note.id)?.title == "From the phone")
        #expect(cloud.requested.isEmpty, "no picture request while Notes is off")

        await sync.setNotesActive(true)
        await sync.syncNow()
        #expect(cloud.requested == [sha])
    }

    @Test func expiredCursorBootstrapsAgainWithoutLosingTheOutbox() async throws {
        let cloud = FakeCloud()
        let (ws, sync, _) = try signedInDevice(cloud)
        await sync.enable(tenantId: "s")
        cloud.remoteWrite("list", TaskList(id: "remote-list", name: "Errands", position: 3).json)
        cloud.floor = 1000 // every cursor is now expired
        let t = try ws.addTask(title: "Queued")
        let status = await sync.syncNow()
        #expect(status.state == .synced)
        #expect(ws.list("remote-list")?.name == "Errands")
        #expect(cloud.records["task/\(t.id)"] != nil)
    }

    @Test func lostAccessStopsSyncAndKeepsData() async throws {
        let cloud = FakeCloud()
        let (ws, sync, api) = try signedInDevice(cloud)
        await sync.enable(tenantId: "s")
        let t = try ws.addTask(title: "Keep me")
        cloud.tenantGone = true
        let status = await sync.syncNow()
        #expect(status.state == .errorPermanent)
        #expect(api.session?.syncEnabled == false)
        #expect(ws.task(t.id) != nil)
    }

    @Test func completionHistoryTravelsWithTheTaskChange() async throws {
        let cloud = FakeCloud()
        let (ws, sync, _) = try signedInDevice(cloud)
        await sync.enable(tenantId: "s")
        var t = try ws.addTask(title: "Water plants", due: CalendarDate("2026-11-21"))
        t.recurrence = RecurrenceRule(frequency: .daily, anchor: CalendarDate("2026-11-21"))
        ws.save(t)
        await sync.syncNow()
        ws.setCompleted(t.id, true)
        await sync.syncNow()
        #expect(cloud.completions.count == 1)
        #expect(cloud.records["task/\(t.id)"]?.obj.string("dueDate") == "2026-11-22")
        #expect(ws.store.outbox().isEmpty)
    }

    @Test func duplicateTagsMadeOfflineMerge() async throws {
        let cloud = FakeCloud()
        let (ws, sync, _) = try signedInDevice(cloud)
        await sync.enable(tenantId: "s")
        cloud.remoteWrite("tag", Tag(id: "cloud-tag", name: "Travel").json)
        let local = try ws.createTag(name: "travel")
        let t = try ws.addTask(title: "Visa")
        try ws.assign(tagId: local.id, objectType: "task", ref: t.id)
        try await sync.pull("s") // the cloud's tag arrives before this device pushes its own
        try await sync.mergeDuplicateTags()
        #expect(ws.tags().map(\.id) == ["cloud-tag"])
        #expect(ws.tags(on: "task", t.id).map(\.id) == ["cloud-tag"])
    }
}

@Suite("Account isolation")
struct PartitionTests {
    @Test func accountsNeverShareALocalDatabase() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("a1-partitions-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let p = Partitions(root: root)
        #expect(p.active.name == "local")
        // first sign-in: the local data joins that account
        #expect(p.select(forUser: "alice").name == "local")
        let aliceStore = try Store(directory: p.directory(p.active.name))
        aliceStore.postsChanges = false
        _ = try Workspace(store: aliceStore).addTask(title: "Alice's task")
        // Alice signs out keeping her data; Bob signs in and gets an empty database
        p.signedOut(removeData: false)
        let bob = p.select(forUser: "bob")
        #expect(bob.name != "local")
        let bobStore = try Store(directory: p.directory(bob.name))
        bobStore.postsChanges = false
        #expect(Workspace(store: bobStore).tasks().isEmpty)
        // Alice comes back to her own data
        p.signedOut(removeData: true) // Bob removes his copy
        #expect(!FileManager.default.fileExists(atPath: p.directory(bob.name).path))
        #expect(p.select(forUser: "alice").name == "local")
    }

    /// Installs from before the Hey Genda rename keep their data: the store reopens the same file (D-021).
    @Test func theStoreReopensTheDatabaseOfExistingInstalls() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("a1-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = try Store(directory: dir)
        first.postsChanges = false
        _ = try Workspace(store: first).addTask(title: "Kept across the rename")
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("alondra1.sqlite").path))
        let again = try Store(directory: dir)
        again.postsChanges = false
        #expect(Workspace(store: again).tasks().map(\.title) == ["Kept across the rename"])
    }
}

@Suite("API client")
struct APIClientTests {
    final class Script: HTTPTransport, @unchecked Sendable {
        var calls: [String] = []
        var responses: [(String, Int, JSONObject)]
        init(_ r: [(String, Int, JSONObject)]) { responses = r }
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            calls.append((request.url!.host ?? "") + " " + request.url!.path)
            let next = responses.removeFirst()
            if next.1 == 0 { throw URLError(.timedOut) }
            return (JSONValue.object(next.2).data(), HTTPURLResponse(url: request.url!, statusCode: next.1, httpVersion: nil, headerFields: nil)!)
        }
    }

    @Test func failsOverOnGatewayErrorsButNotOnClientErrors() async throws {
        let script = Script([("", 503, [:]), ("", 200, ["ok": true]), ("", 429, ["error": ["code": "RATE_LIMITED", "message": "slow", "request_id": "x"]])])
        let api = APIClient(baseURLs: [URL(string: "https://eu1-api.alondra1.dev")!, URL(string: "https://api.alondra1.dev")!], secrets: MemorySecrets(), transport: script, platform: "ios")
        let r = try await api.call("GET", "/v1/billing/plans", auth: false)
        #expect(r.bool("ok") == true)
        #expect(script.calls == ["eu1-api.alondra1.dev /v1/billing/plans", "api.alondra1.dev /v1/billing/plans"])
        await #expect(throws: APIError.self) { try await api.call("GET", "/v1/billing/plans", auth: false) }
        #expect(script.calls.count == 3) // 429 is never retried elsewhere
    }

    @Test func signInStoresTheRefreshTokenOnlyInTheSecretStore() async throws {
        let script = Script([
            ("", 202, ["challenge_id": "c-1", "expires_in_seconds": 600, "resend_after_seconds": 60]),
            ("", 200, ["token_type": "Bearer", "access_token": "at", "access_token_expires_at": "2099-01-01T00:00:00Z", "refresh_token": "a1r_x",
                       "refresh_token_expires_at": "2099-01-01T00:00:00Z", "session": ["id": "s", "device_id": "d"], "user": ["id": "u-9", "email": "p@example.invalid"]]),
            ("", 401, ["error": ["code": "UNAUTHENTICATED", "message": "expired", "request_id": "x"]]),
            ("", 200, ["access_token": "at2", "access_token_expires_at": "2099-01-01T00:00:00Z", "refresh_token": "a1r_y"]),
            ("", 200, ["tenants": []]),
        ])
        let secrets = MemorySecrets()
        let api = APIClient(baseURLs: [URL(string: "http://127.0.0.1:8080")!], secrets: secrets, transport: script, platform: "ios")
        let challenge = try await api.startSignIn(email: "p@example.invalid")
        try await api.verify(email: "p@example.invalid", code: "123456", challengeId: challenge.id, deviceName: "Test iPhone")
        #expect(secrets.get("refresh_token") == "a1r_x")
        #expect(api.session?.userId == "u-9")
        // an expired access token is refreshed once and the request retried
        _ = try await api.spaces()
        #expect(secrets.get("refresh_token") == "a1r_y")
        api.forgetSession()
        #expect(secrets.get("refresh_token") == nil && api.session == nil)
    }
}
