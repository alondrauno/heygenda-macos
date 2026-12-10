import HeyGendaKit
import SwiftUI

// Planned (AL1-SPEC-0023 §5, AL1-SPEC-0024 §6.1/6.2/6.4): a compact Month and a List (agenda) of the same dated tasks,
// the same rules as heygenda-web src/ui/PlannedView.tsx. The mode is remembered on this device and the selected date
// is kept when switching. On the Mac the month shows the selected day's agenda beside it; on the iPhone a date (or
// "+N more") opens its agenda and Month brings the same month back. Color tags paint task labels (ColorTag).

public extension AppModel {
    /// The effective color tag of every tagged task (first recognized color in palette order).
    func taskColors() -> [String: ColorTag] {
        let names = Dictionary(tags.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        var byTask: [String: [String]] = [:]
        for l in tagLinks where l.objectType == "task" { if let n = names[l.tagId] { byTask[l.objectRef, default: []].append(n) } }
        return byTask.compactMapValues { ColorTag.effective($0) }
    }

    func colorTag(of task: TodoTask) -> ColorTag? { ColorTag.effective(tags(on: "task", task.id).map(\.name)) }
}

public extension Palette {
    /// A color tag's accent (bar, dot) in this theme.
    func color(_ tag: ColorTag) -> Color { self.tag(tag.rawValue) }
    /// The subtle label background of a color tag: the accent over the surface, text stays `text`.
    func labelFill(_ tag: ColorTag) -> Color { self.tag(tag.rawValue).opacity(isDark ? 0.30 : 0.16) }
}

public struct PlannedView: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    let compact: Bool
    let selectedTask: String?
    let openTask: (String) -> Void
    @State private var date: CalendarDate?
    @State private var listFilter: String?
    @State private var tagFilter: String?

    public init(compact: Bool, selectedTask: String? = nil, openTask: @escaping (String) -> Void) {
        self.compact = compact; self.selectedTask = selectedTask; self.openTask = openTask
    }

    var day: CalendarDate { date ?? model.today }
    var mode: PlannedCalendar.Mode { model.plannedMode }

    public var body: some View {
        let range = mode == .month ? PlannedCalendar.monthRange(day, firstWeekday: model.firstWeekday) : PlannedCalendar.agendaRange(day, days: compact ? 1 : 14)
        let tagged: Set<String>? = tagFilter.map { id in Set(model.tagLinks.filter { $0.tagId == id && $0.objectType == "task" }.map(\.objectRef)) }
        let visible = model.tasks.filter { (listFilter == nil || $0.listId == listFilter) && (tagged?.contains($0.id) ?? true) }
        let days = PlannedCalendar.byDate(PlannedCalendar.entries(visible, from: range.lowerBound, to: range.upperBound, includeCompleted: model.plannedShowDone))
        let colors = model.taskColors()
        VStack(spacing: Space.s) {
            toolbar
            if mode == .month {
                if compact {
                    ScrollView { monthGrid(days, colors).padding(.horizontal, Space.screen - 8).padding(.bottom, Space.xl) }
                } else {
                    HStack(alignment: .top, spacing: Space.s) {
                        monthGrid(days, colors).frame(maxWidth: .infinity, maxHeight: .infinity)
                        ScrollView { agenda(days, colors, count: 1) }.frame(width: 300)
                    }
                    .padding(.horizontal, Space.l)
                }
            } else {
                ScrollView { agenda(days, colors, count: compact ? 1 : 14).padding(.horizontal, compact ? Space.screen - 4 : Space.l).padding(.bottom, 80) }
            }
        }
        .padding(.top, compact ? Space.s : Space.l)
        .frame(maxHeight: .infinity, alignment: .top)
        // Calendar adoption (AL1-SPEC-0023 §8): which mode is opened, never what it shows.
        .onAppear { model.track(.plannerOpened(model.plannedMode)) }
        .onChange(of: model.plannedMode) { _, m in model.track(.plannerOpened(m)) }
    }

    // MARK: Toolbar

    var title: String { mode == .month ? Format.monthTitle(day) : Format.longDay(day) }

