import Foundation
import Testing
import HeyGendaKit
@testable import HeyGendaUI

/// A cloud that answers by path (sign-in, spaces, entitlements, task-file limits); records every request.
final class PathCloud: HTTPTransport, @unchecked Sendable {
    let lock = NSLock()
    var answers: [String: (Int, JSONObject)] = [:]
    private(set) var requests: [String] = []
    var offline = false

    func answer(_ method: String, _ path: String, _ body: JSONObject, status: Int = 200) { lock.withLock { answers[method + " " + path] = (status, body) } }
    func count(_ method: String, _ path: String) -> Int { lock.withLock { requests.filter { $0 == method + " " + path }.count } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let key = (request.httpMethod ?? "GET") + " " + request.url!.path
        let (answer, off) = lock.withLock { () -> ((Int, JSONObject)?, Bool) in requests.append(key); return (answers[key], offline) }
        if off { throw URLError(.notConnectedToInternet) }
        let (status, body): (Int, JSONObject)
        if let answer { (status, body) = answer }
        else if key == "POST /v1/auth/refresh" { (status, body) = (200, ["access_token": "at", "access_token_expires_at": "2099-01-01T00:00:00Z", "refresh_token": "a1r_next"]) }
        else { (status, body) = (404, ["error": ["code": "NOT_FOUND", "message": "nope", "request_id": "r"]]) }
        return (JSONValue.object(body).data(), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

enum AppModelHarness {
    static func folder() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("heygenda-appmodel-tests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func prefs() -> UserDefaults { UserDefaults(suiteName: "heygenda.appmodel.tests.\(UUID().uuidString)")! }

    static let environment = BuildEnvironment(name: "dev", fixedAPI: URL(string: "http://127.0.0.1:9"), feedbackURL: nil, platform: "macos")

    /// Secrets of a device already signed in to `tenant` (nil: signed out).
    static func secrets(user: String = "u-1", tenant: String?, syncEnabled: Bool = false) -> MemorySecrets {
        let secrets = MemorySecrets()
        guard let tenant else { return secrets }
        secrets.set("a1r_test", for: "refresh_token")
        let s: [String: Any] = ["userId": user, "email": "person@example.invalid", "tenantId": tenant, "tenantName": "My space", "syncEnabled": syncEnabled]
        secrets.set(String(decoding: try! JSONSerialization.data(withJSONObject: s), as: UTF8.self), for: "session")
        return secrets
    }

    @MainActor static func model(root: URL = folder(), prefs: UserDefaults = prefs(), secrets: SecretStore, cloud: HTTPTransport) -> AppModel {
        AppModel(root: root, environment: environment, secrets: secrets, prefs: prefs, features: .todoOnly(.session), transport: cloud)
    }
}

/// AL1-SPEC-0014 T18 / shared lists spec §3.9: free accounts cannot add files; the plan comes from the limits endpoint.
@MainActor
@Suite("Task files and the space's plan", .serialized)
struct TaskFileAccessTests {
    static func limits(_ access: String, maxBytes: Int64 = 1_000, perTask: Int64 = 2) -> JSONObject {
        ["attachments": .string(access), "max_file_bytes": .int(maxBytes), "max_per_task": .int(perTask), "quota_bytes": 0, "space_used_bytes": 0]
    }

    @Test func withoutAnAccountLocalFilesWorkAsBefore() async throws {
        let cloud = PathCloud()
        let model = AppModelHarness.model(secrets: AppModelHarness.secrets(tenant: nil), cloud: cloud)
        await model.refreshFileLimits()
        #expect(model.fileLimits == .local && model.canAddFiles)
        let task = try model.workspace.addTask(title: "Local")
        model.attachFiles([(Data("a".utf8), "a.txt"), (Data("b".utf8), "b.txt"), (Data("c".utf8), "c.txt")], to: task.id)
        #expect(model.workspace.task(task.id)?.attachments.count == 3, "no per-task count without an account")
        #expect(cloud.count("GET", "/v1/task-files/limits") == 0, "nothing asked of the cloud without an account")
    }

    @Test func aFreeSpaceHidesAddingButKeepsExistingFiles() async throws {
        let cloud = PathCloud()
        cloud.answer("GET", "/v1/task-files/limits", Self.limits("unavailable"))
        let model = AppModelHarness.model(secrets: AppModelHarness.secrets(tenant: "t-free"), cloud: cloud)
        let task = try model.workspace.addTask(title: "Has a file from before")
        _ = try model.workspace.attach(Data("kept".utf8), fileName: "kept.txt", to: task.id)

        await model.refreshFileLimits()
        #expect(model.fileLimits.access == .unavailable && !model.canAddFiles)
        #expect(!model.fileLimits.access.canDownload)
        model.attachFiles([(Data("new".utf8), "new.txt")], to: task.id)
        #expect(model.workspace.task(task.id)?.attachments.map(\.fileName) == ["kept.txt"], "nothing added, the old file stays")
        #expect(model.toast == AttachmentAccess.planNote)
        #expect(cloud.count("GET", "/v1/task-files/limits") >= 1)
    }

    @Test func recoveryKeepsFilesDownloadableButAddsNothing() async throws {
        let cloud = PathCloud()
        cloud.answer("GET", "/v1/task-files/limits", Self.limits("recovery"))
        let model = AppModelHarness.model(secrets: AppModelHarness.secrets(tenant: "t-ended", syncEnabled: true), cloud: cloud)
        await model.refreshFileLimits()
        #expect(model.fileLimits.access == .recovery && !model.canAddFiles && model.fileLimits.access.canDownload)
        let task = try model.workspace.addTask(title: "Read-only space")
        model.attachFiles([(Data("x".utf8), "x.txt")], to: task.id)
        #expect(model.workspace.task(task.id)?.attachments.isEmpty == true)
    }

    @Test func aPaidSpaceEnforcesTheServersSizeAndCountLimits() async throws {
        let cloud = PathCloud()
        cloud.answer("GET", "/v1/task-files/limits", Self.limits("available", maxBytes: 10, perTask: 2))
        let model = AppModelHarness.model(secrets: AppModelHarness.secrets(tenant: "t-paid"), cloud: cloud)
        await model.refreshFileLimits()
        #expect(model.canAddFiles && model.fileLimits.maxFileBytes == 10 && model.fileLimits.maxPerTask == 2)
        let task = try model.workspace.addTask(title: "Paid")
        model.attachFiles([(Data(repeating: 1, count: 11), "big.bin")], to: task.id)
        #expect(model.workspace.task(task.id)?.attachments.isEmpty == true, "larger than max_file_bytes")
        model.attachFiles([(Data("1".utf8), "1.txt"), (Data("2".utf8), "2.txt"), (Data("3".utf8), "3.txt")], to: task.id)
        #expect(model.workspace.task(task.id)?.attachments.map(\.fileName) == ["1.txt", "2.txt"], "max_per_task")
        #expect(model.toast?.contains("at most 2 files") == true)
    }

    @Test func thePlanIsReadAgainWhenTheAccountChangesAndRememberedOffline() async throws {
        let cloud = PathCloud()
        cloud.answer("GET", "/v1/task-files/limits", Self.limits("unavailable"))
        let root = AppModelHarness.folder(), prefs = AppModelHarness.prefs()
        let secrets = AppModelHarness.secrets(tenant: "t-1")
        let model = AppModelHarness.model(root: root, prefs: prefs, secrets: secrets, cloud: cloud)
        await model.refreshFileLimits()
        #expect(model.fileLimits.access == .unavailable)

        // Restarted offline: the last answer for this space still applies (no "Add file" a Free space would refuse).
        cloud.offline = true
        let again = AppModelHarness.model(root: root, prefs: prefs, secrets: secrets, cloud: cloud)
        #expect(again.fileLimits.access == .unavailable)
        await again.refreshFileLimits()
        #expect(again.fileLimits.access == .unavailable)

        // Signing out: local files work as before.
        cloud.offline = false
        await again.signOut(removeData: false)
        #expect(again.fileLimits == .local && again.canAddFiles)
    }

    @Test func limitsParseTheContractAndKeepDefaultsForUnknownValues() {
        let paid = TaskFileLimits(json: ["attachments": "available", "max_file_bytes": 26_214_400, "max_per_task": 10, "quota_bytes": 1_000, "space_used_bytes": 990])
        #expect(paid.access == .available && paid.maxFileBytes == 26_214_400 && paid.maxPerTask == 10)
        #expect(paid.refusal(bytes: 20, existing: 0, fileName: "f") != nil, "the space's quota")
        #expect(paid.refusal(bytes: 5, existing: 0, fileName: "f") == nil)
        let odd = TaskFileLimits(json: ["attachments": "future-value"])
        #expect(odd == .signedInDefault)
        #expect(AttachmentAccess.parse("recovery") == .recovery && AttachmentAccess.parse(nil) == nil)
        #expect(TaskFileLimits.local.refusal(bytes: 1, existing: 50, fileName: "f") == nil)
        #expect(TaskFileLimits.local.refusal(bytes: FileSniffer.maxTaskFileBytes + 1, existing: 0, fileName: "f") != nil)
    }
}
