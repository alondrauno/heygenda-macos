import HeyGendaKit
import SwiftUI

/// What a task list shows: a smart view or one list.
public enum TaskSource: Hashable, Sendable {
    case view(SmartView)
    case list(String)
    /// A shared list (AL1-SPEC-0010 §3): its own screen, served from the cloud with an offline copy.
    case shared(String)

    public var key: String {
        switch self {
        case .view(let v): return v.rawValue
        case .list(let id): return "list:" + id
        case .shared(let id): return "shared:" + id
        }
    }
}

public extension AppModel {
    func title(of source: TaskSource) -> String {
        switch source {
        case .view(let v): return v.title
        case .list(let id): return list(id)?.name ?? "List"
        case .shared(let id): return shared.list(id)?.name ?? "Shared list"
        }
    }

    func sort(for source: TaskSource) -> TaskSort { sortByView[source.key] ?? (source == .view(.planned) ? .dueDate : .manual) }

    func tasks(for source: TaskSource, tagFilter: String? = nil) -> [TodoTask] {
        var result: [TodoTask]
        switch source {
        case .view(let v):
            result = TaskRules.select(v, tasks, now: now, sort: sort(for: source), status: statusFilter, zone: zone)
        case .list(let id):
            result = TaskRules.sort(tasks.filter { $0.listId == id && TaskRules.statusMatches($0, statusFilter) }, by: sort(for: source))
        case .shared:
            return [] // shared tasks are not local tasks (SharedListScreen)
        }
        if let tagFilter {
            let ids = Set(tagLinks.filter { $0.tagId == tagFilter && $0.objectType == "task" }.map(\.objectRef))
            result = result.filter { ids.contains($0.id) }
        }
        return result
    }

    /// Quick add in context. The typed line is read for a date, time, repeat and "!" (BL-030: "Call Sam tomorrow 3pm",
    /// "Pay rent every month on the 1st"); what it names wins over the view's default date.
    func addTask(_ typed: String, in source: TaskSource) -> TodoTask? {
        let parsed = NaturalDateParser.parse(typed, now: now, zone: zone)
        let title = parsed.title
        var created: TodoTask?
        attempt {
            switch source {
            case .view(.myDay): created = try workspace.addTask(title: title, myDay: true)
            case .view(.important): created = try workspace.addTask(title: title, important: true)
            case .view(.planned), .view(.upcoming): created = try workspace.addTask(title: title, due: parsed.dueDate ?? today)
            case .view: created = try workspace.addTask(title: title)
            case .list(let id): created = try workspace.addTask(title: title, listId: id)
            case .shared: created = nil // added in the shared list's own screen
            }
        }
        if created != nil { track(.taskCreated(AppModel.telemetryView(source))) }
        guard var task = created, parsed.hasSchedule || parsed.important else { return created }
        if let due = parsed.dueDate { task.dueDate = due }
        if let time = parsed.dueTime { task.dueTime = time }
        if let rule = parsed.recurrence { task.recurrence = rule }
        if parsed.important { task.important = true }
        workspace.save(task)
        return workspace.task(task.id) ?? task
    }
}

