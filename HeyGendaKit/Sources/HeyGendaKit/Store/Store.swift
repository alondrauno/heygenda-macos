import Foundation
import GRDB

public extension Notification.Name {
    /// Posted on the main queue after every committed write to a `Store`.
    static let heygendaStoreChanged = Notification.Name("HeyGendaStoreChanged")
}

/// One record with its local sync state.
public struct StoredRecord: Sendable {
    public let kind: Kind
    public let id: String
    public var json: JSONObject
    /// The server version this copy is based on; nil until it first synced.
    public var version: Int64?
    /// The last server copy (wire form), for computing patches and three-way merges.
    public var remote: JSONObject?
    public var deletedUtc: Date?
}

public struct OutboxRow: Sendable, Hashable {
    public let seq: Int64
    public let kind: Kind
    public let id: String
    public let mutationId: String
    public let attempted: Bool
}

public struct SyncIssue: Sendable, Identifiable, Hashable {
    public let seq: Int64
    public let kind: Kind
    public let objectId: String
    public let title: String
    public let message: String
    public let createdUtc: Date
    /// For note conflicts: the conflict copy's id (Compare opens both versions).
    public let copyId: String?
    public var id: Int64 { seq }
}

/// The local database of one account partition. Every local edit changes the copy here at once (local first);
/// once Cloud Sync is set up for the partition the edit enters the outbox in the same transaction.
public final class Store: @unchecked Sendable {
    public let db: DatabaseQueue
    public let directory: URL?
    /// Posting notifications can be turned off in tests.
    public var postsChanges = true

    /// A database in `directory` (created when missing), or in memory when nil.
    public init(directory: URL?) throws {
        self.directory = directory
        var config = Configuration()
        config.foreignKeysEnabled = true
        config.label = "HeyGendaStore"
        // Wait for another connection's write instead of failing at once with SQLITE_BUSY (which a sync run would report
        // as "offline"): e.g. a run still finishing while the app reopens the same database.
        config.busyMode = .timeout(5)
        if let directory {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            #if os(iOS)
            try? (directory as NSURL).setResourceValue(URLFileProtection.completeUntilFirstUserAuthentication, forKey: .fileProtectionKey)
            #endif
            var url = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true // no OS cloud backup of task content (SET-PRIV-02)
            try? url.setResourceValues(values)
            db = try DatabaseQueue(path: directory.appendingPathComponent("alondra1.sqlite").path, configuration: config)  // database of existing installs (D-021)
        } else {
            db = try DatabaseQueue(configuration: config)
        }
        try Store.migrator.migrate(db)
    }

    static var migrator: DatabaseMigrator {
        var m = DatabaseMigrator()
        m.registerMigration("v1") { db in
            try db.execute(sql: """
            CREATE TABLE records(
              kind TEXT NOT NULL, id TEXT NOT NULL, json TEXT NOT NULL,
              version INTEGER, remote_json TEXT, deleted_utc TEXT, modified_utc TEXT NOT NULL,
              PRIMARY KEY(kind, id));
            CREATE TABLE completions(id TEXT PRIMARY KEY, task_id TEXT NOT NULL, json TEXT NOT NULL, sent INTEGER NOT NULL DEFAULT 0);
            CREATE INDEX completions_task ON completions(task_id);
            CREATE TABLE outbox(
              seq INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, id TEXT NOT NULL,
              mutation_id TEXT NOT NULL, attempted INTEGER NOT NULL DEFAULT 0, created_utc TEXT NOT NULL,
              UNIQUE(kind, id));
            CREATE TABLE sync_issues(
              seq INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, id TEXT NOT NULL, title TEXT NOT NULL,
              message TEXT NOT NULL, created_utc TEXT NOT NULL, copy_id TEXT);
            CREATE TABLE kv(key TEXT PRIMARY KEY, value TEXT NOT NULL);
            CREATE TABLE blobs(
              purpose TEXT NOT NULL, sha256 TEXT NOT NULL, mime TEXT, bytes INTEGER NOT NULL DEFAULT 0,
              present INTEGER NOT NULL DEFAULT 0, uploaded INTEGER NOT NULL DEFAULT 0, error TEXT,
              PRIMARY KEY(purpose, sha256));
            CREATE VIRTUAL TABLE search USING fts5(kind UNINDEXED, id UNINDEXED, title, body, tokenize = 'unicode61 remove_diacritics 2');
            """)
        }
        return m
    }

