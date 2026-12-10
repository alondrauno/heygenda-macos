import Foundation
import Testing
@testable import HeyGendaKit

/// A scripted shared-lists server: answers by method and path, records every request, can go offline or refuse.
final class FakeSharedServer: HTTPTransport, @unchecked Sendable {
    typealias Handler = (URLRequest, JSONObject) -> (Int, JSONObject)
    var routes: [String: Handler] = [:] // "METHOD path" (path without the query)
    var requests: [(method: String, path: String, query: String?, body: JSONObject, tenant: String?)] = []
    var offline = false
    let lock = NSLock()

    func on(_ method: String, _ path: String, _ handler: @escaping Handler) { routes[method + " " + path] = handler }
    func on(_ method: String, _ path: String, status: Int = 200, _ body: JSONObject) { on(method, path) { _, _ in (status, body) } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try lock.withLock {
            if offline { throw URLError(.notConnectedToInternet) }
            let comps = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            let body = request.httpBody.flatMap { try? JSONValue.parse($0).object } ?? [:]
            requests.append((request.httpMethod!, comps.path, comps.query, body, request.value(forHTTPHeaderField: "X-Tenant-ID")))
            if comps.path == "/v1/auth/refresh" {
                return reply(request, 200, ["access_token": "at", "access_token_expires_at": "2099-01-01T00:00:00Z", "refresh_token": "a1r_new"])
            }
            guard let h = routes[request.httpMethod! + " " + comps.path] else {
                return reply(request, 404, ["error": ["code": "NOT_FOUND", "message": "No such shared list or item.", "request_id": "r"]])
            }
            let (status, json) = h(request, body)
            return reply(request, status, json)
        }
    }