/// A list of tasks with a header, sort and filter, tag filter chips, quick add and an empty state.
public struct TaskListView: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    let source: TaskSource
    @Binding var selection: String?
    @State private var tagFilter: String?
    let compact: Bool

    public init(source: TaskSource, selection: Binding<String?>, compact: Bool) {
        self.source = source; _selection = selection; self.compact = compact
    }

    public var body: some View {
        if case .shared(let id) = source {
            SharedListScreen(listId: id, compact: compact)
        } else {
            localBody
        }
    }

    @ViewBuilder var localBody: some View {
        let items = model.tasks(for: source, tagFilter: tagFilter)
        VStack(spacing: 0) {
            header(count: items.filter { !$0.completed }.count)
            if !model.tags.isEmpty { tagChips }
            ScrollView {
                LazyVStack(spacing: Space.cardGap) {
                    if items.isEmpty {
                        empty.padding(.top, 60)
                    }
                    ForEach(items) { t in
                        TaskRow(task: t, showList: !isList, selected: selection == t.id)
                            .onTapGesture { selection = t.id }
                            .contextMenu { TaskMenu(task: t) }
                            .accessibilityAction(named: "Open") { selection = t.id }
                            #if os(macOS)
                            .draggable(t.id)
                            #endif
                    }
                }
                .padding(.horizontal, compact ? Space.screen - 4 : Space.l)
                .padding(.bottom, 90)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .safeAreaInset(edge: .bottom) {
            if source != .view(.completed) {
                Composer(placeholder: composerHint) { title in
                    if let t = model.addTask(title, in: source), !compact { selection = t.id }
                }
                .padding(.horizontal, compact ? Space.screen - 4 : Space.l)
                .padding(.bottom, Space.s)
            }
        }
    }

    var isList: Bool { if case .list = source { return true }; return false }

    var composerHint: String {
        switch source {
        case .view(.myDay): return "Add a task to My Day"
        case .view(.important): return "Add an important task"
        case .view(.planned): return "Add a task due today"
        default: return "Add a task"
        }
    }

    func header(count: Int) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.title(of: source)).appFont(compact ? 28 : 22, .bold).foregroundStyle(p.text)
                    .accessibilityAddTraits(.isHeader)
                if source == .view(.myDay) { Text(Format.longDay(model.today)).font(.subheadline).foregroundStyle(p.muted) }
            }
            Spacer()
            Text(count == 1 ? "1 open" : "\(count) open").font(.subheadline).foregroundStyle(p.muted)
            Menu {
                Picker("Sort", selection: Binding(get: { model.sort(for: source) }, set: { model.sortByView[source.key] = $0 })) {
                    ForEach(TaskSort.allCases) { Text($0.rawValue).tag($0) }
                }
                if source == .view(.all) || isList {
                    Picker("Show", selection: Binding(get: { model.statusFilter }, set: { model.statusFilter = $0 })) {
                        ForEach(StatusFilter.allCases) { Text($0.rawValue + " tasks").tag($0) }
                    }
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down").foregroundStyle(p.text).frame(width: 36, height: 36)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("Sort and filter")
        }
        .padding(.horizontal, compact ? Space.screen : Space.l)
        .padding(.top, compact ? Space.s : Space.l)
        .padding(.bottom, Space.m)
    }

    var tagChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(model.tags) { tag in
                    let on = tagFilter == tag.id
                    Button { tagFilter = on ? nil : tag.id } label: {
                        Text("#" + tag.name).font(.caption)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(Capsule().fill(on ? p.selected : p.raised))
                            .foregroundStyle(on ? p.accent : p.text)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                    .accessibilityLabel("Filter by tag \(tag.name)")
                }
            }
            .padding(.horizontal, compact ? Space.screen : Space.l)
        }
        .padding(.bottom, Space.s)
    }

    @ViewBuilder var empty: some View {
        switch source {
        case .view(.myDay): EmptyState(symbol: "sun.max", title: "Focus on your day", message: "Add tasks to My Day. It starts empty every morning.")
        case .view(.important): EmptyState(symbol: "star", title: "Nothing important", message: "Star a task to see it here.")
        case .view(.planned): EmptyState(symbol: "calendar", title: "Nothing planned", message: "Tasks with a due date show up here.")
        case .view(.overdue): EmptyState(symbol: "checkmark.circle", title: "Nothing overdue", message: "You're on track.")
        case .view(.completed): EmptyState(symbol: "checkmark", title: "No completed tasks yet", message: "Completed tasks are kept here.")
        default: EmptyState(symbol: "checklist", title: "No tasks", message: "Add a task below.")
        }
    }
}

