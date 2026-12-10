import Foundation
import Testing
@testable import HeyGendaKit

/// Records every batch; answers with the scripted outcomes (then `accepted`).
final class FakeTelemetryTransport: TelemetryTransport, @unchecked Sendable {
    struct Batch { let events: [JSONObject]; let asAccount: Bool }
    private let lock = NSLock()
    private var _batches: [Batch] = []
    var outcomes: [TelemetryOutcome] = []
    var batches: [Batch] { lock.withLock { _batches } }
    func send(_ body: Data, asAccount: Bool) async -> TelemetryOutcome {
        let events = ((try? JSONValue.parse(body))?.object?.array("events") ?? []).compactMap(\.object)
        return lock.withLock {
            _batches.append(Batch(events: events, asAccount: asAccount))
            return outcomes.isEmpty ? .accepted : outcomes.removeFirst()
        }
    }
}

/// A mutable clock and account for one test.
final class TelemetryWorld: @unchecked Sendable {
    var now = Instant.parse("2026-12-09T10:00:00Z")!
    var account: String?
}

/// The server registry (heygenda-backend internal/analytics/registry.go, schema version 1), the part this app may send:
/// event name → property → allowed values ("bool" for booleans). Copied here so a new client event cannot appear without
/// a reviewed registry entry.
let registry: [String: [String: Set<String>]] = [
    "app_launched": ["first_launch": ["bool"]], "session_started": [:], "telemetry_enabled": [:],
    "app_crashed": ["kind": ["fatal", "unhandled"]],
    "registration_start": [:], "registration_done": ["kind": ["new_account", "existing_account"]], "sync_enabled": [:],
    "task_created": ["view": ["myday", "important", "planned", "list", "other"]],
    "task_completed": [:], "task_reopened": [:], "task_edited": [:], "task_deleted": [:], "list_created": [:], "list_deleted": [:],
    "planner_opened": ["mode": ["month", "list"]],
    "planner_navigated": ["unit": ["month", "day", "today", "jump"], "direction": ["prev", "next"]],
    "planner_overflow_opened": [:],
    "color_tag_applied": ["color": ["red", "orange", "yellow", "green", "teal", "cyan", "blue", "purple", "pink", "gray", "black"]],
    "calendar_opened": ["mode": ["month", "week", "day"]],
    "calendar_navigated": ["mode": ["month", "week", "day"], "direction": ["prev", "next", "today", "jump"]],
    "tag_applied": ["object": ["task", "note", "event", "mail"]],
    "magic_gate_shown": ["gate": ["account", "plan"]],
    "magic_gate_clicked": ["gate": ["account", "plan"], "action": ["sign_in", "view_plans"]],
    "magic_gate_dismissed": ["gate": ["account", "plan"]],
    "magic_plan_result": ["result": ["saved", "discarded", "regenerated"]],
    "shared_list_created": ["mode": ["collaborative", "assigned", "individual"]], "shared_list_joined": [:],
]

/// Every event this app can record.
let allEvents: [TelemetryEvent] = {
    var out: [TelemetryEvent] = [.enabled, .launched(firstLaunch: true), .launched(firstLaunch: false), .sessionStarted,
                                 .taskCompleted, .taskReopened, .taskDeleted, .listCreated, .listDeleted, .plannerOverflowOpened,
                                 .calendarMonthOpened, .registrationStarted, .registrationDone(newAccount: true),
                                 .registrationDone(newAccount: false), .syncEnabled, .sharedListJoined]
    out += SharedMode.allCases.map { .sharedListCreated($0) }
    out += TelemetryEvent.TaskView.allCases.map { .taskCreated($0) }
    out += TelemetryEvent.TagObject.allCases.map { .tagApplied($0) }
    out += ColorTag.allCases.map { .colorTagApplied($0) }
    out += PlannedCalendar.Mode.allCases.map { .plannerOpened($0) }
    for u in TelemetryEvent.PlannerUnit.allCases {
        out.append(.plannerNavigated(u, nil))
        out += TelemetryEvent.Direction.allCases.map { .plannerNavigated(u, $0) }
    }
    out += TelemetryEvent.CalendarDirection.allCases.map { .calendarMonthNavigated($0) }
    for g in MagicGate.allCases {
        out += [.gateShown(g), .gateDismissed(g)]
        out += TelemetryEvent.GateAction.allCases.map { .gateClicked(g, $0) }
    }
    out += TelemetryEvent.PlanResult.allCases.map { .planResult($0) }
    out += TelemetryEvent.CrashKind.allCases.map { .crashed($0) }
    return out
}()

