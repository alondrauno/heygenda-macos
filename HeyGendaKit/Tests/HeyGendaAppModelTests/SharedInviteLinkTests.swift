import Foundation
import Testing
import HeyGendaKit
@testable import HeyGendaUI

/// Invitation links reaching the app model (AL1-SPEC-0010 §3.3): the invitation is shown, never joined by the link
/// alone; other links stay with the shell's own routes; signed out, nothing is requested and the shared lists are empty.
@MainActor
@Suite("Shared-list invitation links on the app model", .serialized)
struct SharedInviteLinkTests {
    static func model() -> AppModel {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("heygenda-invite-tests-\(UUID().uuidString)")
        return AppModel(root: root, environment: .current(platform: "macos"), secrets: MemorySecrets(),
                        prefs: UserDefaults(suiteName: "heygenda.invite.tests.\(UUID().uuidString)")!)
    }

    @Test func anInvitationLinkShowsTheInvitation() async {
        let model = Self.model()
        let token = "a1l_" + String(repeating: "x", count: 20) // synthetic, never a real invitation
        #expect(model.openLink(URL(string: "heygenda://shared/join#\(token)")!))
        #expect(model.shared.invite == token)
        #expect(model.shared.presentingInvite)
        #expect(model.shared.openRequest == nil) // nothing joined
    }

    @Test func otherLinksAreLeftToTheShell() {
        let model = Self.model()
        #expect(!model.openLink(URL(string: "alondra1://task/abc")!))
        #expect(!model.openLink(URL(string: "heygenda://shared/join#nope")!))
        #expect(model.shared.invite == nil)
    }

    @Test func signedOutThereIsNothingToRefreshOrQueue() async {
        let model = Self.model()
        await model.shared.refresh()
        #expect(model.shared.lists.isEmpty)
        #expect(model.title(of: .shared("x")) == "Shared list")
        #expect(model.tasks(for: .shared("x")).isEmpty)
        #expect(model.addTask("Milk", in: .shared("x")) == nil)
    }
}
