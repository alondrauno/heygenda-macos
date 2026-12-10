import Foundation
import Security

/// An error from the cloud with its stable code (openapi `Error`), or a network failure.
public struct APIError: Error, LocalizedError, Sendable {
    public let status: Int
    public let code: String?
    public let message: String
    public let body: JSONObject?
    public var isNetwork: Bool { status == 0 }
    public var retryAfter: Int? { body?.int("retry_after_seconds").map(Int.init) }
    public var errorDescription: String? { message }

    public static func network(_ message: String = "No connection.") -> APIError { APIError(status: 0, code: nil, message: message, body: nil) }

    /// The account's space list came back incomplete (AL1-SPEC-0022 §13) and no space is known here yet: try later.
    public static let spacesIncomplete = APIError(status: 503, code: "SPACES_PARTIAL",
                                                  message: "Some of your spaces can't be reached right now. Hey Genda will try again; nothing was changed.", body: nil)
    public var isSpacesIncomplete: Bool { code == "SPACES_PARTIAL" }
}

/// HTTP transport, replaceable in tests.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: HTTPTransport {
    let session: URLSession
    public init(session: URLSession = URLSession(configuration: .ephemeral)) { self.session = session }
    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.network() }
        return (data, http)
    }
}

/// Where secrets live: the Keychain in the apps, memory in tests.
public protocol SecretStore: AnyObject, Sendable {
    func get(_ key: String) -> String?
    func set(_ value: String?, for key: String)
}

public final class MemorySecrets: SecretStore, @unchecked Sendable {
    private var values: [String: String] = [:]
    private let lock = NSLock()
    public init() {}
    public func get(_ key: String) -> String? { lock.withLock { values[key] } }
    public func set(_ value: String?, for key: String) { lock.withLock { values[key] = value } }
}

/// Generic passwords in the Keychain, this device only, available after first unlock (background sync).
public final class KeychainSecrets: SecretStore, @unchecked Sendable {
    let service: String
    public init(service: String) { self.service = service }

