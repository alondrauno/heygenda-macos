import CryptoKit
import Foundation

/// The Plan for me unlock banner a person saw (analytics spec §8.2): `account` for guests, `plan` for a plan without
/// Plan for me. The raw values are the registry's `gate` values.
public enum MagicGate: String, Sendable, Equatable, CaseIterable {
    case account, plan
}

/// One event of optional usage statistics. Only names and values of the server's registry exist here
/// (heygenda-backend internal/analytics/registry.go, schema version 1): enums, booleans and fixed values, never a
/// title, text, name, address, search word, date or object id. Adding an event means adding it to the registry first.
public enum TelemetryEvent: Equatable, Sendable {
    /// Where a task was added (registry `task_created.view`).
    public enum TaskView: String, Sendable, CaseIterable { case myday, important, planned, list, other }
    /// The object a tag was put on (registry `tag_applied.object`; Apple has no mail).
    public enum TagObject: String, Sendable, CaseIterable { case task, note, event }
    /// Planned navigation (registry `planner_navigated.unit`).
    public enum PlannerUnit: String, Sendable, CaseIterable { case month, day, today, jump }
    public enum Direction: String, Sendable, CaseIterable { case prev, next }
    /// Calendar module navigation (registry `calendar_navigated.direction`).
    public enum CalendarDirection: String, Sendable, CaseIterable { case prev, next, today, jump }
    public enum GateAction: String, Sendable, CaseIterable { case signIn = "sign_in", viewPlans = "view_plans" }
    public enum PlanResult: String, Sendable, CaseIterable { case saved, discarded, regenerated }
    public enum CrashKind: String, Sendable, CaseIterable { case fatal, unhandled }

    case enabled
    case launched(firstLaunch: Bool)
    case sessionStarted
    case taskCreated(TaskView)
    case taskCompleted, taskReopened, taskDeleted
    case listCreated, listDeleted
    case tagApplied(TagObject)
    case colorTagApplied(ColorTag)
    /// Planned (To-do) opened in Month or List (AL1-SPEC-0023 §8).
    case plannerOpened(PlannedCalendar.Mode)
    case plannerNavigated(PlannerUnit, Direction?)
    case plannerOverflowOpened
    /// The Calendar module's month (its agenda has no registry mode, so it is not counted).
    case calendarMonthOpened
    case calendarMonthNavigated(CalendarDirection)
    case gateShown(MagicGate)
    case gateClicked(MagicGate, GateAction)
    case gateDismissed(MagicGate)
    case planResult(PlanResult)
    case registrationStarted
    case registrationDone(newAccount: Bool)
    case syncEnabled
    /// Shared lists (registry `shared_list_created.mode`, `shared_list_joined`; AL1-SPEC-0010, 0011).
    case sharedListCreated(SharedMode)
    case sharedListJoined
    case crashed(CrashKind)

    public var name: String {
        switch self {
        case .enabled: return "telemetry_enabled"
        case .launched: return "app_launched"
        case .sessionStarted: return "session_started"
        case .taskCreated: return "task_created"
        case .taskCompleted: return "task_completed"
        case .taskReopened: return "task_reopened"
        case .taskDeleted: return "task_deleted"
        case .listCreated: return "list_created"
        case .listDeleted: return "list_deleted"
        case .tagApplied: return "tag_applied"
        case .colorTagApplied: return "color_tag_applied"
        case .plannerOpened: return "planner_opened"
        case .plannerNavigated: return "planner_navigated"
        case .plannerOverflowOpened: return "planner_overflow_opened"
        case .calendarMonthOpened: return "calendar_opened"
        case .calendarMonthNavigated: return "calendar_navigated"
        case .gateShown: return "magic_gate_shown"
        case .gateClicked: return "magic_gate_clicked"
        case .gateDismissed: return "magic_gate_dismissed"
        case .planResult: return "magic_plan_result"
        case .registrationStarted: return "registration_start"
        case .registrationDone: return "registration_done"
        case .syncEnabled: return "sync_enabled"
        case .sharedListCreated: return "shared_list_created"
        case .sharedListJoined: return "shared_list_joined"
        case .crashed: return "app_crashed"
        }
    }

