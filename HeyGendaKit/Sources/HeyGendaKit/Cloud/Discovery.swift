import CryptoKit
import Foundation

/// Signed cloud discovery (`alondra1.discovery/v1`), verified exactly as heygenda-infra discovery/README.md specifies;
/// passes the 32 shared fixture cases. Nothing in a manifest is read before its signature verified.
public enum Discovery {
    public enum Failure: String, Error, Sendable {
        case tooLarge = "TOO_LARGE", badSignature = "BAD_SIGNATURE", untrustedKey = "UNTRUSTED_KEY", malformed = "MALFORMED"
        case unsupportedSchema = "UNSUPPORTED_SCHEMA", wrongEnvironment = "WRONG_ENVIRONMENT", badValidity = "BAD_VALIDITY"
        case notYetValid = "NOT_YET_VALID", expired = "EXPIRED", rollback = "ROLLBACK", badEndpoint = "BAD_ENDPOINT", noEndpoints = "NO_ENDPOINTS"
    }

    public struct TrustedKey: Sendable {
        public let keyId: String
        public let environment: String
        public let publicKey: Data
        public init(keyId: String, environment: String, publicKeyBase64: String) {
            self.keyId = keyId; self.environment = environment; self.publicKey = Data(base64Encoded: publicKeyBase64) ?? Data()
        }
    }

    public struct Endpoint: Sendable, Hashable {
        public let id: String
        public let url: URL
        public let priority: Int
    }

    public struct Manifest: Sendable {
        public let version: Int64
        public let expiresAt: Date
        public let endpoints: [Endpoint]
        public let bytes: Data
    }

    /// Public keys of the dev environment (heygenda-infra discovery/trust/dev.json). Public, safe to embed.
    public static let devTrust = [TrustedKey(keyId: "dev-2026-1", environment: "dev", publicKeyBase64: "9866fABqc4F5q2wLZ2WgMZ0KF5AUZwXepQo5KYqGCSw=")]
    public static let devSources = [URL(string: "https://config.heygenda.dev/manifest.json")!, URL(string: "https://config2.heygenda.dev/manifest.json")!]

    static let maxBytes = 64 * 1024
    static let maxValidity: TimeInterval = 90 * 86_400

    public static func verify(manifest: Data, signature: Data, environment: String, trust: [TrustedKey], now: Date, cached: Data?) -> Result<Manifest, Failure> {
        // 1. Size
        guard manifest.count <= maxBytes, signature.count <= maxBytes else { return .failure(.tooLarge) }
        // 2. Signature, before anything in the manifest is read
        guard let sig = (try? JSONValue.parse(signature))?.object, sig.string("alg") == "Ed25519",
              let keyId = sig.string("key_id"), let b64 = sig.string("signature"),
              let raw = strictBase64(b64), raw.count == 64 else { return .failure(.badSignature) }
        guard let key = trust.first(where: { $0.keyId == keyId && $0.environment == environment }) else { return .failure(.untrustedKey) }
        guard let pub = try? Curve25519.Signing.PublicKey(rawRepresentation: key.publicKey),
              pub.isValidSignature(raw, for: manifest) else { return .failure(.badSignature) }
        // 3. Structure
        guard let m = (try? JSONValue.parse(manifest))?.object else { return .failure(.malformed) }
        guard m.string("schema") == "alondra1.discovery/v1" else { return .failure(.unsupportedSchema) }
        // 4. Environment
        guard m.string("environment") == environment else { return .failure(.wrongEnvironment) }
        // 5. Validity
        guard let issued = Instant.parse(m.string("issued_at")), let expires = Instant.parse(m.string("expires_at")) else { return .failure(.malformed) }
        let span = expires.timeIntervalSince(issued)
        guard span > 0, span <= maxValidity else { return .failure(.badValidity) }
        guard issued <= now.addingTimeInterval(300) else { return .failure(.notYetValid) }
        guard now < expires else { return .failure(.expired) }
        // 6. Version and rollback
        guard case .int(let version)? = m["version"], version > 0 else { return .failure(.malformed) }
        if let cached, let cachedVersion = (try? JSONValue.parse(cached))?.object?.int("version") {
            if version < cachedVersion || (version == cachedVersion && cached != manifest) { return .failure(.rollback) }
        }
        // 7. Endpoints
        var seen = Set<String>()
        var usable: [Endpoint] = []
        for e in (m.array("endpoints") ?? []) {
            guard let o = e.object, let id = o.string("id"), matches(id, "^[a-z0-9-]{1,32}$"), seen.insert(id).inserted,
                  let region = o.string("region"), matches(region, "^[a-z0-9]{2,16}$"),
                  let priority = o.int("priority"), (0...1000).contains(priority),
                  o.string("service") == "alondra1-api",
                  let urlText = o.string("url"), let url = endpointURL(urlText, environment: environment) else { return .failure(.badEndpoint) }
            let versions = (o.array("api_versions") ?? []).compactMap(\.string)
            if o.bool("enabled") == true, versions.contains("v1") { usable.append(Endpoint(id: id, url: url, priority: Int(priority))) }
        }
        // 8. Usable endpoints
        usable.sort { ($0.priority, $0.id) < ($1.priority, $1.id) }
        guard !usable.isEmpty else { return .failure(.noEndpoints) }
        return .success(Manifest(version: version, expiresAt: expires, endpoints: usable, bytes: manifest))
    }

