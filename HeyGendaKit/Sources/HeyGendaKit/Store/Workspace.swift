import CryptoKit
import Foundation
import GRDB

/// Plans local notifications for task reminders and events (UserNotifications in the apps, a no-op in tests).
public protocol ReminderScheduler: AnyObject, Sendable {
    func sync(task: TodoTask)
    func cancel(taskId: String)
    func sync(event: CalendarEvent)
    func cancel(eventId: String)
}

public final class NoReminders: ReminderScheduler, @unchecked Sendable {
    public init() {}
    public func sync(task: TodoTask) {}
    public func cancel(taskId: String) {}
    public func sync(event: CalendarEvent) {}
    public func cancel(eventId: String) {}
}

public struct WorkspaceError: Error, LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// A search hit across modules.
public struct SearchHit: Identifiable, Hashable, Sendable {
    public let kind: Kind
    public let objectId: String
    public let title: String
    public let detail: String
    public var id: String { kind.rawValue + ":" + objectId }
}

/// Every user action of To-do, Notes, Calendar and Tags, applied to the local database in one transaction each.
/// The UI never waits for the network (ADR 0005 rule 1).
public final class Workspace: @unchecked Sendable {
    public let store: Store
    public var reminders: ReminderScheduler
    /// The clock and zone (fixed in tests and screenshots).
    public var now: () -> Date
    public var zone: TimeZone

    public init(store: Store, reminders: ReminderScheduler = NoReminders(), now: @escaping () -> Date = Date.init, zone: TimeZone = .current) {
        self.store = store; self.reminders = reminders; self.now = now; self.zone = zone
    }

    public var today: CalendarDate { CalendarDate(now(), in: zone) }

    // MARK: - To-do: lists and groups

    @discardableResult
    public func ensureDefaultList() -> TaskList {
        if let d = lists().first(where: \.isDefault) { return d }
        let list = TaskList(name: "Tasks", position: 0, isDefault: true, now: now())
        try? store.write { try Store.put(.list, list.json, in: $0) }
        return list
    }

    public func lists() -> [TaskList] { store.all(TaskList.self).sorted { ($0.isDefault ? -1 : $0.position, $0.name) < ($1.isDefault ? -1 : $1.position, $1.name) } }
    public func groups() -> [ListGroup] { store.all(ListGroup.self).sorted { $0.position < $1.position } }
    public func tasks() -> [TodoTask] { store.all(TodoTask.self) }
    public func task(_ id: String) -> TodoTask? { store.get(TodoTask.self, id) }
    public func list(_ id: String) -> TaskList? { store.get(TaskList.self, id) }

    @discardableResult
    public func addList(name: String, groupId: String? = nil) throws -> TaskList {
        let clean = name.trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty, clean.count <= 200 else { throw WorkspaceError("Enter a list name (up to 200 characters).") }
        var list = TaskList(name: clean, position: (lists().map(\.position).max() ?? 0) + 1, now: now())
        list.groupId = groupId
        try store.write { try Store.put(.list, list.json, in: $0) }
        return list
    }

    public func save(_ list: TaskList) { try? store.write { try Store.put(.list, list.json, in: $0) } }

    /// Moves a list up (-1) or down (+1) among the non-default lists.
    public func moveList(_ id: String, by delta: Int) {
        var others = lists().filter { !$0.isDefault }
        guard let i = others.firstIndex(where: { $0.id == id }), others.indices.contains(i + delta) else { return }
        others.swapAt(i, i + delta)
        try? store.write { db in
            for (n, var l) in others.enumerated() where l.position != Double(n + 1) {
                l.position = Double(n + 1)
                try Store.put(.list, l.json, in: db)
            }
        }
    }

    /// The lists shown in one place of the navigation: a group's lists, or (nil) the lists in no existing group.
    public func lists(inGroup groupId: String?) -> [TaskList] {
        let groupIds = Set(groups().map(\.id))
        return lists().filter { l in
            let scope = l.groupId.flatMap { groupIds.contains($0) ? $0 : nil }
            return scope == groupId
        }
    }

