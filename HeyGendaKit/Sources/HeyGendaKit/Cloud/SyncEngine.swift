import Foundation
import GRDB

/// Sync states shown to the user (same names as Windows and Android).
public enum SyncState: String, Sendable {
    case localOnly, signInRequired, planRequired, readyOff, bootstrapping, syncing, synced, offline, paused
    case authRequired, readOnlyPlan, conflict, errorRetryable, errorPermanent
}

public struct SyncStatus: Sendable, Equatable {
    public var state: SyncState
    public var lastSynced: Date?
    public var message: String?
    public init(state: SyncState = .localOnly, lastSynced: Date? = nil, message: String? = nil) {
        self.state = state; self.lastSynced = lastSynced; self.message = message
    }
}

public struct MergePreview: Sendable {
    public let localTasks: Int, localLists: Int, localNotes: Int, localEvents: Int
}

/// Optional Cloud Sync (ADR 0005). The local database stays the source of the UI; this replicates changes.
/// Push first (durable outbox), then pull (ordered change feed); a pulled change never overwrites an item with
/// unsent local edits. Conflicts keep both versions: the server copy under the original id, the local version as a
/// conflict copy, plus a Sync issues entry. Nothing here ever deletes local data because of a server error.
public actor SyncEngine {
    let workspace: Workspace
    let api: APIClient
    var store: Store { workspace.store }
    public private(set) var status = SyncStatus()
    public var onStatus: (@Sendable (SyncStatus) -> Void)?

    static let cursorKey = "sync.cursor"
    static let maxPushBytes = 6 << 20
    static let maxDownloads = 100

    public init(workspace: Workspace, api: APIClient) {
        self.workspace = workspace
        self.api = api
    }

    public func setStatusHandler(_ handler: @escaping @Sendable (SyncStatus) -> Void) { onStatus = handler }

    /// False while the Notes module is off on this device (Todo-first desktop spec; always on iOS, where notes are not
    /// shown): pictures of notes are not downloaded. Note records still arrive with the tasks (one change feed, so nothing
    /// is skipped or lost); their pictures download once Notes is on again.
    public private(set) var notesActive = true
    public func setNotesActive(_ active: Bool) { notesActive = active }

    private func set(_ state: SyncState, _ message: String? = nil, synced: Bool = false) {
        status = SyncStatus(state: state, lastSynced: synced ? Date() : status.lastSynced, message: message)
        onStatus?(status)
    }

    // MARK: - Enable / pause

    public func preview() -> MergePreview {
        let c = store.counts()
        return MergePreview(localTasks: c[.task] ?? 0, localLists: c[.list] ?? 0, localNotes: c[.note] ?? 0, localEvents: c[.event] ?? 0)
    }

    /// First sync for the session's space, after the user confirmed the merge preview: download the cloud copy, merge
    /// it (nothing replaced or deleted), queue everything local the cloud does not have, then sync.
    @discardableResult
    public func enable(tenantId: String) async -> SyncStatus {
        set(.bootstrapping)
        guard var s = api.session else { set(.signInRequired); return status }
        s.tenantId = tenantId
        s.syncEnabled = true
        api.session = s
        store.setValue("1", for: Store.recordsChangesKey)
        do {
            try await bootstrap(tenantId)
        } catch let e as APIError {
            return fail(e)
        } catch {
            return fail(APIError.network())
        }
        return await syncNow()
    }

    /// Stops syncing on this device. Local data stays; queued changes stay queued for a later re-enable.
    public func pause() {
        if var s = api.session { s.syncEnabled = false; api.session = s }
        set(.paused)
    }

    // MARK: - Sync now

    /// The run in progress. Runs never overlap: the actor is re-entrant at every `await`, so a scheduled sync and
    /// "Sync now" could otherwise push the same queue twice and report each other's state.
    private var running: Task<SyncStatus, Never>?

    /// One sync run. A call made while another run is in progress waits for it and then runs once more, so changes
    /// made in the meantime are sent too. The run clears `running` itself before it ends, so a waiter never finds a
    /// finished run still marked as running.
    @discardableResult
    public func syncNow() async -> SyncStatus {
        while let r = running { _ = await r.value }
        let t = Task { () -> SyncStatus in
            let s = await self.runOnce()
            self.running = nil
            return s
        }
        running = t
        return await t.value
    }

    private func runOnce() async -> SyncStatus {
        guard api.configured else { set(.localOnly); return status }
        guard let s = api.session, api.signedIn else { set(.signInRequired); return status }
        guard let tenant = s.tenantId else { set(.readyOff); return status }
        guard s.syncEnabled else { set(.paused); return status }
        set(.syncing)
        do {
            try await push(tenant)
            try await pull(tenant)
            try mergeDuplicateTags()
            try await downloadPictures(tenant)
            // Conflict copies are created while pushing, and each task change carries one completion record (history
            // made before Cloud Sync included): send what is waiting in this same run, in a bounded number of rounds.
            var rounds = 0
            while rounds < 20, store.outbox().contains(where: { !$0.attempted }) { try await push(tenant); rounds += 1 }
            let waiting = store.outbox().count
            set(.synced, waiting > 0 ? "\(waiting) changes still waiting" : nil, synced: true)
        } catch let e as APIError {
            return fail(e)
        } catch {
            return fail(APIError.network())
        }
        return status
    }

    @discardableResult
    private func fail(_ e: APIError) -> SyncStatus {
        if e.isNetwork {
            set(.offline, "Offline. Changes are saved on this device and will sync later.")
        } else if e.code == "ENTITLEMENT_REQUIRED" {
            let readOnly = e.body?.string("entitlement_state") == "read_only"
            set(readOnly ? .readOnlyPlan : .planRequired,
                readOnly ? "The plan ended: cloud data is read-only. New changes stay on this device." : "Cloud Sync needs a paid plan for this space. Your data stays on this device.")
        } else if e.code == "UNAUTHENTICATED" || e.code == "REFRESH_INVALID" || e.code == "REFRESH_REUSED" || e.status == 401 {
            set(.authRequired, "Sign in again to resume Cloud Sync. Nothing was deleted.")
        } else if e.code == "TENANT_NOT_FOUND" {
            if var s = api.session { s.syncEnabled = false; api.session = s }
            set(.errorPermanent, "You no longer have access to this space. Sync stopped; your local data is kept.")
        } else if e.status >= 500 || e.status == 429 || e.status == 408 {
            set(.errorRetryable, "The cloud is busy. Hey Genda will retry.")
        } else {
            set(.errorPermanent, e.message)
        }
        return status
    }

    // MARK: - Bootstrap

    func bootstrap(_ tenant: String) async throws {
        var pageToken: String?
        var cursor = ""
        var remoteIds: [Kind: Set<String>] = [:]
        repeat {
            let path = "/v1/sync/bootstrap?limit=500" + (pageToken.map { "&page_token=" + ($0.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? $0) } ?? "")
            let page = try await api.call("GET", path, tenant: tenant)
            cursor = page.string("cursor") ?? ""
            let items = (page.array("items") ?? []).compactMap(\.object)
            try store.write { db in
                for item in items {
                    if let k = item.string("resource_type").flatMap(Kind.init(rawValue:)), let id = item.string("resource_id") { remoteIds[k, default: []].insert(id) }
                    try self.applyUpsert(item, merging: true, in: db)
                }
            }
            pageToken = page.string("next_page_token")
        } while pageToken != nil

        try store.write { db in
            try self.adoptRemoteDefaultList(in: db)
            // Everything local the cloud does not have yet goes up as a create.
            for kind in Kind.allCases {
                for r in try Store.records(kind, in: db) where r.version == nil && !(remoteIds[kind]?.contains(r.id) ?? false) {
                    if kind == .tagLink, TagLink(json: r.json).removed { continue }
                    try Store.enqueue(kind, r.id, in: db)
                }
            }
            try Store.setValue(cursor, for: SyncEngine.cursorKey, in: db)
        }
    }

    /// The cloud has one default list per person. A local default list that never synced hands its tasks over.
    func adoptRemoteDefaultList(in db: Database) throws {
        let lists = try Store.records(.list, in: db)
        guard let remoteDefault = lists.first(where: { TaskList(json: $0.json).isDefault && $0.version != nil }) else { return }
        for local in lists where TaskList(json: local.json).isDefault && local.version == nil && local.id != remoteDefault.id {
            for t in try Store.records(.task, in: db) where TodoTask(json: t.json).listId == local.id {
                var task = TodoTask(json: t.json)
                task.listId = remoteDefault.id
                task.modifiedUtc = Date()
                try Store.put(.task, task.json, in: db, record: t.version != nil)
            }
            try Store.tombstone(.list, local.id, in: db, record: false)
            try db.execute(sql: "DELETE FROM outbox WHERE kind = 'list' AND id = ?", arguments: [local.id])
        }
    }

    // MARK: - Push

    /// mutation id -> completion record id sent with it (append_completion).
    private var sentCompletions: [String: String] = [:]

    func push(_ tenant: String) async throws {
        let pending = store.outbox().sorted { ($0.kind.pushOrder, $0.seq) < ($1.kind.pushOrder, $1.seq) }
        var batch: [(OutboxRow, JSONObject)] = []
        var bytes = 0
        for row in pending {
            guard let mutation = try mutation(for: row) else {
                try store.write { try Store.completeOutbox(row.kind, row.id, mutationId: row.mutationId, in: $0) }
                continue
            }
            if row.kind == .note { try await uploadPictures(tenant, mutation) }
            if row.kind == .task { try await uploadTaskFiles(tenant, mutation) }
            let size = JSONValue.object(mutation).data().count
            if !batch.isEmpty && (batch.count >= 100 || bytes + size > SyncEngine.maxPushBytes) {
                try await send(tenant, batch); batch = []; bytes = 0
            }
            batch.append((row, mutation)); bytes += size
        }
        if !batch.isEmpty { try await send(tenant, batch) }
    }

    private func send(_ tenant: String, _ mutations: [(OutboxRow, JSONObject)]) async throws {
        try store.write { db in
            for (row, _) in mutations { try db.execute(sql: "UPDATE outbox SET attempted = 1 WHERE seq = ?", arguments: [row.seq]) }
        }
        let response = try await api.call("POST", "/v1/sync/push", body: ["mutations": .array(mutations.map { .object($0.1) })], tenant: tenant)
        let results = (response.array("results") ?? []).compactMap(\.object)
        for (i, result) in results.enumerated() where i < mutations.count {
            try handle(mutations[i].0, result)
        }
    }

    /// create, patch (merge patch from the last server copy) or delete for the item's current local state.
    func mutation(for row: OutboxRow) throws -> JSONObject? {
        guard let r = store.record(row.kind, row.id) else { return nil }
        let local = Wire.outgoing(row.kind, r.json)
        var m: JSONObject = ["mutation_id": .string(row.mutationId), "resource_type": .string(row.kind.rawValue), "resource_id": .string(row.id)]
        switch (r.version, r.deletedUtc != nil) {
        case (nil, true):
            return nil // created and deleted before it ever synced
        case (nil, false):
            m["action"] = "create"; m["resource"] = .object(local)
        case (let v?, true):
            m["action"] = "delete"; m["base_version"] = .int(v)
        case (let v?, false):
            m["action"] = "patch"; m["base_version"] = .int(v)
            m["changes"] = .object(Wire.diff(remote: r.remote, local: local))
            // One completion record per task change, appended by the server in the same transaction.
            if row.kind == .task, let c = try store.read({ db in
                try String.fetchOne(db, sql: "SELECT json FROM completions WHERE task_id = ? AND sent = 0 ORDER BY rowid LIMIT 1", arguments: [row.id])
            }), let obj = (try? JSONValue.parse(c))?.object {
                m["append_completion"] = .object(obj)
                sentCompletions[row.mutationId] = obj.string("id")
            }
        }
        return m
    }

    private func handle(_ row: OutboxRow, _ result: JSONObject) throws {
        switch result.string("status") {
        case "applied":
            try store.write { db in
                if let record = result.object("record") { try self.applyRecord(row.kind, record, force: true, in: db) }
                try Store.completeOutbox(row.kind, row.id, mutationId: row.mutationId, in: db)
                if let cid = self.sentCompletions.removeValue(forKey: row.mutationId) {
                    try db.execute(sql: "UPDATE completions SET sent = 1 WHERE id = ?", arguments: [cid])
                }
                // More completions waiting: send the next one with another change.
                if row.kind == .task,
                   try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM completions WHERE task_id = ? AND sent = 0", arguments: [row.id]) ?? 0 > 0,
                   try Store.record(.task, row.id, in: db)?.deletedUtc == nil {
                    try Store.enqueue(.task, row.id, in: db)
                }
            }
        case "conflict":
            try store.write { db in
                if try self.adoptOwnEarlierCreate(row, result, in: db) { return }
                try self.keepBoth(row, current: result.object("current"), currentDeleted: result.bool("current_deleted") == true, in: db)
                try Store.completeOutbox(row.kind, row.id, mutationId: row.mutationId, in: db)
            }
        default:
            try store.write { db in
                // Tags: a duplicate name (merged after the pull) or a link to something gone. Nothing for the user to do.
                if row.kind != .tag && row.kind != .tagLink {
                    let message = result.string("message") ?? "The cloud did not accept this change."
                    try Store.addIssue(row.kind, row.id, title: try self.title(row.kind, row.id, in: db),
                                       message: "Not synced: \(message) It is still on this device.", in: db)
                }
                try Store.completeOutbox(row.kind, row.id, mutationId: row.mutationId, in: db)
            }
        }
    }

    /// A create answered "already exists" for an item that never synced here, where the cloud's copy is the one this
    /// device created (same id and creation time): an earlier push was applied but its answer was lost (a dropped
    /// connection mid-merge, AL1-SPEC-0011 MIG-06), and the item was edited since, so the retry got a new mutation id.
    /// The cloud copy becomes the base and the local edits go up as a patch: no conflict copy, no duplicate.
    func adoptOwnEarlierCreate(_ row: OutboxRow, _ result: JSONObject, in db: Database) throws -> Bool {
        guard result.string("code") == "ALREADY_EXISTS", let current = result.object("current"), let version = current.int("version"),
              let remote = current.object(row.kind.envelopeKey),
              let mine = try Store.record(row.kind, row.id, in: db), mine.version == nil, mine.deletedUtc == nil,
              let created = mine.json.string("createdUtc"), remote.string("createdUtc") == created else { return false }
        try Store.setSynced(row.kind, row.id, version: version, remote: remote, in: db)
        try Store.completeOutbox(row.kind, row.id, mutationId: row.mutationId, in: db)
        if Wire.diff(remote: remote, local: Wire.outgoing(row.kind, mine.json)).isEmpty == false { try Store.enqueue(row.kind, row.id, in: db) }
        return true
    }

    func title(_ kind: Kind, _ id: String, in db: Database) throws -> String {
        guard let r = try Store.record(kind, id, in: db) else { return "Item" }
        switch kind {
        case .note: return Note(json: r.json).displayTitle
        case .list, .group, .noteFolder, .tag: return r.json.string("name") ?? "Item"
        default: return r.json.string("title") ?? "Item"
        }
    }

    /// Both sides changed. The server copy takes the original id (every device converges); the local version is saved
    /// as a new item "(conflict copy)" and queued, so no edit is lost.
    func keepBoth(_ row: OutboxRow, current: JSONObject?, currentDeleted: Bool, in db: Database) throws {
        let now = Date()
        let copyId = Ids.newId()
        var noteCopy: String?
        var report = true
        var mergedFiles: [JSONValue]?
        let itemTitle = try title(row.kind, row.id, in: db)
        let mine = try Store.record(row.kind, row.id, in: db).flatMap { $0.deletedUtc == nil ? $0 : nil }
        let remoteExists = current != nil && !currentDeleted
        switch row.kind {
        case .task:
            if let mine {
                let local = Wire.outgoing(.task, mine.json)
                let remoteFiles = current?.object("task")?.array("attachments")
                if remoteExists {
                    let merged = AttachmentMerge.merge(base: mine.remote?.array("attachments"), local: local.array("attachments"), remote: remoteFiles)
                    mergedFiles = AttachmentMerge.sameIds(merged, remoteFiles) ? nil : merged
                }
                report = !remoteExists || mine.remote == nil || differsBeyondAttachments(mine.remote!, local)
                if report {
                    var copy = TodoTask(json: mine.json)
                    copy.json["id"] = .string(copyId)
                    copy.title = String((copy.title + NoteMerge.conflictSuffix).prefix(TodoTask.titleMax))
                    if remoteExists { copy.json["attachments"] = [] }
                    copy.json["createdUtc"] = Instant.json(now); copy.modifiedUtc = now
                    try Store.put(.task, copy.json, in: db)
                }
            }
        case .note:
            if let mine {
                var copy = Note(json: mine.json)
                copy.json["id"] = .string(copyId)
                copy.title = String((Note(json: mine.json).displayTitle + NoteMerge.conflictSuffix).prefix(500))
                copy.json["createdUtc"] = Instant.json(now); copy.modifiedUtc = now
                try Store.put(.note, copy.json, in: db)
                noteCopy = copyId
            }
        case .event:
            if let mine {
                var copy = CalendarEvent(json: mine.json)
                copy.json["id"] = .string(copyId)
                copy.title = String((copy.title + NoteMerge.conflictSuffix).prefix(500))
                copy.json["createdUtc"] = Instant.json(now); copy.json["modifiedUtc"] = Instant.json(now)
                try Store.put(.event, copy.json, in: db)
            }
        case .list, .noteFolder, .group:
            break // containers: the server version wins; contents keep their ids
        case .tag, .tagLink:
            report = false
        }
        if let current, !currentDeleted { try applyRecord(row.kind, current, force: true, in: db) }
        if currentDeleted { try Store.tombstone(row.kind, row.id, in: db, record: false) }
        if let files = mergedFiles, let r = try Store.record(.task, row.id, in: db) {
            var json = r.json
            json["attachments"] = .array(files)
            try Store.put(.task, json, in: db)
        }
        if report {
            try Store.addIssue(row.kind, row.id, title: itemTitle,
                               message: currentDeleted ? "It was deleted on another device while you edited it here. Your version was kept as a conflict copy."
                                   : "It was changed on another device too. The other version is shown; yours was kept as a conflict copy.",
                               copyId: noteCopy, in: db)
        }
    }

    /// True when two task objects differ in more than attachments (and the modified time, which every edit changes).
    func differsBeyondAttachments(_ a: JSONObject, _ b: JSONObject) -> Bool {
        Set(a.keys).union(b.keys).subtracting(["attachments", "modifiedUtc"]).contains { !JSONValue.sameValue(a[$0], b[$0]) }
    }

    // MARK: - Pull

    func pull(_ tenant: String) async throws {
        guard var cursor = store.value(SyncEngine.cursorKey), !cursor.isEmpty else { return try await bootstrap(tenant) }
        while true {
            let page: JSONObject
            do {
                let c = cursor.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? cursor
                page = try await api.call("GET", "/v1/sync/changes?limit=500&cursor=" + c, tenant: tenant)
            } catch let e as APIError where e.code == "CURSOR_EXPIRED" || e.code == "INVALID_CURSOR" {
                // Too old: download everything again and merge; unsent local changes stay queued.
                return try await bootstrap(tenant)
            }
            let changes = (page.array("changes") ?? []).compactMap(\.object)
            let next = page.string("cursor") ?? cursor
            try store.write { db in
                for change in changes {
                    switch change.string("action") {
                    case "upsert": try self.applyUpsert(change, merging: false, in: db)
                    case "delete": try self.applyDelete(change, in: db)
                    default: break
                    }
                }
                try Store.setValue(next, for: SyncEngine.cursorKey, in: db) // the cursor moves with the changes
            }
            cursor = next
            if page.bool("has_more") != true { break }
        }
    }

    func dirty(_ kind: Kind, _ id: String, in db: Database) throws -> Bool {
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM outbox WHERE kind = ? AND id = ?", arguments: [kind.rawValue, id]) ?? 0 > 0
    }

    func applyUpsert(_ item: JSONObject, merging: Bool, in db: Database) throws {
        guard let type = item.string("resource_type") else { return }
        if type == "completion" {
            if let r = item.object("record") { try Store.addCompletion(CompletionRecord(json: r), sent: true, in: db) }
            return
        }
        guard let kind = Kind(rawValue: type), let record = item.object("record"), let id = record.string("id") else { return }
        if try dirty(kind, id, in: db) {
            // Local edits win the race here and are pushed; a real conflict is then reported by the server.
            if merging, let v = record.int("version") {
                try Store.setSynced(kind, id, version: v, remote: record.object(kind.envelopeKey), in: db)
            }
            return
        }
        if merging, try keepNeverSyncedLocal(kind, record, in: db) { return }
        try applyRecord(kind, record, force: false, in: db)
    }

    /// First merge (bootstrap): the cloud has an item under the id of one made here that never synced. The local
    /// version is never silently replaced (AL1-SPEC-0011 MIG-05): the same object this device created earlier (same
    /// creation time, edited since its create was applied) keeps its edits as a patch; a different object with that id
    /// is kept as a conflict copy and reported, and the cloud's version takes the id. Returns true when handled here.
    func keepNeverSyncedLocal(_ kind: Kind, _ record: JSONObject, in db: Database) throws -> Bool {
        guard let version = record.int("version"), let remote = record.object(kind.envelopeKey), let id = remote.string("id"),
              let mine = try Store.record(kind, id, in: db), mine.version == nil, mine.deletedUtc == nil else { return false }
        let local = Wire.outgoing(kind, mine.json)
        let differs = Set(local.keys).union(remote.keys).subtracting(["modifiedUtc"]).contains { !JSONValue.sameValue(local[$0], remote[$0]) }
        guard differs else { return false }
        if let created = local.string("createdUtc"), remote.string("createdUtc") == created {
            try Store.setSynced(kind, id, version: version, remote: remote, in: db)
            try Store.enqueue(kind, id, in: db)
            return true
        }
        let now = Date(), copyId = Ids.newId()
        var copy = mine.json
        copy["id"] = .string(copyId)
        copy["createdUtc"] = Instant.json(now); copy["modifiedUtc"] = Instant.json(now)
        let itemTitle = try title(kind, id, in: db)
        switch kind {
        case .task: copy["title"] = .string(String((itemTitle + NoteMerge.conflictSuffix).prefix(TodoTask.titleMax)))
        case .note, .event: copy["title"] = .string(String((itemTitle + NoteMerge.conflictSuffix).prefix(500)))
        default: return false // containers and tags: the cloud's version wins; their contents keep their ids
        }
        try Store.put(kind, copy, in: db)
        try Store.addIssue(kind, id, title: itemTitle,
                           message: "The cloud already had a different item with the same id. The cloud's version is shown; yours was kept as a conflict copy.",
                           copyId: kind == .note ? copyId : nil, in: db)
        return false
    }

    func applyRecord(_ kind: Kind, _ record: JSONObject, force: Bool, in db: Database) throws {
        guard let version = record.int("version"), let remote = record.object(kind.envelopeKey), let id = remote.string("id") else { return }
        let local = try Store.record(kind, id, in: db)
        if !force, let lv = local?.version, lv >= version { return }
        let merged = Wire.incoming(kind, remote: remote, local: local?.json)
        try Store.put(kind, merged, in: db, record: false)
        try Store.setSynced(kind, id, version: version, remote: remote, in: db)
        switch kind {
        case .task: workspace.reminders.sync(task: TodoTask(json: merged))
        case .event: workspace.reminders.sync(event: CalendarEvent(json: merged))
        case .list: if !force { try adoptRemoteDefaultList(in: db) }
        case .note:
            for sha in Note(json: merged).assets {
                try db.execute(sql: "INSERT OR IGNORE INTO blobs(purpose, sha256, present, uploaded) VALUES ('note', ?, 0, 1)", arguments: [sha])
            }
        default: break
        }
    }

    func applyDelete(_ change: JSONObject, in db: Database) throws {
        guard let kind = change.string("resource_type").flatMap(Kind.init(rawValue:)), let id = change.string("resource_id") else { return }
        if try dirty(kind, id, in: db) { return }
        try Store.tombstone(kind, id, in: db, record: false)
        switch kind {
        case .group:
            for l in try Store.records(.list, in: db) where l.json.string("groupId") == id {
                var json = l.json; json.removeValue(forKey: "groupId")
                try Store.put(.list, json, in: db, record: false)
            }
        case .task: workspace.reminders.cancel(taskId: id)
        case .event: workspace.reminders.cancel(eventId: id)
        default: break
        }
    }

    /// Two live tags with the same name made offline on two devices: the cloud's keeps its id; one that never reached
    /// the cloud hands its items over and disappears locally.
    func mergeDuplicateTags() throws {
        try store.write { db in
            let tags = try Store.records(.tag, in: db)
            let groups = Dictionary(grouping: tags, by: { TagRules.nameKey($0.json.string("name") ?? "") }).values.filter { $0.count > 1 }
            for group in groups {
                let sorted = group.sorted { ($0.version == nil ? 1 : 0, $0.json.string("createdUtc") ?? "") < ($1.version == nil ? 1 : 0, $1.json.string("createdUtc") ?? "") }
                let keeper = sorted[0]
                for other in sorted.dropFirst() where other.version == nil {
                    for l in try Store.records(.tagLink, in: db) where l.json.string("tagId") == other.id {
                        let link = TagLink(json: l.json)
                        if !link.removed {
                            let moved = TagLink(tagId: keeper.id, objectType: link.objectType, objectRef: link.objectRef)
                            let existing = try Store.record(.tagLink, moved.id, in: db)
                            if existing == nil || existing?.deletedUtc != nil || TagLink(json: existing!.json).removed {
                                var json = existing?.deletedUtc == nil ? (existing?.json ?? moved.json) : moved.json
                                json["removed"] = false
                                try Store.put(.tagLink, json, in: db)
                            }
                        }
                        try Store.tombstone(.tagLink, l.id, in: db, record: false)
                        try db.execute(sql: "DELETE FROM outbox WHERE kind = 'tag_link' AND id = ?", arguments: [l.id])
                    }
                    try Store.tombstone(.tag, other.id, in: db, record: false)
                    try db.execute(sql: "DELETE FROM outbox WHERE kind = 'tag' AND id = ?", arguments: [other.id])
                }
            }
        }
    }

    // MARK: - Pictures and task files (content-addressed; uploaded before the object that uses them)

    private func uploadPictures(_ tenant: String, _ mutation: JSONObject) async throws {
        let note = mutation.object("resource") ?? mutation.object("changes") ?? [:]
        for sha in (note.array("assets") ?? []).compactMap(\.string) {
            let row = try store.read { try Row.fetchOne($0, sql: "SELECT * FROM blobs WHERE purpose = 'note' AND sha256 = ?", arguments: [sha]) }
            guard let row, (row["uploaded"] as Int64) == 0, let data = workspace.blobData(.notePicture, sha) else { continue }
            _ = try await api.raw("PUT", "/v1/note-assets/\(sha)", body: data, contentType: row["mime"] ?? "application/octet-stream", tenant: tenant)
            try store.write { try $0.execute(sql: "UPDATE blobs SET uploaded = 1 WHERE purpose = 'note' AND sha256 = ?", arguments: [sha]) }
        }
    }

    private func uploadTaskFiles(_ tenant: String, _ mutation: JSONObject) async throws {
        let task = mutation.object("resource") ?? mutation.object("changes") ?? [:]
        for a in (task.array("attachments") ?? []).compactMap(\.object) {
            guard let sha = a.string("sha256") else { continue }
            let row = try store.read { try Row.fetchOne($0, sql: "SELECT * FROM blobs WHERE purpose = 'task' AND sha256 = ?", arguments: [sha]) }
            guard let row, (row["uploaded"] as Int64) == 0, (row["error"] as String?) == nil, let data = workspace.blobData(.taskFile, sha) else { continue }
            do {
                _ = try await api.raw("PUT", "/v1/task-files/\(sha)", body: data, contentType: "application/octet-stream", tenant: tenant)
                try store.write { try $0.execute(sql: "UPDATE blobs SET uploaded = 1 WHERE purpose = 'task' AND sha256 = ?", arguments: [sha]) }
            } catch let e as APIError {
                if e.isNetwork || e.status == 401 || e.status == 403 || e.status >= 500 || e.status == 429 || e.status == 408 { throw e }
                // Refused for good (too large, no room): the task still syncs; the user sees why on the task.
                try store.write { try $0.execute(sql: "UPDATE blobs SET error = ? WHERE purpose = 'task' AND sha256 = ?", arguments: [e.message, sha]) }
            }
        }
    }

    /// Pictures of notes from other devices (a batch per run; the rest next time). Bytes are checked against the hash.
    private func downloadPictures(_ tenant: String) async throws {
        guard notesActive else { return }
        let missing = try store.read { try String.fetchAll($0, sql: "SELECT sha256 FROM blobs WHERE purpose = 'note' AND present = 0 LIMIT ?", arguments: [SyncEngine.maxDownloads]) }
        for sha in missing {
            do {
                let (data, _) = try await api.raw("GET", "/v1/note-assets/\(sha)", tenant: tenant)
                let stored = try workspace.storeBlob(.notePicture, data, mime: FileSniffer.imageType(of: data), uploaded: true)
                if stored != sha { try store.write { try $0.execute(sql: "DELETE FROM blobs WHERE purpose = 'note' AND sha256 = ?", arguments: [stored]) } }
            } catch let e as APIError {
                if e.isNetwork { throw e }
                if e.status == 404 { try store.write { try $0.execute(sql: "UPDATE blobs SET present = 1, mime = 'gone' WHERE purpose = 'note' AND sha256 = ?", arguments: [sha]) } }
            }
        }
    }

    /// Downloads a task attachment added on another device, on demand, verified by its hash.
    public func downloadTaskFile(sha: String) async -> Bool {
        guard let s = api.session, let tenant = s.tenantId, s.syncEnabled else { return false }
        guard let (data, _) = try? await api.raw("GET", "/v1/task-files/\(sha)", tenant: tenant) else { return false }
        return (try? workspace.storeBlob(.taskFile, data, mime: nil, uploaded: true)) == sha
    }
}
