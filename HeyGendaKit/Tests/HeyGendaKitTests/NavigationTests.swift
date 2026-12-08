import Foundation
import Testing
@testable import HeyGendaKit

/// AL1-SPEC-0024 §4: the same cases as heygenda-web test/navigation.test.ts.
@Suite("Navigation preferences (AL1-SPEC-0024 §4)")
struct NavPrefsTests {
    @Test func defaultsToThreeViewsAndTheRestUnderMoreViews() {
        let p = NavPrefs.default
        #expect(p.pinned == [.myDay, .important, .planned])
        #expect(p.moreViews == [.upcoming, .overdue, .all, .completed, .unscheduled])
        #expect(p.moreOpen == false)
        #expect(p.listsFirst == false)
    }

    @Test func normalizesOldPartialOrDamagedSettings() {
        #expect(NavPrefs.normalize(nil) == .default)
        #expect(NavPrefs.normalize("x") == .default)
        #expect(NavPrefs.decode(Data("not json".utf8)) == .default)
        #expect(NavPrefs.decode(nil) == .default)
        let n = NavPrefs.normalize(["pinned": ["planned", "nope", "planned", "myday", "overdue"], "hidden": ["overdue", 3] as [Any], "moreOpen": true])
        #expect(n.pinned == [.planned, .myDay]) // unknown and duplicate removed, a hidden view is not also pinned
        #expect(n.hidden == [.overdue])
        #expect(n.moreOpen)
        #expect(NavPrefs.normalize(["pinned": [String]()]).pinned.isEmpty) // an explicit empty choice is kept
        #expect(NavPrefs.normalize(["moreOpen": "yes"]).moreOpen == false)
    }

    @Test func roundTripsInTheWebShape() throws {
        let p = NavPrefs(pinned: [.planned, .upcoming], hidden: [.completed], moreOpen: true, listsFirst: true)
        #expect(NavPrefs.decode(p.encoded()) == p)
        let raw = try #require(try JSONSerialization.jsonObject(with: p.encoded()) as? [String: Any])
        #expect(raw["pinned"] as? [String] == ["planned", "upcoming"])
        #expect(raw["v"] as? Int == 1)
    }

    @Test func pinsUnpinsHidesRestoresAndReorders() {
        var p = NavPrefs.default.pinning(.upcoming)
        #expect(p.pinned == [.myDay, .important, .planned, .upcoming])
        p = p.movingPinned(.upcoming, by: -1)
        #expect(p.pinned == [.myDay, .important, .upcoming, .planned])
        #expect(p.movingPinned(.myDay, by: -1) == p)
        #expect(!p.canMovePinned(.myDay, by: -1))
        #expect(p.canMovePinned(.myDay, by: 1))
        p = p.hiding(.important)
        #expect(!p.pinned.contains(.important))
        #expect(!p.moreViews.contains(.important))
        #expect(p.place(of: .important) == .hidden)
        p = p.showing(.important)
        #expect(p.moreViews.contains(.important))
        p = p.unpinning(.myDay)
        #expect(p.moreViews.first == .myDay)
        p = p.hiding(.all).pinning(.all)
        #expect(!p.hidden.contains(.all))
        #expect(p.placing(.all, .more).place(of: .all) == .more)
        #expect(p.placing(.completed, .hidden).placing(.completed, .more).place(of: .completed) == .more)
    }
}

@Suite("Ordering lists and groups (AL1-SPEC-0024 §4.2)")
struct NavOrderTests {
    @Test func computesTheFewestPositionChanges() {
        let xs: [(id: String, position: Double)] = [("a", 1), ("b", 2), ("c", 3)]
        let m1 = NavOrder.positionsAfterMove(xs, id: "c", before: "a")
        #expect(m1.map(\.id) == ["c", "a", "b"] && m1.map(\.position) == [1, 2, 3])
        let m2 = NavOrder.positionsAfterMove(xs, id: "a", before: nil)
        #expect(m2.map(\.id) == ["b", "c", "a"] && m2.map(\.position) == [1, 2, 3])
        #expect(NavOrder.positionsAfterMove(xs, id: "b", before: "c").isEmpty)
        #expect(NavOrder.positionsAfterMove(xs, id: "zz", before: "a").isEmpty)
        #expect(NavOrder.positionsAfterMove(xs, id: "a", before: "missing").isEmpty)
        let ids = xs.map(\.id)
        #expect(NavOrder.step(ids, id: "b", by: -1) == .before("a"))
        #expect(NavOrder.step(ids, id: "a", by: 1) == .before("c"))
        #expect(NavOrder.step(ids, id: "b", by: 1) == .before(nil))
        #expect(NavOrder.step(ids, id: "a", by: -1) == .none)
        #expect(NavOrder.step(ids, id: "c", by: 1) == .none)
    }

    @Test func movesListsWithinAndBetweenGroupsAndKeepsEverythingElse() throws {
        let ws = try memoryWorkspace()
        ws.ensureDefaultList()
        ws.store.setValue("1", for: Store.recordsChangesKey) // Cloud Sync set up: edits enter the outbox
        let a = try ws.addList(name: "A")
        let b = try ws.addList(name: "B")
        let c = try ws.addList(name: "C")
        ws.moveList(c.id, toGroup: nil, before: a.id)
        #expect(ws.lists(inGroup: nil).filter { !$0.isDefault }.map(\.name) == ["C", "A", "B"])
        #expect(ws.lists().first?.isDefault == true) // the default list stays first

        let g = try ws.addGroup(name: "Home")
        ws.moveList(a.id, toGroup: g.id, before: nil)
        let moved = try #require(ws.list(a.id))
        #expect(moved.groupId == g.id)
        #expect(moved.name == "A")
        #expect(ws.store.outbox().contains { $0.id == a.id }) // queued for sync

        ws.moveList(b.id, toGroup: g.id, before: a.id)
        #expect(ws.lists(inGroup: g.id).map(\.name) == ["B", "A"])
        ws.moveList(b.id, toGroup: nil, before: nil)
        #expect(ws.lists(inGroup: nil).filter { !$0.isDefault }.map(\.name) == ["C", "B"])
        // A group that does not exist moves the list out of groups instead of hiding it.
        ws.moveList(a.id, toGroup: "missing", before: nil)
        #expect(ws.list(a.id)?.groupId == nil)
        // The default list never moves.
        let def = ws.ensureDefaultList()
        ws.moveList(def.id, toGroup: g.id, before: nil)
        #expect(ws.list(def.id)?.groupId == nil)
    }

    @Test func reordersAndRenamesGroups() throws {
        let ws = try memoryWorkspace()
        let x = try ws.addGroup(name: "X")
        _ = try ws.addGroup(name: "Y")
        let z = try ws.addGroup(name: "Z")
        ws.moveGroup(z.id, before: x.id)
        #expect(ws.groups().map(\.name) == ["Z", "X", "Y"])
        ws.moveGroup(z.id, before: nil)
        #expect(ws.groups().map(\.name) == ["X", "Y", "Z"])
        try ws.rename(listOrGroup: x.id, to: "  Work ")
        #expect(ws.groups().first?.name == "Work")
        #expect(throws: WorkspaceError.self) { try ws.rename(listOrGroup: x.id, to: "  ") }
    }
}