    /// Moves a list into a group (nil: no group) just before `beforeId` among that group's lists (nil: at the end), in one
    /// write that renumbers only the lists whose `position` changes (AL1-SPEC-0024 §4.2). A group that does not exist
    /// means no group, so a list is never hidden. The default list does not move; nothing is placed before it.
    public func moveList(_ id: String, toGroup groupId: String?, before beforeId: String?) {
        guard var list = list(id), !list.isDefault else { return }
        let groupIds = Set(groups().map(\.id))
        let target = groupId.flatMap { groupIds.contains($0) ? $0 : nil }
        let oldScope = list.groupId.flatMap { groupIds.contains($0) ? $0 : nil }
        list.groupId = target
        let scope = lists(inGroup: target).filter { $0.id != id && !$0.isDefault } + [list]
        let before = scope.contains(where: { $0.id == beforeId }) ? beforeId : nil
        let changes = Dictionary(NavOrder.positionsAfterMove(scope.map { ($0.id, $0.position) }, id: id, before: before).map { ($0.id, $0.position) },
                                 uniquingKeysWith: { a, _ in a })
        try? store.write { db in
            for var l in scope {
                let position = changes[l.id]
                let moved = l.id == id && oldScope != target
                guard position != nil || moved else { continue }
                if let position { l.position = position }
                try Store.put(.list, l.json, in: db)
            }
        }
    }

    /// Places a group just before `beforeId` among the groups (nil: at the end).
    public func moveGroup(_ id: String, before beforeId: String?) {
        let all = groups()
        let changes = NavOrder.positionsAfterMove(all.map { ($0.id, $0.position) }, id: id, before: beforeId)
        guard !changes.isEmpty else { return }
        try? store.write { db in
            for c in changes {
                guard var g = all.first(where: { $0.id == c.id }) else { continue }
                g.position = c.position
                try Store.put(.group, g.json, in: db)
            }
        }
    }

    /// Renames a list or group (trimmed, 1–200 characters).
    public func rename(listOrGroup id: String, to name: String) throws {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.count <= 200 else { throw WorkspaceError("Enter a name (up to 200 characters).") }
        if var l = list(id) { l.name = clean; save(l) }
        else if var g = store.get(ListGroup.self, id) { g.name = clean; save(g) }
    }

    /// Deletes a list: its tasks move to the default list (recommended) or are deleted. The default list stays.
    public func deleteList(_ id: String, moveTasksToDefault: Bool) throws {
        guard let list = list(id) else { return }
        if list.isDefault { throw WorkspaceError("The Tasks list can't be deleted.") }
        let target = ensureDefaultList()
        // Read before the write: GRDB refuses a read re-entering its own write transaction (it trapped here).
        let affected = tasks().filter { $0.listId == id }
        try store.write { db in
            for var t in affected {
                if moveTasksToDefault {
                    t.listId = target.id; t.modifiedUtc = self.now()
                    try Store.put(.task, t.json, in: db)
                } else {
                    try Store.tombstone(.task, t.id, in: db)
                    self.reminders.cancel(taskId: t.id)
                }
            }
            try Store.tombstone(.list, id, in: db)
        }
    }

    @discardableResult
    public func addGroup(name: String) throws -> ListGroup {
        let clean = name.trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty else { throw WorkspaceError("Enter a group name.") }
        let g = ListGroup(name: clean, position: (groups().map(\.position).max() ?? 0) + 1)
        try store.write { try Store.put(.group, g.json, in: $0) }
        return g
    }

    public func save(_ group: ListGroup) { try? store.write { try Store.put(.group, group.json, in: $0) } }

    /// Collapsing a group is device-local: it never enters the outbox.
    public func setCollapsed(_ groupId: String, _ collapsed: Bool) {
        guard var g = store.get(ListGroup.self, groupId) else { return }
        g.collapsed = collapsed
        try? store.write { try Store.put(.group, g.json, in: $0, record: false) }
    }

    /// Removes a group; its lists are kept, ungrouped.
    public func deleteGroup(_ id: String) {
        try? store.write { db in
            for var l in self.lists() where l.groupId == id {
                l.groupId = nil
                try Store.put(.list, l.json, in: db)
            }
            try Store.tombstone(.group, id, in: db)
        }
    }