func telemetry(_ store: TelemetryStore = MemoryTelemetryStore(), _ transport: TelemetryTransport? = FakeTelemetryTransport(),
               world: TelemetryWorld = TelemetryWorld(), available: Bool = true) -> Telemetry {
    Telemetry(store: store, transport: transport, platform: "macos", appVersion: "1.2.3", now: { world.now }, account: { world.account },
              available: available, autoFlush: false)
}

@Suite("Usage statistics (AL1-SPEC-0011 §3–§6)")
struct TelemetryTests {
    @Test func nothingIsRecordedOrSentBeforeConsent() async {
        let store = MemoryTelemetryStore(), fake = FakeTelemetryTransport()
        let t = telemetry(store, fake)
        #expect(!t.enabled, "off by default")
        t.start()
        t.track(.taskCreated(.myday))
        t.crashing()
        await t.flush()
        #expect(t.pending().isEmpty)
        #expect(fake.batches.isEmpty)
        #expect(store.all.isEmpty, "no id, no queue, no marker before opting in")
    }

    @Test func optingInMakesARandomIdAndOptingOutDeletesItWithTheQueue() async {
        let store = MemoryTelemetryStore(), fake = FakeTelemetryTransport()
        let t = telemetry(store, fake)
        t.setEnabled(true)
        let id = store.get(Telemetry.installationKey)
        #expect(id.map(Telemetry.isUUID) == true)
        #expect(t.pending().map { $0.string("event_name") } == ["session_started", "telemetry_enabled", "app_launched"])
        t.track(.listCreated)
        t.setEnabled(false)
        #expect(store.all.isEmpty, "id, queue and crash marker deleted")
        #expect(t.pending().isEmpty)
        await t.flush()
        #expect(fake.batches.isEmpty, "nothing queued before opting out is sent")
        t.setEnabled(true)
        #expect(store.get(Telemetry.installationKey) != id, "a new random id on opting in again")
        #expect(!t.pending().contains { $0.string("event_name") == "list_created" }, "nothing is replayed")
    }