    static func strictBase64(_ s: String) -> Data? {
        guard s.count % 4 == 0, matches(s, "^[A-Za-z0-9+/]*={0,2}$"), let d = Data(base64Encoded: s) else { return nil }
        return d.base64EncodedString() == s ? d : nil
    }

    static func matches(_ s: String, _ pattern: String) -> Bool {
        s.range(of: pattern, options: .regularExpression) != nil
    }

    /// `https://` + lowercase host only, the host allowed for the environment.
    static func endpointURL(_ text: String, environment: String) -> URL? {
        let prefix = "https://"
        guard text.hasPrefix(prefix) else { return nil }
        var host = String(text.dropFirst(prefix.count))
        if host.hasSuffix("/") { host.removeLast() }
        // The Dev zone moves to heygenda.dev (AL1-SPEC-0017) while alondra1.dev keeps serving: both are Dev.
        let domains = environment == "prod" ? ["heygenda.com"] : environment == "dev" ? ["heygenda.dev", "alondra1.dev"] : []
        let label = "[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?"
        guard domains.contains(where: { domain in
            matches(host, "^(api|\(label)-api)\\.\(NSRegularExpression.escapedPattern(for: domain))$")
        }) else { return nil }
        return URL(string: prefix + host)
    }
}

/// Fetches and caches the dev manifest: primary, then mirror, then the last verified copy. No redirects.
public final class EndpointResolver: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let sources: [URL]
    let trust: [Discovery.TrustedKey]
    let environment: String
    let cacheURL: URL?
    private lazy var session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)

    public init(environment: String = "dev", sources: [URL] = Discovery.devSources, trust: [Discovery.TrustedKey] = Discovery.devTrust, cacheURL: URL?) {
        self.environment = environment; self.sources = sources; self.trust = trust; self.cacheURL = cacheURL
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }

    public func resolve(now: Date = Date()) async -> [URL] {
        let cached = cacheURL.flatMap { try? Data(contentsOf: $0) }
        for source in sources {
            do {
                var req = URLRequest(url: source, timeoutInterval: 10)
                req.cachePolicy = .reloadIgnoringLocalCacheData
                let (m, r1) = try await session.data(for: req)
                let (s, r2) = try await session.data(for: URLRequest(url: source.appendingPathExtension("sig"), timeoutInterval: 10))
                guard (r1 as? HTTPURLResponse)?.statusCode == 200, (r2 as? HTTPURLResponse)?.statusCode == 200 else { continue }
                if case .success(let manifest) = Discovery.verify(manifest: m, signature: s, environment: environment, trust: trust, now: now, cached: cached) {
                    if let cacheURL { try? m.write(to: cacheURL, options: .atomic) }
                    return manifest.endpoints.map(\.url)
                }
            } catch { continue }
        }
        // The cached copy was verified when stored; it is still bounded by its own expiry.
        if let cached, let o = (try? JSONValue.parse(cached))?.object, let exp = Instant.parse(o.string("expires_at")), now < exp {
            return (o.array("endpoints") ?? []).compactMap { e -> (Int64, String, URL)? in
                guard let eo = e.object, eo.bool("enabled") == true, let u = eo.string("url").flatMap({ Discovery.endpointURL($0, environment: environment) }) else { return nil }
                return (eo.int("priority") ?? 0, eo.string("id") ?? "", u)
            }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
        }
        return []
    }
}