    // MARK: - To-do: tasks

    @discardableResult
    public func addTask(title: String, listId: String? = nil, myDay: Bool = false, important: Bool = false, due: CalendarDate? = nil) throws -> TodoTask {
        guard let clean = TaskRules.cleanTitle(title) else { throw WorkspaceError("Enter a title (up to \(TodoTask.titleMax) characters).") }
        let target = listId.flatMap(list) ?? defaultListForNewTasks()
        var t = TodoTask(listId: target.id, title: clean, position: (tasks().map(\.position).max() ?? 0) + 1, now: now())
        if myDay { t.myDayDate = today }
        t.important = important
        t.dueDate = due
        try store.write { try Store.put(.task, t.json, in: $0) }
        return t
    }

    public func defaultListForNewTasks() -> TaskList {
        if let id = store.value("pref.defaultList"), let l = list(id) { return l }
        return ensureDefaultList()
    }

    /// Saves an edited task (modified time set here) and replans its reminders.
    public func save(_ task: TodoTask) {
        var t = task
        t.modifiedUtc = now()
        try? store.write { try Store.put(.task, t.json, in: $0) }
        reminders.sync(task: t)
    }

    /// Completes or reopens; a repeating task moves to its next occurrence. One completion record per completion.
    public func setCompleted(_ id: String, _ completed: Bool) {
        guard var t = task(id) else { return }
        if completed {
            let (updated, record) = TaskCompletion.complete(t, now: now(), today: today)
            try? store.write { db in
                try Store.put(.task, updated.json, in: db)
                // Unsent until the cloud has it: history made before Cloud Sync goes up with the merge (MIG-01).
                try Store.addCompletion(record, sent: false, in: db)
            }
            if updated.completed { reminders.cancel(taskId: id) } else { reminders.sync(task: updated) }
        } else {
            t.completed = false; t.completedUtc = nil; t.modifiedUtc = now()
            try? store.write { db in
                try Store.put(.task, t.json, in: db)
                // Undo of a completion that was not sent yet removes its record.
                try db.execute(sql: "DELETE FROM completions WHERE id = (SELECT id FROM completions WHERE task_id = ? AND sent = 0 ORDER BY rowid DESC LIMIT 1)", arguments: [id])
            }
            reminders.sync(task: t)
        }
    }

    public func toggleImportant(_ id: String) { if var t = task(id) { t.important.toggle(); save(t) } }

    public func toggleMyDay(_ id: String) {
        guard var t = task(id) else { return }
        t.myDayDate = t.myDayDate == today ? nil : today
        save(t)
    }

    /// Deletes a task; returns its JSON so Undo can bring it back.
    @discardableResult
    public func deleteTask(_ id: String) -> JSONObject? {
        let previous = task(id)?.json
        try? store.write { try Store.tombstone(.task, id, in: $0) }
        reminders.cancel(taskId: id)
        return previous
    }

    /// Undo for a delete: the same id comes back (a patch if it already synced, else a create).
    public func restore(_ kind: Kind, _ json: JSONObject) {
        try? store.write { try Store.put(kind, json, in: $0) }
        if kind == .task { reminders.sync(task: TodoTask(json: json)) }
        if kind == .event { reminders.sync(event: CalendarEvent(json: json)) }
    }

    // MARK: - Files (task attachments and note pictures), content-addressed by SHA-256

    public enum BlobPurpose: String, Sendable { case taskFile = "task", notePicture = "note" }

    public func blobURL(_ purpose: BlobPurpose, _ sha: String) -> URL? {
        guard let dir = store.directory else { return nil }
        let folder = purpose == .taskFile ? "task-files" : "notes-assets"
        return dir.appendingPathComponent(folder).appendingPathComponent(String(sha.prefix(2))).appendingPathComponent(sha)
    }

    public func blobData(_ purpose: BlobPurpose, _ sha: String) -> Data? {
        blobURL(purpose, sha).flatMap { try? Data(contentsOf: $0) }
    }

