import Foundation
import Testing
import HeyGendaKit
@testable import HeyGendaUI

/// AL1-SPEC-0022 §13 / T04 on the app model: signing in while the space list is partial keeps the known space, or
/// stays signed in without one and says so, and never creates a second personal space.
@MainActor
@Suite("Signing in with a partial space list", .serialized)
struct PartialSpaceSignInTests {
    static func signInAnswers(_ cloud: PathCloud, user: String = "u-1") {
        cloud.answer("POST", "/v1/auth/email/start", ["challenge_id": "c-1", "resend_after_seconds": 60])
        cloud.answer("POST", "/v1/auth/email/verify", ["access_token": "at", "access_token_expires_at": "2099-01-01T00:00:00Z", "refresh_token": "a1r_x",
                                                         "session": ["id": "s", "device_id": "d"], "user": ["id": .string(user), "email": "person@example.invalid"]])
        cloud.answer("POST", "/v1/tenants", ["id": "t-dup", "type": "personal", "name": "My space", "role": "owner"], status: 201)
        cloud.answer("GET", "/v1/task-files/limits", ["attachments": "available", "max_file_bytes": 100, "max_per_task": 10, "quota_bytes": 0, "space_used_bytes": 0])
    }

    @Test func aNewSignInDuringAPartialAnswerCreatesNothingAndSaysSo() async throws {
        let cloud = PathCloud()
        Self.signInAnswers(cloud)
        cloud.answer("GET", "/v1/tenants", ["tenants": [], "partial": true])
        let model = AppModelHarness.model(secrets: AppModelHarness.secrets(tenant: nil), cloud: cloud)
        let task = try model.workspace.addTask(title: "Made before signing in")
        let challenge = try await model.startSignIn(email: "person@example.invalid")
        try await model.verify(email: "person@example.invalid", code: "123456", challenge: challenge)

        #expect(model.api.signedIn && model.session?.tenantId == nil)
        #expect(model.syncStatus.state == .errorRetryable && model.syncStatus.message?.contains("can't be reached") == true)
        #expect(cloud.count("POST", "/v1/tenants") == 0, "no duplicate personal space")
        #expect(model.workspace.task(task.id) != nil, "local data untouched")

        // The cell answers again: the existing personal space is found, still nothing created.
        cloud.answer("GET", "/v1/tenants", ["tenants": [["id": "t-mine", "type": "personal", "name": "My space", "role": "owner"]]])
        await model.refreshAccount()
        #expect(model.session?.tenantId == "t-mine")
        #expect(model.syncStatus.state == .readyOff)
        #expect(cloud.count("POST", "/v1/tenants") == 0)
    }

    @Test func signingInAgainDuringAPartialAnswerKeepsTheSpaceThisDeviceKnows() async throws {
        let cloud = PathCloud()
        Self.signInAnswers(cloud)
        let root = AppModelHarness.folder()
        // This device synced with t-known before: its partition is bound to that space.
        let partitions = Partitions(root: root)
        partitions.select(forUser: "u-1")
        partitions.bind(tenantId: "t-known")
        partitions.signedOut(removeData: false)
        cloud.answer("GET", "/v1/tenants", ["tenants": [["id": "t-fam", "type": "family", "name": "Family", "role": "member"]], "partial": true])
        let model = AppModelHarness.model(root: root, secrets: AppModelHarness.secrets(tenant: nil), cloud: cloud)
        let challenge = try await model.startSignIn(email: "person@example.invalid")
        try await model.verify(email: "person@example.invalid", code: "123456", challenge: challenge)
        #expect(model.session?.tenantId == "t-known")
        #expect(cloud.count("POST", "/v1/tenants") == 0)
    }
}
