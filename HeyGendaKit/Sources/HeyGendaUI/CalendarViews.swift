import HeyGendaKit
import SwiftUI

public enum CalendarMode: String, CaseIterable, Identifiable, Sendable {
    case month = "Month", agenda = "Agenda"
    public var id: String { rawValue }
}

/// Month grid with a day panel, or a 60-day agenda; events and task due dates in their own colors (CAL-VIEW-01…06).
public struct CalendarView: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    @State private var month: CalendarDate?
    @State private var selected: CalendarDate?
    @State private var mode: CalendarMode = .month
    @State private var filter: CalendarFilter = .both
    @State private var editing: CalendarEvent?
    let compact: Bool
    let openTask: (String) -> Void

    public init(compact: Bool, openTask: @escaping (String) -> Void) { self.compact = compact; self.openTask = openTask }

    var day: CalendarDate { selected ?? model.today }
    var shownMonth: CalendarDate { month ?? CalendarDate(year: model.today.year, month: model.today.month, day: 1) }

    public var body: some View {
        VStack(spacing: Space.s) {
            HStack {
                Picker("View", selection: $mode) { ForEach(CalendarMode.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).frame(maxWidth: 220)
                Spacer()
                Picker("Show", selection: $filter) { ForEach(CalendarFilter.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.menu).fixedSize()
                IconButton("plus", label: "New event") { editing = newEvent(on: day) }
            }
            .padding(.horizontal, compact ? Space.screen : Space.l)
            if mode == .month {
                if compact {
                    ScrollView { VStack(spacing: Space.m) { monthGrid; dayPanel } .padding(.horizontal, Space.screen - 4) }
                } else {
                    HStack(alignment: .top, spacing: Space.s) {
                        monthGrid.frame(maxWidth: .infinity)
                        ScrollView { dayPanel }.frame(width: 320)
                    }
                    .padding(.horizontal, Space.l)
                }
            } else {
                agenda
            }
        }
        .padding(.top, Space.s)
        .sheet(item: $editing) { e in EventEditor(event: e).environment(model) }
        .onChange(of: model.route) { _, r in if case .event(let id)? = r, let e = model.event(id) { editing = e; model.route = nil } }
        // Calendar adoption (AL1-SPEC-0023 §8): the month view opened (the agenda has no registry mode).
        .onAppear { if mode == .month { model.track(.calendarMonthOpened) } }
        .onChange(of: mode) { _, m in if m == .month { model.track(.calendarMonthOpened) } }
    }

    // MARK: Month

    var weekdays: [Int] { (0..<7).map { (model.firstWeekday - 1 + $0) % 7 + 1 } }

    var monthGrid: some View {
        let first = shownMonth
        let lead = (first.weekday - model.firstWeekday + 7) % 7
        let days = (0..<42).map { first.adding(days: $0 - lead) }
        let symbols = Calendar.current.veryShortWeekdaySymbols
        return VStack(spacing: 6) {
            HStack {
                Button { month = first.adding(months: -1); model.track(.calendarMonthNavigated(.prev)) } label: { Image(systemName: "chevron.left").frame(width: 36, height: 36) }.buttonStyle(.plain).accessibilityLabel("Previous month")
                Spacer()
                Text(Format.monthTitle(first)).font(.headline).foregroundStyle(p.text)
                Spacer()
                Button { month = first.adding(months: 1); model.track(.calendarMonthNavigated(.next)) } label: { Image(systemName: "chevron.right").frame(width: 36, height: 36) }.buttonStyle(.plain).accessibilityLabel("Next month")
            }
            .foregroundStyle(p.text)
            HStack { ForEach(weekdays, id: \.self) { w in Text(symbols[w - 1]).font(.caption).foregroundStyle(p.muted).frame(maxWidth: .infinity) } }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 2) {
                ForEach(days, id: \.self) { d in dayCell(d, inMonth: d.month == first.month) }
            }
        }
        .padding(Space.m)
        .background(RoundedRectangle(cornerRadius: Radius.card).fill(p.panel))
    }

    func dayCell(_ d: CalendarDate, inMonth: Bool) -> some View {
        let events = filter != .tasks ? model.events.filter { EventRules.occurs($0, on: d, zone: model.zone) } : []
        let tasks = filter != .events ? model.tasks.filter { !$0.completed && $0.dueDate == d } : []
        let isToday = d == model.today, isSel = d == day
        return Button { selected = d } label: {
            VStack(spacing: 3) {
                Text("\(d.day)").appFont(14, isToday ? .bold : .regular)
                    .foregroundStyle(isSel ? p.onAccent : inMonth ? p.text : p.muted.opacity(0.6))
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(isSel ? p.accent : isToday ? p.selected : .clear))
                HStack(spacing: 3) {
                    if !events.isEmpty { Circle().fill(p.event).frame(width: 5, height: 5) }
                    if !tasks.isEmpty { Circle().fill(p.task).frame(width: 5, height: 5) }
                }
                .frame(height: 5)
            }
            .frame(maxWidth: .infinity, minHeight: compact ? 44 : 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Format.longDay(d) + (events.isEmpty ? "" : ", \(events.count) events") + (tasks.isEmpty ? "" : ", \(tasks.count) tasks due"))
        .accessibilityAddTraits(isSel ? .isSelected : [])
    }

    var dayPanel: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack {
                Text(Format.relativeDay(day, today: model.today) == "Today" ? "Today · " + Format.longDay(day) : Format.longDay(day))
                    .font(.headline).foregroundStyle(p.text)
                Spacer()
                Menu {
                    Button("New event") { editing = newEvent(on: day) }
                    Button("New task due this day") { model.attempt { let t = try model.workspace.addTask(title: "New task", due: day); model.taskAdded(in: .other); openTask(t.id) } }
                } label: { Image(systemName: "plus.circle").foregroundStyle(p.accent) }
                    .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Add to this day")
            }
            items(on: day)
        }
        .padding(Space.m)
        .background(RoundedRectangle(cornerRadius: Radius.card).fill(p.panel))
    }

    @ViewBuilder func items(on d: CalendarDate) -> some View {
        let events = filter != .tasks ? model.workspace.events(on: d) : []
        // A stable order (title, then id): the store's order is not.
        let tasks = filter != .events ? model.tasks.filter { !$0.completed && $0.dueDate == d }.sorted { ($0.title, $0.id) < ($1.title, $1.id) } : []
        if events.isEmpty && tasks.isEmpty {
            Text("Nothing planned").font(.subheadline).foregroundStyle(p.muted).padding(.vertical, Space.s)
        }
        ForEach(events) { e in
            Button { editing = e } label: { eventRow(e) }.buttonStyle(.plain)
                .contextMenu {
                    if model.notesOn { Button("Meeting notes") { if let n = model.workspace.meetingNote(for: e.id) { model.route = .note(n.id) } } }
                    Button("Delete event", role: .destructive) { model.delete(e) }
                }
        }
        ForEach(tasks) { t in
            Button { openTask(t.id) } label: {
                HStack(spacing: Space.s) {
                    // The task's color tag when it has one (AL1-SPEC-0024 §6.4), else the task color.
                    RoundedRectangle(cornerRadius: 2).fill(model.colorTag(of: t).map(p.color) ?? p.task).frame(width: 4, height: 30)
                    Image(systemName: "circle").foregroundStyle(p.task)
                    VStack(alignment: .leading) {
                        Text(t.title).foregroundStyle(p.text).lineLimit(1)
                        Text(t.dueTime.map { Format.time($0, use24h: model.use24h) } ?? "Task").font(.caption).foregroundStyle(p.muted)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Task \(t.title)")
        }
    }

    func eventRow(_ e: CalendarEvent) -> some View {
        HStack(spacing: Space.s) {
            RoundedRectangle(cornerRadius: 2).fill(p.event).frame(width: 4, height: 34)
            VStack(alignment: .leading) {
                Text(e.title).foregroundStyle(p.text).lineLimit(1)
                Text(timeText(e)).font(.caption).foregroundStyle(p.muted)
            }
            Spacer()
            if e.reminderMinutes != nil { Image(systemName: "bell").font(.caption).foregroundStyle(p.muted).accessibilityLabel("Has a reminder") }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    func timeText(_ e: CalendarEvent) -> String {
        if e.allDay {
            if let s = e.startDate, let end = e.endDate, s != end { return "All day · until " + Format.mediumDate(end) }
            return "All day"
        }
        guard let s = e.startUtc, let end = e.endUtc else { return "" }
        let fmt: (Date) -> String = { Format.time(LocalTime($0, in: model.zone), use24h: model.use24h) }
        let zoneNote = e.timeZone != model.zone.identifier ? " · " + e.timeZone : ""
        return fmt(s) + " – " + fmt(end) + zoneNote
    }

    // MARK: Agenda (next 60 days)

    var agenda: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Space.m) {
                let days = (0..<60).map { model.today.adding(days: $0) }
                let busy = days.filter { d in
                    (filter != .tasks && !model.workspace.events(on: d).isEmpty) || (filter != .events && model.tasks.contains { !$0.completed && $0.dueDate == d })
                }
                if busy.isEmpty { EmptyState(symbol: "calendar", title: "Nothing in the next 60 days", message: "Add an event with the + button.").padding(.top, 40) }
                ForEach(busy, id: \.self) { d in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(Format.relativeDay(d, today: model.today)).font(.subheadline.weight(.semibold)).foregroundStyle(p.muted)
                        items(on: d)
                    }
                    .padding(Space.m)
                    .background(RoundedRectangle(cornerRadius: Radius.card).fill(p.panel))
                }
            }
            .padding(.horizontal, compact ? Space.screen - 4 : Space.l)
            .padding(.bottom, 40)
        }
    }

    func newEvent(on d: CalendarDate) -> CalendarEvent {
        let hour = d == model.today ? min(22, LocalTime(model.now, in: model.zone).hour + 1) : 9
        let start = d.at(LocalTime(hour: hour, minute: 0)).instant(in: model.zone)
        var e = CalendarEvent.timed(title: "", start: start, end: start.addingTimeInterval(3600), zone: model.zone, now: model.now)
        e.json["__new"] = true
        return e
    }
}