    /// Stores bytes once (verified by hash on download). Returns the SHA-256.
    @discardableResult
    public func storeBlob(_ purpose: BlobPurpose, _ data: Data, mime: String?, uploaded: Bool = false) throws -> String {
        let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        if let url = blobURL(purpose, sha) {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: url.path) {
                try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
        }
        try store.write { db in
            try db.execute(sql: """
                INSERT INTO blobs(purpose, sha256, mime, bytes, present, uploaded) VALUES (?, ?, ?, ?, 1, ?)
                ON CONFLICT(purpose, sha256) DO UPDATE SET present = 1, mime = COALESCE(excluded.mime, blobs.mime), bytes = excluded.bytes
                """, arguments: [purpose.rawValue, sha, mime, data.count, uploaded ? 1 : 0])
        }
        return sha
    }

    /// Adds a file to a task: a private copy, metadata only in the task JSON (bytes never travel in it). `limits`: the
    /// space's plan and limits (T18): a plan without attachments adds nothing; the size and per-task count are enforced.
    @discardableResult
    public func attach(_ data: Data, fileName: String, to taskId: String, limits: TaskFileLimits = .local) throws -> TaskAttachment {
        guard var t = task(taskId) else { throw WorkspaceError("The task no longer exists.") }
        guard !data.isEmpty else { throw WorkspaceError("The file is empty.") }
        if let refusal = limits.refusal(bytes: data.count, existing: t.attachments.count, fileName: fileName) { throw WorkspaceError(refusal) }
        let mime = FileSniffer.mediaType(of: data, fileName: fileName)
        let sha = try storeBlob(.taskFile, data, mime: mime)
        var json: JSONObject = ["id": .string(Ids.newId()), "fileName": .string(String(FileSniffer.safeFileName(fileName).prefix(260))),
                                "size": .int(Int64(data.count)), "addedUtc": Instant.json(now()), "sha256": .string(sha)]
        json.put("mediaType", mime)
        let a = TaskAttachment(json: json)
        t.attachments.append(a)
        save(t)
        return a
    }

    public func removeAttachment(_ attachmentId: String, from taskId: String) {
        guard var t = task(taskId) else { return }
        t.attachments.removeAll { $0.id == attachmentId }
        save(t)
    }

    // MARK: - Notes

    public func notes() -> [Note] { store.all(Note.self) }
    public func note(_ id: String) -> Note? { store.get(Note.self, id) }
    public func folders() -> [NoteFolder] { store.all(NoteFolder.self).sorted { ($0.position, $0.name) < ($1.position, $1.name) } }

    @discardableResult
    public func addNote(folderId: String? = nil, favorite: Bool = false, title: String = "", doc: JSONObject? = nil, body: String = "") -> Note {
        var n = Note(title: title, folderId: folderId, doc: doc, body: body, now: now())
        n.favorite = favorite
        try? store.write { try Store.put(.note, n.json, in: $0) }
        return n
    }

    public func save(_ note: Note) {
        var n = note
        n.modifiedUtc = now()
        try? store.write { try Store.put(.note, n.json, in: $0) }
    }

    /// Saves what the editor reported (`change` / `flush`). A newer-schema document is never rewritten.
    public func saveFromEditor(noteId: String, doc: JSONObject, title: String, text: String, assetIds: [String]) throws {
        guard var n = note(noteId) else { return }
        if NoteDocument.isReadOnly(n.doc) { return }
        let size = JSONValue.object(doc).data().count
        guard size <= NoteRules.maxDocumentBytes else { throw WorkspaceError("This note is larger than 2 MB. Split it into several notes.") }
        if n.doc.map(JSONValue.object) == .object(doc), n.title == title, n.body == text { return }
        n.doc = doc; n.title = title; n.body = text; n.assets = assetIds
        save(n)
    }

    public func setTrashed(_ id: String, _ trashed: Bool) {
        guard var n = note(id) else { return }
        n.trashedUtc = trashed ? now() : nil
        save(n)
    }

    public func setArchived(_ id: String, _ archived: Bool) {
        guard var n = note(id) else { return }
        n.archivedUtc = archived ? now() : nil
        save(n)
    }

