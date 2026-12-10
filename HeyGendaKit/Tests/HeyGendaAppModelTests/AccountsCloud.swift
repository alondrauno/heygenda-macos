import Foundation
import HeyGendaKit

/// An in-memory cloud with several accounts and spaces, for the guest-to-account scenarios (AL1-SPEC-0011 §9.3):
/// passwordless sign-in per email, bearer tokens per account, spaces with membership checks (a request for a space the
/// account is not a member of is refused with TENANT_NOT_FOUND, like the backend), plan entitlements per space, the
/// /v1/sync protocol (versions, base_version conflicts, idempotent receipts, change feed) and task files.
final class AccountsCloud: HTTPTransport, @unchecked Sendable {
    struct Rec { var obj: JSONObject; var version: Int64; var deleted: Bool }
    final class Space {
        let id: String, type: String
        var paid = true
        var records: [String: Rec] = [:] // "kind/id"
        var log: [(seq: Int, key: String)] = []
        var receipts: [String: JSONObject] = [:]
        var files: [String: Data] = [:]
        var completions: [JSONObject] = []
        init(id: String, type: String) { self.id = id; self.type = type }
    }

    let lock = NSLock()
    var users: [String: String] = [:] // email -> user id
    var members: [String: [String]] = [:] // user id -> space ids (first is listed first)
    var spaces: [String: Space] = [:]
    var offline = false
    /// The next push is applied by the server, then the connection breaks before the answer arrives.
    var dropNextPushResponse = false
    /// Task-file uploads fail with 503 (an interrupted attachment upload).
    var filesBusy = false
    /// The server fails every push with 500 (a server rejection mid-merge).
    var pushFails = false
    private(set) var requests: [(user: String?, tenant: String?, call: String)] = []
    private(set) var pushes: [(tenant: String, mutations: [JSONObject])] = []

    /// A new account with a personal space (and optionally a family space listed before it).
    @discardableResult
    func account(_ email: String, familyFirst: String? = nil) -> (user: String, personal: String) {
        lock.withLock {
            let user = "u-" + email.prefix(while: { $0 != "@" })
            users[email] = user
            let personal = "t-" + user
            spaces[personal] = Space(id: personal, type: "personal")
            var list = [personal]
            if let familyFirst {
                if spaces[familyFirst] == nil { spaces[familyFirst] = Space(id: familyFirst, type: "family") }
                list.insert(familyFirst, at: 0)
            }
            members[user] = list
            return (user, personal)
        }
    }

    func space(_ id: String) -> Space { lock.withLock { spaces[id]! } }

    /// Creates in `tenant` (the server accepted them), so they can be checked one by one.
    func creates(in tenant: String) -> [String] {
        lock.withLock {
            pushes.filter { $0.tenant == tenant }.flatMap(\.mutations).filter { $0.string("action") == "create" }
                .map { m in (m.string("resource_type") ?? "") + "/" + (m.string("resource_id") ?? "") }
        }
    }

    func live(_ tenant: String, _ kind: String) -> [JSONObject] {
        lock.withLock { spaces[tenant]!.records.filter { $0.key.hasPrefix(kind + "/") && !$0.value.deleted }.map(\.value.obj) }
    }

    func calls(where match: (String?, String?, String) -> Bool) -> Int { lock.withLock { requests.filter { match($0.user, $0.tenant, $0.call) }.count } }

    func remoteWrite(_ tenant: String, _ kind: String, _ obj: JSONObject) { lock.withLock { write(spaces[tenant]!, kind, obj) } }

    private func write(_ s: Space, _ kind: String, _ obj: JSONObject) {
        let k = kind + "/" + obj.string("id")!
        s.records[k] = Rec(obj: obj, version: (s.records[k]?.version ?? 0) + 1, deleted: false)
        s.log.append((s.log.count + 1, k))
    }