    // MARK: - Change notification

    func didChange() {
        guard postsChanges else { return }
        if Thread.isMainThread { NotificationCenter.default.post(name: .heygendaStoreChanged, object: self) }
        else { DispatchQueue.main.async { NotificationCenter.default.post(name: .heygendaStoreChanged, object: self) } }
    }

    @discardableResult
    public func write<T>(_ body: (Database) throws -> T) throws -> T {
        let result = try db.write(body)
        didChange()
        return result
    }

    public func read<T>(_ body: (Database) throws -> T) throws -> T { try db.read(body) }

    // MARK: - Key/value

    public func value(_ key: String) -> String? {
        try? db.read { try String.fetchOne($0, sql: "SELECT value FROM kv WHERE key = ?", arguments: [key]) }
    }

    public func setValue(_ value: String?, for key: String) {
        try? db.write { try Store.setValue(value, for: key, in: $0) }
    }

    static func setValue(_ value: String?, for key: String, in db: Database) throws {
        if let value { try db.execute(sql: "INSERT OR REPLACE INTO kv(key, value) VALUES (?, ?)", arguments: [key, value]) }
        else { try db.execute(sql: "DELETE FROM kv WHERE key = ?", arguments: [key]) }
    }

    static func value(_ key: String, in db: Database) throws -> String? {
        try String.fetchOne(db, sql: "SELECT value FROM kv WHERE key = ?", arguments: [key])
    }

    /// Once Cloud Sync was set up for this partition, local changes are recorded in the outbox (also while paused).
    public static let recordsChangesKey = "sync.recordsChanges"

    // MARK: - Records

    static func decode(_ row: Row) -> StoredRecord? {
        guard let kind = Kind(rawValue: row["kind"]), let json = (try? JSONValue.parse(row["json"] as String))?.object else { return nil }
        let remote = (row["remote_json"] as String?).flatMap { try? JSONValue.parse($0) }?.object
        return StoredRecord(kind: kind, id: row["id"], json: json, version: row["version"], remote: remote,
                            deletedUtc: Instant.parse(row["deleted_utc"]))
    }

    public func record(_ kind: Kind, _ id: String) -> StoredRecord? {
        try? db.read { try Store.record(kind, id, in: $0) }
    }

    static func record(_ kind: Kind, _ id: String, in db: Database) throws -> StoredRecord? {
        try Row.fetchOne(db, sql: "SELECT * FROM records WHERE kind = ? AND id = ?", arguments: [kind.rawValue, id]).flatMap(decode)
    }

    static func records(_ kind: Kind, includeDeleted: Bool = false, in db: Database) throws -> [StoredRecord] {
        let sql = "SELECT * FROM records WHERE kind = ?" + (includeDeleted ? "" : " AND deleted_utc IS NULL")
        return try Row.fetchAll(db, sql: sql, arguments: [kind.rawValue]).compactMap(decode)
    }

    public func all<T: ContractObject>(_ type: T.Type) -> [T] {
        (try? db.read { try Store.records(T.kind, in: $0) })?.map { T(json: $0.json) } ?? []
    }

    public func get<T: ContractObject>(_ type: T.Type, _ id: String) -> T? {
        guard let r = record(T.kind, id), r.deletedUtc == nil else { return nil }
        return T(json: r.json)
    }

