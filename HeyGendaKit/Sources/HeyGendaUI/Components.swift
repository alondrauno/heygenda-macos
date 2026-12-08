import HeyGendaKit
import SwiftUI

/// A rounded surface (task cards, panels).
public struct Card<Content: View>: View {
    @Environment(\.palette) var p
    let radius: CGFloat
    let padding: CGFloat
    let content: Content
    public init(radius: CGFloat = Radius.card, padding: CGFloat = Space.l, @ViewBuilder content: () -> Content) {
        self.radius = radius; self.padding = padding; self.content = content()
    }
    public var body: some View {
        content.padding(padding)
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(p.panel))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(p.line, lineWidth: p.isDark ? 0 : 1))
    }
}

public struct Panel<Content: View>: View {
    @Environment(\.palette) var p
    let content: Content
    public init(@ViewBuilder content: () -> Content) { self.content = content() }
    public var body: some View {
        content
            .background(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous).fill(p.panel.opacity(0.92)))
            .clipShape(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous))
    }
}

/// The round completion checkbox of a task card.
public struct CheckCircle: View {
    @Environment(\.palette) var p
    let checked: Bool
    let action: () -> Void
    public init(checked: Bool, action: @escaping () -> Void) { self.checked = checked; self.action = action }
    public var body: some View {
        Button(action: action) {
            ZStack {
                Circle().stroke(checked ? p.task : p.muted, lineWidth: 1.6).frame(width: 22, height: 22)
                if checked { Image(systemName: "checkmark").appFont(11, .bold).foregroundStyle(p.task) }
            }
            .frame(width: Space.touch, height: Space.touch)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(checked ? "Mark as not completed" : "Complete")
    }
}

public struct StarButton: View {
    @Environment(\.palette) var p
    let on: Bool
    let action: () -> Void
    public init(on: Bool, action: @escaping () -> Void) { self.on = on; self.action = action }
    public var body: some View {
        Button(action: action) {
            Image(systemName: on ? "star.fill" : "star")
                .foregroundStyle(on ? p.star : p.muted)
                .frame(width: Space.touch, height: Space.touch)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(on ? "Remove importance" : "Mark as important")
    }
}

public struct TagChip: View {
    @Environment(\.palette) var p
    let tag: Tag
    var onRemove: (() -> Void)?
    public init(_ tag: Tag, onRemove: (() -> Void)? = nil) { self.tag = tag; self.onRemove = onRemove }
    public var body: some View {
        HStack(spacing: 4) {
            // The tag's own color, else the color its name stands for (a "red" tag is red, AL1-SPEC-0023 §6).
            Circle().fill(p.tag(tag.color ?? ColorTag(tagName: tag.name)?.rawValue)).frame(width: 7, height: 7)
            Text("#" + tag.name).font(.caption).foregroundStyle(p.text)
            if let onRemove {
                Button(action: onRemove) { Image(systemName: "xmark").appFont(9, .bold) }
                    .buttonStyle(.plain).foregroundStyle(p.muted)
                    .accessibilityLabel("Remove tag \(tag.name)")
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Capsule().fill(p.raised))
        .accessibilityElement(children: .combine)
    }
}

/// One task as a card: check, title, metadata line (My Day · list · due · steps) and star.
public struct TaskRow: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    let task: TodoTask
    var showList = true
    var selected = false
    public init(task: TodoTask, showList: Bool = true, selected: Bool = false) { self.task = task; self.showList = showList; self.selected = selected }