    public func deleteNotePermanently(_ id: String) {
        try? store.write { try Store.tombstone(.note, id, in: $0) }
    }

    public func emptyTrash() {
        let trashed = notes().filter { $0.trashedUtc != nil }
        try? store.write { db in for n in trashed { try Store.tombstone(.note, n.id, in: db) } }
    }

    /// Notes in Trash for more than 30 days are deleted for good (checked at start).
    public func purgeOldTrash() {
        let limit = now().addingTimeInterval(-Double(NoteRules.trashRetentionDays) * 86_400)
        let old = notes().filter { ($0.trashedUtc ?? .distantFuture) < limit }
        guard !old.isEmpty else { return }
        try? store.write { db in for n in old { try Store.tombstone(.note, n.id, in: db) } }
    }

    @discardableResult
    public func addFolder(name: String, parentId: String? = nil) throws -> NoteFolder {
        let clean = name.trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty, clean.count <= 200 else { throw WorkspaceError("Enter a folder name (up to 200 characters).") }
        let f = NoteFolder(name: clean, parentId: parentId, position: (folders().map(\.position).max() ?? 0) + 1, now: now())
        try store.write { try Store.put(.noteFolder, f.json, in: $0) }
        return f
    }

    public func save(_ folder: NoteFolder) { try? store.write { try Store.put(.noteFolder, folder.json, in: $0) } }

    /// Deleting a folder never deletes its notes: they move out (All notes).
    public func deleteFolder(_ id: String) {
        try? store.write { db in
            for var n in self.notes() where n.folderId == id {
                n.folderId = nil; n.modifiedUtc = self.now()
                try Store.put(.note, n.json, in: db)
            }
            try Store.tombstone(.noteFolder, id, in: db)
        }
    }

    /// Stores a picture for a note: PNG, JPEG, GIF or WebP checked from the bytes, at most 20 MB.
    public func storePicture(_ data: Data) throws -> (sha: String, mime: String) {
        guard let mime = FileSniffer.imageType(of: data) else { throw WorkspaceError("Only PNG, JPEG, GIF and WebP pictures can be added.") }
        guard data.count <= NoteRules.maxPictureBytes else { throw WorkspaceError("Pictures can be at most 20 MB.") }
        return (try storeBlob(.notePicture, data, mime: mime), mime)
    }

    /// Checklist item → task, linked to the note it came from.
    @discardableResult
    public func taskFromChecklist(noteId: String, text: String, checked: Bool) throws -> TodoTask {
        var t = try addTask(title: String(text.prefix(TodoTask.titleMax)))
        t.sourceNoteId = noteId
        save(t)
        if checked { setCompleted(t.id, true) }
        if var n = note(noteId), !n.links.contains(where: { $0.type == "task" && $0.id == t.id }) {
            n.links.append(NoteLink(type: "task", id: t.id, label: t.title))
            save(n)
        }
        return task(t.id) ?? t
    }

    public func link(noteId: String, to link: NoteLink) {
        guard var n = note(noteId), !n.links.contains(where: { $0.type == link.type && $0.id == link.id }), n.links.count < 50 else { return }
        n.links.append(link)
        save(n)
    }

    public func unlink(noteId: String, type: String, id: String) {
        guard var n = note(noteId) else { return }
        n.links.removeAll { $0.type == type && $0.id == id }
        save(n)
    }

    /// Opens the event's meeting note, creating it from the shared template the first time.
    public func meetingNote(for eventId: String) -> Note? {
        guard let e = event(eventId) else { return nil }
        if let existing = notes().first(where: { $0.trashedUtc == nil && $0.links.contains { $0.type == "event" && $0.id == eventId } }) { return existing }
        let when: String
        if e.allDay, let s = e.startDate { when = Format.longDay(s) }
        else if let s = e.startUtc { when = Format.longDay(CalendarDate(s, in: zone)) + " · " + Format.time(s, zone: zone) }
        else { when = "" }
        let (doc, text) = MeetingNotes.document(when: when, description: e.description)
        var n = addNote(title: MeetingNotes.title(e.title), doc: doc, body: text)
        n.links = [NoteLink(type: "event", id: eventId, label: e.title)]
        save(n)
        return n
    }