    private func envelope(_ key: String, _ r: Rec) -> JSONObject {
        let kind = String(key.split(separator: "/")[0])
        return ["id": r.obj["id"]!, "version": .int(r.version), "schema_version": 1, "updated_at": "2026-12-09T10:00:00Z", kind: .object(r.obj)]
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (status, body, data, lost) = try lock.withLock { try handle(request) }
        if lost { throw URLError(.networkConnectionLost) }
        let payload = data ?? (body.map { JSONValue.object($0).data() } ?? Data())
        return (payload, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    private func error(_ status: Int, _ code: String, _ extra: JSONObject = [:]) -> (Int, JSONObject?, Data?, Bool) {
        var e: JSONObject = ["code": .string(code), "message": .string(code.lowercased()), "request_id": "r"]
        extra.forEach { e[$0] = $1 }
        return (status, ["error": .object(e)], nil, false)
    }

    private func handle(_ req: URLRequest) throws -> (Int, JSONObject?, Data?, Bool) {
        if offline { throw URLError(.notConnectedToInternet) }
        let comps = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)!
        let q = Dictionary(uniqueKeysWithValues: (comps.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        let method = req.httpMethod ?? "GET", path = comps.path
        let user = req.value(forHTTPHeaderField: "Authorization").map { String($0.dropFirst("Bearer at-".count)) }
        let tenant = req.value(forHTTPHeaderField: "X-Tenant-ID")
        requests.append((user, tenant, method + " " + path))
        let body = req.httpBody.flatMap { try? JSONValue.parse($0).object } ?? [:]

        switch (method, path) {
        case ("POST", "/v1/auth/email/start"):
            return (202, ["challenge_id": "c-1", "expires_in_seconds": 600, "resend_after_seconds": 60], nil, false)
        case ("POST", "/v1/auth/email/verify"):
            guard body.string("code") == "123456", let email = body.string("email"), let u = users[email] else { return error(400, "INVALID_CODE") }
            return (200, ["token_type": "Bearer", "access_token": .string("at-" + u), "access_token_expires_at": "2099-01-01T00:00:00Z",
                          "refresh_token": .string("rt-" + u), "session": ["id": "s", "device_id": "d"], "user": ["id": .string(u), "email": .string(email)]], nil, false)
        case ("POST", "/v1/auth/refresh"):
            let u = String((body.string("refresh_token") ?? "").dropFirst(3))
            guard members[u] != nil else { return error(401, "REFRESH_INVALID") }
            return (200, ["access_token": .string("at-" + u), "access_token_expires_at": "2099-01-01T00:00:00Z", "refresh_token": .string("rt-" + u)], nil, false)
        default: break
        }
        guard let user, let mine = members[user] else { return error(401, "UNAUTHENTICATED") }
        switch (method, path) {
        case ("POST", "/v1/auth/logout"): return (204, nil, nil, false)
        case ("GET", "/v1/tenants"):
            return (200, ["tenants": .array(mine.map { id in .object(["id": .string(id), "type": .string(spaces[id]!.type), "name": "Space", "role": "owner"]) })], nil, false)
        case ("POST", "/v1/tenants"):
            return error(409, "UNEXPECTED_CREATE")
        default: break
        }
        guard let tenant, mine.contains(tenant), let s = spaces[tenant] else { return error(404, "TENANT_NOT_FOUND") }
        switch (method, path) {
        case ("GET", "/v1/me/entitlements"): return (200, ["paid": .bool(s.paid)], nil, false)
        case ("GET", "/v1/task-files/limits"):
            return (200, ["attachments": .string(s.paid ? "available" : "unavailable"), "max_file_bytes": 26_214_400, "max_per_task": 10, "quota_bytes": 0, "space_used_bytes": 0], nil, false)
        case ("GET", "/v1/sync/bootstrap"):
            guard s.paid else { return error(403, "ENTITLEMENT_REQUIRED") }
            let items: [JSONValue] = s.records.sorted { $0.key < $1.key }.filter { !$0.value.deleted }.map { k, r in
                ["resource_type": .string(String(k.split(separator: "/")[0])), "action": "upsert", "resource_id": r.obj["id"]!, "record": .object(envelope(k, r))]
            }
                + s.completions.map { c in ["resource_type": "completion", "action": "upsert", "resource_id": c["id"]!, "record": .object(c)] }
            return (200, ["items": .array(items), "cursor": .string("c\(s.log.count)")], nil, false)
        case ("GET", "/v1/sync/changes"):
            guard s.paid else { return error(403, "ENTITLEMENT_REQUIRED") }
            let at = Int((q["cursor"] ?? "c0").dropFirst()) ?? 0
            var changes: [JSONValue] = []
            for e in s.log where e.seq > at {
                let r = s.records[e.key]!
                let kind = String(e.key.split(separator: "/")[0])
                changes.append(r.deleted
                    ? ["resource_type": .string(kind), "action": "delete", "resource_id": r.obj["id"]!, "version": .int(r.version)]
                    : ["resource_type": .string(kind), "action": "upsert", "resource_id": r.obj["id"]!, "record": .object(envelope(e.key, r))])
            }
            return (200, ["changes": .array(changes), "cursor": .string("c\(s.log.count)"), "has_more": false], nil, false)
        case ("POST", "/v1/sync/push"):
            guard s.paid else { return error(403, "ENTITLEMENT_REQUIRED", ["entitlement_state": "none"]) }
            if pushFails { return error(500, "INTERNAL") }
            let mutations = (body.array("mutations") ?? []).compactMap(\.object)
            pushes.append((tenant, mutations))
            let results = mutations.map { JSONValue.object(apply(s, $0)) }
            if dropNextPushResponse { dropNextPushResponse = false; return (200, nil, nil, true) }
            return (200, ["results": .array(results)], nil, false)
        default:
            if path.hasPrefix("/v1/task-files/") {
                let sha = String(path.dropFirst("/v1/task-files/".count))
                guard s.paid else { return error(403, "ENTITLEMENT_REQUIRED") }
                if method == "PUT" {
                    if filesBusy { return error(503, "BUSY") }
                    s.files[sha] = req.httpBody ?? Data()
                    return (201, ["id": .string(sha)], nil, false)
                }
                if method == "GET", let data = s.files[sha] { return (200, nil, data, false) }
            }
            return error(404, "NOT_FOUND")
        }
    }

    private func apply(_ s: Space, _ m: JSONObject) -> JSONObject {
        let mid = m.string("mutation_id")!
        if var r = s.receipts[mid] { r["replayed"] = true; return r }
        let kind = m.string("resource_type")!, k = kind + "/" + m.string("resource_id")!
        var result: JSONObject = ["mutation_id": .string(mid)]
        let existing = s.records[k]
        switch m.string("action")! {
        case "create":
            if let existing, !existing.deleted {
                result["status"] = "conflict"; result["code"] = "ALREADY_EXISTS"; result["current"] = .object(envelope(k, existing))
                return result
            }
            write(s, kind, m.object("resource")!)
        case "patch":
            guard let existing, !existing.deleted else { result["status"] = "conflict"; result["code"] = "NOT_FOUND"; result["current_deleted"] = true; return result }
            if existing.version != m.int("base_version") {
                result["status"] = "conflict"; result["code"] = "VERSION_CONFLICT"; result["current"] = .object(envelope(k, existing)); return result
            }
            var obj = existing.obj
            for (key, value) in m.object("changes")! { if value.isNull { obj.removeValue(forKey: key) } else { obj[key] = value } }
            write(s, kind, obj)
            if let c = m.object("append_completion") { s.completions.append(c) }
        default:
            guard let existing, !existing.deleted else { result["status"] = "conflict"; result["code"] = "NOT_FOUND"; result["current_deleted"] = true; return result }
            s.records[k] = Rec(obj: existing.obj, version: existing.version + 1, deleted: true)
            s.log.append((s.log.count + 1, k))
            result["status"] = "applied"; s.receipts[mid] = result
            return result
        }
        result["status"] = "applied"
        result["record"] = .object(envelope(k, s.records[k]!))
        s.receipts[mid] = result
        return result
    }
}
