import Foundation
import HeyGendaKit
import Observation

/// The shared lists as the screens see them (AL1-SPEC-0010 §3): snapshots of the account's offline copy
/// (``SharedListsRepository``), refreshed from the cloud, and the invitation opened from a link. Signed in is enough:
/// shared lists need no paid plan and no Cloud Sync. Errors are told in plain language (``SharedListRules/message(for:)``).
@MainActor
@Observable
public final class SharedListsModel {
    @ObservationIgnored weak var app: AppModel?
    @ObservationIgnored private var repository: SharedListsRepository?

    public private(set) var lists: [SharedList] = []
    public private(set) var copies: [String: SharedListCopy] = [:]
    public private(set) var threads: [String: [SharedComment]] = [:]
    /// The last request could not reach the cloud: the screens show this device's copy.
    public private(set) var offline = false
    /// Ticks, tasks and comments waiting to be sent.
    public private(set) var pendingCount = 0
    /// Queued changes the server refused (access ended, role changed), said once.
    public private(set) var notices: [String] = []
    public private(set) var lastSynced: Date?
    /// Shared lists cannot be used now (for example the server has them turned off); the copy stays readable.
    public private(set) var problem: String?
    public private(set) var refreshing = false

    /// An invitation code from a link or a paste, waiting to be previewed.
    public var invite: String?
    /// The invitation sheet is showing (otherwise the navigation shows "Invitation waiting").
    public var presentingInvite = false
    /// A list to open in the navigation (after joining or creating it).
    public var openRequest: String?

    public init() {}

    func repo() -> SharedListsRepository? {
        guard let app, app.api.signedIn, let user = app.api.session?.userId, !user.isEmpty else { return nil }
        if let r = repository, r.store === app.workspace.store, r.account == user { return r }
        let r = SharedListsRepository(api: app.api, store: app.workspace.store, account: user)
        repository = r
        return r
    }

    /// Forgets the in-memory state (another account, another partition, signed out). The stored copy is untouched.
    public func reset() {
        repository = nil
        lists = []; copies = [:]; threads = [:]; notices = []
        offline = false; pendingCount = 0; lastSynced = nil; problem = nil
    }

    public func list(_ id: String) -> SharedList? { copies[id]?.list ?? lists.first { $0.id == id } }

