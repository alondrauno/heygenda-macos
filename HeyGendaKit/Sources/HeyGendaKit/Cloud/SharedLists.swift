import Foundation

// Shared lists (AL1-SPEC-0010 §3; heygenda-backend contract/openapi.yaml, tag shared-lists): lists shared between
// registered people, free, outside every space (no X-Tenant-ID). The server decides every permission; the rules here
// only shape the screen. Shared tasks hold instructions only: no attachments (§3.9). Same model and wording as the
// Android (`SharedLists.kt`) and Windows clients.

/// How people work on a shared list; fixed when the list is created.
public enum SharedMode: String, CaseIterable, Sendable, Codable, Identifiable {
    case collaborative, assigned, individual
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .collaborative: return "Together"
        case .assigned: return "Assigned"
        case .individual: return "Each on their own"
        }
    }
    public var help: String {
        switch self {
        case .collaborative: return "Everyone works on the same tasks: one tick for everybody (a shopping list)."
        case .assigned: return "Each task can be assigned to one person, who ticks it off (household chores)."
        case .individual: return "Everyone gets their own copy of each task and their own progress (homework, training)."
        }
    }
}

public enum SharedRole: String, CaseIterable, Sendable, Codable, Identifiable {
    case owner, editor, participant, viewer
    public var id: String { rawValue }
    public var label: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    public var help: String {
        switch self {
        case .owner: return "manages the list"
        case .editor: return "writes and assigns tasks"
        case .participant: return "completes tasks"
        case .viewer: return "can only read"
        }
    }
    /// The roles an invitation or a role change can give (ownership moves only by transfer).
    public static let invitable: [SharedRole] = [.editor, .participant, .viewer]
}

public enum SharedState: String, CaseIterable, Sendable, Codable, Identifiable {
    case notStarted = "not_started", inProgress = "in_progress", completed
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .notStarted: return "Not started"
        case .inProgress: return "In progress"
        case .completed: return "Done"
        }
    }
}

public enum SharedCommentKind: String, Sendable, Codable {
    case comment, submission, correction
    public var label: String {
        switch self {
        case .comment: return ""
        case .submission: return "Submission"
        case .correction: return "Corrections requested"
        }
    }
}

public struct SharedList: Identifiable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var mode: SharedMode
    public var role: SharedRole
    public var memberCount: Int
    public var seq: Int64
    /// The caller muted this list's emails.
    public var muted: Bool
    /// An editor the owner allowed to see everyone's progress (always true for the owner).
    public var canViewProgress: Bool

    public init(id: String, name: String, mode: SharedMode, role: SharedRole, memberCount: Int = 1, seq: Int64 = 0, muted: Bool = false,
                canViewProgress: Bool = false) {
        self.id = id; self.name = name; self.mode = mode; self.role = role; self.memberCount = memberCount; self.seq = seq
        self.muted = muted; self.canViewProgress = canViewProgress
    }

    public init(json o: JSONObject) {
        self.init(id: o.string("id") ?? "", name: o.string("name") ?? "", mode: SharedMode(rawValue: o.string("mode") ?? "") ?? .collaborative,
                  role: SharedRole(rawValue: o.string("role") ?? "") ?? .participant, memberCount: Int(o.int("member_count") ?? 1),
                  seq: o.int("seq") ?? 0, muted: o.bool("muted") ?? false, canViewProgress: o.bool("can_view_progress") ?? false)
    }
}

public struct SharedMember: Identifiable, Hashable, Sendable {
    public let userId: String
    /// The email for owners and editors, a redacted email otherwise, or "you".
    public let label: String
    public let email: String?
    public let role: SharedRole
    public let canViewProgress: Bool
    public var id: String { userId }
    public var isMe: Bool { label == "you" }

    public init(json o: JSONObject) {
        userId = o.string("user_id") ?? ""
        label = o.string("label") ?? ""
        email = o.string("email")
        role = SharedRole(rawValue: o.string("role") ?? "") ?? .participant
        canViewProgress = o.bool("can_view_progress") ?? false
    }
}

public struct SharedListDetail: Hashable, Sendable {
    public var list: SharedList
    public var members: [SharedMember]
    public var me: SharedMember? { members.first(where: \.isMe) }

    public init(json o: JSONObject) {
        list = SharedList(json: o)
        members = (o.array("members") ?? []).compactMap(\.object).map(SharedMember.init(json:))
    }
}