    var toolbar: some View {
        let size: CGFloat = compact ? Space.touch : 32
        return VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: 6) {
                if !compact { Text("Planned").appFont(22, .bold).foregroundStyle(p.text).accessibilityAddTraits(.isHeader).padding(.trailing, Space.s) }
                Picker("Planned view", selection: Binding(get: { model.plannedMode }, set: { model.plannedMode = $0 })) {
                    ForEach(PlannedCalendar.Mode.allCases) { m in Text(m.title).tag(m) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: compact ? .infinity : 180)
                .accessibilityIdentifier("planned-mode")
                if !compact { Spacer(); filters }
            }
            HStack(spacing: 2) {
                Button { step(-1) } label: { Image(systemName: "chevron.left").frame(width: size, height: size).contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityLabel(mode == .month ? "Previous month" : "Previous day")
                Text(title).appFont(compact ? 17 : 16, .semibold).foregroundStyle(p.text).lineLimit(1)
                    .accessibilityAddTraits(.isHeader).accessibilityIdentifier("planned-title")
                Button { step(1) } label: { Image(systemName: "chevron.right").frame(width: size, height: size).contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityLabel(mode == .month ? "Next month" : "Next day")
                Spacer(minLength: 4)
                Button("Today") { date = nil; model.track(.plannerNavigated(.today, nil)) }.disabled(day == model.today)
                    .frame(minHeight: size)
                if !compact { datePicker }
            }
            .foregroundStyle(p.text)
            // On a phone the filters share one menu, beside the date picker, so the title keeps its room.
            if compact { HStack { filterMenu; Spacer(); datePicker } }
        }
        .padding(.horizontal, compact ? Space.screen : Space.l)
    }

    var datePicker: some View {
        DatePicker("Go to date", selection: Binding(get: { day.startOfDay(in: model.zone) }, set: { date = CalendarDate($0, in: model.zone); model.track(.plannerNavigated(.jump, nil)) }), displayedComponents: .date)
            .labelsHidden()
            .environment(\.timeZone, model.zone) // the app's zone, so the picker shows the same day
            .accessibilityLabel("Go to date")
    }

    var filtered: Bool { listFilter != nil || tagFilter != nil || model.plannedShowDone }

    var filterMenu: some View {
        Menu {
            Picker("List", selection: $listFilter) {
                Text("All lists").tag(String?.none)
                ForEach(model.lists) { l in Text(l.name).tag(String?.some(l.id)) }
            }
            if !model.tags.isEmpty {
                Picker("Tag", selection: $tagFilter) {
                    Text("All tags").tag(String?.none)
                    ForEach(model.tags) { t in Text("#" + t.name).tag(String?.some(t.id)) }
                }
            }
            Toggle("Show completed", isOn: Binding(get: { model.plannedShowDone }, set: { model.plannedShowDone = $0 }))
        } label: {
            Label(filtered ? "Filtered" : "Filter", systemImage: filtered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                .frame(minHeight: Space.touch)
        }
        .accessibilityLabel("Filter by list, tag and completed")
    }

    var filters: some View {
        HStack(spacing: Space.s) {
            Menu {
                Button(listFilter == nil ? "✓ All lists" : "All lists") { listFilter = nil }
                ForEach(model.lists) { l in Button(listFilter == l.id ? "✓ \(l.name)" : l.name) { listFilter = l.id } }
            } label: {
                Label(listFilter.flatMap { model.list($0)?.name } ?? "All lists", systemImage: "list.bullet").lineLimit(1)
            }
            .menuStyle(.borderlessButton).fixedSize()
            .accessibilityLabel("Filter by list")
            if !model.tags.isEmpty {
                Menu {
                    Button(tagFilter == nil ? "✓ All tags" : "All tags") { tagFilter = nil }
                    ForEach(model.tags) { t in Button(tagFilter == t.id ? "✓ #\(t.name)" : "#" + t.name) { tagFilter = t.id } }
                } label: {
                    Label(tagFilter.flatMap { id in model.tags.first { $0.id == id }.map { "#" + $0.name } } ?? "All tags", systemImage: "tag").lineLimit(1)
                }
                .menuStyle(.borderlessButton).fixedSize()
                .accessibilityLabel("Filter by tag")
            }
            Toggle("Show completed", isOn: Binding(get: { model.plannedShowDone }, set: { model.plannedShowDone = $0 }))
                .fixedSize()
                #if os(macOS)
                .toggleStyle(.checkbox)
                #endif
        }
        .font(compact ? .subheadline : .callout)
    }

    func step(_ n: Int) {
        date = mode == .month ? day.adding(months: n) : day.adding(days: n)
        model.track(.plannerNavigated(mode == .month ? .month : .day, n < 0 ? .prev : .next))
    }

    /// A date chosen in the month: beside the month on the Mac, its agenda on the iPhone (Month returns to it).
    func openDay(_ d: CalendarDate) {
        date = d
        if compact { model.plannedMode = .list }
    }

    // MARK: Month

    func monthGrid(_ days: [CalendarDate: [PlannedCalendar.Entry]], _ colors: [String: ColorTag]) -> some View {
        let weeks = PlannedCalendar.monthWeeks(day, firstWeekday: model.firstWeekday)
        let symbols = Calendar.current.shortWeekdaySymbols
        let capacity = compact ? 2 : 4
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(weeks[0], id: \.self) { d in
                    Text(symbols[d.weekday - 1]).appFont(12, .medium).foregroundStyle(p.muted).frame(maxWidth: .infinity).padding(.vertical, 4)
                }
            }
            .accessibilityHidden(true)
            VStack(spacing: 1) {
                ForEach(weeks, id: \.self) { week in
                    HStack(spacing: 1) {
                        ForEach(week, id: \.self) { d in cell(d, days[d] ?? [], colors, capacity: capacity) }
                    }
                    .frame(maxHeight: .infinity)
                }
            }
            .background(p.line)
            .clipShape(RoundedRectangle(cornerRadius: Radius.control))
        }
        .padding(compact ? Space.s : Space.m)
        .background(RoundedRectangle(cornerRadius: Radius.card).fill(p.panel))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(Format.monthTitle(day)), tasks by due date")
    }