    /// One line under the lists: offline with the age of the copy, or changes waiting.
    public var statusLine: String? {
        if let problem { return problem }
        var parts: [String] = []
        if offline {
            parts.append(lastSynced.map { "Offline. Showing this device's copy from \($0.formatted(date: .abbreviated, time: .shortened))." }
                         ?? "Offline. Showing this device's copy.")
        }
        if pendingCount > 0 { parts.append(pendingCount == 1 ? "1 change waits to sync." : "\(pendingCount) changes wait to sync.") }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    func ensureEndpoints() async -> Bool {
        guard let app else { return false }
        do { try await app.ensureEndpoints(); return true } catch { offline = true; return false }
    }

    private func publish(_ r: SharedListsRepository) async {
        lists = await r.cachedLists()
        offline = await r.offline
        pendingCount = await r.pendingCount()
        notices = await r.notices()
        lastSynced = await r.lastSynced()
        for id in copies.keys { copies[id] = await r.cached(id) }
    }

    /// Shows the copy at once, then refreshes the lists from the cloud.
    public func refresh() async {
        guard let r = repo() else { return }
        await publish(r)
        guard await ensureEndpoints() else { return }
        refreshing = true
        defer { refreshing = false }
        do {
            _ = try await r.refreshLists()
            problem = nil
        } catch {
            problem = SharedListRules.message(for: error)
        }
        await publish(r)
        // The open count in the navigation: refresh the lists already opened on this device.
        for l in lists where copies[l.id] == nil {
            if let c = await r.cached(l.id) { copies[l.id] = c }
        }
    }

    /// Shows the cached list at once, then refreshes it. A list the account lost leaves this device.
    public func refresh(_ listId: String) async {
        guard let r = repo() else { return }
        copies[listId] = await r.cached(listId)
        guard await ensureEndpoints() else { return }
        do {
            let c = try await r.refresh(listId)
            copies[listId] = c
            if c == nil { show("This list is no longer shared with you.") }
        } catch {
            show(SharedListRules.message(for: error))
        }
        await publish(r)
    }

    public func thread(_ listId: String, _ taskId: String, _ thread: String?) -> [SharedComment]? {
        threads[SharedListsRepository.threadKey(listId, taskId, thread)]
    }

    public func refreshThread(_ listId: String, taskId: String, thread: String?) async {
        guard let r = repo() else { return }
        let key = SharedListsRepository.threadKey(listId, taskId, thread)
        threads[key] = await r.cachedThread(listId, taskId: taskId, thread: thread)
        guard await ensureEndpoints() else { return }
        do { threads[key] = try await r.refreshThread(listId, taskId: taskId, thread: thread) }
        catch { show(SharedListRules.message(for: error)) }
        offline = await r.offline
    }

    func show(_ message: String) { app?.show(message) }

    /// Runs an online-only action; failures are said in plain language. Returns whether it worked.
    @discardableResult
    func run(_ body: (SharedListsRepository) async throws -> Void) async -> Bool {
        guard let r = repo() else { show("Sign in to use shared lists."); return false }
        guard await ensureEndpoints() else { show("This needs a connection. Try again when you're online."); return false }
        do { try await body(r); return true } catch { show(SharedListRules.message(for: error)); return false }
    }

    // MARK: Changes that work offline

    public func setState(_ list: SharedList, _ task: SharedTask, _ state: SharedState) async {
        guard let r = repo() else { return }
        _ = await ensureEndpoints()
        await r.setState(list.id, taskId: task.id, state: state)
        await afterQueued(r, list.id)
    }

    public func addTask(_ list: SharedList, title: String, dueDate: CalendarDate? = nil, repeats: Frequency? = nil, assignee: String? = nil) async {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let r = repo() else { return }
        _ = await ensureEndpoints()
        await r.addTask(to: list, title: clean, dueDate: dueDate, repeats: repeats, assignee: assignee)
        await afterQueued(r, list.id)
    }

    public func addComment(_ list: SharedList, _ task: SharedTask, text: String, submission: Bool, thread: String?) async {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let r = repo() else { return }
        _ = await ensureEndpoints()
        await r.addComment(list.id, taskId: task.id, text: clean, submission: submission, thread: thread)
        threads[SharedListsRepository.threadKey(list.id, task.id, thread)] = await r.cachedThread(list.id, taskId: task.id, thread: thread)
        await afterQueued(r, list.id)
    }

    private func afterQueued(_ r: SharedListsRepository, _ listId: String) async {
        offline = await r.offline
        if !offline, (try? await r.refresh(listId)) != nil {}
        copies[listId] = await r.cached(listId)
        pendingCount = await r.pendingCount()
        notices = await r.notices()
    }

    public func dismissNotices() async {
        await repo()?.dismissNotices()
        notices = []
    }

    // MARK: Online only

    public func create(name: String, mode: SharedMode) async -> SharedList? {
        var created: SharedList?
        await run { created = try await $0.create(name: name, mode: mode) }
        if let created { lists = await repo()?.cachedLists() ?? lists; openRequest = created.id; app?.track(.sharedListCreated(mode)) }
        return created
    }

    public func updateTask(_ list: SharedList, _ task: SharedTask, content: JSONObject, assignee: String?) async -> Bool {
        let ok = await run { try await $0.updateTask(list.id, task: task, content: content, assignee: assignee) }
        if let r = repo() { copies[list.id] = await r.cached(list.id) }
        return ok
    }

    public func deleteTask(_ list: SharedList, _ task: SharedTask) async {
        if await run({ try await $0.deleteTask(list.id, taskId: task.id) }) { await refresh(list.id) }
    }

    public func publishToEveryone(_ list: SharedList, _ task: SharedTask) async {
        if await run({ try await $0.api.publishSharedTask(list.id, taskId: task.id, to: ["all"]) }) {
            show("Published to everyone in the list.")
            await refresh(list.id)
        }
    }

    public func askForCorrections(_ list: SharedList, _ task: SharedTask, userId: String, reason: String) async {
        if await run({ try await $0.askForCorrections(list.id, taskId: task.id, userId: userId, reason: reason) }) {
            show("Their task is open again, with your reason in the thread.")
            await refreshThread(list.id, taskId: task.id, thread: userId)
            await refresh(list.id)
        }
    }

    public func deleteComment(_ list: SharedList, _ task: SharedTask, _ comment: SharedComment, thread: String?) async {
        if await run({ try await $0.deleteComment(list.id, taskId: task.id, commentId: comment.id, thread: thread) }) {
            await refreshThread(list.id, taskId: task.id, thread: thread)
        }
    }

    public func invite(_ list: SharedList, email: String, role: SharedRole) async -> Bool {
        let ok = await run { try await $0.invite(list.id, email: email, role: role) }
        if ok {
            show("Invitation sent to \(email.trimmingCharacters(in: .whitespacesAndNewlines)). It works for 7 days.")
            await refresh(list.id)
        }
        return ok
    }

    public func revoke(_ list: SharedList, _ invite: SharedInvite) async {
        if await run({ try await $0.api.revokeSharedInvite(list.id, inviteId: invite.id) }) { await refresh(list.id) }
    }

    public func setRole(_ list: SharedList, _ member: SharedMember, _ role: SharedRole) async {
        if await run({ try await $0.api.setSharedMember(list.id, userId: member.userId, role: role) }) { await refresh(list.id) }
    }

    public func setCanViewProgress(_ list: SharedList, _ member: SharedMember, _ on: Bool) async {
        if await run({ try await $0.api.setSharedMember(list.id, userId: member.userId, canViewProgress: on) }) { await refresh(list.id) }
    }

    public func makeOwner(_ list: SharedList, _ member: SharedMember) async {
        if await run({ try await $0.api.transferSharedList(list.id, to: member.userId) }) {
            show("\(member.label) is now the owner. You are an editor.")
            await refresh(list.id)
        }
    }

    public func remove(_ list: SharedList, _ member: SharedMember) async {
        if await run({ try await $0.api.removeSharedMember(list.id, userId: member.userId) }) { await refresh(list.id) }
    }

    /// Leaves the list (not the owner, who makes someone else the owner first or deletes it).
    public func leave(_ list: SharedList) async -> Bool {
        guard let me = app?.api.session?.userId else { return false }
        let ok = await run { try await $0.leave(list.id, myUserId: me) }
        if ok { copies[list.id] = nil; lists.removeAll { $0.id == list.id }; show("You left “\(list.name)”.") }
        return ok
    }

    public func delete(_ list: SharedList) async -> Bool {
        let ok = await run { try await $0.delete(list.id) }
        if ok { copies[list.id] = nil; lists.removeAll { $0.id == list.id }; show("“\(list.name)” was deleted for everyone.") }
        return ok
    }

    public func setMuted(_ listId: String, _ muted: Bool) async {
        if await run({ try await $0.setMuted(listId, muted) }), let r = repo() {
            lists = await r.cachedLists()
            copies[listId] = await r.cached(listId)
            show(muted ? "Emails for this list are muted." : "You'll get emails for this list again.")
        }
    }

    public func notificationPrefs() async -> SharedNotificationPrefs? {
        var prefs: SharedNotificationPrefs?
        await run { prefs = try await $0.notificationPrefs() }
        return prefs
    }

    /// Saves the preferences with this device's time zone (the morning "due today" email follows it).
    public func save(_ prefs: SharedNotificationPrefs) async -> Bool {
        var p = prefs
        p.timeZone = TimeZone.current.identifier
        return await run { _ = try await $0.saveNotificationPrefs(p) }
    }

    // MARK: Invitations

    public func showInvite(_ token: String) { invite = token; presentingInvite = true }

    public func preview(_ token: String) async throws -> SharedInvitePreview {
        guard let r = repo() else { throw WorkspaceError("Sign in again to use shared lists.") }
        guard await ensureEndpoints() else { throw APIError.network() }
        return try await r.preview(token: token)
    }

    public func accept(_ token: String) async -> SharedList? {
        var joined: SharedList?
        await run { joined = try await $0.accept(token: token) }
        if let joined {
            invite = nil
            app?.track(.sharedListJoined)
            if let r = repo() { lists = await r.cachedLists() }
            openRequest = joined.id
            show("You joined “\(joined.name)”.")
        }
        return joined
    }

    public func decline(_ token: String) async -> Bool {
        let ok = await run { try await $0.decline(token: token) }
        if ok { invite = nil; show("Invitation declined.") }
        return ok
    }

    /// Before signing out: sends what it can, then deletes this device's copy of the shared lists.
    public func forgetThisDevice() async {
        if let r = repo() {
            if (try? await app?.ensureEndpoints()) != nil {}
            await r.forgetThisDevice()
        }
        reset()
        invite = nil
    }
}