public struct SharedTask: Identifiable, Hashable, Sendable {
    public let id: String
    public let version: Int64
    public let deleted: Bool
    /// The instructions as the server sent them (SharedTaskContent), so an edit keeps every field.
    public let content: JSONObject
    /// Collaborative and assigned modes: the one shared state.
    public var state: SharedState?
    public let assigneeUserId: String?
    /// Individual mode: the caller's own assignment, when the task was published to them.
    public var myState: SharedState?
    /// Why an owner or editor reopened the caller's assignment.
    public let reopenReason: String?
    /// A later instance of a repeating task: the series' first task.
    public let seriesId: String?
    public var commentCount: Int
    public let completedAt: Date?
    /// Made on this device and not yet sent, or ticked offline.
    public var pending = false

    public var title: String { content.string("title") ?? "" }
    public var notes: String { content.string("notes") ?? "" }
    public var important: Bool { content.bool("important") ?? false }
    public var dueDate: CalendarDate? { content.string("dueDate").flatMap(CalendarDate.init) }
    public var steps: [String] { (content.array("steps") ?? []).compactMap(\.string) }
    public var recurrence: RecurrenceRule? { RecurrenceRule(json: content.object("recurrence")) }

    public init(json o: JSONObject) {
        id = o.string("id") ?? ""
        version = o.int("version") ?? 0
        deleted = o.bool("deleted") ?? false
        content = o.object("task") ?? [:]
        state = o.string("state").flatMap(SharedState.init(rawValue:))
        assigneeUserId = o.string("assignee_user_id").flatMap { $0.isEmpty ? nil : $0 }
        let mine = o.object("mine")
        myState = mine.map { SharedState(rawValue: $0.string("state") ?? "") ?? .notStarted }
        reopenReason = mine?.string("reason").flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        seriesId = o.string("series_id").flatMap { $0.isEmpty ? nil : $0 }
        commentCount = Int(o.int("comment_count") ?? 0)
        completedAt = Instant.parse(o.string("completed_at") ?? mine?.string("completed_at"))
    }
}

public struct SharedComment: Identifiable, Hashable, Sendable {
    public let id: String
    public let kind: SharedCommentKind
    public let body: String
    /// "you", an email (owners and editors), a redacted email, or "former member".
    public let author: String
    public let mine: Bool
    public let createdAt: Date?
    /// Written on this device and not yet sent.
    public var pending = false

    public init(id: String, kind: SharedCommentKind, body: String, author: String, mine: Bool, createdAt: Date?, pending: Bool = false) {
        self.id = id; self.kind = kind; self.body = body; self.author = author; self.mine = mine; self.createdAt = createdAt; self.pending = pending
    }

    public init(json o: JSONObject) {
        self.init(id: o.string("id") ?? "", kind: SharedCommentKind(rawValue: o.string("kind") ?? "") ?? .comment, body: o.string("body") ?? "",
                  author: o.string("author") ?? "", mine: o.bool("mine") ?? false, createdAt: Instant.parse(o.string("created_at")))
    }
}

public struct SharedInvite: Identifiable, Hashable, Sendable {
    public let id: String
    public let email: String
    public let role: SharedRole
    public let expiresAt: Date?
    public init(json o: JSONObject) {
        id = o.string("id") ?? ""
        email = o.string("email") ?? ""
        role = SharedRole(rawValue: o.string("role") ?? "") ?? .participant
        expiresAt = Instant.parse(o.string("expires_at"))
    }
}

public struct SharedProgress: Hashable, Sendable {
    public struct Person: Hashable, Sendable, Identifiable {
        public let userId: String, label: String, completed: Int, total: Int
        public var id: String { userId + label }
    }
    public var completed: Int
    public var total: Int
    public var people: [Person]

    public init(completed: Int, total: Int, people: [Person] = []) { self.completed = completed; self.total = total; self.people = people }

    public init(json o: JSONObject) {
        completed = Int(o.int("completed") ?? 0)
        total = Int(o.int("total") ?? 0)
        people = (o.array("participants") ?? []).compactMap(\.object).map {
            Person(userId: $0.string("user_id") ?? "", label: $0.string("label") ?? "", completed: Int($0.int("completed") ?? 0), total: Int($0.int("total") ?? 0))
        }
    }

    /// "3 of 5 done", and an explicit "No tasks yet" for zero (§3.4: handle zero explicitly).
    public var summary: String { total == 0 ? "No tasks yet" : "\(completed) of \(total) done" }
    public var fraction: Double { total == 0 ? 0 : Double(completed) / Double(total) }
}