/// Context menu actions of a task (also used on macOS right-click).
public struct TaskMenu: View {
    @Environment(AppModel.self) var model
    let task: TodoTask
    public init(task: TodoTask) { self.task = task }
    public var body: some View {
        Button(task.completed ? "Mark as not completed" : "Complete") { model.complete(task) }
        Button(task.important ? "Remove importance" : "Mark as important") { model.workspace.toggleImportant(task.id) }
        Button(task.myDayDate == model.today ? "Remove from My Day" : "Add to My Day") { model.workspace.toggleMyDay(task.id) }
        Menu("Due") {
            Button("Today") { var t = task; t.dueDate = model.today; model.workspace.save(t) }
            Button("Tomorrow") { var t = task; t.dueDate = model.today.adding(days: 1); model.workspace.save(t) }
            Button("Next week") { var t = task; t.dueDate = model.today.adding(days: 7); model.workspace.save(t) }
            if task.dueDate != nil { Button("Remove due date") { var t = task; t.dueDate = nil; t.dueTime = nil; model.workspace.save(t) } }
        }
        Menu("Move to") {
            ForEach(model.lists.filter { $0.id != task.listId }) { l in
                Button(l.name) { var t = task; t.listId = l.id; model.workspace.save(t) }
            }
        }
        Divider()
        Button("Delete task", role: .destructive) { model.delete(task) }
    }
}