    // MARK: - Calendar

    public func events() -> [CalendarEvent] { store.all(CalendarEvent.self) }
    public func event(_ id: String) -> CalendarEvent? { store.get(CalendarEvent.self, id) }

    public func save(_ event: CalendarEvent) throws {
        if let error = EventRules.validate(event) { throw WorkspaceError(error.rawValue) }
        var e = event
        e.json["modifiedUtc"] = Instant.json(now())
        try store.write { try Store.put(.event, e.json, in: $0) }
        reminders.sync(event: e)
    }

    @discardableResult
    public func deleteEvent(_ id: String) -> JSONObject? {
        let previous = event(id)?.json
        try? store.write { try Store.tombstone(.event, id, in: $0) }
        reminders.cancel(eventId: id)
        return previous
    }

    public func events(on date: CalendarDate) -> [CalendarEvent] {
        events().filter { EventRules.occurs($0, on: date, zone: zone) }.sorted { EventRules.sortKey($0, zone: zone) < EventRules.sortKey($1, zone: zone) }
    }

    // MARK: - Tags

    public func tags() -> [Tag] { store.all(Tag.self).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending } }

    public func links() -> [TagLink] { store.all(TagLink.self).filter { !$0.removed } }

    @discardableResult
    public func createTag(name: String, color: String? = nil) throws -> Tag {
        let clean = try TagRules.cleanName(name)
        let all = tags()
        if let existing = all.first(where: { $0.nameKey == TagRules.nameKey(clean) }) { return existing }
        guard all.count < TagRules.maxTags else { throw TagError(message: "You can have at most \(TagRules.maxTags) tags.") }
        let tag = Tag(name: clean, color: color, now: now())
        try store.write { try Store.put(.tag, tag.json, in: $0) }
        return tag
    }

    public func renameTag(_ id: String, to name: String) throws {
        let clean = try TagRules.cleanName(name)
        guard var tag = store.get(Tag.self, id) else { return }
        if tags().contains(where: { $0.id != id && $0.nameKey == TagRules.nameKey(clean) }) { throw TagError(message: "A tag with this name already exists.") }
        tag.name = clean
        tag.json["modifiedUtc"] = Instant.json(now())
        try store.write { try Store.put(.tag, tag.json, in: $0) }
    }

    public func setTagColor(_ id: String, _ color: String?) {
        guard var tag = store.get(Tag.self, id) else { return }
        tag.color = color
        tag.json["modifiedUtc"] = Instant.json(now())
        try? store.write { try Store.put(.tag, tag.json, in: $0) }
    }

    /// Deleting a tag keeps the items. Only the tag is sent; the cloud deletes its links.
    public func deleteTag(_ id: String) {
        try? store.write { db in
            for l in try Store.records(.tagLink, in: db) where TagLink(json: l.json).tagId == id {
                try Store.tombstone(.tagLink, l.id, in: db, record: false)
            }
            try Store.tombstone(.tag, id, in: db)
        }
    }

    public func tags(on objectType: String, _ ref: String) -> [Tag] {
        let ids = Set(links().filter { $0.objectType == objectType && $0.objectRef == ref }.map(\.tagId))
        return tags().filter { ids.contains($0.id) }
    }

    /// Assigns a tag. The link id is derived, so a removed link comes back with the same id.
    public func assign(tagId: String, objectType: String, ref: String) throws {
        guard tags(on: objectType, ref).count < TagRules.maxPerItem else { throw TagError(message: "An item can have at most \(TagRules.maxPerItem) tags.") }
        let id = TagRules.linkId(tagId: tagId, objectType: objectType, objectRef: ref)
        var link = store.record(.tagLink, id).flatMap { $0.deletedUtc == nil ? TagLink(json: $0.json) : nil }
            ?? TagLink(tagId: tagId, objectType: objectType, objectRef: ref, now: now())
        guard link.removed || store.get(TagLink.self, id) == nil else { return }
        link.removed = false
        link.json["modifiedUtc"] = Instant.json(now())
        try store.write { try Store.put(.tagLink, link.json, in: $0) }
    }

    /// Unassigning keeps the link as removed.
    public func unassign(tagId: String, objectType: String, ref: String) {
        let id = TagRules.linkId(tagId: tagId, objectType: objectType, objectRef: ref)
        guard var link = store.get(TagLink.self, id), !link.removed else { return }
        link.removed = true
        link.json["modifiedUtc"] = Instant.json(now())
        try? store.write { try Store.put(.tagLink, link.json, in: $0) }
    }

    public func usage(of tagId: String) -> [String: Int] {
        links().filter { $0.tagId == tagId }.reduce(into: [:]) { $0[$1.objectType, default: 0] += 1 }
    }

    // MARK: - Search

    /// One search across tasks, notes (full text) and events; trashed notes and deleted items are excluded.
    public func search(_ query: String) -> [SearchHit] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        var hits = store.search(q).compactMap { hit -> SearchHit? in
            switch hit.kind {
            case .task:
                guard let t = task(hit.id) else { return nil }
                return SearchHit(kind: .task, objectId: t.id, title: t.title, detail: (list(t.listId)?.name ?? "") + (t.completed ? " · Completed" : ""))
            case .note:
                guard let n = note(hit.id), n.trashedUtc == nil else { return nil }
                return SearchHit(kind: .note, objectId: n.id, title: n.displayTitle, detail: NoteRules.preview(n))
            case .event:
                guard let e = event(hit.id) else { return nil }
                let day = e.allDay ? e.startDate : e.startUtc.map { CalendarDate($0, in: zone) }
                return SearchHit(kind: .event, objectId: e.id, title: e.title, detail: day.map { Format.relativeDay($0, today: today) } ?? "")
            default: return nil
            }
        }
        // Tags match by name too (#tag).
        let tagQuery = q.hasPrefix("#") ? String(q.dropFirst()) : q
        for tag in tags() where TagRules.nameKey(tag.name).hasPrefix(TagRules.nameKey(tagQuery)) {
            hits.append(SearchHit(kind: .tag, objectId: tag.id, title: "#" + tag.name, detail: TagRules.describeUsage(usage(of: tag.id))))
        }
        return hits
    }
}