    public var properties: JSONObject {
        switch self {
        case .launched(let first): return ["first_launch": .bool(first)]
        case .taskCreated(let v): return ["view": .string(v.rawValue)]
        case .tagApplied(let o): return ["object": .string(o.rawValue)]
        case .colorTagApplied(let c): return ["color": .string(c.rawValue)]
        case .plannerOpened(let m): return ["mode": .string(m.rawValue)]
        case .plannerNavigated(let unit, let direction):
            var p: JSONObject = ["unit": .string(unit.rawValue)]
            if let direction { p["direction"] = .string(direction.rawValue) }
            return p
        case .calendarMonthOpened: return ["mode": "month"]
        case .calendarMonthNavigated(let d): return ["mode": "month", "direction": .string(d.rawValue)]
        case .gateShown(let g), .gateDismissed(let g): return ["gate": .string(g.rawValue)]
        case .gateClicked(let g, let a): return ["gate": .string(g.rawValue), "action": .string(a.rawValue)]
        case .planResult(let r): return ["result": .string(r.rawValue)]
        case .registrationDone(let new): return ["kind": .string(new ? "new_account" : "existing_account")]
        case .crashed(let k): return ["kind": .string(k.rawValue)]
        case .sharedListCreated(let m): return ["mode": .string(m.rawValue)]
        default: return [:]
        }
    }
}

/// Where the choice, the random installation id, the queue and the crash marker are kept (device preferences, never
/// synced or backed up with account data).
public protocol TelemetryStore: AnyObject {
    func get(_ key: String) -> String?
    func set(_ value: String?, _ key: String)
    /// Written before returning (the crash marker: the process may end right after).
    func setNow(_ value: String?, _ key: String)
}

public final class DefaultsTelemetryStore: TelemetryStore, @unchecked Sendable {
    let defaults: UserDefaults
    public init(_ defaults: UserDefaults) { self.defaults = defaults }
    public func get(_ key: String) -> String? { defaults.string(forKey: key) }
    public func set(_ value: String?, _ key: String) { if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) } }
    public func setNow(_ value: String?, _ key: String) { set(value, key); defaults.synchronize() }
}

public final class MemoryTelemetryStore: TelemetryStore, @unchecked Sendable {
    private var values: [String: String] = [:]
    private let lock = NSLock()
    public init() {}
    public func get(_ key: String) -> String? { lock.withLock { values[key] } }
    public func set(_ value: String?, _ key: String) { lock.withLock { values[key] = value } }
    public func setNow(_ value: String?, _ key: String) { set(value, key) }
    /// Every stored value (tests: nothing before consent, nothing left after opting out).
    public var all: [String: String] { lock.withLock { values } }
}

/// What became of one batch: accepted, refused as invalid (dropped, never retried) or to be retried later.
public enum TelemetryOutcome: Equatable, Sendable {
    case accepted, invalid
    case retry(after: Int?)
}

/// Sends one batch (`{"events": [...]}`). `asAccount`: with the account's token (events recorded signed in); otherwise
/// without credentials, also when someone is signed in now.
public protocol TelemetryTransport: Sendable {
    func send(_ body: Data, asAccount: Bool) async -> TelemetryOutcome
}

/// `POST /v1/telemetry/events` through the API client. Endpoints are looked up first when there are none yet (the person
/// opted in, so the cloud may be contacted). An account batch whose session is gone is refused, never sent as a guest's.
public struct APITelemetryTransport: TelemetryTransport {
    let api: APIClient
    let prepare: @Sendable () async -> Void
    public init(api: APIClient, prepare: @escaping @Sendable () async -> Void = {}) { self.api = api; self.prepare = prepare }

    public func send(_ body: Data, asAccount: Bool) async -> TelemetryOutcome {
        if asAccount && !api.signedIn { return .invalid }
        await prepare()
        do {
            _ = try await api.raw("POST", "/v1/telemetry/events", body: body, contentType: "application/json", auth: asAccount, failover: true)
            return .accepted
        } catch let e as APIError {
            switch e.status {
            case 400, 413, 422: return .invalid
            case 401, 403: return asAccount ? .invalid : .retry(after: nil)
            case 429: return .retry(after: e.retryAfter ?? 60)
            default: return .retry(after: e.retryAfter)
            }
        } catch {
            return .retry(after: nil)
        }
    }
}