    public var body: some View {
        let list = model.list(task.listId)
        HStack(spacing: 4) {
            CheckCircle(checked: task.completed) { model.complete(task) }
            VStack(alignment: .leading, spacing: 3) {
                Text(task.title)
                    .appFont(16, .medium)
                    .strikethrough(task.completed)
                    .foregroundStyle(task.completed ? p.muted : p.text)
                    .lineLimit(2)
                meta(list)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 10)
            StarButton(on: task.important) { model.workspace.toggleImportant(task.id) }
        }
        .padding(.trailing, 4)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(selected ? p.selected : p.panel))
        .overlay(alignment: .leading) {
            // Accent: the task's color tag, then the list's own color, then none (AL1-SPEC-0024 §6.4).
            if let c = model.colorTag(of: task).map(p.color) ?? list?.color.flatMap(Color.init(hexString:)) {
                RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 3).padding(.vertical, 10)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder func meta(_ list: TaskList?) -> some View {
        let today = model.today
        let tags = model.tags(on: "task", task.id)
        let progress = task.stepProgress
        let overdue = TaskRules.isOverdue(task, now: model.now, zone: model.zone)
        let parts: [String] = [task.myDayDate == today ? "My Day" : nil, showList ? list?.name : nil].compactMap { $0 }
        if !parts.isEmpty || task.dueDate != nil || progress.total > 0 || !tags.isEmpty || task.recurrence != nil || !task.attachments.isEmpty {
            HStack(spacing: 6) {
                if !parts.isEmpty { Text(parts.joined(separator: " · ")).foregroundStyle(p.muted) }
                if let due = task.dueDate {
                    Label {
                        Text(Format.relativeDay(due, today: today) + (task.dueTime.map { " " + Format.time($0, use24h: model.use24h) } ?? ""))
                    } icon: { Image(systemName: "calendar") }
                    .foregroundStyle(overdue ? p.overdue : p.muted)
                }
                if task.recurrence != nil { Image(systemName: "repeat").foregroundStyle(p.muted).accessibilityLabel("Repeats") }
                if !task.reminders.isEmpty { Image(systemName: "bell").foregroundStyle(p.muted).accessibilityLabel("Has reminders") }
                if !task.attachments.isEmpty { Image(systemName: "paperclip").foregroundStyle(p.muted).accessibilityLabel("Has attachments") }
                if progress.total > 0 {
                    ProgressView(value: Double(progress.done), total: Double(progress.total)).tint(p.task).frame(width: 36)
                    Text("\(progress.done) of \(progress.total)").foregroundStyle(p.muted)
                }
                ForEach(tags.prefix(3)) { t in Text("#" + t.name).foregroundStyle(p.accent) }
            }
            .appFont(13)
            .lineLimit(1)
        }
    }
}

/// Quick add: "Add a task" with context (My Day, Important, a list).
public struct Composer: View {
    @Environment(\.palette) var p
    @State private var text = ""
    @FocusState private var focused: Bool
    let placeholder: String
    let onAdd: (String) -> Void
    public init(placeholder: String = "Add a task", onAdd: @escaping (String) -> Void) { self.placeholder = placeholder; self.onAdd = onAdd }
    public var body: some View {
        HStack(spacing: Space.s) {
            Image(systemName: "plus").foregroundStyle(p.accent)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit(submit)
                .accessibilityLabel("New task title")
            if !text.trimmingCharacters(in: .whitespaces).isEmpty {
                Button("Add", action: submit).buttonStyle(.plain).foregroundStyle(p.accent).fontWeight(.semibold)
            }
        }
        .padding(.horizontal, Space.l)
        .frame(minHeight: 48)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(p.raised))
    }
    func submit() {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        onAdd(t)
        text = ""
        focused = true
    }
}

public struct EmptyState: View {
    @Environment(\.palette) var p
    let symbol: String, title: String, message: String
    public init(symbol: String, title: String, message: String) { self.symbol = symbol; self.title = title; self.message = message }
    public var body: some View {
        VStack(spacing: Space.s) {
            Image(systemName: symbol).appFont(34, .light).foregroundStyle(p.accent)
            Text(title).font(.headline).foregroundStyle(p.text)
            Text(message).font(.subheadline).foregroundStyle(p.muted).multilineTextAlignment(.center)
        }
        .padding(Space.xxl)
        .frame(maxWidth: 360)
        .accessibilityElement(children: .combine)
    }
}

public struct SectionHeader: View {
    @Environment(\.palette) var p
    let title: String
    public init(_ title: String) { self.title = title }
    public var body: some View {
        Text(title).appFont(13, .semibold).foregroundStyle(p.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The Undo snackbar and transient messages, shown over the content for a few seconds.
public struct UndoBar: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    public init() {}
    public var body: some View {
        VStack {
            if let undo = model.undo {
                bar(undo.message, action: ("Undo", { undo.undo(); model.undo = nil }))
                    .task(id: undo.id) {
                        try? await Task.sleep(nanoseconds: 5_000_000_000)
                        if model.undo?.id == undo.id { model.undo = nil }
                    }
            } else if let toast = model.toast {
                bar(toast, action: nil)
                    .task(id: toast) {
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        if model.toast == toast { model.toast = nil }
                    }
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.undo?.id)
    }

    func bar(_ text: String, action: (String, () -> Void)?) -> some View {
        HStack {
            Text(text).foregroundStyle(p.onInverse)
            Spacer(minLength: Space.l)
            if let action {
                Button(action.0, action: action.1).fontWeight(.semibold).buttonStyle(.plain)
                    .foregroundStyle(p.inverseLink)
            }
        }
        .padding(.horizontal, Space.l).frame(minHeight: 48)
        .background(RoundedRectangle(cornerRadius: 14).fill(p.inverse))
        .padding(Space.l)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .accessibilityElement(children: .contain)
    }
}

/// Sync state as a dot and a label (Windows shows it in the toolbar; the phone in Settings and the sidebar).
public struct SyncBadge: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    public init() {}
    public var body: some View {
        let (color, label) = describe(model.syncStatus.state)
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label).font(.caption).foregroundStyle(p.muted)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Sync: \(label)")
        .help(model.syncStatus.message ?? label)
    }

    func describe(_ s: SyncState) -> (Color, String) {
        switch s {
        case .localOnly: return (p.muted, "On this device")
        case .signInRequired: return (p.muted, "Not signed in")
        case .readyOff, .paused: return (p.muted, "Sync off")
        case .bootstrapping, .syncing: return (p.accent, "Syncing…")
        case .synced: return (p.task, model.outboxCount > 0 ? "\(model.outboxCount) waiting" : "Up to date")
        case .offline: return (p.star, "Offline")
        case .authRequired: return (p.overdue, "Sign in again")
        case .planRequired, .readOnlyPlan: return (p.star, "Plan required")
        case .conflict: return (p.star, "Sync issues")
        case .errorRetryable: return (p.star, "Will retry")
        case .errorPermanent: return (p.overdue, "Sync stopped")
        }
    }
}

public struct IconButton: View {
    @Environment(\.palette) var p
    let symbol: String, label: String, action: () -> Void
    public init(_ symbol: String, label: String, action: @escaping () -> Void) { self.symbol = symbol; self.label = label; self.action = action }
    public var body: some View {
        Button(action: action) {
            Image(systemName: symbol).appFont(16, .regular).foregroundStyle(p.text)
                .frame(width: 36, height: 36).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }
}