    @Test func everyEventUsesRegistryNamesAndValuesOnly() {
        let store = MemoryTelemetryStore()
        let t = telemetry(store)
        t.setEnabled(true)
        for e in allEvents { t.track(e) }
        let pending = t.pending()
        #expect(pending.count == allEvents.count + 3)
        let allowedKeys: Set<String> = ["schema_version", "event_id", "event_name", "occurred_at", "installation_id", "session_id",
                                        "platform", "app_version", "properties"]
        for e in pending {
            #expect(Set(e.keys).isSubset(of: allowedKeys))
            let name = e.string("event_name") ?? ""
            guard let allowed = registry[name] else { Issue.record("not in the registry: \(name)"); continue }
            for (k, v) in e.object("properties") ?? [:] {
                let value = v.bool != nil ? "bool" : v.string ?? "?"
                #expect(allowed[k]?.contains(value) == true, "\(name).\(k)=\(value)")
            }
            #expect(e.string("platform") == "macos" && e.string("app_version") == "1.2.3" && e.int("schema_version") == 1)
            for id in ["event_id", "installation_id", "session_id"] { #expect(Telemetry.isUUID(e.string(id) ?? "")) }
        }
    }

    @Test func sendsBatchesOfFiftyBacksOffAndDropsARefusedBatch() async {
        let fake = FakeTelemetryTransport()
        let t = telemetry(MemoryTelemetryStore(), fake)
        t.setEnabled(true)
        for _ in 0..<117 { t.track(.taskCompleted) } // 3 + 117 = 120 queued
        fake.outcomes = [.retry(after: nil)]
        await t.flush()
        #expect(fake.batches.count == 1 && fake.batches[0].events.count == 50)
        #expect(t.pending().count == 120, "kept for later")
        #expect(t.backoff == 30)
        fake.outcomes = [.retry(after: nil)]
        await t.flush()
        #expect(t.backoff == 60, "exponential")
        fake.outcomes = [.retry(after: 600)]
        await t.flush()
        #expect(t.backoff == 600, "Retry-After wins when longer")
        fake.outcomes = [.invalid, .accepted, .accepted]
        await t.flush()
        #expect(fake.batches.suffix(3).map(\.events.count) == [50, 50, 20])
        #expect(t.pending().isEmpty, "refused batch dropped, never retried")
        #expect(t.backoff == 0)
    }

    @Test func theQueueIsBoundedAndKeptOneWeek() async {
        let world = TelemetryWorld(), store = MemoryTelemetryStore(), fake = FakeTelemetryTransport()
        let t = telemetry(store, fake, world: world)
        t.setEnabled(true)
        for _ in 0..<(Telemetry.maxQueue + 20) { t.track(.taskCompleted) }
        #expect(t.pending().count == Telemetry.maxQueue)
        // Reopened eight days later: nothing older than a week survives or is sent.
        world.now = world.now.addingTimeInterval(8 * 24 * 3600)
        let reopened = telemetry(store, fake, world: world)
        #expect(reopened.pending().isEmpty)
        await reopened.flush()
        #expect(fake.batches.isEmpty)
    }

    @Test func identityBridgeSendsGuestEventsWithoutAndRegistrationWithTheAccount() async {
        let world = TelemetryWorld(), fake = FakeTelemetryTransport()
        let t = telemetry(MemoryTelemetryStore(), fake, world: world)
        t.setEnabled(true)
        t.track(.taskCreated(.list))
        t.track(.registrationStarted)
        world.account = "user-1" // signed in
        t.track(.registrationDone(newAccount: true))
        t.track(.taskCompleted)
        #expect(t.pendingAsAccount() == [false, false, false, false, false, true, true])
        await t.flush()
        #expect(fake.batches.map(\.asAccount) == [false, true])
        #expect(fake.batches[0].events.last?.string("event_name") == "registration_start")
        #expect(fake.batches[1].events.first?.string("event_name") == "registration_done")
        #expect(fake.batches[1].events.first?.object("properties")?.string("kind") == "new_account")
        #expect(!fake.batches.flatMap(\.events).contains { $0["_account"] != nil }, "the local account mark never travels")

        // Signed out (or another account): events recorded for the first account are dropped, never relabelled.
        t.track(.listCreated)
        world.account = nil
        t.track(.taskDeleted)
        world.account = "user-2"
        await t.flush()
        #expect(fake.batches.count == 3)
        #expect(fake.batches[2].asAccount == false && fake.batches[2].events.map { $0.string("event_name") } == ["task_deleted"])
        #expect(t.pending().isEmpty)
    }

    @Test func aRunWithoutACleanExitIsSentAsAFatalCrashAtTheNextStart() async {
        let world = TelemetryWorld(), store = MemoryTelemetryStore()
        let first = telemetry(store, world: world)
        first.start() // statistics still off: nothing
        first.setEnabled(true)
        let session = first.pending().last?.string("session_id")
        #expect(store.get(Telemetry.crashKey)?.hasSuffix(session ?? "-") == true, "running marker with its session")
        first.crashing() // last-resort handler: marker stays

        world.now = world.now.addingTimeInterval(3600)
        let second = telemetry(store, world: world)
        second.start()
        let crash = second.pending().first { $0.string("event_name") == "app_crashed" }
        #expect(crash?.object("properties")?.string("kind") == "fatal")
        #expect(crash?.string("session_id") == session, "counted in the crashed session")
        #expect(crash?.string("occurred_at") == "2026-12-09T10:00:00Z", "at the crashed session's time")
        #expect(second.pending().last?.string("session_id") != session, "the new run has its own session")

        second.cleanExit()
        #expect(store.get(Telemetry.crashKey) == nil)
        let third = telemetry(store, world: world)
        third.start()
        #expect(!third.pending().contains { $0.string("event_name") == "app_crashed" && $0.string("session_id") != session }, "a clean exit is no crash")
        #expect(third.pending().filter { $0.string("event_name") == "app_crashed" }.count == 1)
    }

    @Test func aCrashMarkerWithoutConsentIsForgotten() {
        let store = MemoryTelemetryStore()
        store.set("2026-12-09T09:00:00Z 11111111-1111-4111-8111-111111111111", Telemetry.crashKey)
        let t = telemetry(store)
        t.start()
        #expect(store.all.isEmpty)
        #expect(t.pending().isEmpty)
    }

    @Test func fixtureAndDemoRunsCannotTurnItOn() async {
        let store = MemoryTelemetryStore(), fake = FakeTelemetryTransport()
        store.set("on", Telemetry.enabledKey) // even a choice saved earlier
        store.set("11111111-1111-4111-8111-111111111111", Telemetry.installationKey)
        let t = telemetry(store, fake, available: false)
        #expect(!t.enabled)
        t.setEnabled(true)
        t.start()
        t.track(.taskCreated(.myday))
        await t.flush()
        #expect(t.pending().isEmpty && fake.batches.isEmpty)
        #expect(store.get(Telemetry.queueKey) == nil && store.get(Telemetry.crashKey) == nil)
    }

    @Test func apiTransportSendsGuestsWithoutCredentialsAndAccountsWithTheirToken() async throws {
        final class Recorder: HTTPTransport, @unchecked Sendable {
            var requests: [URLRequest] = []
            var status = 200
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                requests.append(request)
                if request.url?.path == "/v1/auth/refresh" {
                    return (JSONValue.object(["access_token": "at-1", "access_token_expires_at": "2099-01-01T00:00:00Z", "refresh_token": "r2"]).data(),
                            HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                return (Data(#"{"accepted":1,"duplicates":0,"rejected":[]}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
            }
        }
        let rec = Recorder(), secrets = MemorySecrets()
        let api = APIClient(baseURLs: [URL(string: "http://127.0.0.1:9")!], secrets: secrets, transport: rec, platform: "macos")
        let transport = APITelemetryTransport(api: api)
        let body = Data(#"{"events":[]}"#.utf8)

        #expect(await transport.send(body, asAccount: false) == .accepted)
        #expect(rec.requests.last?.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(rec.requests.last?.url?.path == "/v1/telemetry/events")
        #expect(await transport.send(body, asAccount: true) == .invalid, "no session: an account batch is never sent as a guest's")
        #expect(rec.requests.count == 1)

        secrets.set("r1", for: "refresh_token")
        api.session = SessionInfo(userId: "u1", email: "test@example.invalid", tenantId: nil, tenantName: nil, syncEnabled: false, deviceId: nil)
        #expect(await transport.send(body, asAccount: true) == .accepted)
        #expect(rec.requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer at-1")
        #expect(await transport.send(body, asAccount: false) == .accepted)
        #expect(rec.requests.last?.value(forHTTPHeaderField: "Authorization") == nil, "guest events stay a guest's while signed in")

        rec.status = 400
        #expect(await transport.send(body, asAccount: false) == .invalid)
        rec.status = 503
        #expect(await transport.send(body, asAccount: false) == .retry(after: nil))
        rec.status = 429
        #expect(await transport.send(body, asAccount: false) == .retry(after: 60))
    }
}

@Suite("Plan for me gate (AL1-SPEC-0011 §8)")
struct MagicGateTests {
    final class Script: HTTPTransport, @unchecked Sendable {
        var paths: [String] = []
        var bodies: [String: JSONObject] = [:]
        var replies: [String: (Int, JSONObject)]
        init(_ replies: [String: (Int, JSONObject)]) { self.replies = replies }
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let path = request.url!.path
            paths.append(path)
            if let data = request.httpBody, let o = (try? JSONValue.parse(data))?.object { bodies[path] = o }
            let (status, body) = replies[path] ?? (404, ["error": ["code": "NOT_FOUND", "message": "x"]])
            return (JSONValue.object(body).data(), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }

    static func signedIn(_ script: Script) -> APIClient {
        let secrets = MemorySecrets()
        let api = APIClient(baseURLs: [URL(string: "http://127.0.0.1:9")!], secrets: secrets, transport: script, platform: "macos")
        secrets.set("r1", for: "refresh_token")
        api.session = SessionInfo(userId: "u1", email: "test@example.invalid", tenantId: "t1", tenantName: nil, syncEnabled: false, deviceId: nil)
        return api
    }

    static let refresh: (Int, JSONObject) = (200, ["access_token": "at", "access_token_expires_at": "2099-01-01T00:00:00Z", "refresh_token": "r2"])

    @Test func aGenerationSaysWhichAppleAppAsked() async throws {
        let script = Script(["/v1/auth/refresh": Self.refresh,
                             "/v1/planning/generate": (200, ["plan": ["title": "Week", "tasks": [["title": "Plan", "priority": "normal", "subtasks": []]]], "quota": [:]])])
        _ = try await Planner(api: Self.signedIn(script)).generate(access: .ready(PlanQuota([:])), topic: "Plan my week")
        #expect(script.bodies["/v1/planning/generate"]?.string("platform") == "macos")
    }

    @Test func guestsGetTheAccountGateWithoutAnyRequest() async {
        let script = Script([:])
        let api = APIClient(baseURLs: [URL(string: "http://127.0.0.1:9")!], secrets: MemorySecrets(), transport: script, platform: "ios")
        let access = await Planner(api: api).access()
        #expect(access == .gate(.account))
        await #expect(throws: PlanningError.signInRequired) { try await Planner(api: api).generate(access: access, topic: "x") }
        #expect(script.paths.isEmpty)
    }

    @Test func aPlanWithoutPlanForMeGetsThePlanGateAndNoGenerateRequest() async {
        let script = Script(["/v1/auth/refresh": Self.refresh,
                             "/v1/planning/quota": (200, ["enabled": true, "quota": ["plan": "free", "limit": 0, "used": 0, "remaining": 0, "entitled": false]])])
        let planner = Planner(api: Self.signedIn(script))
        let access = await planner.access()
        #expect(access == .gate(.plan))
        await #expect(throws: PlanningError.planRequired) { try await planner.generate(access: access, topic: "Plan my week") }
        #expect(!script.paths.contains("/v1/planning/generate"))
    }

    @Test func planRequiredFromTheServerIsThePlanGate() async {
        let script = Script(["/v1/auth/refresh": Self.refresh,
                             "/v1/planning/quota": (200, ["enabled": true, "quota": ["plan": "personal", "limit": 100, "used": 1, "remaining": 99, "entitled": true]]),
                             "/v1/planning/generate": (403, ["error": ["code": "PLAN_REQUIRED", "message": "Plan required"]])])
        let planner = Planner(api: Self.signedIn(script))
        let access = await planner.access()
        guard case .ready(let q) = access else { Issue.record("expected ready, got \(access)"); return }
        #expect(q.entitled == true && q.remaining == 99)
        do {
            _ = try await planner.generate(access: access, topic: "Plan my week")
            Issue.record("expected PLAN_REQUIRED")
        } catch let e as PlanningError {
            #expect(e == .planRequired && e.gate == .plan)
            #expect(e.localizedDescription == MagicGateText.planBody)
        } catch { Issue.record("\(error)") }
        #expect(script.paths.filter { $0 == "/v1/planning/generate" }.count == 1)
        // A 403 on the quota itself is the plan gate too.
        let quota403 = Script(["/v1/auth/refresh": Self.refresh, "/v1/planning/quota": (403, ["error": ["code": "PLAN_REQUIRED", "message": "x"]])])
        #expect(await Planner(api: Self.signedIn(quota403)).access() == .gate(.plan))
    }

    @Test func theBannerUsesTheSharedWording() {
        #expect(MagicGateText.title(.account) == "Unlock Magic with an Hey Genda account")
        #expect(MagicGateText.body(.account).hasPrefix("Create an account or sign in, then choose a plan to use AI-powered productivity features."))
        #expect(MagicGateText.body(.plan).contains("plans can't be bought in the app"))
    }
}

@Suite("Plan catalog prices (AL1-SPEC-0023 §3)")
struct PlanCatalogTests {
    static let catalog: JSONObject = [
        "policy_version": 3, "pricing_version": "2026-12-08", "currency": "EUR", "checkout_available": false,
        "plans": [
            ["code": "free", "name": "Free", "price_cents": 0, "currency": "EUR", "interval": "", "prices": [], "price_status": "approved"],
            ["code": "personal", "name": "Personal", "price_cents": 3000, "currency": "EUR", "interval": "year", "price_status": "approved",
             "prices": [["interval": "year", "price_cents": 3000], ["interval": "month", "price_cents": 500]]],
            ["code": "family", "name": "Friends & Family", "price_cents": 6000, "currency": "EUR", "interval": "year", "price_status": "approved",
             "prices": [["interval": "month", "price_cents": 1000], ["interval": "year", "price_cents": 6000]]],
        ],
    ]

    @Test func showsTheApprovedMonthlyAndAnnualPrices() {
        let c = PlanCatalog(Self.catalog)
        let en = Locale(identifier: "en_US")
        #expect(c.plans.map(\.code) == ["free", "personal", "family"])
        #expect(c.plans.map { $0.priceText(locale: en) } == ["Free", "€5 a month or €30 a year", "€10 a month or €60 a year"])
        #expect(!c.checkoutAvailable && c.pricingVersion == "2026-12-08")
    }

    @Test func pendingPricesAndOlderServers() {
        let pending = PlanCatalog(["plans": [["code": "personal", "name": "Personal", "price_cents": 3000, "interval": "year", "price_status": "pending_approval"]]])
        #expect(pending.plans[0].priceText() == "Price not yet available")
        let legacy = PlanCatalog(["currency": "EUR", "plans": [["code": "personal", "name": "Personal", "price_cents": 3000, "interval": "year"]]])
        #expect(legacy.plans[0].priceText(locale: Locale(identifier: "en_US")) == "€30 a year")
        #expect(PlanCatalog.format(cents: 250, currency: "EUR", locale: Locale(identifier: "en_US")) == "€2.50")
    }
}