    /// Writes the object's JSON (keeping its sync state), updates search and records the change for sync.
    static func put(_ kind: Kind, _ json: JSONObject, in db: Database, record change: Bool = true, now: Date = Date()) throws {
        guard let id = json.string("id") else { return }
        try db.execute(sql: """
            INSERT INTO records(kind, id, json, modified_utc) VALUES (?, ?, ?, ?)
            ON CONFLICT(kind, id) DO UPDATE SET json = excluded.json, modified_utc = excluded.modified_utc, deleted_utc = NULL
            """, arguments: [kind.rawValue, id, JSONValue.object(json).text, Instant.format(now)])
        try index(kind, json, in: db)
        if change { try enqueue(kind, id, in: db) }
    }

    /// Marks deleted (a tombstone, so an older copy can't bring it back) and records the delete for sync.
    static func tombstone(_ kind: Kind, _ id: String, in db: Database, record change: Bool = true, now: Date = Date()) throws {
        try db.execute(sql: "UPDATE records SET deleted_utc = ?, modified_utc = ? WHERE kind = ? AND id = ?",
                       arguments: [Instant.format(now), Instant.format(now), kind.rawValue, id])
        try db.execute(sql: "DELETE FROM search WHERE kind = ? AND id = ?", arguments: [kind.rawValue, id])
        if change { try enqueue(kind, id, in: db) }
    }

    /// Sync state after the cloud accepted or sent a copy.
    static func setSynced(_ kind: Kind, _ id: String, version: Int64?, remote: JSONObject?, in db: Database) throws {
        try db.execute(sql: "UPDATE records SET version = ?, remote_json = ? WHERE kind = ? AND id = ?",
                       arguments: [version, remote.map { JSONValue.object($0).text }, kind.rawValue, id])
    }

    static func index(_ kind: Kind, _ json: JSONObject, in db: Database) throws {
        guard let id = json.string("id") else { return }
        try db.execute(sql: "DELETE FROM search WHERE kind = ? AND id = ?", arguments: [kind.rawValue, id])
        let title: String, body: String
        switch kind {
        case .task:
            let t = TodoTask(json: json)
            title = t.title; body = t.notes + "\n" + t.subtasks.map(\.title).joined(separator: "\n")
        case .note:
            let n = Note(json: json)
            if n.trashedUtc != nil { return }
            title = n.displayTitle; body = n.body
        case .event:
            let e = CalendarEvent(json: json)
            title = e.title; body = e.description
        default:
            return
        }
        try db.execute(sql: "INSERT INTO search(kind, id, title, body) VALUES (?, ?, ?, ?)", arguments: [kind.rawValue, id, title, body])
    }

    // MARK: - Outbox

    static func enqueue(_ kind: Kind, _ id: String, in db: Database) throws {
        guard try value(recordsChangesKey, in: db) == "1" else { return }
        let existing = try Row.fetchOne(db, sql: "SELECT mutation_id, attempted FROM outbox WHERE kind = ? AND id = ?", arguments: [kind.rawValue, id])
        if let existing, (existing["attempted"] as Int64) == 0 { return } // still unsent: it already covers this change
        let mutationId = Ids.newId()
        if existing != nil {
            // The last batch may have been lost after the server applied it: a new mutation id for the newer state.
            try db.execute(sql: "UPDATE outbox SET mutation_id = ?, attempted = 0 WHERE kind = ? AND id = ?", arguments: [mutationId, kind.rawValue, id])
        } else {
            try db.execute(sql: "INSERT INTO outbox(kind, id, mutation_id, attempted, created_utc) VALUES (?, ?, ?, 0, ?)",
                           arguments: [kind.rawValue, id, mutationId, Instant.format(Date())])
        }
    }

    public func outbox() -> [OutboxRow] {
        (try? db.read { try Store.outbox(in: $0) }) ?? []
    }