/// Create, edit and delete an event (CAL-EDIT-01…04), its tags and meeting notes (CAL-MEET-01).
public struct EventEditor: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    @Environment(\.dismiss) var dismiss
    @State var event: CalendarEvent
    @State private var error: String?
    @State private var showTags = false
    let isNew: Bool

    public init(event: CalendarEvent) {
        var e = event
        isNew = e.json.removeValue(forKey: "__new") != nil
        _event = State(initialValue: e)
    }

    var zone: TimeZone { model.zone }

    public var body: some View {
        NavigationStack {
            Form {
                TextField("Title", text: Binding(get: { event.title }, set: { event.title = String($0.prefix(500)) }))
                    .accessibilityLabel("Event title")
                Toggle("All day", isOn: Binding(get: { event.allDay }, set: { allDay in
                    if allDay {
                        let s = CalendarDate(event.startUtc ?? model.now, in: zone), e = CalendarDate(event.endUtc ?? model.now, in: zone)
                        event.setAllDay(start: s, end: max(s, e))
                    } else {
                        let s = (event.startDate ?? model.today).at(LocalTime(hour: 9, minute: 0)).instant(in: zone)
                        event.setTimed(start: s, end: s.addingTimeInterval(3600), zone: zone)
                    }
                }))
                if event.allDay {
                    DatePicker("Starts", selection: Binding(get: { (event.startDate ?? model.today).startOfDay(in: zone) }, set: { d in
                        let s = CalendarDate(d, in: zone)
                        let length = (event.startDate ?? s).days(until: event.endDate ?? s)
                        event.setAllDay(start: s, end: s.adding(days: max(0, length)))
                    }), displayedComponents: .date)
                    DatePicker("Ends", selection: Binding(get: { (event.endDate ?? model.today).startOfDay(in: zone) }, set: { d in
                        event.setAllDay(start: event.startDate ?? model.today, end: CalendarDate(d, in: zone))
                    }), displayedComponents: .date)
                } else {
                    DatePicker("Starts", selection: Binding(get: { event.startUtc ?? model.now }, set: { event = EventRules.movingStart(of: event, to: $0) }))
                    DatePicker("Ends", selection: Binding(get: { event.endUtc ?? model.now }, set: { event.setTimed(start: event.startUtc ?? $0, end: $0, zone: TimeZone(identifier: event.timeZone) ?? zone) }))
                    if event.timeZone != zone.identifier { LabeledContent("Time zone", value: event.timeZone) }
                }
                Picker("Reminder", selection: Binding(get: { event.reminderMinutes ?? -1 }, set: { event.reminderMinutes = $0 < 0 ? nil : $0 })) {
                    Text("None").tag(-1)
                    if event.allDay {
                        Text("At 09:00 on the day").tag(0)
                        Text("1 day before (09:00)").tag(1440)
                    } else {
                        Text("At start").tag(0)
                        ForEach([5, 15, 30, 60, 120, 1440], id: \.self) { m in Text(m < 60 ? "\(m) minutes before" : m < 1440 ? "\(m / 60) hours before" : "1 day before").tag(m) }
                    }
                }
                Section("Description") {
                    TextField("Description", text: Binding(get: { event.description }, set: { event.description = String($0.prefix(20000)) }), axis: .vertical).lineLimit(3...10)
                }
                if !isNew {
                    Section {
                        HStack {
                            ForEach(model.tags(on: "event", event.id)) { TagChip($0) }
                            Spacer()
                            Button("Tags") { showTags = true }
                        }
                        if model.notesOn { Button { if let n = model.workspace.meetingNote(for: event.id) { dismiss(); model.route = .note(n.id) } } label: { Label("Meeting notes", systemImage: "note.text") } }
                        Button(role: .destructive) { model.delete(event); dismiss() } label: { Label("Delete event", systemImage: "trash") }
                    }
                }
                if let error { Text(error).foregroundStyle(p.danger) }
            }
            .formStyle(.grouped)
            .navigationTitle(isNew ? "New event" : "Event")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        do {
                            if event.reminderMinutes != nil { Task { _ = await model.notifier.requestPermission() } }
                            try model.workspace.save(event); dismiss()
                        } catch { self.error = error.localizedDescription }
                    }
                }
            }
            .sheet(isPresented: $showTags) { TagPicker(objectType: "event", ref: event.id) }
        }
        .macSheetFrame(minWidth: 420, minHeight: 520)
    }
}
