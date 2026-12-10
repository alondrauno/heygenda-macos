import Foundation
import Testing
import HeyGendaKit
@testable import HeyGendaUI

/// AL1-SPEC-0024 §4 limits on Apple: drag and drop of lists and groups in the To-do navigation (same synced `position`
/// semantics as Move up/down and Move to group), and panel widths kept across restarts.
@MainActor
@Suite("Navigation drag and drop, panel widths", .serialized)
struct NavigationDragTests {
    static func model(root: URL = AppModelHarness.folder(), prefs: UserDefaults = AppModelHarness.prefs()) -> AppModel {
        AppModelHarness.model(root: root, prefs: prefs, secrets: MemorySecrets(), cloud: PathCloud())
    }

    func names(_ m: AppModel, group: String? = nil) -> [String] {
        m.reload()
        return (group.map { m.lists(inGroup: $0) } ?? m.ungroupedLists).map(\.name)
    }

    @Test func listsReorderAndMoveBetweenGroupsByDragging() throws {
        let m = Self.model()
        let a = try m.workspace.addList(name: "A"), b = try m.workspace.addList(name: "B"), c = try m.workspace.addList(name: "C")
        let work = try m.workspace.addGroup(name: "Work")
        let w1 = try m.workspace.addList(name: "W1", groupId: work.id)
        m.reload()
        #expect(names(m) == ["Tasks", "A", "B", "C"])

        // Upwards: before the target. Downwards: after it.
        #expect(m.dropNav(NavDrag.list(c.id), on: .list(a.id)))
        #expect(names(m) == ["Tasks", "C", "A", "B"])
        #expect(m.dropNav(NavDrag.list(c.id), on: .list(b.id)))
        #expect(names(m) == ["Tasks", "A", "B", "C"])
        // Onto the default list: first after it; the default list itself never moves.
        #expect(m.dropNav(NavDrag.list(b.id), on: .list(m.workspace.lists().first(where: \.isDefault)!.id)))
        #expect(names(m) == ["Tasks", "B", "A", "C"])
        let tasks = m.workspace.lists().first(where: \.isDefault)!
        #expect(!m.dropNav(NavDrag.list(tasks.id), on: .list(c.id)))

        // Onto a group: the end of that group. Onto a list in a group: into that group, before it.
        #expect(m.dropNav(NavDrag.list(a.id), on: .group(work.id)))
        #expect(names(m, group: work.id) == ["W1", "A"])
        #expect(m.dropNav(NavDrag.list(c.id), on: .list(w1.id)))
        #expect(names(m, group: work.id) == ["C", "W1", "A"])
        #expect(names(m) == ["Tasks", "B"])
        // Out of the group again by dropping on an ungrouped list.
        #expect(m.dropNav(NavDrag.list(w1.id), on: .list(b.id)))
        #expect(names(m) == ["Tasks", "W1", "B"])

        // Positions are what syncs: the same order after a restart of the app model.
        #expect(m.workspace.lists().filter { $0.groupId == nil && !$0.isDefault }.sorted { $0.position < $1.position }.map(\.name) == ["W1", "B"])
        // Nothing else is a navigation drop: a task id, the list onto itself.
        #expect(!m.dropNav("0123456789abcdef", on: .list(b.id)))
        #expect(!m.dropNav(NavDrag.list(b.id), on: .list(b.id)))
    }

    @Test func groupsReorderByDragging() throws {
        let m = Self.model()
        let g1 = try m.workspace.addGroup(name: "G1"), g2 = try m.workspace.addGroup(name: "G2"), g3 = try m.workspace.addGroup(name: "G3")
        m.reload()
        #expect(m.dropNav(NavDrag.group(g3.id), on: .group(g1.id)))
        m.reload()
        #expect(m.groups.map(\.name) == ["G3", "G1", "G2"])
        #expect(m.dropNav(NavDrag.group(g3.id), on: .group(g2.id)))
        m.reload()
        #expect(m.groups.map(\.name) == ["G1", "G2", "G3"])
        #expect(!m.dropNav(NavDrag.group(g1.id), on: .list(m.lists[0].id)), "a group never goes into a list")
        #expect(!m.dropNav(NavDrag.group(g1.id), on: .group(g1.id)))
    }

    /// BL-030: quick add reads dates, times, repeats and "!" from the typed line.
    @Test func quickAddReadsNaturalLanguage() {
        let now = Instant.parse("2026-11-21T10:00:00Z")!
        let m = AppModel(root: AppModelHarness.folder(), environment: AppModelHarness.environment, secrets: MemorySecrets(),
                         prefs: AppModelHarness.prefs(), now: { now }, zone: TimeZone(identifier: "UTC")!, features: .todoOnly(.session), transport: PathCloud())
        let call = m.addTask("Call Sam tomorrow 3pm", in: .view(.myDay))
        #expect(call?.title == "Call Sam" && call?.dueDate == CalendarDate("2026-11-22") && call?.dueTime?.description == "15:00:00")
        #expect(call?.myDayDate == CalendarDate("2026-11-21"), "the view's own default still applies")
        let rent = m.addTask("Pay rent every month on the 1st !", in: .view(.planned))
        #expect(rent?.title == "Pay rent" && rent?.dueDate == CalendarDate("2026-12-01") && rent?.recurrence?.frequency == .monthly && rent?.important == true)
        let plain = m.addTask("Call the plumber", in: .view(.planned))
        #expect(plain?.title == "Call the plumber" && plain?.dueDate == CalendarDate("2026-11-21") && plain?.recurrence == nil)
    }

    @Test func panelWidthsAreKeptAcrossRestartsAndClamped() {
        let root = AppModelHarness.folder(), prefs = AppModelHarness.prefs()
        let m = Self.model(root: root, prefs: prefs)
        #expect(m.savedWidth(.todoSidebar) == nil, "the layout's own width until the user resizes")
        m.saveWidth(301.4, for: .todoSidebar)
        m.saveWidth(900, for: .notesList)
        m.saveWidth(.nan, for: .notesScopes)
        let again = Self.model(root: root, prefs: prefs)
        #expect(again.savedWidth(.todoSidebar) == 301)
        #expect(again.savedWidth(.notesList) == PanelWidth.notesList.range.upperBound)
        #expect(again.savedWidth(.notesScopes) == nil)
        prefs.set(12.0, forKey: PanelWidth.todoSidebar.key) // an older or damaged value
        #expect(again.savedWidth(.todoSidebar) == PanelWidth.todoSidebar.range.lowerBound)
    }
}
