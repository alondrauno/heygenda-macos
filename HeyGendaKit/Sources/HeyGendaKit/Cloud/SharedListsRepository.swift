import Foundation

/// One list as this device has it: the server's copy with queued changes laid over it.
public struct SharedListCopy: Hashable, Sendable {
    public var detail: SharedListDetail
    public var tasks: [SharedTask]
    public var progress: SharedProgress?
    public var invites: [SharedInvite]
    public var syncedAt: Date?
    public var pendingTaskIds: Set<String>
    public var list: SharedList { detail.list }
}

/// Shared lists over the cloud API with an offline copy (AL1-SPEC-0010 §3.5), the same rules as the Web, Windows and
/// Android clients:
///
/// - The copy lives in the account's own partition database (`kv`, one document per account), so account isolation and
///   the partition's protection (no backup, file protection on iPhone) apply. It holds the server's data only: lists,
///   people, tasks (refreshed with the change cursor and tombstones), progress, owners' invitations and opened threads.
/// - Ticks, new tasks and comments made offline wait in a queue laid over the copy when read, and are replayed in order.
///   The server authorizes each at replay; a refused one (access ended, role changed, task deleted) is dropped with a
///   notice saying which and why. Network errors, 401, 408 and 429 keep it for later.
/// - Lists the account lost are removed at the next successful refresh; an answer that is not the server's (no `lists`
///   array, a `partial` answer) never empties the copy. Signing out deletes it (``forgetThisDevice()``).
public actor SharedListsRepository {
    public nonisolated let api: APIClient
    public nonisolated let store: Store
    public nonisolated let account: String
    let now: @Sendable () -> Date

    /// The last request could not reach the server.
    public private(set) var offline = false

    public init(api: APIClient, store: Store, account: String, now: @escaping @Sendable () -> Date = { Date() }) {
        self.api = api; self.store = store; self.account = account; self.now = now
    }

    struct Op: Codable, Sendable {
        var id: String
        var listId: String
        var at: String
        var kind: String // state | task | comment
        var taskId: String
        var state: String?
        var body: JSONValue?
        var thread: String
    }

    struct ListDoc: Codable, Sendable {
        var detail: JSONValue
        var tasks: [JSONValue]
        var seq: Int64
        var progress: JSONValue?
        var invites: [JSONValue]
        var syncedAt: String
    }

    struct Doc: Codable, Sendable {
        var account: String
        var lists: [JSONValue] = []
        var cache: [String: ListDoc] = [:]
        var threads: [String: [JSONValue]] = [:]
        var queue: [Op] = []
        var notices: [String] = []
        var syncedAt: String?
    }

    private var loaded: Doc?

    var key: String { "shared.v1." + account }

    func doc() -> Doc {
        if let loaded { return loaded }
        let d = store.value(key).flatMap { try? JSONDecoder().decode(Doc.self, from: Data($0.utf8)) }
        let out = d?.account == account ? d! : Doc(account: account)
        loaded = out
        return out
    }

    func save(_ d: Doc) {
        loaded = d
        if let data = try? JSONEncoder().encode(d) { store.setValue(String(decoding: data, as: UTF8.self), for: key) }
    }

    static func isNetwork(_ e: Error) -> Bool { (e as? APIError)?.isNetwork ?? true }

    /// A definite refusal by the server (not offline, signed out, busy or rate limited).
    static func refused(_ e: Error) -> Bool {
        guard let a = e as? APIError, !a.isNetwork else { return false }
        return (400..<500).contains(a.status) && ![401, 408, 429].contains(a.status)
    }

    public static func threadKey(_ listId: String, _ taskId: String, _ thread: String?) -> String { listId + "|" + taskId + "|" + (thread ?? "") }

    // MARK: - Status

    public func pendingCount() -> Int { doc().queue.count }
    public func notices() -> [String] { doc().notices }
    public func dismissNotices() { var d = doc(); d.notices = []; save(d) }
    public func lastSynced() -> Date? { Instant.parse(doc().syncedAt) }

    // MARK: - Reading the copy

    public func cachedLists() -> [SharedList] { doc().lists.compactMap(\.object).map(SharedList.init(json:)) }

    /// The list as cached with queued changes on top; nil when it was never opened on this device.
    public func cached(_ listId: String) -> SharedListCopy? {
        let d = doc()
        guard let c = d.cache[listId], let detailJSON = c.detail.object else { return nil }
        let detail = SharedListDetail(json: detailJSON)
        var tasks = c.tasks.compactMap(\.object).map(SharedTask.init(json:)).filter { !$0.deleted }
        var pending = Set<String>()
        for op in d.queue where op.listId == listId {
            switch op.kind {
            case "task":
                guard !tasks.contains(where: { $0.id == op.taskId }), let body = op.body?.object else { continue }
                var json: JSONObject = ["id": .string(op.taskId), "version": 0, "deleted": false, "state": "not_started"]
                json.put("task", body["task"])
                json.put("assignee_user_id", body["assignee_user_id"])
                if detail.list.mode == .individual, detail.list.role == .participant { json["mine"] = ["state": "not_started"] }
                var t = SharedTask(json: json)
                t.pending = true
                tasks.append(t)
                pending.insert(op.taskId)
            case "state":
                guard let i = tasks.firstIndex(where: { $0.id == op.taskId }) else { continue }
                let s = SharedState(rawValue: op.state ?? "") ?? .notStarted
                if detail.list.mode == .individual { tasks[i].myState = s } else { tasks[i].state = s }
                tasks[i].pending = true
                pending.insert(op.taskId)
            default:
                if let i = tasks.firstIndex(where: { $0.id == op.taskId }) { tasks[i].commentCount += 1 }
            }
        }
        var progress = c.progress?.object.map(SharedProgress.init(json:))
        // Common lists count tasks, so their progress follows queued ticks; individual progress is the server's.
        if detail.list.mode != .individual {
            progress = SharedProgress(completed: tasks.filter { $0.state == .completed }.count, total: tasks.count, people: progress?.people ?? [])
        }
        return SharedListCopy(detail: detail, tasks: tasks, progress: progress, invites: c.invites.compactMap(\.object).map(SharedInvite.init(json:)),
                              syncedAt: Instant.parse(c.syncedAt), pendingTaskIds: pending)
    }

    /// A comment thread as cached plus queued comments (thread: the participant an owner reads, or nil).
    public func cachedThread(_ listId: String, taskId: String, thread: String?) -> [SharedComment]? {
        let d = doc()
        let cached = d.threads[SharedListsRepository.threadKey(listId, taskId, thread)]
        let queued = d.queue.filter { $0.kind == "comment" && $0.listId == listId && $0.taskId == taskId && $0.thread == (thread ?? "") }.map { op in
            SharedComment(id: op.body?["id"]?.string ?? op.id, kind: op.body?["kind"]?.string == "submission" ? .submission : .comment,
                          body: op.body?["body"]?.string ?? "", author: "you", mine: true, createdAt: Instant.parse(op.at), pending: true)
        }
        if cached == nil && queued.isEmpty { return nil }
        return (cached ?? []).compactMap(\.object).map(SharedComment.init(json:)) + queued
    }

    // MARK: - Refreshing

    /// Sends queued changes, then refreshes the lists; lists no longer available leave this device. Offline: the copy.
    /// Other errors (signed out, shared lists unavailable) are thrown; the copy is kept.
    @discardableResult
    public func refreshLists() async throws -> [SharedList] {
        await replayQueue()
        do {
            let r = try await api.sharedLists()
            // An answer without the list (a captive portal, a proxy) is not the server's: never prune on it.
            guard let lists = r.array("lists")?.compactMap(\.object) else { throw APIError.network("Not the shared-list API.") }
            var d = doc()
            if r.bool("partial") != true {
                let ids = Set(lists.compactMap { $0.string("id") })
                for old in d.lists.compactMap(\.object) {
                    if let id = old.string("id"), !ids.contains(id) { d = forget(d, id, name: old.string("name")) }
                }
                d.lists = lists.map(JSONValue.object)
            } else {
                // Keep the lists not in this answer; update the ones that are.
                var byId = Dictionary(d.lists.compactMap { v in v.object?.string("id").map { ($0, v) } }, uniquingKeysWith: { a, _ in a })
                for l in lists { if let id = l.string("id") { byId[id] = .object(l) } }
                d.lists = byId.values.sorted { ($0.object?.string("name") ?? "") < ($1.object?.string("name") ?? "") }
            }
            d.syncedAt = Instant.format(now())
            save(d)
            offline = false
        } catch {
            guard SharedListsRepository.isNetwork(error) else { throw error }
            offline = true
        }
        return cachedLists()
    }

    /// Refreshes one list: people, tasks changed since the cached change number, progress and (owners) invitations.
    /// Nil when the account can no longer open it (it then leaves this device); offline, the cached copy.
    public func refresh(_ listId: String) async throws -> SharedListCopy? {
        await replayQueue()
        do {
            let previous = doc().cache[listId]
            let detail = try await api.sharedList(listId)
            guard detail.string("id") == listId else { throw APIError.network("Not the shared-list API.") }
            var tasks: [String: JSONObject] = [:]
            for t in previous?.tasks.compactMap(\.object) ?? [] { if let id = t.string("id") { tasks[id] = t } }
            var seq = previous?.seq ?? 0
            for _ in 0..<100 {
                let feed = try await api.sharedTasks(listId, after: seq)
                for t in feed.array("tasks")?.compactMap(\.object) ?? [] {
                    guard let id = t.string("id") else { continue }
                    if t.bool("deleted") == true { tasks[id] = nil } else { tasks[id] = t }
                }
                seq = feed.int("seq") ?? seq
                if feed.bool("has_more") != true { break }
            }
            let progress = try await api.sharedProgress(listId)
            let invites = detail.string("role") == SharedRole.owner.rawValue ? (try await api.sharedInvites(listId)).array("invites") ?? [] : []
            let ordered = tasks.values.sorted { ($0.int("seq") ?? 0, $0.string("id") ?? "") < ($1.int("seq") ?? 0, $1.string("id") ?? "") }
            var d = doc()
            d.cache[listId] = ListDoc(detail: .object(detail), tasks: ordered.map(JSONValue.object), seq: seq, progress: .object(progress),
                                      invites: invites, syncedAt: Instant.format(now()))
            // The list row follows the detail (name, role, members, muted).
            var row = detail
            row["members"] = nil
            if let i = d.lists.firstIndex(where: { $0.object?.string("id") == listId }) { d.lists[i] = .object(row) } else { d.lists.append(.object(row)) }
            save(d)
            offline = false
        } catch {
            if let a = error as? APIError, a.status == 404 {
                let d = doc()
                save(forget(d, listId, name: d.lists.first { $0.object?.string("id") == listId }?.object?.string("name")))
                return nil
            }
            guard SharedListsRepository.isNetwork(error) else { throw error }
            offline = true
        }
        return cached(listId)
    }

    /// Refreshes one comment thread (thread: the participant an owner reads in individual mode, or nil).
    public func refreshThread(_ listId: String, taskId: String, thread: String?) async throws -> [SharedComment] {
        await replayQueue()
        do {
            let r = try await api.sharedComments(listId, taskId: taskId, thread: thread)
            var d = doc()
            d.threads[SharedListsRepository.threadKey(listId, taskId, thread)] = r.array("comments") ?? []
            save(d)
            offline = false
        } catch {
            guard SharedListsRepository.isNetwork(error) else { throw error }
            offline = true
        }
        return cachedThread(listId, taskId: taskId, thread: thread) ?? []
    }

    /// Removes a list from the copy with its threads and queued changes (a notice when some were waiting).
    func forget(_ d: Doc, _ listId: String, name: String?) -> Doc {
        var next = d
        let dropped = d.queue.filter { $0.listId == listId }.count
        next.queue.removeAll { $0.listId == listId }
        next.cache[listId] = nil
        next.threads = next.threads.filter { !$0.key.hasPrefix(listId + "|") }
        next.lists.removeAll { $0.object?.string("id") == listId }
        if dropped > 0 {
            notice(&next, "You no longer have access to “\(name ?? "a shared list")”; \(dropped) \(dropped == 1 ? "change was" : "changes were") not applied.")
        }
        return next
    }

    func notice(_ d: inout Doc, _ text: String) { d.notices = Array((d.notices + [text]).suffix(20)) }

    /// Removes a list from this device at once (after leaving or deleting it).
    public func remove(_ listId: String) {
        var d = doc()
        d.queue.removeAll { $0.listId == listId }
        d.cache[listId] = nil
        d.threads = d.threads.filter { !$0.key.hasPrefix(listId + "|") }
        d.lists.removeAll { $0.object?.string("id") == listId }
        save(d)
    }

    // MARK: - Changes that work offline (queued, replayed in order)

    func enqueue(_ op: Op) {
        var d = doc()
        // A newer tick of the same task replaces an older one that has not been sent.
        if op.kind == "state" { d.queue.removeAll { $0.kind == "state" && $0.listId == op.listId && $0.taskId == op.taskId } }
        d.queue.append(op)
        save(d)
    }

    func op(_ listId: String, _ kind: String, _ taskId: String, state: String? = nil, body: JSONObject? = nil, thread: String? = nil) -> Op {
        Op(id: UUID().uuidString.lowercased(), listId: listId, at: Instant.format(now()), kind: kind, taskId: taskId, state: state,
           body: body.map(JSONValue.object), thread: thread ?? "")
    }

    /// Ticks (or sets the progress of) a task: the shared state, or in individual mode the caller's own.
    public func setState(_ listId: String, taskId: String, state: SharedState) async {
        enqueue(op(listId, "state", taskId, state: state.rawValue))
        await replayQueue()
    }

    /// Adds a task (owners and editors). A due date may carry a repeat; the server makes each next instance (§3.1).
    /// Individual lists publish it to all current participants. Returns the new task's id.
    @discardableResult
    public func addTask(to list: SharedList, title: String, notes: String = "", dueDate: CalendarDate? = nil, repeats: Frequency? = nil,
                        assignee: String? = nil) async -> String {
        let taskId = Ids.newId()
        var content: JSONObject = ["title": .string(String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500)))]
        if !notes.isEmpty { content["notes"] = .string(notes) }
        if let dueDate {
            content["dueDate"] = dueDate.json
            if let repeats { content["recurrence"] = .object(RecurrenceRule(frequency: repeats, anchor: dueDate).json()) }
        }
        var body: JSONObject = ["id": .string(taskId), "task": .object(content)]
        if list.mode == .assigned, let assignee, !assignee.isEmpty { body["assignee_user_id"] = .string(assignee) }
        if list.mode == .individual { body["publish_to"] = ["all"] }
        enqueue(op(list.id, "task", taskId, body: body))
        await replayQueue()
        return taskId
    }

    /// Writes a comment or (participant, individual mode) a submission note; thread: the participant an owner writes to.
    public func addComment(_ listId: String, taskId: String, text: String, submission: Bool = false, thread: String? = nil) async {
        var body: JSONObject = ["id": .string(UUID().uuidString.lowercased()), "body": .string(String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2000)))]
        if submission { body["kind"] = "submission" }
        if let thread { body["user_id"] = .string(thread) }
        enqueue(op(listId, "comment", taskId, body: body, thread: thread))
        await replayQueue()
    }

    /// Sends queued changes in order; stops at the first one that cannot be sent now.
    public func replayQueue() async {
        while let op = doc().queue.first {
            var sent: JSONObject?
            var failure: String?
            do {
                switch op.kind {
                case "state": _ = try await api.setSharedTaskState(op.listId, taskId: op.taskId, state: SharedState(rawValue: op.state ?? "") ?? .notStarted)
                case "task": _ = try await api.createSharedTask(op.listId, body: op.body?.object ?? [:])
                default: sent = try await api.addSharedComment(op.listId, taskId: op.taskId, body: op.body?.object ?? [:])
                }
                offline = false
            } catch {
                // A task sent before whose answer was lost: the server has it already.
                let duplicate = op.kind == "task" && (error as? APIError)?.code == "ALREADY_EXISTS"
                if !duplicate {
                    guard SharedListsRepository.refused(error) else { offline = SharedListsRepository.isNetwork(error); return }
                    let why = (error as? APIError)?.status == 404 ? "the list or the task is no longer available to you." : SharedListRules.message(for: error)
                    failure = describe(op) + ": " + why
                }
            }
            var d = doc()
            d.queue.removeAll { $0.id == op.id }
            if let failure { notice(&d, failure) }
            // A sent comment joins the cached thread as the server answered it; ticks and tasks come with the next refresh.
            let key = SharedListsRepository.threadKey(op.listId, op.taskId, op.thread.isEmpty ? nil : op.thread)
            if let sent, d.threads[key] != nil { d.threads[key]?.append(.object(sent)) }
            save(d)
        }
    }

    func describe(_ op: Op) -> String {
        let title = op.kind == "task" ? op.body?["task"]?["title"]?.string
            : doc().cache[op.listId]?.tasks.first { $0.object?.string("id") == op.taskId }?["task"]?["title"]?.string
        let t = title ?? "a task"
        switch op.kind {
        case "state": return "Your tick on “\(t)” was not applied"
        case "task": return "“\(t)” was not added"
        default: return "Your comment on “\(t)” was not sent"
        }
    }

    /// Before signing out: sends what it can, then deletes this device's copy.
    public func forgetThisDevice() async {
        if api.signedIn { await replayQueue() }
        loaded = nil
        store.setValue(nil, for: key)
    }

    // MARK: - Online only (owners and editors manage; the server decides)

    public func create(name: String, mode: SharedMode) async throws -> SharedList {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.count <= 100 else { throw WorkspaceError("Enter a name (up to 100 characters).") }
        let list = SharedList(json: try await api.createSharedList(name: clean, mode: mode))
        var d = doc()
        d.lists.append(.object(try await api.sharedList(list.id).filter { $0.key != "members" }))
        save(d)
        return list
    }

    /// Replaces a task's instructions when its version is current. On a conflict the current task replaces the cached
    /// one, and the error is thrown so nothing is overwritten silently.
    public func updateTask(_ listId: String, task: SharedTask, content: JSONObject, assignee: String?) async throws {
        do {
            let updated = try await api.updateSharedTask(listId, taskId: task.id, baseVersion: task.version, content: content, assignee: assignee)
            replaceCachedTask(listId, updated)
        } catch let e as APIError where e.code == "VERSION_CONFLICT" {
            if let current = e.body?.object("current") { replaceCachedTask(listId, current) }
            throw e
        }
    }

    func replaceCachedTask(_ listId: String, _ json: JSONObject) {
        guard let id = json.string("id"), json.object("task") != nil || json.bool("deleted") == true else { return }
        var d = doc()
        guard var c = d.cache[listId] else { return }
        if let i = c.tasks.firstIndex(where: { $0.object?.string("id") == id }) {
            // The conflict's current copy is bare (no caller state): keep what the cached one knew.
            var merged = c.tasks[i].object ?? [:]
            for (k, v) in json { merged[k] = v }
            c.tasks[i] = .object(merged)
        } else {
            c.tasks.append(.object(json))
        }
        d.cache[listId] = c
        save(d)
    }

    public func deleteTask(_ listId: String, taskId: String) async throws {
        try await api.deleteSharedTask(listId, taskId: taskId)
        var d = doc()
        d.cache[listId]?.tasks.removeAll { $0.object?.string("id") == taskId }
        save(d)
    }

    /// Individual mode: reopens a participant's assignment with a reason, which joins their thread as a correction.
    public func askForCorrections(_ listId: String, taskId: String, userId: String, reason: String) async throws {
        _ = try await api.setSharedTaskState(listId, taskId: taskId, state: .inProgress, userId: userId,
                                             reason: String(reason.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500)))
    }

    public func deleteComment(_ listId: String, taskId: String, commentId: String, thread: String?) async throws {
        try await api.deleteSharedComment(listId, taskId: taskId, commentId: commentId)
        var d = doc()
        d.threads[SharedListsRepository.threadKey(listId, taskId, thread)]?.removeAll { $0.object?.string("id") == commentId }
        save(d)
    }

    public func invite(_ listId: String, email: String, role: SharedRole) async throws {
        let clean = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.contains("@"), clean.count <= 254 else { throw WorkspaceError("Enter an email address.") }
        _ = try await api.inviteToSharedList(listId, email: clean, role: role)
    }

    /// Leaves the list (any member but the owner, who transfers it first) and removes it from this device.
    public func leave(_ listId: String, myUserId: String) async throws {
        try await api.removeSharedMember(listId, userId: myUserId)
        remove(listId)
    }

    /// Deletes the list for everyone (owner) and removes it from this device.
    public func delete(_ listId: String) async throws {
        try await api.deleteSharedList(listId)
        remove(listId)
    }

    public func setMuted(_ listId: String, _ muted: Bool) async throws {
        try await api.muteSharedList(listId, muted: muted)
        var d = doc()
        if let i = d.lists.firstIndex(where: { $0.object?.string("id") == listId }) { d.lists[i]["muted"] = .bool(muted) }
        d.cache[listId]?.detail["muted"] = .bool(muted)
        save(d)
    }

    public func preview(token: String) async throws -> SharedInvitePreview { SharedInvitePreview(json: try await api.previewSharedInvite(token: token)) }

    /// Joins with the invited account (never by the link alone: the person chose Join), then refreshes the lists.
    public func accept(token: String) async throws -> SharedList {
        let list = SharedList(json: try await api.acceptSharedInvite(token: token))
        _ = try? await refreshLists()
        return list
    }

    public func decline(token: String) async throws { try await api.declineSharedInvite(token: token) }

    public func notificationPrefs() async throws -> SharedNotificationPrefs { SharedNotificationPrefs(json: try await api.sharedNotificationPrefs()) }

    @discardableResult
    public func saveNotificationPrefs(_ prefs: SharedNotificationPrefs) async throws -> SharedNotificationPrefs {
        SharedNotificationPrefs(json: try await api.setSharedNotificationPrefs(prefs))
    }
}
