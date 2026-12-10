import Foundation
import Testing
@testable import HeyGendaKit

/// AL1-SPEC-0022 §13 / T04: `/v1/tenants` may answer `partial: true` when a cell is unreachable. A partial list never
/// creates a space; the space this device knows is kept.
@Suite("Partial space lists")
struct PartialSpaceListTests {
    final class Tenants: HTTPTransport, @unchecked Sendable {
        let lock = NSLock()
        var lists: [JSONObject]
        private(set) var created = 0
        init(_ lists: [JSONObject]) { self.lists = lists }
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let (status, body): (Int, JSONObject) = lock.withLock {
                switch (request.httpMethod!, request.url!.path) {
                case ("POST", "/v1/auth/refresh"): return (200, ["access_token": "at", "access_token_expires_at": "2099-01-01T00:00:00Z", "refresh_token": "a1r_n"])
                case ("GET", "/v1/tenants"): return (200, lists.count > 1 ? lists.removeFirst() : lists[0])
                case ("POST", "/v1/tenants"): created += 1; return (201, ["id": "t-new", "type": "personal", "name": "My space", "role": "owner"])
                default: return (404, ["error": ["code": "NOT_FOUND", "message": "nope", "request_id": "r"]])
                }
            }
            return (JSONValue.object(body).data(), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }

    func client(_ t: Tenants) -> APIClient {
        let secrets = MemorySecrets()
        secrets.set("a1r_test", for: "refresh_token")
        let api = APIClient(baseURLs: [URL(string: "http://127.0.0.1:9")!], secrets: secrets, transport: t, platform: "macos")
        api.session = SessionInfo(userId: "u1", email: "p@example.invalid", tenantId: nil, tenantName: nil, syncEnabled: false, deviceId: nil)
        return api
    }

    static let family: JSONValue = ["id": "t-fam", "type": "family", "name": "Family", "role": "member"]

    @Test func aPartialListWithoutTheKnownSpaceNeverCreatesOne() async throws {
        let t = Tenants([["tenants": [Self.family], "partial": true]])
        let api = client(t)
        let list = try await api.spaceList()
        #expect(list.partial && list.spaces.map(\.id) == ["t-fam"])
        do {
            _ = try await api.personalSpace()
            Issue.record("a partial list without a known space must not give a space")
        } catch let e as APIError {
            #expect(e.isSpacesIncomplete && !e.isNetwork)
        }
        let kept = try await api.personalSpace(known: "t-mine")
        #expect(kept.id == "t-mine")
        #expect(t.created == 0, "no duplicate personal space from a partial answer")
    }

    @Test func aCompleteListWithoutAPersonalSpaceCreatesItOnce() async throws {
        let t = Tenants([["tenants": [Self.family]], ["tenants": [Self.family, ["id": "t-new", "type": "personal", "name": "My space", "role": "owner"]]]])
        let api = client(t)
        #expect(try await api.personalSpace().id == "t-new")
        #expect(try await api.personalSpace().id == "t-new")
        #expect(t.created == 1)
        #expect(try await api.spaceList().partial == false)
    }

    @Test func aPartialListThatHasThePersonalSpaceUsesIt() async throws {
        let t = Tenants([["tenants": [Self.family, ["id": "t-p", "type": "personal", "name": "My space", "role": "owner"]], "partial": true]])
        #expect(try await client(t).personalSpace(known: "t-other").id == "t-p")
        #expect(t.created == 0)
    }
}