    func cell(_ d: CalendarDate, _ items: [PlannedCalendar.Entry], _ colors: [String: ColorTag], capacity: Int) -> some View {
        let inMonth = d.month == day.month
        let isToday = d == model.today, isSel = d == day
        let weekend = d.weekday == 1 || d.weekday == 7
        let shown = Array(items.prefix(items.count > capacity ? capacity - 1 : capacity))
        let more = items.count - shown.count
        let count = items.isEmpty ? "no tasks" : items.count == 1 ? "1 task" : "\(items.count) tasks"
        return VStack(alignment: .leading, spacing: 2) {
            Button { openDay(d) } label: {
                HStack(spacing: 4) {
                    Text("\(d.day)")
                        .appFont(13, isToday ? .bold : .regular)
                        .foregroundStyle(isToday ? p.onAccent : inMonth ? p.text : p.muted)
                        .frame(minWidth: 22, minHeight: 22)
                        .background(Circle().fill(isToday ? p.accent : Color.clear))
                    if isToday && !compact { Text("Today").appFont(11, .semibold).foregroundStyle(p.accent) }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: compact ? 28 : 24, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Format.longDay(d) + ", " + count + (isToday ? ", today" : ""))
            .accessibilityAddTraits(isSel ? .isSelected : [])
            ForEach(shown) { e in label(e, colors[e.task.id], wide: false) }
            if more > 0 {
                Button { openDay(d); model.track(.plannerOverflowOpened) } label: {
                    Text("+\(more) more").appFont(11, .semibold).foregroundStyle(p.accent).frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(more) more on \(Format.longDay(d))")
            }
            Spacer(minLength: 0)
        }
        .padding(3)
        // Desktop cells share the height so the whole 4–6 week grid fits the window (AL1-SPEC-0024 §6.1).
        .frame(maxWidth: .infinity, minHeight: compact ? 84 : 40, maxHeight: .infinity, alignment: .topLeading)
        .background(isSel ? p.selected : weekend || !inMonth ? p.raised : p.panel)
        .overlay { if isSel { Rectangle().stroke(p.accent, lineWidth: 1.5) } }
    }

    /// A task label: time, title on one line, the color tag as a subtle fill with an accent bar; completed is subdued and
    /// marked with a check (never color alone).
    func label(_ e: PlannedCalendar.Entry, _ color: ColorTag?, wide: Bool) -> some View {
        let t = e.task
        let time = t.dueTime.map { Format.time($0, use24h: model.use24h) }
        let parts = [t.title, time.map { "at " + $0 }, color.map { $0.label + " tag" }, t.completed ? "completed" : nil, e.projected ? "repeat" : nil]
        return Button { openTask(t.id) } label: {
            HStack(spacing: 3) {
                if let color { RoundedRectangle(cornerRadius: 1).fill(p.color(color)).frame(width: 3) }
                if t.completed { Image(systemName: "checkmark").appFont(9, .bold).foregroundStyle(p.muted) }
                if e.projected { Image(systemName: "repeat").appFont(9).foregroundStyle(p.muted) }
                if let time, wide || !compact { Text(time).appFont(wide ? 13 : 10, .medium).foregroundStyle(p.muted).monospacedDigit().lineLimit(1).fixedSize() }
                Text(t.title).appFont(wide ? 14 : 11).lineLimit(1).truncationMode(.tail)
                    .strikethrough(t.completed)
                    .foregroundStyle(t.completed ? p.muted : p.text)
                Spacer(minLength: 0)
            }
            .padding(.vertical, wide ? 4 : 1).padding(.trailing, 3).padding(.leading, color == nil ? 3 : 0)
            .frame(maxWidth: .infinity, minHeight: wide ? 28 : 16, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 3).fill(color.map(p.labelFill) ?? (t.id == selectedTask ? p.selected : p.raised.opacity(0.6))))
            .overlay { if t.id == selectedTask { RoundedRectangle(cornerRadius: 3).stroke(p.accent, lineWidth: 1) } }
            .opacity(t.completed ? 0.7 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(t.title)
        .accessibilityLabel(parts.compactMap { $0 }.joined(separator: ", "))
        .contextMenu { if !e.projected { TaskMenu(task: t) } }
    }

    // MARK: Agenda

    func agenda(_ days: [CalendarDate: [PlannedCalendar.Entry]], _ colors: [String: ColorTag], count: Int) -> some View {
        let dates = (0..<count).map { day.adding(days: $0) }
        // The selected day always shows (with quick add); later days only when they have tasks.
        let shown = dates.enumerated().filter { $0.offset == 0 || !(days[$0.element] ?? []).isEmpty }.map(\.element)
        return LazyVStack(alignment: .leading, spacing: Space.m) {
            ForEach(shown, id: \.self) { d in agendaDay(d, days[d] ?? [], colors, first: d == day) }
            if count > 1 && shown.count == 1 && (days[day] ?? []).isEmpty {
                Text("Nothing planned in the next two weeks.").font(.footnote).foregroundStyle(p.muted)
            }
        }
    }

    func agendaDay(_ d: CalendarDate, _ entries: [PlannedCalendar.Entry], _ colors: [String: ColorTag], first: Bool) -> some View {
        let allDay = entries.filter { $0.task.dueTime == nil }
        let timed = entries.filter { $0.task.dueTime != nil }
        let rel = d == model.today ? "Today" : d == model.today.adding(days: 1) ? "Tomorrow" : nil
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(Format.longDay(d)).appFont(compact ? 15 : 14, .semibold).foregroundStyle(p.text)
                if let rel { Text("· " + rel).appFont(compact ? 15 : 14).foregroundStyle(p.accent) }
            }
            .accessibilityAddTraits(.isHeader)
            if entries.isEmpty { Text("Nothing planned.").font(.subheadline).foregroundStyle(p.muted) }
            if !allDay.isEmpty { agendaRows(timed.isEmpty ? nil : "All day", allDay, colors) }
            if !timed.isEmpty { agendaRows(allDay.isEmpty ? nil : "Timed", timed, colors) }
            if first {
                Composer(placeholder: "Add a task to this day") { title in
                    model.attempt {
                        let t = try model.workspace.addTask(title: title, listId: listFilter, due: d)
                        model.taskAdded(in: .planned)
                        if !compact { openTask(t.id) }
                    }
                }
            }
        }
        .padding(Space.m)
        .background(RoundedRectangle(cornerRadius: Radius.card).fill(p.panel))
    }

    @ViewBuilder func agendaRows(_ title: String?, _ entries: [PlannedCalendar.Entry], _ colors: [String: ColorTag]) -> some View {
        if let title { Text(title).appFont(12, .semibold).foregroundStyle(p.muted) }
        ForEach(entries) { e in
            HStack(spacing: 2) {
                if e.projected {
                    Image(systemName: "repeat").foregroundStyle(p.muted).frame(width: Space.touch, height: Space.touch).accessibilityLabel("Upcoming repeat")
                } else {
                    CheckCircle(checked: e.task.completed) { model.complete(e.task) }
                }
                label(e, colors[e.task.id], wide: true)
                if e.task.recurrence != nil && !e.projected {
                    Image(systemName: "repeat").font(.caption).foregroundStyle(p.muted).accessibilityLabel(Recurrence.describe(e.task.recurrence))
                }
                if !e.task.reminders.isEmpty {
                    Image(systemName: "bell").font(.caption).foregroundStyle(p.muted).accessibilityLabel("Has reminders")
                }
            }
        }
    }
}