/// Optional usage statistics (AL1-SPEC-0011 §3–§6), the rules of the Web, Windows and Android apps: off by default and
/// on only when the person turns them on (Settings → Privacy & data). The installation id is random, made on opting in
/// and deleted with the queue on opting out; nothing is recorded before consent and nothing is replayed after it.
/// Events carry registry values only. Sending never blocks the app: a bounded persistent queue (1,000 events, one week),
/// batches of 50, exponential backoff with jitter and `Retry-After`, a refused batch dropped. Events recorded signed in
/// go with that account's token; events recorded as a guest go without credentials; events of an account that is no
/// longer signed in are dropped, never relabelled. Never available in fixture, demo, screenshot or UI-test runs.
public final class Telemetry: @unchecked Sendable {
    public static let enabledKey = "telemetry"
    public static let installationKey = "telemetry_installation"
    public static let queueKey = "telemetry_queue"
    public static let crashKey = "telemetry_running"
    static let accountField = "_account" // local only: removed before sending
    public static let maxQueue = 1000
    public static let batchSize = 50
    public static let maxAge: TimeInterval = 7 * 24 * 3600
    public static let sessionIdle: TimeInterval = 30 * 60
    public static let maxBackoff = 30 * 60

    let store: TelemetryStore
    let transport: TelemetryTransport?
    public let platform: String
    let appVersion: String
    let now: () -> Date
    /// The signed-in account now (its user id), or nil as a guest. Kept on this device only as a short hash.
    let account: () -> String?
    /// False in fixture, demo, screenshot and UI-test runs: nothing can be turned on, recorded or sent.
    public let available: Bool
    let autoFlush: Bool

    private let lock = NSLock()
    private var queue: [JSONObject]
    private var session: (id: String, last: Date)?
    private var timer: Task<Void, Never>?
    private var flushing = false
    /// Seconds to wait before the next attempt after a failure (0 after a success).
    public private(set) var backoff = 0

    public init(store: TelemetryStore, transport: TelemetryTransport?, platform: String, appVersion: String = Telemetry.bundleVersion(),
                now: @escaping () -> Date = Date.init, account: @escaping () -> String? = { nil }, available: Bool = true, autoFlush: Bool = true) {
        self.store = store; self.transport = transport; self.platform = platform
        self.appVersion = Telemetry.sanitized(appVersion); self.now = now; self.account = account
        self.available = available; self.autoFlush = autoFlush
        queue = []
        if available && store.get(Telemetry.enabledKey) == "on" { queue = load() }
    }

