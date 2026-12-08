import Foundation
import Testing
@testable import HeyGendaKit

private func d(_ s: String) -> CalendarDate { CalendarDate(s)! }

private func task(_ id: String, due: String? = nil, time: String? = nil, position: Double = 0, completed: Bool = false, rule: RecurrenceRule? = nil) -> TodoTask {
    var t = TodoTask(id: id, listId: "l", title: id, position: position, now: Instant.parse("2026-12-01T10:00:00Z")!)
    t.dueDate = due.map(d)
    t.dueTime = time.flatMap(LocalTime.init)
    t.completed = completed
    t.recurrence = rule
    return t
}

/// AL1-SPEC-0023 §6: the shared cases of heygenda-backend contract/fixtures/color-tags-v1.json.
@Suite("Color tags (shared fixture)")
struct ColorTagTests {
    struct Fixture: Decodable {
        struct Name: Decodable { let name: String; let color: String? }
        struct Tags: Decodable { let tags: [String]; let color: String? }
        let palette: [String]
        let names: [Name]
        let tasks: [Tags]
    }

    @Test func matchesTheSharedFixture() throws {
        let f = try JSONDecoder().decode(Fixture.self, from: fixture("color-tags-v1.json"))
        #expect(ColorTag.allCases.map(\.rawValue) == f.palette)
        for n in f.names { #expect(ColorTag(tagName: n.name)?.rawValue == n.color, "name \(n.name)") }
        for t in f.tasks { #expect(ColorTag.effective(t.tags)?.rawValue == t.color, "tags \(t.tags)") }
        #expect(ColorTag.gray.label == "Gray")
    }
}

/// AL1-SPEC-0023 §5: the same cases as heygenda-web test/planner.test.ts (firstWeekday 1 = Sunday, 2 = Monday).
@Suite("Planned month and agenda")
struct PlannerTests {
    @Test func laysOutFourFiveOrSixWeeksWithTheFirstWeekday() {
        #expect(PlannedCalendar.monthWeeks(d("2026-02-10"), firstWeekday: 1).count == 4) // February 2026 starts on Sunday
        #expect(PlannedCalendar.monthWeeks(d("2026-02-10"), firstWeekday: 2).count == 5)
        #expect(PlannedCalendar.monthWeeks(d("2026-08-10"), firstWeekday: 1).count == 6) // Saturday the 1st, 31 days
        #expect(PlannedCalendar.monthWeeks(d("2026-12-08"), firstWeekday: 2)[0][0] == d("2026-11-30"))
        #expect(PlannedCalendar.monthWeeks(d("2026-12-08"), firstWeekday: 1)[0][0] == d("2026-11-29"))
        #expect(PlannedCalendar.monthWeeks(d("2028-02-15"), firstWeekday: 2).flatMap { $0 }.contains(d("2028-02-29")))
        let r = PlannedCalendar.monthRange(d("2026-12-08"), firstWeekday: 2)
        #expect(r.lowerBound == d("2026-11-30") && r.upperBound == d("2027-01-03"))
    }

    @Test func placesDatedTasksOnceAndOrdersAllDayBeforeTimed() {
        let tasks = [
            task("b", due: "2026-12-08", time: "09:00:00"),
            task("a", due: "2026-12-08", time: "09:00:00"),
            task("c", due: "2026-12-08", position: 2),
            task("d", due: "2026-12-08", position: 1),
            task("e", due: "2026-12-08", time: "07:30:00"),
            task("undated"),
            task("done", due: "2026-12-08", completed: true),
        ]
        #expect(PlannedCalendar.entries(tasks, from: d("2026-12-01"), to: d("2026-12-31"), includeCompleted: false).map(\.task.id) == ["d", "c", "e", "a", "b"])
        #expect(PlannedCalendar.entries(tasks, from: d("2026-12-01"), to: d("2026-12-31"), includeCompleted: true).map(\.task.id).contains("done"))
    }

    @Test func projectsARepeatingTaskInsideTheRangeBounded() {
        let weekly = task("w", due: "2026-12-01", rule: RecurrenceRule(frequency: .weekly, anchor: d("2026-12-01")))
        let e = PlannedCalendar.entries([weekly], from: d("2026-11-30"), to: d("2027-01-03"), includeCompleted: false)
        #expect(e.map(\.date) == [d("2026-12-01"), d("2026-12-08"), d("2026-12-15"), d("2026-12-22"), d("2026-12-29")])
        #expect(e.map(\.projected) == [false, true, true, true, true])
        let daily = task("d", due: "2026-01-01", rule: RecurrenceRule(frequency: .daily))
        #expect(PlannedCalendar.entries([daily], from: d("2026-01-01"), to: d("2027-12-31"), includeCompleted: false).count <= 63)
        let ended = task("u", due: "2026-12-01", rule: RecurrenceRule(frequency: .daily, until: d("2026-12-03")))
        #expect(PlannedCalendar.entries([ended], from: d("2026-12-01"), to: d("2026-12-31"), includeCompleted: false).map(\.date) == [d("2026-12-01"), d("2026-12-02"), d("2026-12-03")])
        var done = weekly
        done.completed = true
        #expect(PlannedCalendar.entries([done], from: d("2026-11-30"), to: d("2027-01-03"), includeCompleted: true).count == 1)
    }

    @Test func crossesMonthAndYearBoundaries() {
        let tasks = [task("x", due: "2026-12-31"), task("y", due: "2027-01-01")]
        let map = PlannedCalendar.byDate(PlannedCalendar.entries(tasks, from: d("2026-12-28"), to: d("2027-01-03"), includeCompleted: false))
        #expect(map.keys.sorted() == [d("2026-12-31"), d("2027-01-01")])
        let r = PlannedCalendar.agendaRange(d("2026-12-25"), days: 14)
        #expect(r.lowerBound == d("2026-12-25") && r.upperBound == d("2027-01-07"))
        #expect(PlannedCalendar.entries([task("dst", due: "2027-03-28")], from: d("2027-03-28"), to: d("2027-03-28"), includeCompleted: false).count == 1)
    }

    @Test func keepsAReadableNumberOfLabelsPerCell() {
        #expect(PlannedCalendar.cellCapacity(width: 390) == 2)
        #expect(PlannedCalendar.cellCapacity(width: 800) == 3)
        #expect(PlannedCalendar.cellCapacity(width: 1440) == 4)
    }
}