/// Recognises file types from their bytes, never from the name alone.
public enum FileSniffer {
    public static let maxTaskFileBytes = 25 * 1024 * 1024

    public static func imageType(of data: Data) -> String? {
        let b = [UInt8](data.prefix(12))
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if b.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if b.starts(with: Array("GIF8".utf8)) { return "image/gif" }
        if b.count >= 12, b.starts(with: Array("RIFF".utf8)), Array(b[8..<12]) == Array("WEBP".utf8) { return "image/webp" }
        return nil
    }

    public static func mediaType(of data: Data, fileName: String) -> String? {
        if let image = imageType(of: data) { return image }
        let b = [UInt8](data.prefix(8))
        if b.starts(with: Array("%PDF".utf8)) { return "application/pdf" }
        if b.starts(with: [0x50, 0x4B, 0x03, 0x04]) { return "application/zip" }
        let ext = (fileName as NSString).pathExtension.lowercased()
        switch ext {
        case "txt", "md": return "text/plain"
        case "csv": return "text/csv"
        default: return nil
        }
    }

    /// Apps, installers and scripts are never opened from an attachment (share only).
    public static func isRisky(_ fileName: String) -> Bool {
        let ext = (fileName as NSString).pathExtension.lowercased()
        return ["app", "pkg", "dmg", "exe", "msi", "bat", "cmd", "sh", "command", "js", "jar", "apk", "ps1", "vbs", "scpt", "workflow", "py", "rb", "pl", "ipa", "mobileconfig"].contains(ext)
    }

    /// A file name without path separators or control characters.
    public static func safeFileName(_ name: String) -> String {
        let last = (name as NSString).lastPathComponent
        let cleaned = String(last.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && $0 != "/" && $0 != "\\" && $0 != ":" })
        return cleaned.isEmpty || cleaned == "." || cleaned == ".." ? "file" : cleaned
    }
}