public struct SharedInvitePreview: Hashable, Sendable {
    public let listName: String
    public let mode: SharedMode
    public let role: SharedRole
    /// The inviter's redacted email.
    public let invitedBy: String
    public let expiresAt: Date?
    public init(json o: JSONObject) {
        listName = o.string("list_name") ?? ""
        mode = SharedMode(rawValue: o.string("mode") ?? "") ?? .collaborative
        role = SharedRole(rawValue: o.string("role") ?? "") ?? .participant
        invitedBy = o.string("invited_by") ?? ""
        expiresAt = Instant.parse(o.string("expires_at"))
    }
}

/// Which shared-list emails the account gets (§3.7). Defaults: assigned, feedback and due on; digest off.
public struct SharedNotificationPrefs: Hashable, Sendable {
    public enum Digest: String, CaseIterable, Sendable, Identifiable {
        case off, daily, weekly
        public var id: String { rawValue }
        public var label: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    }
    public var assigned = true
    public var feedback = true
    public var due = true
    public var digest: Digest = .off
    public var timeZone = "UTC"

    public init() {}

    public init(json o: JSONObject) {
        assigned = o.bool("assigned") ?? true
        feedback = o.bool("feedback") ?? true
        due = o.bool("due") ?? true
        digest = Digest(rawValue: o.string("digest") ?? "") ?? .off
        timeZone = o.string("time_zone").flatMap { $0.isEmpty ? nil : $0 } ?? "UTC"
    }

    public var json: JSONObject {
        ["assigned": .bool(assigned), "feedback": .bool(feedback), "due": .bool(due), "digest": .string(digest.rawValue), "time_zone": .string(timeZone)]
    }
}

/// What a person may do in a list (§3.2), as the screen shows it. The server checks again on every request.
public enum SharedListRules {
    public static func canEdit(_ role: SharedRole) -> Bool { role == .owner || role == .editor }

    /// Owners and editors the owner allowed see every participant's progress and thread in individual lists.
    public static func seesAll(_ list: SharedList) -> Bool { list.role == .owner || (list.role == .editor && list.canViewProgress) }

    /// What this member sees as the task's state: their own in individual mode, the shared one otherwise.
    public static func state(of task: SharedTask, in mode: SharedMode) -> SharedState {
        (mode == .individual ? task.myState : task.state) ?? .notStarted
    }

    /// Whether this member may tick the task: nobody completes another person's individual assignment.
    public static func canTick(_ list: SharedList, me: String?, task: SharedTask) -> Bool {
        guard list.role != .viewer else { return false }
        switch list.mode {
        case .collaborative: return true
        case .assigned: return canEdit(list.role) || (me != nil && task.assigneeUserId == me)
        case .individual: return task.myState != nil
        }
    }

    /// Whether this member writes comments: everyone but viewers; in individual lists the participant in their own
    /// thread and owners and editors (with progress access) in anyone's.
    public static func canComment(_ list: SharedList) -> Bool {
        list.mode == .individual ? list.role == .participant || seesAll(list) : list.role != .viewer
    }

    /// Whether the member has a thread for the task: one per task, or (individual) their own or the chosen participant's.
    public static func hasThread(_ list: SharedList, task: SharedTask, thread: String?) -> Bool {
        list.mode != .individual || (list.role == .participant && task.myState != nil) || (seesAll(list) && thread != nil)
    }

    // MARK: Invitation links (§3.3)

    /// The custom schemes that may carry an invitation: this app's own, the legacy one, and the Dev web page's.
    public static let linkSchemes: Set<String> = ["heygenda", "alondra1", "alondra1-dev"]
    /// The Web app hosts whose join page (`/shared/join#<code>`) may be opened by the app.
    public static let webHosts: Set<String> = ["app.heygenda.dev", "app.alondra1.dev"]

    static let tokenPattern = "^a1l_[A-Za-z0-9_-]{10,124}$"

    public static func isInviteToken(_ s: String) -> Bool { s.range(of: tokenPattern, options: .regularExpression) != nil }