/// Everything about one task: steps, My Day, dates, repeat, reminders, list, notes, files, tags.
public struct TaskDetailView: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    @Environment(\.dismiss) var dismiss
    let taskId: String
    @State private var draftTitle = ""
    @State private var draftNotes = ""
    @State private var newStep = ""
    @State private var showFiles = false
    @State private var showTags = false
    @State private var confirmDelete = false

    public init(taskId: String) { self.taskId = taskId }

    public var body: some View {
        if let task = model.task(taskId) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.m) {
                    titleCard(task)
                    stepsCard(task)
                    Card(padding: 0) {
                        VStack(spacing: 0) {
                            toggleRow("sun.max", "Add to My Day", "Added to My Day", on: task.myDayDate == model.today) { model.workspace.toggleMyDay(task.id) }
                            Divider().overlay(p.line)
                            dueRow(task)
                            Divider().overlay(p.line)
                            startRow(task)
                            Divider().overlay(p.line)
                            repeatRow(task)
                        }
                    }
                    remindersCard(task)
                    Card(padding: 0) { listRow(task) }
                    tagsCard(task)
                    attachmentsCard(task)
                    notesCard(task)
                    footer(task)
                }
                .padding(Space.l)
            }
            .background(p.chrome)
            .environment(\.timeZone, model.zone) // dates and times in the app's zone (the same as the lists)
            .onAppear { draftTitle = task.title; draftNotes = task.notes }
            .onChange(of: taskId) { draftTitle = model.task(taskId)?.title ?? ""; draftNotes = model.task(taskId)?.notes ?? "" }
            .sheet(isPresented: $showTags) { TagPicker(objectType: "task", ref: task.id) }
            .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                guard case .success(let urls) = result, model.canAddFiles else { return }
                var files: [(data: Data, name: String)] = []
                for url in urls {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    model.attempt { files.append((try Data(contentsOf: url), url.lastPathComponent)) }
                }
                model.attachFiles(files, to: task.id)
            }
            .confirmationDialog("Delete “\(task.title)”?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete task", role: .destructive) { model.delete(task); dismiss() }
            }
        } else {
            EmptyState(symbol: "checklist", title: "No task selected", message: "Choose a task to see its details.")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    func titleCard(_ task: TodoTask) -> some View {
        Card {
            HStack(alignment: .top, spacing: 0) {
                CheckCircle(checked: task.completed) { model.complete(task) }.offset(x: -10, y: -10)
                TextField("Title", text: $draftTitle, axis: .vertical)
                    .textFieldStyle(.plain).appFont(20, .semibold).foregroundStyle(p.text)
                    .onSubmit { commitTitle(task) }
                    .onChange(of: draftTitle) { _, v in if v.contains("\n") { draftTitle = v.replacingOccurrences(of: "\n", with: ""); commitTitle(task) } }
                    .accessibilityLabel("Task title")
                StarButton(on: task.important) { model.workspace.toggleImportant(task.id) }.offset(x: 10, y: -10)
            }
        }
        .onDisappear { commitTitle(task) }
    }

    func commitTitle(_ task: TodoTask) {
        guard let t = model.task(task.id), let clean = TaskRules.cleanTitle(draftTitle), clean != t.title else { return }
        var e = t; e.title = clean; model.workspace.save(e)
    }

    func stepsCard(_ task: TodoTask) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(task.subtasks.enumerated()), id: \.element.id) { i, step in
                    HStack {
                        Button {
                            var t = task; var s = t.subtasks
                            s[i].completed.toggle(); s[i].completedUtc = s[i].completed ? model.now : nil
                            t.subtasks = s; model.workspace.save(t)
                        } label: { Image(systemName: step.completed ? "checkmark.circle.fill" : "circle").foregroundStyle(step.completed ? p.task : p.muted) }
                            .buttonStyle(.plain).accessibilityLabel(step.completed ? "Uncheck step \(step.title)" : "Check step \(step.title)")
                        Text(step.title).strikethrough(step.completed).foregroundStyle(step.completed ? p.muted : p.text)
                        Spacer()
                        Menu {
                            if i > 0 { Button("Move up") { move(task, i, -1) } }
                            if i < task.subtasks.count - 1 { Button("Move down") { move(task, i, 1) } }
                            Button("Remove step", role: .destructive) { var t = task; t.subtasks.remove(at: i); model.workspace.save(t) }
                        } label: { Image(systemName: "ellipsis").foregroundStyle(p.muted).frame(width: 30, height: 30) }
                            .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Step actions")
                    }
                }
                HStack {
                    Image(systemName: "plus").foregroundStyle(p.accent)
                    TextField("Add step", text: $newStep).textFieldStyle(.plain).onSubmit {
                        let s = newStep.trimmingCharacters(in: .whitespaces)
                        guard !s.isEmpty, var t = model.task(task.id) else { return }
                        t.subtasks.append(Subtask(title: String(s.prefix(2000)))); model.workspace.save(t); newStep = ""
                    }
                    .accessibilityLabel("New step")
                }
            }
        }
    }

    func move(_ task: TodoTask, _ i: Int, _ d: Int) {
        var t = task; var s = t.subtasks; s.swapAt(i, i + d); t.subtasks = s; model.workspace.save(t)
    }

    func toggleRow(_ symbol: String, _ off: String, _ on: String, on isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Image(systemName: symbol).frame(width: 24).foregroundStyle(isOn ? p.accent : p.muted)
                Text(isOn ? on : off).foregroundStyle(isOn ? p.accent : p.text)
                Spacer()
            }
            .padding(.horizontal, Space.l).frame(minHeight: 48).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    func dateBinding(_ task: TodoTask, _ kp: WritableKeyPath<TodoTask, CalendarDate?>) -> Binding<Date> {
        Binding(get: { (model.task(task.id)?[keyPath: kp] ?? model.today).startOfDay(in: model.zone) },
                set: { var t = model.task(task.id) ?? task; t[keyPath: kp] = CalendarDate($0, in: model.zone); model.workspace.save(t) })
    }

    func dueRow(_ task: TodoTask) -> some View {
        HStack {
            Image(systemName: "calendar").frame(width: 24).foregroundStyle(task.dueDate != nil ? p.accent : p.muted)
            if task.dueDate != nil {
                DatePicker("Due", selection: dateBinding(task, \.dueDate), displayedComponents: .date).foregroundStyle(p.text)
                if let time = task.dueTime {
                    DatePicker("Time", selection: Binding(
                        get: { (task.dueDate ?? model.today).at(time).instant(in: model.zone) },
                        set: { var t = model.task(task.id) ?? task; t.dueTime = LocalTime($0, in: model.zone); model.workspace.save(t) }),
                               displayedComponents: .hourAndMinute).labelsHidden()
                } else {
                    Button("Add time") { var t = task; t.dueTime = LocalTime(hour: 9, minute: 0); model.workspace.save(t) }.buttonStyle(.plain).foregroundStyle(p.accent)
                }
                Button { var t = task; t.dueDate = nil; t.dueTime = nil; t.recurrence = nil; model.workspace.save(t) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(p.muted).accessibilityLabel("Remove due date")
            } else {
                Menu {
                    Button("Today") { set(task, due: model.today) }
                    Button("Tomorrow") { set(task, due: model.today.adding(days: 1)) }
                    Button("Next week") { set(task, due: model.today.adding(days: 7)) }
                } label: { Text("Add due date").foregroundStyle(p.text) }
                    .menuStyle(.borderlessButton).fixedSize()
                Spacer()
            }
        }
        .padding(.horizontal, Space.l).frame(minHeight: 48)
    }

    func set(_ task: TodoTask, due: CalendarDate) { var t = task; t.dueDate = due; model.workspace.save(t) }

    func startRow(_ task: TodoTask) -> some View {
        HStack {
            Image(systemName: "play.circle").frame(width: 24).foregroundStyle(task.startDate != nil ? p.accent : p.muted)
            if task.startDate != nil {
                DatePicker("Starts", selection: dateBinding(task, \.startDate), displayedComponents: .date)
                Button { var t = task; t.startDate = nil; model.workspace.save(t) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(p.muted).accessibilityLabel("Remove start date")
            } else {
                Button("Add start date") { var t = task; t.startDate = model.today; model.workspace.save(t) }.buttonStyle(.plain).foregroundStyle(p.text)
                Spacer()
            }
        }
        .padding(.horizontal, Space.l).frame(minHeight: 48)
    }

    func repeatRow(_ task: TodoTask) -> some View {
        HStack {
            Image(systemName: "repeat").frame(width: 24).foregroundStyle(task.recurrence != nil ? p.accent : p.muted)
            Menu {
                ForEach(["Daily", "Weekdays", "Weekly", "Monthly", "Yearly"], id: \.self) { name in
                    Button(name) {
                        var t = task
                        let base = t.dueDate ?? model.today
                        t.dueDate = base
                        t.recurrence = Recurrence.preset(name, from: base)
                        model.workspace.save(t)
                    }
                }
                Menu("Every…") {
                    ForEach([2, 3, 4], id: \.self) { n in
                        Button("Every \(n) days") { setRule(task, RecurrenceRule(frequency: .daily, interval: n)) }
                        Button("Every \(n) weeks") { setRule(task, RecurrenceRule(frequency: .weekly, interval: n)) }
                        Button("Every \(n) months") { setRule(task, RecurrenceRule(frequency: .monthly, interval: n)) }
                    }
                }
                if task.recurrence != nil { Button("Don't repeat", role: .destructive) { var t = task; t.recurrence = nil; model.workspace.save(t) } }
            } label: {
                Text(task.recurrence.map(Recurrence.describe) ?? "Repeat").foregroundStyle(task.recurrence != nil ? p.accent : p.text)
            }
            .menuStyle(.borderlessButton).fixedSize()
            Spacer()
            if task.recurrence != nil {
                DatePicker("Until", selection: Binding(
                    get: { (task.recurrence?.until ?? model.today.adding(months: 12)).startOfDay(in: model.zone) },
                    set: { var t = model.task(task.id) ?? task; var r = t.recurrence; r?.until = CalendarDate($0, in: model.zone); t.recurrence = r; model.workspace.save(t) }),
                           displayedComponents: .date)
                    .labelsHidden()
                    .accessibilityLabel("Repeat until")
            }
        }
        .padding(.horizontal, Space.l).frame(minHeight: 48)
    }

    func setRule(_ task: TodoTask, _ rule: RecurrenceRule) {
        var t = task
        var r = rule
        let base = t.dueDate ?? model.today
        r.anchor = base
        t.dueDate = base
        t.recurrence = r
        model.workspace.save(t)
    }

    func remindersCard(_ task: TodoTask) -> some View {
        Card(padding: 0) {
            VStack(spacing: 0) {
                ForEach(task.reminders) { r in
                    HStack {
                        Image(systemName: "bell").frame(width: 24).foregroundStyle(p.accent)
                        DatePicker("Remind me", selection: Binding(
                            get: { (r.at ?? LocalDateTime(model.now)).instant(in: model.zone) },
                            set: { d in
                                var t = model.task(task.id) ?? task
                                t.reminders = t.reminders.map { x in
                                    guard x.id == r.id else { return x }
                                    var y = TaskReminder(json: x.json.filter { !TaskReminder.deviceLocalKeys.contains($0.key) }); y.at = LocalDateTime(d, in: model.zone); return y
                                }
                                model.workspace.save(t)
                            }))
                        Button { var t = task; t.reminders.removeAll { $0.id == r.id }; model.workspace.save(t) } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(p.muted).accessibilityLabel("Remove reminder")
                    }
                    .padding(.horizontal, Space.l).frame(minHeight: 48)
                    Divider().overlay(p.line)
                }
                Button {
                    Task {
                        let granted = await model.notifier.requestPermission()
                        if !granted, await model.notifier.authorizationDenied() {
                            model.show("Notifications are off for Hey Genda. Turn them on in System Settings to get reminders.")
                        }
                    }
                    var t = task
                    let base = (task.dueDate ?? model.today).at(task.dueTime ?? LocalTime(hour: 9, minute: 0))
                    let at = base > LocalDateTime(model.now, in: model.zone) ? base : LocalDateTime(model.now, in: model.zone).adding(minutes: 60)
                    t.reminders.append(TaskReminder(at: at))
                    model.workspace.save(t)
                } label: {
                    HStack {
                        Image(systemName: "bell.badge").frame(width: 24).foregroundStyle(p.muted)
                        Text("Add reminder").foregroundStyle(p.text)
                        Spacer()
                    }
                    .padding(.horizontal, Space.l).frame(minHeight: 48).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    func listRow(_ task: TodoTask) -> some View {
        HStack {
            Image(systemName: "list.bullet").frame(width: 24).foregroundStyle(p.muted)
            Picker("List", selection: Binding(get: { task.listId }, set: { var t = model.task(task.id) ?? task; t.listId = $0; model.workspace.save(t) })) {
                ForEach(model.lists) { Text($0.name).tag($0.id) }
            }
        }
        .padding(.horizontal, Space.l).frame(minHeight: 48)
    }

    func tagsCard(_ task: TodoTask) -> some View {
        Card {
            VStack(alignment: .leading, spacing: Space.s) {
                HStack {
                    Image(systemName: "tag").foregroundStyle(p.muted)
                    Text("Tags").foregroundStyle(p.text)
                    Spacer()
                    Button("Edit") { showTags = true }.buttonStyle(.plain).foregroundStyle(p.accent)
                }
                let tags = model.tags(on: "task", task.id)
                if !tags.isEmpty {
                    FlowLayout(spacing: 6) {
                        ForEach(tags) { t in TagChip(t) { model.workspace.unassign(tagId: t.id, objectType: "task", ref: task.id) } }
                    }
                }
            }
        }
    }

    func attachmentsCard(_ task: TodoTask) -> some View {
        Card {
            VStack(alignment: .leading, spacing: Space.s) {
                HStack {
                    Image(systemName: "paperclip").foregroundStyle(p.muted)
                    Text("Files").foregroundStyle(p.text)
                    Spacer()
                    // A plan without attachments (T18): no way to add a file; files already here stay openable.
                    if model.canAddFiles {
                        let full = model.fileLimits.maxPerTask.map { task.attachments.count >= $0 } ?? false
                        Button("Add file") { showFiles = true }.buttonStyle(.plain).foregroundStyle(full ? p.muted : p.accent)
                            .disabled(full)
                            .help(full ? "A task can have at most \(model.fileLimits.maxPerTask ?? 0) files." : "Add file")
                            .accessibilityIdentifier("task-add-file")
                    }
                }
                if !model.canAddFiles {
                    Text(AttachmentAccess.planNote).font(.caption).foregroundStyle(p.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("attachments-plan-note")
                }
                ForEach(task.attachments) { a in AttachmentRow(task: task, attachment: a) }
            }
        }
    }

    func notesCard(_ task: TodoTask) -> some View {
        Card {
            TextField("Add a note", text: $draftNotes, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(3...12).foregroundStyle(p.text)
                .onChange(of: draftNotes) { _, v in
                    guard var t = model.task(task.id), t.notes != v, v.count <= 100_000 else { return }
                    t.notes = v; model.workspace.save(t)
                }
                .accessibilityLabel("Task note")
        }
    }

    func footer(_ task: TodoTask) -> some View {
        HStack {
            if let c = task.createdUtc {
                Text("Created \(c.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundStyle(p.muted)
            }
            if model.notesOn, let source = task.sourceNoteId, model.note(source) != nil {
                Button("Open note") { model.route = .note(source) }.font(.caption).buttonStyle(.plain).foregroundStyle(p.accent)
            }
            Spacer()
            Button(role: .destructive) { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }
                .buttonStyle(.plain).foregroundStyle(p.danger)
        }
        .padding(.top, Space.s)
    }
}

/// A file attached to a task: open (never apps or scripts), share, remove; downloads on demand with Cloud Sync.
struct AttachmentRow: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    @Environment(\.openURL) var openURL
    let task: TodoTask
    let attachment: TaskAttachment
    @State private var busy = false

    var body: some View {
        let local = attachment.sha256.flatMap { model.workspace.blobURL(.taskFile, $0) }.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        HStack {
            Image(systemName: icon).foregroundStyle(p.accent)
            VStack(alignment: .leading) {
                Text(attachment.fileName).lineLimit(1).foregroundStyle(p.text)
                Text(attachment.size.map(Format.bytes) ?? "").font(.caption).foregroundStyle(p.muted)
            }
            Spacer()
            if busy { ProgressView().controlSize(.small) }
            if let local {
                if !FileSniffer.isRisky(attachment.fileName) {
                    Button("Open") { open(local) }.buttonStyle(.plain).foregroundStyle(p.accent)
                }
                ShareLink(item: local) { Image(systemName: "square.and.arrow.up") }.buttonStyle(.plain).foregroundStyle(p.accent)
                    .accessibilityLabel("Share \(attachment.fileName)")
            } else if attachment.sha256 != nil, model.fileLimits.access == .unavailable {
                // The plan has no attachments: the cloud copy can't be downloaded here (T18).
                Text("Not on this device").font(.caption).foregroundStyle(p.muted)
            } else if attachment.sha256 != nil {
                Button("Download") {
                    busy = true
                    Task { let ok = await model.sync.downloadTaskFile(sha: attachment.sha256!); busy = false; if !ok { model.show("The file isn't in the cloud yet. Try again after the other device synced.") } }
                }.buttonStyle(.plain).foregroundStyle(p.accent)
            } else {
                Text("On another device").font(.caption).foregroundStyle(p.muted)
            }
            Button { model.workspace.removeAttachment(attachment.id, from: task.id) } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).foregroundStyle(p.muted).accessibilityLabel("Remove \(attachment.fileName)")
        }
        .frame(minHeight: 44)
    }

    var icon: String {
        let t = attachment.mediaType ?? ""
        if t.hasPrefix("image/") { return "photo" }
        if t == "application/pdf" { return "doc.richtext" }
        return "doc"
    }

    func open(_ url: URL) {
        // A private copy with the original name, so the viewer shows it properly; removed at the next launch.
        guard let named = try? OpenedCopies.copy(url, named: FileSniffer.safeFileName(attachment.fileName)) else { return }
        openURL(named)
    }
}

/// Wrapping layout for chips.
public struct FlowLayout: Layout {
    var spacing: CGFloat
    public init(spacing: CGFloat = 6) { self.spacing = spacing }
    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x + size.width > width, x > 0 { x = 0; y += row + spacing; row = 0 }
            x += size.width + spacing; row = max(row, size.height)
        }
        return CGSize(width: width, height: y + row)
    }
    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += row + spacing; row = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            x += size.width + spacing; row = max(row, size.height)
        }
    }
}