    private func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key]
    }

    public func get(_ key: String) -> String? {
        var q = query(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func set(_ value: String?, for key: String) {
        SecItemDelete(query(key) as CFDictionary)
        guard let value else { return }
        var q = query(key)
        q[kSecValueData as String] = Data(value.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }
}

/// The signed-in session. The refresh token is a secret (Keychain); everything else is plain state.
public struct SessionInfo: Codable, Sendable, Equatable {
    public var userId: String
    public var email: String
    public var tenantId: String?
    public var tenantName: String?
    public var syncEnabled: Bool
    public var deviceId: String?
}

/// The `/v1` API client: bearer tokens with rotation, failover between discovered endpoints, stable error codes.
public final class APIClient: @unchecked Sendable {
    public let transport: HTTPTransport
    let secrets: SecretStore
    /// Endpoints in priority order (discovery, or a fixed local address for the dev server).
    public var baseURLs: [URL]
    public var platform: String
    private var accessToken: String?
    private var accessExpires: Date = .distantPast
    private let lock = NSLock()
    private var refreshTask: Task<Void, Error>?

    static let refreshKey = "refresh_token"
    static let sessionKey = "session"

    public init(baseURLs: [URL], secrets: SecretStore, transport: HTTPTransport = URLSessionTransport(), platform: String) {
        self.baseURLs = baseURLs; self.secrets = secrets; self.transport = transport; self.platform = platform
    }

    public var configured: Bool { !baseURLs.isEmpty }

    public var session: SessionInfo? {
        get { secrets.get(APIClient.sessionKey).flatMap { try? JSONDecoder().decode(SessionInfo.self, from: Data($0.utf8)) } }
        set { secrets.set(newValue.flatMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) }, for: APIClient.sessionKey) }
    }

    public var signedIn: Bool { session != nil && secrets.get(APIClient.refreshKey) != nil }

    // MARK: - Sign-in (passwordless email code, unified registration and sign-in)

    public struct Challenge: Sendable { public let id: String; public let resendAfter: Int }

    public func startSignIn(email: String) async throws -> Challenge {
        let r = try await call("POST", "/v1/auth/email/start", body: ["email": .string(email)], auth: false)
        return Challenge(id: r.string("challenge_id") ?? "", resendAfter: Int(r.int("resend_after_seconds") ?? 60))
    }

    /// Signs in; returns whether this verification created the account (`created`; false for an existing account).
    @discardableResult
    public func verify(email: String, code: String, challengeId: String, deviceName: String) async throws -> Bool {
        let body: JSONObject = ["email": .string(email), "code": .string(code), "challenge_id": .string(challengeId),
                                "device": ["name": .string(String(deviceName.prefix(100))), "platform": .string(platform)]]
        let r = try await call("POST", "/v1/auth/email/verify", body: body, auth: false)
        storeTokens(r)
        let user = r.object("user")
        session = SessionInfo(userId: user?.string("id") ?? "", email: user?.string("email") ?? email, tenantId: nil, tenantName: nil,
                              syncEnabled: false, deviceId: r.object("session")?.string("device_id"))
        return r.bool("created") ?? false
    }

    private func storeTokens(_ r: JSONObject) {
        lock.withLock {
            accessToken = r.string("access_token")
            accessExpires = Instant.parse(r.string("access_token_expires_at")) ?? Date().addingTimeInterval(600)
        }
        secrets.set(r.string("refresh_token"), for: APIClient.refreshKey)
    }

    /// Rotates the refresh token. Never retried against a second endpoint while its outcome is unknown.
    func refresh() async throws {
        if let running = lock.withLock({ refreshTask }) { return try await running.value }
        let task = Task<Void, Error> {
            guard let token = secrets.get(APIClient.refreshKey) else { throw APIError(status: 401, code: "UNAUTHENTICATED", message: "Sign in again.", body: nil) }
            let r = try await call("POST", "/v1/auth/refresh", body: ["refresh_token": .string(token)], auth: false, failover: false)
            storeTokens(r)
        }
        lock.withLock { refreshTask = task }
        defer { lock.withLock { refreshTask = nil } }
        try await task.value
    }

    /// Ends this device's sign-in on the server (best effort) and forgets the tokens and session here.
    public func signOut() async {
        if signedIn { _ = try? await call("POST", "/v1/auth/logout") }
        forgetSession()
    }

    public func forgetSession() {
        lock.withLock { accessToken = nil; accessExpires = .distantPast }
        secrets.set(nil, for: APIClient.refreshKey)
        session = nil
    }

    // MARK: - Requests

    /// Calls the API and returns the JSON object (an empty object for 204).
    @discardableResult
    public func call(_ method: String, _ path: String, body: JSONObject? = nil, tenant: String? = nil, auth: Bool = true,
                     failover: Bool = true, headers: [String: String] = [:]) async throws -> JSONObject {
        let (data, _) = try await raw(method, path, body: body.map { JSONValue.object($0).data() }, contentType: "application/json",
                                       tenant: tenant, auth: auth, failover: failover, headers: headers)
        if data.isEmpty { return [:] }
        return (try? JSONValue.parse(data))?.object ?? [:]
    }

    public func raw(_ method: String, _ path: String, body: Data? = nil, contentType: String? = nil, tenant: String? = nil,
                    auth: Bool = true, failover: Bool = true, headers: [String: String] = [:]) async throws -> (Data, HTTPURLResponse) {
        guard configured else { throw APIError(status: 0, code: "NOT_CONFIGURED", message: "This build has no cloud address.", body: nil) }
        if auth {
            let expired = lock.withLock { accessToken == nil || accessExpires < Date().addingTimeInterval(30) }
            if expired { try await refresh() }
        }
        var attempt = 0
        while true {
            let (data, response) = try await send(method, path, body: body, contentType: contentType, tenant: tenant, auth: auth, failover: failover, headers: headers)
            if response.statusCode == 401, auth, attempt == 0 {
                attempt += 1
                try await refresh()
                continue
            }
            guard (200..<300).contains(response.statusCode) else { throw APIClient.error(data, response) }
            return (data, response)
        }
    }

    /// Failover only on transport errors, timeouts and 502/503/504; never on 401/403/404/429.
    private func send(_ method: String, _ path: String, body: Data?, contentType: String?, tenant: String?, auth: Bool, failover: Bool,
                      headers: [String: String]) async throws -> (Data, HTTPURLResponse) {
        var lastError: Error = APIError.network()
        let bases = failover ? baseURLs : Array(baseURLs.prefix(1))
        for base in bases {
            var req = URLRequest(url: URL(string: base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + path)!, timeoutInterval: 30)
            req.httpMethod = method
            req.httpBody = body
            if let contentType, body != nil { req.setValue(contentType, forHTTPHeaderField: "Content-Type") }
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            if auth, let token = lock.withLock({ accessToken }) { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
            if let tenant { req.setValue(tenant, forHTTPHeaderField: "X-Tenant-ID") }
            headers.forEach { req.setValue($1, forHTTPHeaderField: $0) }
            do {
                let (data, response) = try await transport.send(req)
                if [502, 503, 504].contains(response.statusCode), base != bases.last {
                    lastError = APIClient.error(data, response)
                    continue
                }
                return (data, response)
            } catch let e as APIError {
                throw e
            } catch {
                lastError = APIError.network((error as NSError).localizedDescription)
            }
        }
        throw lastError
    }

    static func error(_ data: Data, _ response: HTTPURLResponse) -> APIError {
        let body = (try? JSONValue.parse(data))?.object
        let e = body?.object("error")
        return APIError(status: response.statusCode, code: e?.string("code"),
                        message: e?.string("message") ?? HTTPURLResponse.localizedString(forStatusCode: response.statusCode), body: e)
    }

    // MARK: - Account

    public struct Space: Sendable, Hashable, Identifiable {
        public let id: String, type: String, name: String, role: String
    }

    /// The spaces the account belongs to. `partial`: a cell holding some of them did not answer (AL1-SPEC-0022 §13):
    /// the list is incomplete, a missing space is not known to be gone.
    public struct SpaceList: Sendable, Equatable {
        public let spaces: [Space]
        public let partial: Bool
    }

    public func spaceList() async throws -> SpaceList {
        let r = try await call("GET", "/v1/tenants")
        let spaces = (r.array("tenants") ?? []).compactMap { $0.object }.map {
            Space(id: $0.string("id") ?? "", type: $0.string("type") ?? "", name: $0.string("name") ?? "", role: $0.string("role") ?? "")
        }
        return SpaceList(spaces: spaces, partial: r.bool("partial") == true)
    }

    public func spaces() async throws -> [Space] { try await spaceList().spaces }

    /// The person's Personal space, created only when a complete list shows the account has none. From a partial list
    /// (AL1-SPEC-0022 §13) nothing is created: the space already known on this device (`known`) is kept, and without one
    /// `APIError.spacesIncomplete` asks to try again later, so a cell outage never makes a second personal space.
    public func personalSpace(known: String? = nil) async throws -> Space {
        let list = try await spaceList()
        if let s = list.spaces.first(where: { $0.type == "personal" }) { return s }
        if list.partial {
            if let known, !known.isEmpty {
                return list.spaces.first { $0.id == known }
                    ?? Space(id: known, type: "personal", name: session?.tenantName ?? "My space", role: "owner")
            }
            throw APIError.spacesIncomplete
        }
        let r = try await call("POST", "/v1/tenants", body: ["type": "personal"])
        return Space(id: r.string("id") ?? "", type: "personal", name: r.string("name") ?? "My space", role: "owner")
    }

    public func entitlements(tenant: String) async throws -> JSONObject { try await call("GET", "/v1/me/entitlements", tenant: tenant) }
    public func planQuota(tenant: String) async throws -> JSONObject { try await call("GET", "/v1/planning/quota", tenant: tenant) }
    public func plans() async throws -> JSONObject { try await call("GET", "/v1/billing/plans", auth: false) }
    /// The published plan catalog with its approved prices (read only: nothing can be bought in the app, D-006).
    public func planCatalog() async throws -> PlanCatalog { PlanCatalog(try await plans()) }
    public func devices() async throws -> [JSONObject] { (try await call("GET", "/v1/devices").array("devices") ?? []).compactMap(\.object) }
    public func deleteAccount() async throws { try await call("DELETE", "/v1/me"); forgetSession() }
}

extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock(); defer { unlock() }
        return try body()
    }
}