    func reply(_ req: URLRequest, _ status: Int, _ body: JSONObject) -> (Data, HTTPURLResponse) {
        (status == 204 ? Data() : JSONValue.object(body).data(), HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    func count(_ method: String, _ path: String) -> Int { lock.withLock { requests.filter { $0.method == method && $0.path == path }.count } }

    static func error(_ code: String, _ message: String = "refused") -> JSONObject { ["error": ["code": .string(code), "message": .string(message), "request_id": "r"]] }
}

@Suite("Shared lists: client, offline copy, errors and links")
struct SharedListsTests {
    static let listId = "6f0c1a52-1111-4222-8333-944455556666"
    static let me = "11111111-1111-4111-8111-111111111111"
    static let other = "22222222-2222-4222-8222-222222222222"

    static func listJSON(role: String = "owner", mode: String = "collaborative", name: String = "Groceries") -> JSONObject {
        ["id": .string(listId), "name": .string(name), "mode": .string(mode), "role": .string(role), "member_count": 2, "seq": 3, "muted": false,
         "owned": .bool(role == "owner"), "can_view_progress": .bool(role == "owner")]
    }

    static func detailJSON(role: String = "owner", mode: String = "collaborative") -> JSONObject {
        var d = listJSON(role: role, mode: mode)
        d["members"] = [["user_id": .string(me), "label": "you", "role": .string(role)],
                        ["user_id": .string(other), "label": "b***@example.invalid", "role": "participant"]]
        return d
    }

    static func task(_ id: String, _ title: String, seq: Int64, state: String = "not_started", version: Int64 = 1) -> JSONObject {
        ["id": .string(id), "version": .int(version), "seq": .int(seq), "deleted": false, "task": ["title": .string(title)], "state": .string(state), "comment_count": 0]
    }

    /// A signed-in client against the fake server, and a repository over an in-memory partition store.
    static func make(_ server: FakeSharedServer, account: String = me) throws -> (SharedListsRepository, Store, APIClient) {
        let secrets = MemorySecrets()
        secrets.set("a1r_test", for: APIClient.refreshKey)
        let api = APIClient(baseURLs: [URL(string: "http://127.0.0.1:9")!], secrets: secrets, transport: server, platform: "macos")
        api.session = SessionInfo(userId: account, email: "a@example.invalid", tenantId: nil, tenantName: nil, syncEnabled: false, deviceId: nil)
        let store = try Store(directory: nil)
        store.postsChanges = false
        return (SharedListsRepository(api: api, store: store, account: account), store, api)
    }

    static func serveList(_ s: FakeSharedServer, role: String = "owner", mode: String = "collaborative", tasks: [JSONObject]) {
        s.on("GET", "/v1/shared-lists", ["lists": [.object(listJSON(role: role, mode: mode))]])
        s.on("GET", "/v1/shared-lists/\(listId)", detailJSON(role: role, mode: mode))
        s.on("GET", "/v1/shared-lists/\(listId)/tasks", ["tasks": .array(tasks.map(JSONValue.object)), "seq": .int(tasks.map { $0.int("seq") ?? 0 }.max() ?? 0), "has_more": false])
        s.on("GET", "/v1/shared-lists/\(listId)/progress", ["completed": 0, "total": .int(Int64(tasks.count)), "participants": []])
        s.on("GET", "/v1/shared-lists/\(listId)/invites", ["invites": [["id": "inv1", "email": "c@example.invalid", "role": "viewer", "expires_at": "2026-12-16T10:00:00Z"]]])
    }

    // MARK: API client

    @Test func listsAndDetailAreReadWithoutASpaceHeader() async throws {
        let s = FakeSharedServer()
        Self.serveList(s, tasks: [Self.task("t1", "Milk", seq: 1), Self.task("t2", "Bread", seq: 2)])
        let (repo, _, _) = try Self.make(s)
        let lists = try await repo.refreshLists()
        #expect(lists.map(\.name) == ["Groceries"])
        #expect(lists.first?.mode == .collaborative && lists.first?.role == .owner)
        let copy = try #require(try await repo.refresh(Self.listId))
        #expect(copy.tasks.map(\.title) == ["Milk", "Bread"])
        #expect(copy.detail.members.count == 2 && copy.detail.me?.userId == Self.me)
        #expect(copy.invites.map(\.email) == ["c@example.invalid"]) // the owner reads invitations
        #expect(copy.progress?.summary == "0 of 2 done")
        #expect(s.requests.allSatisfy { $0.tenant == nil })
    }

    @Test func taskFeedFollowsTheCursorAndTombstones() async throws {
        let s = FakeSharedServer()
        Self.serveList(s, tasks: [Self.task("t1", "Milk", seq: 1), Self.task("t2", "Bread", seq: 2)])
        let (repo, _, _) = try Self.make(s)
        _ = try await repo.refresh(Self.listId)
        s.on("GET", "/v1/shared-lists/\(Self.listId)/tasks") { req, _ in
            #expect(req.url!.query == "after=2")
            return (200, ["tasks": [["id": "t1", "version": 2, "seq": 3, "deleted": true]], "seq": 3, "has_more": false])
        }
        let copy = try #require(try await repo.refresh(Self.listId))
        #expect(copy.tasks.map(\.title) == ["Bread"])
    }

    @Test func requestsCarryTheContractBodies() async throws {
        let s = FakeSharedServer()
        Self.serveList(s, mode: "assigned", tasks: [])
        s.on("POST", "/v1/shared-lists/\(Self.listId)/tasks", status: 201, Self.task("x", "Vacuum", seq: 4))
        s.on("POST", "/v1/shared-lists/\(Self.listId)/invites", status: 201, ["id": "inv2"])
        s.on("PUT", "/v1/shared-lists/\(Self.listId)/mute", status: 204, [:])
        s.on("PUT", "/v1/shared-lists/notifications") { _, body in (200, body) }
        let (repo, _, _) = try Self.make(s)
        _ = try await repo.refresh(Self.listId)
        let list = SharedList(json: Self.listJSON(mode: "assigned"))
        try await repo.invite(list.id, email: " c@example.invalid ", role: .editor)
        await repo.addTask(to: list, title: " Vacuum ", dueDate: CalendarDate("2026-12-14"), repeats: .weekly, assignee: Self.other)
        try await repo.setMuted(list.id, true)
        var prefs = SharedNotificationPrefs()
        prefs.digest = .weekly
        prefs.timeZone = "Europe/Madrid"
        let saved = try await repo.saveNotificationPrefs(prefs)

        let invite = try #require(s.requests.last { $0.path.hasSuffix("/invites") && $0.method == "POST" })
        #expect(invite.body == ["email": "c@example.invalid", "role": "editor"])
        let add = try #require(s.requests.last { $0.path.hasSuffix("/tasks") && $0.method == "POST" })
        #expect(add.body.object("task")?.string("title") == "Vacuum")
        #expect(add.body.object("task")?.string("dueDate") == "2026-12-14")
        #expect(add.body.object("task")?.object("recurrence")?.string("frequency") == "Weekly")
        #expect(add.body.string("assignee_user_id") == Self.other)
        #expect(add.body["publish_to"] == nil)
        #expect(s.requests.last { $0.path.hasSuffix("/mute") }?.body == ["muted": true])
        #expect(saved.digest == .weekly && saved.timeZone == "Europe/Madrid")
        #expect(await repo.cachedLists().first?.muted == true)
    }

    @Test func invitationTokensTravelOnlyInTheBody() async throws {
        let s = FakeSharedServer()
        let token = "a1l_" + String(repeating: "x", count: 20) // synthetic, never a real invitation
        s.on("POST", "/v1/shared-list-invites/preview", ["list_name": "Book club", "mode": "individual", "role": "participant", "invited_by": "o***@example.invalid"])
        s.on("POST", "/v1/shared-list-invites/accept", Self.listJSON(role: "participant", mode: "individual", name: "Book club"))
        s.on("POST", "/v1/shared-list-invites/decline", status: 204, [:])
        s.on("GET", "/v1/shared-lists", ["lists": [.object(Self.listJSON(role: "participant", mode: "individual", name: "Book club"))]])
        let (repo, _, _) = try Self.make(s)
        let preview = try await repo.preview(token: token)
        #expect(preview.listName == "Book club" && preview.mode == .individual && preview.role == .participant)
        #expect(s.count("POST", "/v1/shared-list-invites/accept") == 0) // previewing never joins
        let joined = try await repo.accept(token: token)
        #expect(joined.name == "Book club")
        #expect(await repo.cachedLists().map(\.name) == ["Book club"])
        try await repo.decline(token: token)
        #expect(s.requests.allSatisfy { !($0.path + ($0.query ?? "")).contains(token) })
        #expect(s.requests.filter { $0.path.hasPrefix("/v1/shared-list-invites/") }.allSatisfy { $0.body == ["token": .string(token)] })
    }

    @Test func leavingRemovesTheListFromThisDevice() async throws {
        let s = FakeSharedServer()
        Self.serveList(s, role: "editor", tasks: [Self.task("t1", "Milk", seq: 1)])
        s.on("DELETE", "/v1/shared-lists/\(Self.listId)/members/\(Self.me)", status: 204, [:])
        let (repo, _, _) = try Self.make(s)
        _ = try await repo.refreshLists()
        _ = try await repo.refresh(Self.listId)
        try await repo.leave(Self.listId, myUserId: Self.me)
        #expect(await repo.cachedLists().isEmpty)
        #expect(await repo.cached(Self.listId) == nil)
    }

    @Test func aConflictingEditOverwritesNothingAndShowsTheCurrentTask() async throws {
        let s = FakeSharedServer()
        Self.serveList(s, tasks: [Self.task("t1", "Milk", seq: 1)])
        s.on("PATCH", "/v1/shared-lists/\(Self.listId)/tasks/t1", status: 409, ["error": ["code": "VERSION_CONFLICT", "message": "changed", "request_id": "r",
                                                                                     "current": .object(Self.task("t1", "Oat milk", seq: 5, version: 2))]])
        let (repo, _, _) = try Self.make(s)
        let copy = try #require(try await repo.refresh(Self.listId))
        let t = try #require(copy.tasks.first)
        await #expect(throws: APIError.self) { try await repo.updateTask(Self.listId, task: t, content: ["title": "Whole milk"], assignee: nil) }
        let patch = try #require(s.requests.last { $0.method == "PATCH" })
        #expect(patch.body.int("base_version") == 1)
        let after = try #require(await repo.cached(Self.listId))
        #expect(after.tasks.first?.title == "Oat milk" && after.tasks.first?.version == 2)
    }

    // MARK: Offline copy

    @Test func theCopyOpensOfflineAndQueuedChangesReplayInOrder() async throws {
        let s = FakeSharedServer()
        Self.serveList(s, tasks: [Self.task("t1", "Milk", seq: 1)])
        var order: [String] = []
        s.on("PUT", "/v1/shared-lists/\(Self.listId)/tasks/t1/state") { _, b in order.append("state:" + (b.string("state") ?? "")); return (200, Self.task("t1", "Milk", seq: 9, state: b.string("state") ?? "")) }
        s.on("POST", "/v1/shared-lists/\(Self.listId)/tasks") { _, b in order.append("task:" + (b.object("task")?.string("title") ?? "")); return (201, [:]) }
        s.on("GET", "/v1/shared-lists/\(Self.listId)/tasks/t1/comments", ["comments": []])
        s.on("POST", "/v1/shared-lists/\(Self.listId)/tasks/t1/comments") { _, b in
            order.append("comment:" + (b.string("body") ?? ""))
            return (201, ["id": b["id"]!, "task_id": "t1", "kind": "comment", "body": b["body"]!, "author": "you", "mine": true, "created_at": "2026-12-09T10:00:00Z"])
        }
        let (repo, store, _) = try Self.make(s)
        _ = try await repo.refreshLists()
        _ = try await repo.refresh(Self.listId)
        _ = try await repo.refreshThread(Self.listId, taskId: "t1", thread: nil)

        s.offline = true
        let offlineLists = try await repo.refreshLists()
        #expect(offlineLists.map(\.name) == ["Groceries"]) // the copy is kept, not emptied
        #expect(await repo.offline)
        let list = SharedList(json: Self.listJSON())
        await repo.setState(Self.listId, taskId: "t1", state: .inProgress)
        await repo.setState(Self.listId, taskId: "t1", state: .completed) // replaces the unsent tick
        await repo.addTask(to: list, title: "Eggs")
        await repo.addComment(Self.listId, taskId: "t1", text: "Get two")
        #expect(await repo.pendingCount() == 3)
        let copy = try #require(await repo.cached(Self.listId))
        #expect(copy.tasks.map(\.title) == ["Milk", "Eggs"])
        #expect(copy.tasks.first?.state == .completed && copy.pendingTaskIds.count == 2)
        #expect(copy.progress?.summary == "1 of 2 done")
        #expect(await repo.cachedThread(Self.listId, taskId: "t1", thread: nil)?.last?.pending == true)

        // A second repository over the same partition (the app restarted) still has the copy and the queue.
        let reopened = SharedListsRepository(api: repo.api, store: store, account: Self.me)
        #expect(await reopened.pendingCount() == 3)

        s.offline = false
        await reopened.replayQueue()
        #expect(order == ["state:completed", "task:Eggs", "comment:Get two"])
        #expect(await reopened.pendingCount() == 0)
        #expect(await reopened.cachedThread(Self.listId, taskId: "t1", thread: nil)?.map(\.body) == ["Get two"])
    }

    @Test func refusedQueuedChangesAreDroppedWithANotice() async throws {
        let s = FakeSharedServer()
        Self.serveList(s, role: "participant", tasks: [Self.task("t1", "Milk", seq: 1)])
        s.on("PUT", "/v1/shared-lists/\(Self.listId)/tasks/t1/state", status: 403, FakeSharedServer.error("FORBIDDEN"))
        let (repo, _, _) = try Self.make(s)
        _ = try await repo.refresh(Self.listId)
        await repo.setState(Self.listId, taskId: "t1", state: .completed)
        #expect(await repo.pendingCount() == 0)
        let notices = await repo.notices()
        #expect(notices == ["Your tick on “Milk” was not applied: Your role in this list does not allow this."])
        // Busy or rate limited: kept for later.
        s.on("PUT", "/v1/shared-lists/\(Self.listId)/tasks/t1/state", status: 429, FakeSharedServer.error("RATE_LIMITED"))
        await repo.setState(Self.listId, taskId: "t1", state: .completed)
        #expect(await repo.pendingCount() == 1)
    }

    @Test func listsTheAccountLostLeaveTheCopyButPartialAnswersNever() async throws {
        let s = FakeSharedServer()
        Self.serveList(s, tasks: [Self.task("t1", "Milk", seq: 1)])
        let (repo, _, _) = try Self.make(s)
        _ = try await repo.refreshLists()
        _ = try await repo.refresh(Self.listId)
        s.on("GET", "/v1/shared-lists", ["lists": [], "partial": true])
        #expect(try await repo.refreshLists().count == 1)
        s.on("GET", "/v1/shared-lists", ["unexpected": true]) // not the server's answer (a captive portal)
        #expect(try await repo.refreshLists().count == 1)
        s.offline = true
        await repo.addTask(to: SharedList(json: Self.listJSON()), title: "Eggs")
        s.offline = false
        s.on("POST", "/v1/shared-lists/\(Self.listId)/tasks", status: 404, FakeSharedServer.error("NOT_FOUND"))
        s.on("GET", "/v1/shared-lists", ["lists": []])
        s.on("GET", "/v1/shared-lists/\(Self.listId)", status: 404, FakeSharedServer.error("NOT_FOUND"))
        #expect(try await repo.refreshLists().isEmpty)
        #expect(await repo.cached(Self.listId) == nil)
        #expect(await repo.notices().first?.contains("no longer available") == true)
    }

    @Test func eachAccountHasItsOwnCopyAndSigningOutDeletesIt() async throws {
        let s = FakeSharedServer()
        Self.serveList(s, tasks: [Self.task("t1", "Milk", seq: 1)])
        let (repo, store, api) = try Self.make(s)
        _ = try await repo.refreshLists()
        let otherAccount = SharedListsRepository(api: api, store: store, account: Self.other)
        #expect(await otherAccount.cachedLists().isEmpty)
        await repo.forgetThisDevice()
        #expect(store.value("shared.v1." + Self.me) == nil)
        #expect(await repo.cachedLists().isEmpty)
    }

    // MARK: Permissions, errors and links

    @Test func rulesFollowTheRoleTable() {
        let mine = SharedTask(json: ["id": "a", "version": 1, "seq": 1, "deleted": false, "task": ["title": "x"], "assignee_user_id": .string(Self.me)])
        let theirs = SharedTask(json: ["id": "b", "version": 1, "seq": 1, "deleted": false, "task": ["title": "y"], "assignee_user_id": .string(Self.other)])
        let assignedParticipant = SharedList(json: Self.listJSON(role: "participant", mode: "assigned"))
        #expect(SharedListRules.canTick(assignedParticipant, me: Self.me, task: mine))
        #expect(!SharedListRules.canTick(assignedParticipant, me: Self.me, task: theirs))
        #expect(SharedListRules.canTick(SharedList(json: Self.listJSON(role: "editor", mode: "assigned")), me: Self.me, task: theirs))
        let viewer = SharedList(json: Self.listJSON(role: "viewer"))
        #expect(!SharedListRules.canTick(viewer, me: Self.me, task: mine) && !SharedListRules.canComment(viewer) && !SharedListRules.canEdit(viewer.role))
        let individualOwner = SharedList(json: Self.listJSON(role: "owner", mode: "individual"))
        #expect(!SharedListRules.canTick(individualOwner, me: Self.me, task: mine)) // nobody completes another's assignment
        let given = SharedTask(json: ["id": "c", "version": 1, "seq": 1, "deleted": false, "task": ["title": "z"], "mine": ["state": "in_progress"]])
        #expect(SharedListRules.canTick(SharedList(json: Self.listJSON(role: "participant", mode: "individual")), me: Self.me, task: given))
        #expect(SharedListRules.state(of: given, in: .individual) == .inProgress)
        var editor = SharedList(json: Self.listJSON(role: "editor", mode: "individual"))
        editor.canViewProgress = false
        #expect(!SharedListRules.seesAll(editor) && !SharedListRules.canComment(editor))
        #expect(SharedProgress(completed: 0, total: 0).summary == "No tasks yet")
    }

    @Test func errorsAreSaidInPlainLanguage() {
        func msg(_ status: Int, _ code: String?, _ message: String = "server text") -> String {
            SharedListRules.message(for: APIError(status: status, code: code, message: message, body: nil))
        }
        #expect(msg(403, "ENTITLEMENT_REQUIRED").contains("plan doesn't include this"))
        #expect(msg(422, "LIMIT_REACHED", "At most 100 owned lists.") == "You've reached a limit for shared lists: At most 100 owned lists.")
        #expect(msg(429, "RATE_LIMITED") == "Too many invitations were sent. Try again in an hour.")
        #expect(msg(404, "INVITE_INVALID").contains("expired"))
        #expect(msg(403, "INVITE_EMAIL_MISMATCH").contains("another email address"))
        #expect(msg(409, "OWNERSHIP_TRANSFER_REQUIRED").contains("another member the owner"))
        #expect(msg(403, "FORBIDDEN") == "Your role in this list does not allow this.")
        #expect(msg(503, "SHARED_LISTS_UNAVAILABLE").contains("not available"))
        #expect(msg(500, "INTERNAL") == "The Hey Genda cloud is busy. Try again in a moment.")
        #expect(SharedListRules.message(for: APIError.network()) == "This needs a connection. Try again when you're online.")
        #expect(SharedListRules.message(for: CocoaError(.fileNoSuchFile)) == "Something went wrong. Try again.")
    }

    @Test func invitationLinksAreReadOnlyFromKnownLinks() {
        let token = "a1l_" + String(repeating: "x", count: 20) // synthetic, never a real invitation
        for link in ["heygenda://shared/join#\(token)", "alondra1://shared/join#\(token)", "alondra1-dev://shared/join#\(token)",
                     "heygenda://shared/join?token=\(token)", "heygenda://shared/join/#\(token)", "https://app.heygenda.dev/shared/join#\(token)"] {
            #expect(SharedListRules.inviteToken(from: URL(string: link)!) == token, "\(link)")
        }
        for link in ["https://elsewhere.example/shared/join#\(token)", "http://app.heygenda.dev/shared/join#\(token)",
                     "https://app.heygenda.dev/shared/join?token=\(token)", "https://app.heygenda.dev/shared/other#\(token)",
                     "heygenda://task/\(token)", "heygenda://shared/join#a1l_short", "heygenda://shared/join#not-a-code-at-all-xxxx",
                     "otherapp://shared/join#\(token)"] {
            #expect(SharedListRules.inviteToken(from: URL(string: link)!) == nil, "\(link)")
        }
        #expect(SharedListRules.token(fromPasted: "  \(token)\n") == token)
        #expect(SharedListRules.token(fromPasted: "https://app.heygenda.dev/shared/join#\(token)") == token)
        #expect(SharedListRules.token(fromPasted: "hello") == nil)
    }
}