    static func outbox(in db: Database) throws -> [OutboxRow] {
        try Row.fetchAll(db, sql: "SELECT * FROM outbox ORDER BY seq").compactMap { r in
            guard let k = Kind(rawValue: r["kind"]) else { return nil }
            return OutboxRow(seq: r["seq"], kind: k, id: r["id"], mutationId: r["mutation_id"], attempted: (r["attempted"] as Int64) != 0)
        }
    }

    static func completeOutbox(_ kind: Kind, _ id: String, mutationId: String, in db: Database) throws {
        try db.execute(sql: "DELETE FROM outbox WHERE kind = ? AND id = ? AND mutation_id = ?", arguments: [kind.rawValue, id, mutationId])
    }

    // MARK: - Completion history

    static func addCompletion(_ c: CompletionRecord, sent: Bool, in db: Database) throws {
        try db.execute(sql: "INSERT OR IGNORE INTO completions(id, task_id, json, sent) VALUES (?, ?, ?, ?)",
                       arguments: [c.id, c.taskId, JSONValue.object(c.json).text, sent ? 1 : 0])
    }

    public func completions(taskId: String? = nil) -> [CompletionRecord] {
        (try? db.read { db -> [CompletionRecord] in
            let rows = try taskId.map { try Row.fetchAll(db, sql: "SELECT json FROM completions WHERE task_id = ?", arguments: [$0]) }
                ?? Row.fetchAll(db, sql: "SELECT json FROM completions")
            return rows.compactMap { (try? JSONValue.parse($0["json"] as String))?.object.map(CompletionRecord.init(json:)) }
        }) ?? []
    }

    // MARK: - Sync issues

    public func syncIssues() -> [SyncIssue] {
        (try? db.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM sync_issues ORDER BY seq DESC").compactMap { r -> SyncIssue? in
                guard let k = Kind(rawValue: r["kind"]) else { return nil }
                return SyncIssue(seq: r["seq"], kind: k, objectId: r["id"], title: r["title"], message: r["message"],
                                 createdUtc: Instant.parse(r["created_utc"]) ?? Date(), copyId: r["copy_id"])
            }
        }) ?? []
    }

    static func addIssue(_ kind: Kind, _ id: String, title: String, message: String, copyId: String? = nil, in db: Database) throws {
        try db.execute(sql: "INSERT INTO sync_issues(kind, id, title, message, created_utc, copy_id) VALUES (?, ?, ?, ?, ?, ?)",
                       arguments: [kind.rawValue, id, title, message, Instant.format(Date()), copyId])
    }

    public func dismissIssue(_ issue: SyncIssue) {
        try? write { try $0.execute(sql: "DELETE FROM sync_issues WHERE seq = ?", arguments: [issue.seq]) }
    }

    // MARK: - Search

    /// Full-text search (prefix per word) across tasks, notes and events.
    public func search(_ query: String, limit: Int = 100) -> [(kind: Kind, id: String, title: String)] {
        let words = query.split(whereSeparator: { $0.isWhitespace || $0 == "\"" }).map { "\"" + $0.replacingOccurrences(of: "\"", with: "") + "\"*" }
        guard !words.isEmpty else { return [] }
        let match = words.joined(separator: " ")
        return (try? db.read { db in
            try Row.fetchAll(db, sql: "SELECT kind, id, title FROM search WHERE search MATCH ? ORDER BY rank LIMIT ?", arguments: [match, limit])
                .compactMap { r in Kind(rawValue: r["kind"]).map { ($0, r["id"] as String, r["title"] as String) } }
        }) ?? []
    }

    // MARK: - Data management

    /// Counts for Settings → Delete local data.
    public func counts() -> [Kind: Int] {
        var out: [Kind: Int] = [:]
        try? db.read { db in
            for k in Kind.allCases {
                out[k] = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM records WHERE kind = ? AND deleted_utc IS NULL", arguments: [k.rawValue]) ?? 0
            }
        }
        return out
    }
}