    /// The invitation code in a link that opened the app: `heygenda://shared/join#<code>` (or `?token=`), the same
    /// with the legacy schemes, or the Web link from the email (`https://app.<env>/shared/join#<code>`, only after #).
    /// Anything else is not an invitation. Opening a link never joins: the app previews and asks.
    public static func inviteToken(from url: URL) -> String? {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false), let scheme = comps.scheme?.lowercased() else { return nil }
        let path = comps.path.hasSuffix("/") ? String(comps.path.dropLast()) : comps.path
        let ours = linkSchemes.contains(scheme) && comps.host?.lowercased() == "shared" && path == "/join"
        let web = scheme == "https" && webHosts.contains(comps.host?.lowercased() ?? "") && path == "/shared/join"
        guard ours || web else { return nil }
        let fromFragment = comps.fragment.flatMap { $0.isEmpty ? nil : $0 }
        let fromQuery = ours ? comps.queryItems?.first(where: { $0.name == "token" })?.value : nil
        guard let token = fromFragment ?? fromQuery, isInviteToken(token) else { return nil }
        return token
    }

    /// The invitation code from what was pasted: the code itself (a1l_…) or the whole link (the part after #).
    public static func token(fromPasted text: String) -> String? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: s), let t = inviteToken(from: url) { return t }
        let candidate = s.lastIndex(of: "#").map { String(s[s.index(after: $0)...]) } ?? s
        let t = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        return isInviteToken(t) ? t : nil
    }

    // MARK: Errors in plain language

    /// What to tell the person about a failed shared-list request (stable codes, never raw server text for the common ones).
    public static func message(for error: Error) -> String {
        guard let e = error as? APIError else { return "Something went wrong. Try again." }
        if e.isNetwork { return "This needs a connection. Try again when you're online." }
        switch e.code {
        case "ENTITLEMENT_REQUIRED", "PLAN_REQUIRED":
            return "Your plan doesn't include this. Shared lists themselves are free; attachments are not part of shared lists."
        case "LIMIT_REACHED":
            return "You've reached a limit for shared lists" + (e.message.isEmpty ? "." : ": " + e.message)
        case "RATE_LIMITED":
            return "Too many invitations were sent. Try again in an hour."
        case "INVITE_INVALID":
            return "This invitation is invalid, has expired, or was already used. Ask for a new one."
        case "INVITE_EMAIL_MISMATCH":
            return "This invitation was sent to another email address. Sign in with that address to accept it."
        case "ALREADY_MEMBER":
            return "This person is already a member of the list."
        case "OWNERSHIP_TRANSFER_REQUIRED":
            return "Make another member the owner, or delete the list, before you leave."
        case "FORBIDDEN":
            return "Your role in this list does not allow this."
        case "NOT_FOUND":
            return "This list or task is no longer available to you."
        case "VERSION_CONFLICT":
            return "This task changed on another device. Review the current version and try again."
        case "EMAIL_DELIVERY_FAILED":
            return "The invitation email could not be sent. Try again later."
        case "SHARED_LISTS_UNAVAILABLE":
            return "Shared lists are not available right now. Your own lists work as usual."
        case "VALIDATION_FAILED":
            return e.message.isEmpty ? "Check what you entered and try again." : e.message
        case "UNAUTHENTICATED", "REFRESH_INVALID", "REFRESH_REUSED":
            return "Sign in again to use shared lists."
        default:
            if e.status == 401 { return "Sign in again to use shared lists." }
            if e.status >= 500 || e.status == 429 { return "The Hey Genda cloud is busy. Try again in a moment." }
            return "Something went wrong. Try again."
        }
    }
}

// MARK: - API (no space header: access comes from list membership only)

public extension APIClient {
    internal static func seg(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_.~"))) ?? s
    }

    internal static func sharedPath(_ listId: String, _ rest: String = "") -> String { "/v1/shared-lists/" + seg(listId) + rest }

    func sharedLists() async throws -> JSONObject { try await call("GET", "/v1/shared-lists") }

    func createSharedList(id: String = UUID().uuidString.lowercased(), name: String, mode: SharedMode) async throws -> JSONObject {
        try await call("POST", "/v1/shared-lists", body: ["id": .string(id), "name": .string(name), "mode": .string(mode.rawValue)])
    }

    func sharedList(_ id: String) async throws -> JSONObject { try await call("GET", APIClient.sharedPath(id)) }
    func deleteSharedList(_ id: String) async throws { try await call("DELETE", APIClient.sharedPath(id)) }
    func renameSharedList(_ id: String, name: String) async throws -> JSONObject {
        try await call("PATCH", APIClient.sharedPath(id), body: ["name": .string(name)])
    }

    func sharedTasks(_ id: String, after: Int64) async throws -> JSONObject { try await call("GET", APIClient.sharedPath(id, "/tasks?after=\(after)")) }
    func sharedProgress(_ id: String) async throws -> JSONObject { try await call("GET", APIClient.sharedPath(id, "/progress")) }
    func sharedInvites(_ id: String) async throws -> JSONObject { try await call("GET", APIClient.sharedPath(id, "/invites")) }

