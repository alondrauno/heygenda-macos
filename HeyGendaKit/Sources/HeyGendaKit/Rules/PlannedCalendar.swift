import Foundation

/// Color tags (AL1-SPEC-0023 §6). A normal tag whose name, trimmed and compared case-insensitively, exactly equals a
/// palette name paints the task label; "grey" is "gray". Ordinary tags keep their behavior. With several color tags the
/// first in palette order wins, whatever order the tags arrived in. Presentation only: color is never priority, state or
/// permission. Shared cases: heygenda-backend contract/fixtures/color-tags-v1.json (Tests/…/Fixtures).
/// Precedence where a color is drawn: the task's color tag, then the list's own color, then the theme.
public enum ColorTag: String, CaseIterable, Sendable, Identifiable {
    case red, orange, yellow, green, teal, cyan, blue, purple, pink, gray, black
    public var id: String { rawValue }

    /// Display label (the English canonical names are the stable identifiers).
    public var label: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    /// The palette color a tag name stands for, or nil for an ordinary tag.
    public init?(tagName: String) {
        let key = tagName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let c = ColorTag(rawValue: key) { self = c; return }
        if key == "grey" { self = .gray; return }
        return nil
    }

    /// The effective color of an item from its tag names: the first recognized color in palette order.
    public static func effective<S: Sequence>(_ tagNames: S) -> ColorTag? where S.Element == String {
        tagNames.compactMap(ColorTag.init(tagName:)).min { allCases.firstIndex(of: $0)! < allCases.firstIndex(of: $1)! }
    }
}

/// Planned month and agenda (AL1-SPEC-0023 §5), the same rules as heygenda-web src/domain/planner.ts. The canonical
/// Planned field is the due date (`dueDate`, a calendar date that never shifts between time zones) with an optional local
/// due time (`dueTime`). A task appears once, on its due date; a repeating open task also appears, marked as projected,
/// on its next occurrences inside the visible range (bounded). Undated tasks never appear here (they stay in My Day,
/// Unscheduled and the lists); overdue tasks stay on their due date and in Overdue.
public enum PlannedCalendar {
    public enum Mode: String, CaseIterable, Sendable, Identifiable {
        case month, list
        public var id: String { rawValue }
        public var title: String { self == .month ? "Month" : "List" }
        public var symbol: String { self == .month ? "calendar" : "list.bullet" }
    }

    /// UserDefaults key of the last Planned mode on this device.
    public static let modeKey = "heygendaPlannedMode"
    /// UserDefaults key of "show completed" in Planned.
    public static let doneKey = "heygendaPlannedDone"
    /// At most this many projected occurrences per repeating task and range (a daily task over six weeks fits).
    public static let maxProjected = 62

    public struct Entry: Hashable, Sendable, Identifiable {
        public let task: TodoTask
        public let date: CalendarDate
        /// A future occurrence of a repeating task, computed from its rule; opening it opens the task itself.
        public let projected: Bool
        public var id: String { task.id + "@" + date.description }
    }

    /// Entries due within [from, to] (inclusive), sorted per day: all-day first, then by time, then order, then id.
    public static func entries(_ tasks: [TodoTask], from: CalendarDate, to: CalendarDate, includeCompleted: Bool) -> [Entry] {
        var out: [Entry] = []
        for task in tasks {
            guard let due = task.dueDate, !task.completed || includeCompleted else { continue }
            if due >= from && due <= to { out.append(Entry(task: task, date: due, projected: false)) }
            guard let rule = task.recurrence, !task.completed else { continue }
            var next: CalendarDate? = due
            for _ in 0..<maxProjected {
                next = next.flatMap { Recurrence.next(rule, after: $0) }
                guard let n = next, n <= to else { break }
                if n >= from { out.append(Entry(task: task, date: n, projected: true)) }
            }
        }
        return out.sorted(by: precedes)
    }

    public static func precedes(_ a: Entry, _ b: Entry) -> Bool {
        if a.date != b.date { return a.date < b.date }
        let at = a.task.dueTime, bt = b.task.dueTime
        if (at == nil) != (bt == nil) { return at == nil }
        if let at, let bt, at != bt { return at < bt }
        if a.task.position != b.task.position { return a.task.position < b.task.position }
        return a.task.id < b.task.id
    }

    /// Entries grouped by date (each day keeps the sorted order).
    public static func byDate(_ entries: [Entry]) -> [CalendarDate: [Entry]] {
        Dictionary(grouping: entries, by: \.date)
    }

    /// The weeks (4 to 6 rows) covering the month of `date`; `firstWeekday` 1 = Sunday … 7 = Saturday.
    public static func monthWeeks(_ date: CalendarDate, firstWeekday: Int) -> [[CalendarDate]] {
        let first = CalendarDate(year: date.year, month: date.month, day: 1)
        let last = first.adding(months: 1).adding(days: -1)
        var cur = first.adding(days: -((first.weekday - firstWeekday + 7) % 7))
        var weeks: [[CalendarDate]] = []
        while cur <= last {
            weeks.append((0..<7).map { cur.adding(days: $0) })
            cur = cur.adding(days: 7)
        }
        return weeks
    }

    /// The first and last date of the grid of `date`'s month (the range to compute).
    public static func monthRange(_ date: CalendarDate, firstWeekday: Int) -> ClosedRange<CalendarDate> {
        let weeks = monthWeeks(date, firstWeekday: firstWeekday)
        return weeks[0][0]...weeks[weeks.count - 1][6]
    }

    /// The days the agenda lists: the selected day and the next `days - 1`.
    public static func agendaRange(_ date: CalendarDate, days: Int = 14) -> ClosedRange<CalendarDate> {
        date...date.adding(days: max(1, days) - 1)
    }

    /// How many task labels fit a month cell before "+N more" (text is never shrunk to fit more).
    public static func cellCapacity(width: Double) -> Int { width < 600 ? 2 : width < 1024 ? 3 : 4 }
}