    public static func bundleVersion() -> String { (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "dev" }

    static func sanitized(_ v: String) -> String {
        let s = String(v.map { $0.isASCII && ($0.isLetter || $0.isNumber || ".+-".contains($0)) ? $0 : "-" }.prefix(32))
        return s.isEmpty ? "dev" : s
    }

    public var enabled: Bool { available && store.get(Telemetry.enabledKey) == "on" }

    /// Turns statistics on (a new random installation id) or off (deletes the queue, the id and the crash marker).
    public func setEnabled(_ on: Bool) {
        guard available, on != enabled else { return }
        if on {
            store.set("on", Telemetry.enabledKey)
            store.set(UUID().uuidString.lowercased(), Telemetry.installationKey)
            track(.enabled)
            track(.launched(firstLaunch: true))
        } else {
            lock.withLock {
                queue = []
                session = nil
                timer?.cancel(); timer = nil
                backoff = 0
            }
            store.set(nil, Telemetry.enabledKey)
            store.set(nil, Telemetry.installationKey)
            store.set(nil, Telemetry.queueKey)
            store.setNow(nil, Telemetry.crashKey)
        }
    }

    // MARK: - Launch, sessions and crashes

    /// At start: a run that ended without a clean exit (its marker is still there) is counted as `app_crashed` fatal in
    /// its own session and time; then this launch is recorded (only with statistics on).
    public func start() {
        guard available else { return }
        recordPreviousCrash()
        track(.launched(firstLaunch: false))
    }

    func recordPreviousCrash() {
        guard let marker = store.get(Telemetry.crashKey) else { return }
        store.setNow(nil, Telemetry.crashKey)
        guard enabled, let installation = store.get(Telemetry.installationKey) else { return }
        let parts = marker.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2, let at = Instant.parse(parts[0]), Telemetry.isUUID(parts[1]),
              at > now().addingTimeInterval(-Telemetry.maxAge) else { return }
        lock.withLock {
            push(installation, .crashed(.fatal), at: at, sessionId: parts[1], tag: nil)
        }
        schedule(30)
    }

    /// The app is ending normally (Mac: quitting; iPhone: going to the background, where the system may end it).
    public func cleanExit() {
        guard available else { return }
        store.setNow(nil, Telemetry.crashKey)
        schedule(0)
    }

    /// Back in the foreground: the open session is marked as running again.
    public func resume() {
        guard enabled else { return }
        lock.withLock {
            if let s = session, now().timeIntervalSince(s.last) < Telemetry.sessionIdle { writeMarker(s.id, now()) }
        }
    }

    /// The last-resort handler is running (an uncaught exception): the marker is refreshed synchronously and stays, so
    /// the next start reports a fatal crash. Never throws, never records content.
    public func crashing() {
        guard enabled, let s = lock.withLock({ session }) else { return }
        writeMarker(s.id, now())
    }

    private func writeMarker(_ sessionId: String, _ at: Date) {
        store.setNow(Telemetry.iso(at) + " " + sessionId, Telemetry.crashKey)
    }

    // MARK: - Recording

    /// Records one event if statistics are on (never otherwise). A new session starts after 30 minutes without events.
    public func track(_ event: TelemetryEvent) {
        guard enabled, let installation = store.get(Telemetry.installationKey) else { return }
        let at = now()
        let tag = account().map(Telemetry.accountTag)
        let size: Int = lock.withLock {
            if session == nil || at.timeIntervalSince(session!.last) >= Telemetry.sessionIdle {
                session = (UUID().uuidString.lowercased(), at)
                if event != .sessionStarted { push(installation, .sessionStarted, at: at, sessionId: session!.id, tag: tag) }
            }
            session!.last = at
            push(installation, event, at: at, sessionId: session!.id, tag: tag)
            writeMarker(session!.id, at)
            return queue.count
        }
        schedule(size >= 20 || event.name == "registration_done" ? 0 : 30)
    }

    /// Caller holds the lock.
    private func push(_ installation: String, _ event: TelemetryEvent, at: Date, sessionId: String, tag: String?) {
        var e: JSONObject = [
            "schema_version": 1, "event_id": .string(UUID().uuidString.lowercased()), "event_name": .string(event.name),
            "occurred_at": .string(Telemetry.iso(at)), "installation_id": .string(installation), "session_id": .string(sessionId),
            "platform": .string(platform), "app_version": .string(appVersion),
        ]
        let props = event.properties
        if !props.isEmpty { e["properties"] = .object(props) }
        if let tag { e[Telemetry.accountField] = .string(tag) }
        queue.append(e)
        if queue.count > Telemetry.maxQueue { queue.removeFirst(queue.count - Telemetry.maxQueue) } // the oldest go first
        save()
    }

    /// What is waiting to be sent, as it will be sent (tests and diagnostics).
    public func pending() -> [JSONObject] { lock.withLock { queue.map { $0.filter { $0.key != Telemetry.accountField } } } }

    /// Whether each waiting event was recorded signed in (tests).
    public func pendingAsAccount() -> [Bool] { lock.withLock { queue.map { $0[Telemetry.accountField] != nil } } }

    // MARK: - Sending

    private func schedule(_ delay: Int) {
        guard autoFlush, transport != nil, enabled else { return }
        lock.withLock {
            guard timer == nil else { return }
            let wait = max(delay, backoff)
            let jitter = wait > 0 ? Double.random(in: 0...(Double(wait) * 0.2)) : 0
            timer = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64((Double(wait) + jitter) * 1_000_000_000))
                guard let self, !Task.isCancelled else { return }
                self.lock.withLock { self.timer = nil }
                await self.flush()
            }
        }
    }

    /// Sends what is queued, a batch at a time (one kind per batch: guest or account). Failures keep the events for
    /// later; a refused batch is dropped. Never throws.
    public func flush() async {
        guard let transport, enabled else { return }
        guard lock.withLock({ () -> Bool in if flushing { return false }; flushing = true; return true }) else { return }
        defer { lock.withLock { flushing = false } }
        lock.withLock { dropExpired() }
        while enabled {
            let batch: [JSONObject] = lock.withLock {
                guard let first = queue.first else { return [] }
                let tag = first[Telemetry.accountField]
                return Array(queue.prefix(Telemetry.batchSize).prefix { $0[Telemetry.accountField] == tag })
            }
            guard let first = batch.first else { return }
            let tag = first.string(Telemetry.accountField)
            let outcome: TelemetryOutcome
            if let tag, tag != account().map(Telemetry.accountTag) {
                outcome = .invalid // recorded for an account that is not signed in now: dropped, never relabelled
            } else {
                let wire: [JSONValue] = batch.map { .object($0.filter { $0.key != Telemetry.accountField }) }
                outcome = await transport.send(JSONValue.object(["events": .array(wire)]).data(), asAccount: tag != nil)
            }
            switch outcome {
            case .accepted, .invalid:
                lock.withLock {
                    let ids = Set(batch.compactMap { $0.string("event_id") })
                    queue.removeAll { ids.contains($0.string("event_id") ?? "") }
                    save()
                    backoff = 0
                }
            case .retry(let after):
                let next: Int = lock.withLock {
                    backoff = max(after ?? 0, min(max(backoff * 2, 30), Telemetry.maxBackoff))
                    return backoff
                }
                schedule(next)
                return
            }
        }
    }

    // MARK: - Storage

    private func dropExpired() {
        let cutoff = now().addingTimeInterval(-Telemetry.maxAge)
        let before = queue.count
        queue.removeAll { (Instant.parse($0.string("occurred_at")) ?? .distantPast) <= cutoff }
        if queue.count != before { save() }
    }

    private func load() -> [JSONObject] {
        guard let text = store.get(Telemetry.queueKey), let items = (try? JSONValue.parse(text))?.array else { return [] }
        let cutoff = now().addingTimeInterval(-Telemetry.maxAge)
        return Array(items.compactMap(\.object).filter { (Instant.parse($0.string("occurred_at")) ?? .distantPast) > cutoff }.suffix(Telemetry.maxQueue))
    }

    private func save() { store.set(JSONValue.array(queue.map(JSONValue.object)).text, Telemetry.queueKey) }

    static func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: d)
    }

    static func isUUID(_ s: String) -> Bool { s.range(of: "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", options: .regularExpression) != nil }

    /// A short local hash of the account id: tells which account recorded an event without keeping the id itself.
    static func accountTag(_ userId: String) -> String {
        SHA256.hash(data: Data(("heygenda-telemetry:" + userId).utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Last-resort handler

    nonisolated(unsafe) static weak var crashTarget: Telemetry?
    nonisolated(unsafe) static var previousHandler: (@convention(c) (NSException) -> Void)?
    nonisolated(unsafe) static var handlerInstalled = false

    /// Installs the uncaught-exception handler once per process: it refreshes the crash marker of `self`, then runs the
    /// handler that was there before. (Swift runtime traps end the process without a handler; the marker left by the
    /// running session reports them at the next start.)
    public func installCrashHandler() {
        guard available else { return }
        Telemetry.crashTarget = self
        guard !Telemetry.handlerInstalled else { return }
        Telemetry.handlerInstalled = true
        Telemetry.previousHandler = NSGetUncaughtExceptionHandler()
        NSSetUncaughtExceptionHandler { exception in
            Telemetry.crashTarget?.crashing()
            Telemetry.previousHandler?(exception)
        }
    }
}
