import HeyGendaKit
import SwiftUI

// Shared lists screens (AL1-SPEC-0010 §3.7), shared by the Mac and iPhone apps: the list with its tasks, ticks and
// progress; a task with its instructions, editing (owners and editors), progress and comments; people and invitations
// (owner); joining from a link or a code; email preferences and per-list mute. Same flows and wording as the Android
// and Windows apps. Everything the server refuses is said in plain language (SharedListRules.message).

struct SharedTaskRef: Identifiable, Hashable { let id: String }

/// Sheet chrome: a titled navigation stack with Close; a sensible size on the Mac.
struct SharedSheetFrame<Content: View>: View {
    @Environment(\.dismiss) var dismiss
    @Environment(\.palette) var p
    let title: String
    let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }
    var body: some View {
        NavigationStack {
            content
                .navigationTitle(title)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 540, minHeight: 440, idealHeight: 620)
        #endif
    }
}

extension CalendarDate {
    /// Local midnight, for date pickers.
    func pickerDate(in zone: TimeZone) -> Date { startOfDay(in: zone) }
}

// MARK: - The list

/// One shared list: header with mode, role and progress, offline state, tasks and (owners and editors) quick add.
public struct SharedListScreen: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    let listId: String
    let compact: Bool
    @State private var openTask: SharedTaskRef?
    @State private var showPeople = false
    @State private var leaving: SharedList?
    @State private var deleting = false

    public init(listId: String, compact: Bool) { self.listId = listId; self.compact = compact }

    public var body: some View {
        let copy = model.shared.copies[listId]
        VStack(spacing: 0) {
            if let list = model.shared.list(listId) {
                header(list, copy)
                notices
                ScrollView {
                    LazyVStack(spacing: Space.cardGap) {
                        if let copy {
                            if copy.tasks.isEmpty {
                                EmptyState(symbol: "person.2", title: "No tasks yet",
                                           message: SharedListRules.canEdit(list.role) ? "Add the first one below." : "Tasks the owner adds show up here.")
                                    .padding(.top, 40)
                            }
                            ForEach(copy.tasks) { t in
                                SharedTaskRow(list: list, task: t, members: copy.detail.members, me: model.api.session?.userId)
                                    .onTapGesture { openTask = SharedTaskRef(id: t.id) }
                                    .accessibilityAction(named: "Open") { openTask = SharedTaskRef(id: t.id) }
                            }
                        } else if model.shared.offline {
                            EmptyState(symbol: "wifi.slash", title: "Not on this device yet",
                                       message: "This list opens offline once it was opened here with a connection.").padding(.top, 40)
                        } else {
                            ProgressView().padding(.top, 60)
                        }
                        Text("This list is kept on this device, so you can read it and tick tasks offline. If you lose access, the copy is removed the next time this device is online; a device that stays offline keeps its copy until then. Signing out removes it.")
                            .font(.caption).foregroundStyle(p.muted).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, Space.l)
                    }
                    .padding(.horizontal, compact ? Space.screen - 4 : Space.l)
                    .padding(.bottom, 90)
                }
                .safeAreaInset(edge: .bottom) {
                    if SharedListRules.canEdit(list.role) {
                        Composer(placeholder: "Add a shared task") { title in Task { await model.shared.addTask(list, title: title) } }
                            .accessibilityIdentifier("shared-composer")
                            .padding(.horizontal, compact ? Space.screen - 4 : Space.l)
                            .padding(.bottom, Space.s)
                    }
                }
                .sheet(item: $openTask) { ref in
                    SharedTaskSheet(listId: listId, taskId: ref.id)
                        .environment(model).environment(\.palette, p).preferredColorScheme(model.theme.colorScheme)
                }
                .sheet(isPresented: $showPeople) {
                    SharedPeopleSheet(listId: listId)
                        .environment(model).environment(\.palette, p).preferredColorScheme(model.theme.colorScheme)
                }
                .sharedLeaveDialog($leaving) { _ in }
                .confirmationDialog("Delete “\(list.name)” for everyone? This can't be undone.", isPresented: $deleting, titleVisibility: .visible) {
                    Button("Delete shared list", role: .destructive) { Task { _ = await model.shared.delete(list) } }
                    Button("Cancel", role: .cancel) {}
                } message: { Text("Everyone loses the list and its tasks, comments and progress. Open invitations stop working.") }
            } else if !model.api.signedIn {
                EmptyState(symbol: "person.2", title: "Sign in to open shared lists", message: "Shared lists are free with an account.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                EmptyState(symbol: "person.2", title: "This list is not available", message: "It may have been deleted, or you no longer have access.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: listId) { await model.shared.refresh(listId) }
    }

    func header(_ list: SharedList, _ copy: SharedListCopy?) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(list.name).appFont(compact ? 28 : 22, .bold).foregroundStyle(p.text)
                        .accessibilityAddTraits(.isHeader).accessibilityIdentifier("shared-list-title")
                    Text(subtitle(list, copy)).font(.subheadline).foregroundStyle(p.muted)
                }
                Spacer()
                IconButton("person.2", label: "People and invitations") { showPeople = true }
                    .accessibilityIdentifier("shared-people")
                Menu {
                    Button("People and invitations…") { showPeople = true }
                    Button(list.muted ? "Email me about this list" : "Mute emails for this list") { Task { await model.shared.setMuted(list.id, !list.muted) } }
                    Button("Refresh") { Task { await model.shared.refresh(list.id) } }
                    Divider()
                    if list.role == .owner {
                        Button("Delete shared list…", role: .destructive) { deleting = true }
                    } else {
                        Button("Leave list…", role: .destructive) { leaving = list }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").foregroundStyle(p.text).frame(width: 36, height: 36)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("List actions")
                .accessibilityIdentifier("shared-list-menu")
            }
            if let progress = copy?.progress {
                HStack(spacing: Space.s) {
                    ProgressView(value: progress.fraction).tint(p.progress).frame(maxWidth: 220)
                    Text(progress.summary).font(.caption).foregroundStyle(p.muted).monospacedDigit()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Progress: \(progress.summary)")
            }
            if let status = model.shared.statusLine {
                Label(status, systemImage: model.shared.offline ? "wifi.slash" : "arrow.triangle.2.circlepath")
                    .font(.caption).foregroundStyle(p.muted)
                    .accessibilityIdentifier("shared-sync-status")
            }
        }
        .padding(.horizontal, compact ? Space.screen : Space.l)
        .padding(.top, compact ? Space.s : Space.l)
        .padding(.bottom, Space.s)
    }

    func subtitle(_ list: SharedList, _ copy: SharedListCopy?) -> String {
        let others = max(0, (copy?.detail.members.count ?? list.memberCount) - 1)
        let people = others == 0 ? "shared with nobody yet" : "shared with \(others) \(others == 1 ? "person" : "people")"
        return "\(list.mode.label) · you are \(list.role.label.lowercased()) · \(people)" + (list.muted ? " · emails muted" : "")
    }

    @ViewBuilder var notices: some View {
        if !model.shared.notices.isEmpty {
            Card(padding: Space.m) {
                VStack(alignment: .leading, spacing: Space.xs) {
                    ForEach(model.shared.notices, id: \.self) { n in
                        Label(n, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(p.text)
                    }
                    Button("OK") { Task { await model.shared.dismissNotices() } }
                        .buttonStyle(.plain).foregroundStyle(p.accent).fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, compact ? Space.screen - 4 : Space.l)
            .padding(.bottom, Space.s)
            .accessibilityIdentifier("shared-notices")
        }
    }
}

/// A shared task card: tick (when allowed), title, due date and repeat, assignee, comments, waiting to sync.
struct SharedTaskRow: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    let list: SharedList
    let task: SharedTask
    let members: [SharedMember]
    let me: String?

    var body: some View {
        let state = SharedListRules.state(of: task, in: list.mode)
        let done = state == .completed
        Card(padding: Space.m) {
            HStack(alignment: .top, spacing: Space.s) {
                if SharedListRules.canTick(list, me: me, task: task) {
                    CheckCircle(checked: done) { Task { await model.shared.setState(list, task, done ? .notStarted : .completed) } }
                        .padding(.vertical, -Space.s)
                } else {
                    Image(systemName: done ? "checkmark.circle" : "circle.dotted").foregroundStyle(p.muted)
                        .frame(width: Space.touch, height: 22).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(task.title).foregroundStyle(done ? p.muted : p.text).strikethrough(done)
                    let meta = details(state)
                    if !meta.isEmpty { Text(meta).font(.caption).foregroundStyle(p.muted) }
                    if let reason = task.reopenReason, !done {
                        Label("Corrections requested: \(reason)", systemImage: "arrow.uturn.backward").font(.caption).foregroundStyle(p.star)
                    }
                }
                Spacer(minLength: 0)
                if task.important { Image(systemName: "star.fill").foregroundStyle(p.star).accessibilityLabel("Important") }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("shared-task-\(task.title)")
    }

    func details(_ state: SharedState) -> String {
        var parts: [String] = []
        if state == .inProgress { parts.append("In progress") }
        if let d = task.dueDate { parts.append("Due " + Format.relativeDay(d, today: model.today)) }
        if let r = task.recurrence { parts.append(Recurrence.describe(r)) }
        if list.mode == .assigned {
            parts.append(task.assigneeUserId.map { id in "Assigned to " + (members.first { $0.userId == id }?.label ?? "a former member") } ?? "Not assigned")
        }
        if list.mode == .individual, list.role != .participant, task.myState == nil, SharedListRules.seesAll(list) == false {
            parts.append("Not given to you")
        }
        if task.commentCount > 0 { parts.append(task.commentCount == 1 ? "1 comment" : "\(task.commentCount) comments") }
        if task.pending { parts.append("Waiting to sync") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - A task

/// A shared task: instructions, progress, editing (owners and editors), and its comment thread.
struct SharedTaskSheet: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    @Environment(\.dismiss) var dismiss
    let listId: String
    let taskId: String

    @State private var editing = false
    @State private var title = ""
    @State private var notes = ""
    @State private var hasDue = false
    @State private var due = Date()
    @State private var repeats: Frequency?
    @State private var important = false
    @State private var assignee = ""
    @State private var saving = false
    @State private var confirmDelete = false
    @State private var thread: String?
    @State private var comment = ""
    @State private var submission = false
    @State private var correctionReason = ""
    @State private var askingCorrections = false

    var body: some View {
        let copy = model.shared.copies[listId]
        let task = copy?.tasks.first { $0.id == taskId }
        SharedSheetFrame(task?.title ?? "Task") {
            if let copy, let task {
                Form {
                    if editing { editor(copy, task) } else { instructions(copy, task) }
                    progress(copy.list, task)
                    comments(copy, task)
                }
                .formStyle(.grouped)
                .toolbar {
                    if SharedListRules.canEdit(copy.list.role), !task.pending {
                        ToolbarItem(placement: .confirmationAction) {
                            if editing {
                                Button("Save") { Task { await save(copy.list, task) } }.disabled(saving || title.trimmingCharacters(in: .whitespaces).isEmpty)
                            } else {
                                Button("Edit") { startEditing(task) }.accessibilityIdentifier("shared-task-edit")
                            }
                        }
                    }
                }
                .confirmationDialog("Delete “\(task.title)” for everyone?", isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button("Delete task", role: .destructive) { Task { await model.shared.deleteTask(copy.list, task); dismiss() } }
                    Button("Cancel", role: .cancel) {}
                }
                .task(id: thread) {
                    if SharedListRules.hasThread(copy.list, task: task, thread: thread), !task.pending {
                        await model.shared.refreshThread(listId, taskId: taskId, thread: thread)
                    }
                }
                .onAppear {
                    if copy.list.mode == .individual, SharedListRules.seesAll(copy.list), thread == nil {
                        thread = participants(copy).first?.userId
                    }
                }
            } else {
                EmptyState(symbol: "checklist", title: "This task is no longer available", message: "It may have been deleted or changed.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    func participants(_ copy: SharedListCopy) -> [SharedMember] { copy.detail.members.filter { $0.role == .participant && !$0.isMe } }

    @ViewBuilder func instructions(_ copy: SharedListCopy, _ task: SharedTask) -> some View {
        Section("Instructions") {
            Text(task.title).font(.headline).foregroundStyle(p.text).textSelection(.enabled)
            if !task.notes.isEmpty { Text(task.notes).foregroundStyle(p.text).textSelection(.enabled) }
            ForEach(Array(task.steps.enumerated()), id: \.offset) { _, step in
                Label(step, systemImage: "circle").foregroundStyle(p.text)
            }
            if let d = task.dueDate { LabeledContent("Due", value: Format.relativeDay(d, today: model.today)) }
            if let r = task.recurrence {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Recurrence.describe(r)).foregroundStyle(p.text)
                    Text("When this one is done or its date has passed, the next one appears as a separate task; this one keeps its history.")
                        .font(.caption).foregroundStyle(p.muted)
                }
            } else if task.seriesId != nil {
                Text("An earlier instance of a repeating task.").font(.caption).foregroundStyle(p.muted)
            }
            if copy.list.mode == .assigned {
                LabeledContent("Assigned to", value: task.assigneeUserId.map { id in copy.detail.members.first { $0.userId == id }?.label ?? "a former member" } ?? "Not assigned")
            }
            if task.pending { Text("Waiting to sync").font(.caption).foregroundStyle(p.muted) }
            Text("Attachments are not part of shared lists.").font(.caption).foregroundStyle(p.muted)
        }
        if SharedListRules.canEdit(copy.list.role), !task.pending {
            Section {
                if copy.list.mode == .individual {
                    Button("Publish to everyone, including people who joined later") { Task { await model.shared.publishToEveryone(copy.list, task) } }
                }
                Button("Delete task…", role: .destructive) { confirmDelete = true }
            }
        }
    }

    func startEditing(_ task: SharedTask) {
        title = task.title
        notes = task.notes
        hasDue = task.dueDate != nil
        due = (task.dueDate ?? model.today).pickerDate(in: model.zone)
        repeats = task.recurrence?.frequency
        important = task.important
        assignee = task.assigneeUserId ?? ""
        editing = true
    }

    @ViewBuilder func editor(_ copy: SharedListCopy, _ task: SharedTask) -> some View {
        Section("Instructions") {
            TextField("Title", text: $title).accessibilityIdentifier("shared-edit-title")
            TextField("Notes", text: $notes, axis: .vertical).lineLimit(3...10)
            Toggle("Important", isOn: $important)
        }
        Section("Date") {
            Toggle("Due date", isOn: $hasDue)
            if hasDue {
                DatePicker("Due", selection: $due, displayedComponents: .date)
                Picker("Repeat", selection: $repeats) {
                    Text("Doesn't repeat").tag(Frequency?.none)
                    ForEach(Frequency.allCases, id: \.self) { f in Text(f.rawValue).tag(Frequency?.some(f)) }
                }
            }
        }
        if copy.list.mode == .assigned {
            Section("Assigned to") {
                Picker("Assignee", selection: $assignee) {
                    Text("Not assigned").tag("")
                    ForEach(copy.detail.members.filter { $0.role != .viewer }) { m in Text(m.isMe ? "Me" : m.label).tag(m.userId) }
                }
            }
        }
        Section {
            Button("Cancel editing") { editing = false }
        } footer: {
            Text("If someone else changed this task meanwhile, nothing is overwritten: you'll see their version and can edit again.")
        }
    }

    func save(_ list: SharedList, _ task: SharedTask) async {
        var content = task.content
        content["title"] = .string(String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500)))
        content.put("notes", notes.isEmpty ? nil : notes)
        content.put("important", important ? true : nil)
        if hasDue {
            let d = CalendarDate(due, in: model.zone)
            content["dueDate"] = d.json
            if let repeats {
                var rule = task.recurrence ?? RecurrenceRule(frequency: repeats, anchor: d)
                if rule.frequency != repeats { rule = RecurrenceRule(frequency: repeats, anchor: d) }
                content["recurrence"] = .object(rule.json(previous: task.content.object("recurrence")))
            } else {
                content["recurrence"] = nil
            }
        } else {
            content["dueDate"] = nil
            content["recurrence"] = nil // a repeat needs a due date
        }
        let newAssignee: String? = list.mode == .assigned && assignee != (task.assigneeUserId ?? "") ? assignee : nil
        saving = true
        if await model.shared.updateTask(list, task, content: content, assignee: newAssignee) { editing = false }
        saving = false
    }

    @ViewBuilder func progress(_ list: SharedList, _ task: SharedTask) -> some View {
        if SharedListRules.canTick(list, me: model.api.session?.userId, task: task) {
            Section("Progress") {
                Picker("Progress", selection: Binding(get: { SharedListRules.state(of: task, in: list.mode) },
                                                      set: { s in Task { await model.shared.setState(list, task, s) } })) {
                    ForEach(SharedState.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("shared-task-state")
                if let reason = task.reopenReason { Text("Corrections requested: \(reason)").font(.callout).foregroundStyle(p.star) }
            }
        }
    }

    @ViewBuilder func comments(_ copy: SharedListCopy, _ task: SharedTask) -> some View {
        let list = copy.list
        Section {
            if list.mode == .individual, SharedListRules.seesAll(list) {
                let people = participants(copy)
                if people.isEmpty {
                    Text("Nobody has this task yet.").foregroundStyle(p.muted)
                } else {
                    Picker("Thread with", selection: $thread) {
                        ForEach(people) { m in Text(m.label).tag(String?.some(m.userId)) }
                    }
                }
            }
            if task.pending {
                Text("Comments open once the task has synced.").foregroundStyle(p.muted)
            } else if SharedListRules.hasThread(list, task: task, thread: thread) {
                let items = model.shared.thread(listId, taskId, thread) ?? []
                if items.isEmpty { Text("No comments yet.").foregroundStyle(p.muted) }
                ForEach(items) { c in commentRow(list, task, c) }
                if SharedListRules.canComment(list) {
                    TextField("Write a comment", text: $comment, axis: .vertical).lineLimit(1...6)
                        .accessibilityIdentifier("shared-comment-field")
                    if list.mode == .individual, list.role == .participant {
                        Toggle("This is my submission note", isOn: $submission)
                    }
                    Button("Send") {
                        let text = comment
                        comment = ""
                        Task { await model.shared.addComment(list, task, text: text, submission: submission, thread: thread); submission = false }
                    }
                    .disabled(comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || comment.count > 2000)
                    .accessibilityIdentifier("shared-comment-send")
                }
                if list.mode == .individual, SharedListRules.seesAll(list), let who = thread {
                    if askingCorrections {
                        TextField("What needs correcting?", text: $correctionReason, axis: .vertical).lineLimit(1...4)
                        HStack {
                            Button("Ask for corrections") {
                                let reason = correctionReason
                                askingCorrections = false; correctionReason = ""
                                Task { await model.shared.askForCorrections(list, task, userId: who, reason: reason) }
                            }
                            .disabled(correctionReason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            Button("Cancel", role: .cancel) { askingCorrections = false }
                        }
                    } else {
                        Button("Ask for corrections…") { askingCorrections = true }
                    }
                }
            } else if list.mode == .individual, list.role != .participant, !SharedListRules.seesAll(list) {
                Text("In this list, comments are between each participant and the owner.").foregroundStyle(p.muted)
            }
        } header: {
            Text("Comments")
        } footer: {
            if list.mode == .individual {
                Text("Only this participant, the owner and editors allowed to see progress can read this thread.")
            }
        }
    }

    func commentRow(_ list: SharedList, _ task: SharedTask, _ c: SharedComment) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            let when = c.pending ? "Waiting to sync" : (c.createdAt?.formatted(date: .abbreviated, time: .shortened) ?? "")
            Text([c.mine ? "You" : c.author, when, c.kind.label].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.caption).foregroundStyle(c.kind == .correction ? p.star : p.muted)
            Text(c.body.isEmpty ? "Deleted" : c.body).foregroundStyle(c.body.isEmpty ? p.muted : p.text).textSelection(.enabled)
        }
        .contextMenu {
            if !c.pending, !c.body.isEmpty, c.mine || list.role == .owner {
                Button("Delete comment", role: .destructive) { Task { await model.shared.deleteComment(list, task, c, thread: thread) } }
            }
        }
    }
}

// MARK: - People and invitations

/// Members with their roles, invitations (owner), progress by person (owner and permitted editors).
struct SharedPeopleSheet: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    let listId: String
    @State private var email = ""
    @State private var role: SharedRole = .participant
    @State private var sending = false
    @State private var removing: SharedMember?
    @State private var transferring: SharedMember?

    var body: some View {
        SharedSheetFrame("People") {
            if let copy = model.shared.copies[listId] {
                let list = copy.list
                Form {
                    Section("People") {
                        ForEach(copy.detail.members) { m in memberRow(list, m) }
                    }
                    if list.role == .owner {
                        Section {
                            TextField("Email address", text: $email)
                                .textContentType(.emailAddress)
                                #if os(iOS)
                                .keyboardType(.emailAddress)
                                .textInputAutocapitalization(.never)
                                #endif
                                .autocorrectionDisabled()
                                .accessibilityIdentifier("shared-invite-email")
                            Picker("Role", selection: $role) {
                                ForEach(SharedRole.invitable) { r in Text("\(r.label) (\(r.help))").tag(r) }
                            }
                            Button("Send invitation") {
                                Task { sending = true; if await model.shared.invite(list, email: email, role: role) { email = "" }; sending = false }
                            }
                            .disabled(sending || !email.contains("@"))
                            .accessibilityIdentifier("shared-invite-send")
                        } header: {
                            Text("Invite by email")
                        } footer: {
                            Text("Joining is free. People sign in with the invited address; nothing else of yours is shared. Invitations work for 7 days. Attachments are not part of shared lists.")
                        }
                        if !copy.invites.isEmpty {
                            Section("Waiting for an answer") {
                                ForEach(copy.invites) { i in
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(i.email).foregroundStyle(p.text)
                                            Text(i.role.label + (i.expiresAt.map { " · until " + $0.formatted(date: .abbreviated, time: .omitted) } ?? ""))
                                                .font(.caption).foregroundStyle(p.muted)
                                        }
                                        Spacer()
                                        Button("Revoke") { Task { await model.shared.revoke(list, i) } }.buttonStyle(.borderless)
                                    }
                                }
                            }
                        }
                    } else {
                        Section { Text("Only the owner invites and manages people.").foregroundStyle(p.muted) }
                    }
                    if let progress = copy.progress, !progress.people.isEmpty, SharedListRules.seesAll(list) || list.mode == .individual {
                        Section("Progress by person") {
                            ForEach(progress.people) { person in
                                LabeledContent(person.label, value: person.total == 0 ? "Nothing given yet" : "\(person.completed) of \(person.total)")
                            }
                        }
                    }
                }
                .formStyle(.grouped)
                .confirmationDialog("Remove \(removing?.label ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
                    Button("Remove from the list", role: .destructive) { if let m = removing { Task { await model.shared.remove(list, m) } } }
                    Button("Cancel", role: .cancel) {}
                } message: { Text("Their access ends at once. Their progress and comments stay in the list's history.") }
                .confirmationDialog("Make \(transferring?.label ?? "") the owner?", isPresented: Binding(get: { transferring != nil }, set: { if !$0 { transferring = nil } }), titleVisibility: .visible) {
                    Button("Make owner") { if let m = transferring { Task { await model.shared.makeOwner(list, m) } } }
                    Button("Cancel", role: .cancel) {}
                } message: { Text("They will manage the list and its people. You stay in the list as an editor.") }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder func memberRow(_ list: SharedList, _ m: SharedMember) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(m.isMe ? "You" : m.label).foregroundStyle(p.text)
                Text(m.role.label + (m.role == .editor && m.canViewProgress ? " · sees everyone's progress" : "")).font(.caption).foregroundStyle(p.muted)
            }
            Spacer()
            if list.role == .owner, !m.isMe, m.role != .owner {
                Menu {
                    Picker("Role", selection: Binding(get: { m.role }, set: { r in Task { await model.shared.setRole(list, m, r) } })) {
                        ForEach(SharedRole.invitable) { Text($0.label).tag($0) }
                    }
                    if m.role == .editor {
                        Button(m.canViewProgress ? "Hide everyone's progress" : "Let them see everyone's progress") {
                            Task { await model.shared.setCanViewProgress(list, m, !m.canViewProgress) }
                        }
                    }
                    Button("Make owner…") { transferring = m }
                    Divider()
                    Button("Remove from the list…", role: .destructive) { removing = m }
                } label: {
                    Image(systemName: "ellipsis.circle").foregroundStyle(p.accent)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("Manage \(m.label)")
            }
        }
    }
}

// MARK: - Create, join, invitations

/// A new, empty shared list with its mode (fixed once created). Sharing never uploads another list.
struct SharedCreateSheet: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    @Environment(\.dismiss) var dismiss
    @State private var name = ""
    @State private var mode: SharedMode = .collaborative
    @State private var creating = false

    var body: some View {
        SharedSheetFrame("New shared list") {
            Form {
                Section {
                    TextField("Name", text: $name).accessibilityIdentifier("shared-new-name")
                } footer: {
                    Text("A new, empty list that you can share. Your other lists stay private; nothing else is uploaded.")
                }
                Section {
                    Picker("How do people work on it?", selection: $mode) {
                        ForEach(SharedMode.allCases) { m in
                            VStack(alignment: .leading) {
                                Text(m.label)
                                Text(m.help).font(.caption).foregroundStyle(p.muted)
                            }
                            .tag(m)
                        }
                    }
                    .pickerStyle(.inline)
                } footer: {
                    Text("This can't be changed later. Shared lists are free with an account.")
                }
                Section {
                    Button("Create") {
                        Task {
                            creating = true
                            if await model.shared.create(name: name, mode: mode) != nil { dismiss() }
                            creating = false
                        }
                    }
                    .disabled(creating || name.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("shared-create")
                }
            }
            .formStyle(.grouped)
        }
    }
}

/// Join with the code (or the whole link) from the invitation email; shows the invitation before joining.
struct SharedJoinSheet: View {
    @Environment(\.palette) var p
    @Environment(\.dismiss) var dismiss
    @State private var text = ""
    @State private var token: String?

    var body: some View {
        SharedSheetFrame("Join a shared list") {
            if let token {
                SharedInviteContent(token: token, done: { dismiss() }, signIn: { dismiss() })
            } else {
                Form {
                    Section {
                        TextField("Invitation code or link", text: $text).autocorrectionDisabled()
                            .accessibilityIdentifier("shared-join-code")
                    } footer: {
                        Text("Paste the code or the link from the invitation email. Sign in with the address it was sent to.")
                    }
                    Section {
                        Button("Show the invitation") { token = SharedListRules.token(fromPasted: text) }
                            .disabled(SharedListRules.token(fromPasted: text) == nil)
                    }
                }
                .formStyle(.grouped)
            }
        }
    }
}

/// What an invitation gives, then Join, Decline or Not now. Never joins by the link alone.
struct SharedInviteContent: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    let token: String
    let done: () -> Void
    let signIn: () -> Void
    @State private var preview: SharedInvitePreview?
    @State private var problem: String?
    @State private var busy = false

    var body: some View {
        Form {
            if !model.api.signedIn {
                Section {
                    Text("To join the shared list you were invited to, sign in with the email address the invitation was sent to. Joining is free.")
                        .foregroundStyle(p.text)
                    Button("Sign in") { signIn() }.accessibilityIdentifier("shared-invite-sign-in")
                }
            } else if let preview {
                Section {
                    Text("\(preview.listName) · \(preview.mode.label)").font(.headline).foregroundStyle(p.text)
                    Text("\(preview.invitedBy) invited you as \(preview.role.label.lowercased()) (\(preview.role.help)). They will see your email address; you'll see this list and nothing else of theirs.")
                        .foregroundStyle(p.text)
                    Text(preview.mode.help).font(.callout).foregroundStyle(p.muted)
                    if let e = preview.expiresAt { Text("The invitation works until \(e.formatted(date: .abbreviated, time: .shortened)).").font(.caption).foregroundStyle(p.muted) }
                }
                Section {
                    Button("Join the list") {
                        Task { busy = true; if await model.shared.accept(token) != nil { done() }; busy = false }
                    }
                    .disabled(busy)
                    .accessibilityIdentifier("shared-invite-join")
                    Button("Decline", role: .destructive) {
                        Task { busy = true; if await model.shared.decline(token) { done() }; busy = false }
                    }
                    .disabled(busy)
                    Button("Not now") { done() }
                }
            } else if let problem {
                Section {
                    Text(problem).foregroundStyle(p.text).accessibilityIdentifier("shared-invite-problem")
                    Button("Try again") { Task { await load() } }
                    Button("Close") { model.shared.invite = nil; done() }
                }
            } else {
                Section { ProgressView() }
            }
        }
        .formStyle(.grouped)
        .task(id: model.api.signedIn) { await load() }
    }

    func load() async {
        guard model.api.signedIn else { return }
        problem = nil
        do { preview = try await model.shared.preview(token) } catch { problem = SharedListRules.message(for: error) }
    }
}

/// Which shared-list emails this account gets (§3.7), saved with this device's time zone.
struct SharedEmailSettingsSheet: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    @Environment(\.dismiss) var dismiss
    @State private var prefs: SharedNotificationPrefs?
    @State private var saving = false

    var body: some View {
        SharedSheetFrame("Shared list emails") {
            Form {
                if let binding = Binding($prefs) {
                    Section {
                        Toggle("A task is assigned or given to me", isOn: binding.assigned).accessibilityIdentifier("shared-email-assigned")
                        Toggle("Feedback for me, or a submission note on my list", isOn: binding.feedback)
                        Toggle("A task of mine is due today (in the morning)", isOn: binding.due)
                        Picker("Summary of completed tasks in lists I manage", selection: binding.digest) {
                            ForEach(SharedNotificationPrefs.Digest.allCases) { Text($0.label).tag($0) }
                        }
                    } footer: {
                        Text("Emails go only to the person a change concerns, at most one every 10 minutes. Lists everyone ticks together send none. To silence one list, choose Mute emails in its menu.")
                    }
                    Section {
                        Button("Save") {
                            Task { saving = true; if let p = prefs, await model.shared.save(p) { dismiss() }; saving = false }
                        }
                        .disabled(saving)
                        .accessibilityIdentifier("shared-email-save")
                    }
                } else {
                    Section { ProgressView() }
                }
            }
            .formStyle(.grouped)
            .task { prefs = await model.shared.notificationPrefs() ?? (model.shared.offline ? nil : SharedNotificationPrefs()) }
        }
    }
}

// MARK: - Presenters

/// Leave a shared list after confirmation (not the owner, who makes someone else the owner first or deletes it).
struct SharedLeaveDialog: ViewModifier {
    @Environment(AppModel.self) var model
    @Binding var list: SharedList?
    let left: (String) -> Void
    func body(content: Content) -> some View {
        content.confirmationDialog("Leave “\(list?.name ?? "")”?", isPresented: Binding(get: { list != nil }, set: { if !$0 { list = nil } }), titleVisibility: .visible) {
            Button("Leave list", role: .destructive) {
                if let l = list { Task { if await model.shared.leave(l) { left(l.id) } } }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("You lose access at once; the list is removed from this device. The owner can invite you again.") }
    }
}

extension View {
    func sharedLeaveDialog(_ list: Binding<SharedList?>, left: @escaping (String) -> Void) -> some View {
        modifier(SharedLeaveDialog(list: list, left: left))
    }
}

/// Shows an invitation opened from a link (AppModel.openLink) wherever the shell puts it. `signIn` opens the
/// account page; the invitation then waits in Shared lists ("Invitation waiting").
public struct SharedInvitePresenter: ViewModifier {
    @Environment(AppModel.self) var model
    let signIn: () -> Void
    public init(signIn: @escaping () -> Void) { self.signIn = signIn }
    public func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(get: { model.shared.presentingInvite && model.shared.invite != nil },
                                           set: { model.shared.presentingInvite = $0 })) {
            if let token = model.shared.invite {
                SharedSheetFrame("Invitation") {
                    SharedInviteContent(token: token, done: { model.shared.presentingInvite = false },
                                        signIn: { model.shared.presentingInvite = false; signIn() })
                }
                .environment(model).environment(\.palette, model.palette).preferredColorScheme(model.theme.colorScheme)
            }
        }
    }
}

public extension View {
    /// Presents shared-list invitations opened from links (both shells).
    func sharedInvites(signIn: @escaping () -> Void) -> some View { modifier(SharedInvitePresenter(signIn: signIn)) }
}
