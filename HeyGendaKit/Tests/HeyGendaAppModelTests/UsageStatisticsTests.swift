import Foundation
import Testing
import HeyGendaKit
@testable import HeyGendaUI

final class RecordingTelemetryTransport: TelemetryTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var bodies: [(Data, Bool)] = []
    var sent: [(Data, Bool)] { lock.withLock { bodies } }
    func send(_ body: Data, asAccount: Bool) async -> TelemetryOutcome {
        lock.withLock { bodies.append((body, asAccount)) }
        return .accepted
    }
}

/// Usage statistics on the app model (AL1-SPEC-0011 §6): real user actions record registry values only, never titles or
/// ids; a fixture or demo run records and sends nothing; legal links stay on the Dev website (AL1-SPEC-0023 §11).
@MainActor
@Suite("Usage statistics on the app model", .serialized)
struct UsageStatisticsTests {
    static func model(demo: Bool = false, transport: TelemetryTransport) -> AppModel {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("heygenda-telemetry-tests-\(UUID().uuidString)")
        let prefs = UserDefaults(suiteName: "heygenda.telemetry.tests.\(UUID().uuidString)")!
        let env = BuildEnvironment(name: "dev", fixedAPI: nil, feedbackURL: nil, platform: "macos", demo: demo)
        return AppModel(root: root, environment: env, secrets: MemorySecrets(), prefs: prefs, telemetryTransport: transport)
    }

    @Test func userActionsSendNoTitlesOrIds() async throws {
        let fake = RecordingTelemetryTransport()
        let model = Self.model(transport: fake)
        #expect(!model.usageStatistics, "off by default")
        let secret = "Secret dentist appointment"
        _ = model.addTask("Before consent", in: .view(.myDay))
        #expect(model.telemetry.pending().isEmpty, "nothing recorded before opting in")

        model.setUsageStatistics(true)
        #expect(model.usageStatistics)
        let list = try model.addList(name: "Private list name")
        let task = try #require(model.addTask(secret, in: .list(list.id)))
        _ = model.addTask("Another", in: .view(.myDay))
        model.complete(task)
        let tag = try model.workspace.createTag(name: "Red")
        model.reload()
        try model.assignTag(tag.id, objectType: "task", ref: task.id)
        model.delete(task)
        try model.deleteList(list.id, moveTasksToDefault: true)

        let names = model.telemetry.pending().compactMap { $0.string("event_name") }
        #expect(names.suffix(8) == ["list_created", "task_created", "task_created", "task_completed", "tag_applied", "color_tag_applied",
                                    "task_deleted", "list_deleted"])
        let views = model.telemetry.pending().filter { $0.string("event_name") == "task_created" }.compactMap { $0.object("properties")?.string("view") }
        #expect(views == ["list", "myday"])
        await model.telemetry.flush()
        let text = fake.sent.map { String(decoding: $0.0, as: UTF8.self) }.joined()
        for forbidden in [secret, "Private list name", "Before consent", task.id, list.id, tag.id, "Red"] {
            #expect(!text.contains(forbidden), "no user content: \(forbidden)")
        }
        #expect(text.contains("\"color\":\"red\""), "only the canonical color value")
        #expect(fake.sent.allSatisfy { !$0.1 }, "a guest's events go without credentials")

        model.setUsageStatistics(false)
        #expect(model.telemetry.pending().isEmpty)
        #expect(model.prefs.string(forKey: Telemetry.installationKey) == nil)
    }

    @Test func fixtureRunsRecordAndSendNothing() async {
        let fake = RecordingTelemetryTransport()
        let model = Self.model(demo: true, transport: fake)
        model.setUsageStatistics(true)
        #expect(!model.usageStatistics && !model.telemetry.available)
        _ = model.addTask("Fixture task", in: .view(.myDay))
        model.track(.gateShown(.account))
        await model.telemetry.flush()
        #expect(model.telemetry.pending().isEmpty)
        #expect(fake.sent.isEmpty)
        #expect(model.prefs.string(forKey: Telemetry.queueKey) == nil && model.prefs.string(forKey: Telemetry.installationKey) == nil)
    }

    @Test func fixtureModeIsReadFromTheLaunchEnvironment() {
        // The test process itself is not a fixture run; the variables the shells use make one.
        #expect(!BuildEnvironment.current(platform: "macos").demo)
        #expect(BuildEnvironment(name: "dev", fixedAPI: nil, feedbackURL: nil, platform: "ios", demo: true).demo)
    }

    @Test func legalLinksPointAtTheDevWebsite() {
        let env = BuildEnvironment.current(platform: "ios")
        #expect(env.privacyURL?.absoluteString == "https://heygenda.dev/privacy/")
        #expect(env.termsURL?.absoluteString == "https://heygenda.dev/terms/")
        #expect(BuildEnvironment(name: "prod", fixedAPI: nil, feedbackURL: nil, platform: "ios").privacyURL == nil, "no production links in this build")
        #expect(UsageStatisticsText.explanation(platform: "ios").contains("Never the text of tasks"))
    }
}