    func inviteToSharedList(_ id: String, email: String, role: SharedRole) async throws -> JSONObject {
        try await call("POST", APIClient.sharedPath(id, "/invites"), body: ["email": .string(email), "role": .string(role.rawValue)])
    }
    func revokeSharedInvite(_ id: String, inviteId: String) async throws { try await call("DELETE", APIClient.sharedPath(id, "/invites/" + APIClient.seg(inviteId))) }

    func setSharedMember(_ id: String, userId: String, role: SharedRole? = nil, canViewProgress: Bool? = nil) async throws {
        var body: JSONObject = [:]
        body.put("role", role?.rawValue)
        body.put("can_view_progress", canViewProgress)
        try await call("PATCH", APIClient.sharedPath(id, "/members/" + APIClient.seg(userId)), body: body)
    }
    /// Removes a member (owner), or with the caller's own id leaves the list.
    func removeSharedMember(_ id: String, userId: String) async throws { try await call("DELETE", APIClient.sharedPath(id, "/members/" + APIClient.seg(userId))) }
    func transferSharedList(_ id: String, to userId: String) async throws { try await call("POST", APIClient.sharedPath(id, "/transfer"), body: ["user_id": .string(userId)]) }
    func muteSharedList(_ id: String, muted: Bool) async throws { try await call("PUT", APIClient.sharedPath(id, "/mute"), body: ["muted": .bool(muted)]) }

    func sharedNotificationPrefs() async throws -> JSONObject { try await call("GET", "/v1/shared-lists/notifications") }
    func setSharedNotificationPrefs(_ prefs: SharedNotificationPrefs) async throws -> JSONObject {
        try await call("PUT", "/v1/shared-lists/notifications", body: prefs.json)
    }

    /// The token always travels in the body, never in a URL.
    func previewSharedInvite(token: String) async throws -> JSONObject { try await call("POST", "/v1/shared-list-invites/preview", body: ["token": .string(token)]) }
    func acceptSharedInvite(token: String) async throws -> JSONObject { try await call("POST", "/v1/shared-list-invites/accept", body: ["token": .string(token)]) }
    func declineSharedInvite(token: String) async throws { try await call("POST", "/v1/shared-list-invites/decline", body: ["token": .string(token)]) }

    func createSharedTask(_ id: String, body: JSONObject) async throws -> JSONObject { try await call("POST", APIClient.sharedPath(id, "/tasks"), body: body) }
    func updateSharedTask(_ id: String, taskId: String, baseVersion: Int64, content: JSONObject, assignee: String?) async throws -> JSONObject {
        var body: JSONObject = ["base_version": .int(baseVersion), "task": .object(content)]
        if let assignee { body["assignee_user_id"] = .string(assignee) }
        return try await call("PATCH", APIClient.sharedPath(id, "/tasks/" + APIClient.seg(taskId)), body: body)
    }
    func deleteSharedTask(_ id: String, taskId: String) async throws { try await call("DELETE", APIClient.sharedPath(id, "/tasks/" + APIClient.seg(taskId))) }
    func setSharedTaskState(_ id: String, taskId: String, state: SharedState, userId: String? = nil, reason: String? = nil) async throws -> JSONObject {
        var body: JSONObject = ["state": .string(state.rawValue)]
        body.put("user_id", userId)
        body.put("reason", reason)
        return try await call("PUT", APIClient.sharedPath(id, "/tasks/" + APIClient.seg(taskId) + "/state"), body: body)
    }
    func publishSharedTask(_ id: String, taskId: String, to: [String]) async throws {
        try await call("POST", APIClient.sharedPath(id, "/tasks/" + APIClient.seg(taskId) + "/publish"), body: ["publish_to": .array(to.map(JSONValue.string))])
    }

    func sharedComments(_ id: String, taskId: String, thread: String?) async throws -> JSONObject {
        try await call("GET", APIClient.sharedPath(id, "/tasks/" + APIClient.seg(taskId) + "/comments") + (thread.map { "?user_id=" + APIClient.seg($0) } ?? ""))
    }
    func addSharedComment(_ id: String, taskId: String, body: JSONObject) async throws -> JSONObject {
        try await call("POST", APIClient.sharedPath(id, "/tasks/" + APIClient.seg(taskId) + "/comments"), body: body)
    }
    func deleteSharedComment(_ id: String, taskId: String, commentId: String) async throws {
        try await call("DELETE", APIClient.sharedPath(id, "/tasks/" + APIClient.seg(taskId) + "/comments/" + APIClient.seg(commentId)))
    }
}
