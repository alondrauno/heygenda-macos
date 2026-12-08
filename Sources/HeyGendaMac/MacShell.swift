import HeyGendaKit
import HeyGendaUI
import SwiftUI

/// Workspaces in the header, like the Windows app (Chat is not part of the Apple clients). To-do comes first and is
/// always there; Mail and Notes are optional modules (Todo-first desktop spec), shown only while on. Calendar (the app's
/// own events) and Contacts (the Mac's Contacts) are not part of Mail on the Mac and stay as they were.
enum Module: String, CaseIterable, Identifiable {
    case todo = "To-do", mail = "Mail", calendar = "Calendar", notes = "Notes", contacts = "Contacts"
    var id: String { rawValue }

    /// The workspaces this macOS user has, in header order.
    @MainActor static func visible(_ model: AppModel) -> [Module] {
        allCases.filter { m in
            switch m {
            case .mail: return model.mailOn
            case .notes: return model.notesOn
            default: return true
            }
        }
    }
    var symbol: String {
        switch self {
        case .mail: return "envelope"
        case .calendar: return "calendar"
        case .todo: return "checklist"
        case .notes: return "note.text"
        case .contacts: return "person.crop.circle"
        }
    }
    /// ⌘1… by position among the visible workspaces (a module that is off has no shortcut).
    @MainActor func shortcut(_ model: AppModel) -> KeyEquivalent {
        let index = Module.visible(model).firstIndex(of: self) ?? 0
        return KeyEquivalent(Character(String(index + 1)))
    }
}

@MainActor @Observable
final class ShellState {
    var module: Module = .todo
    var source: TaskSource = .view(.myDay)
    var taskSelection: String?
    var notesScope: NotesScope = .all
    var noteSelection: String?
    var search = ""
    var showPlan = false
    var focusSearch = false
    /// Settings shown inside the main window (screenshots); the Settings window (⌘,) is the normal way in.
    var settingsPage: SettingsPage?
}

/// The main window: application header (logo, module tabs, search, sync, settings) above the module's panels.
struct MacShell: View {
    @Environment(AppModel.self) var model
    @Environment(ShellState.self) var shell
    @Environment(\.colorScheme) var scheme
    @Environment(\.openSettings) var openSettings
    let contacts: ContactsSource
    @FocusState private var searchFocused: Bool

    var body: some View {
        let p = model.palette
        VStack(spacing: 8) {
            header(p)
            content
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
        }
        .background(WorkspaceBackground(enabled: model.showBackground))
        .overlay(alignment: .bottom) { UndoBar().frame(maxWidth: 520) }
        .environment(\.palette, p)
        .preferredColorScheme(model.theme.colorScheme)
        .onAppear { model.systemIsDark = scheme == .dark }
        .onChange(of: scheme) { _, s in model.systemIsDark = s == .dark }
        .onChange(of: model.route) { _, route in open(route) }
        // A module turned off in Settings → Features: its workspace closes and To-do opens.
        .onChange(of: model.features) { _, _ in if !Module.visible(model).contains(shell.module) { shell.module = .todo } }
        .onChange(of: shell.focusSearch) { _, v in if v { searchFocused = true; shell.focusSearch = false } }
        .sheet(isPresented: Binding(get: { shell.showPlan }, set: { shell.showPlan = $0 })) { PlanForMeView().environment(model).environment(\.palette, p) }
        .sheet(isPresented: Binding(get: { !model.onboarded }, set: { _ in })) { WelcomeView().environment(model).environment(\.palette, p).frame(width: 560, height: 600) }
    }

    func open(_ route: Route?) {
        guard let route else { return }
        switch route {
        case .task(let id):
            shell.module = .todo
            if let t = model.task(id) { shell.source = .list(t.listId) }
            shell.taskSelection = id
            model.route = nil
        case .note(let id):
            // A link, notification or search result never turns Notes on (LIFE-02).
            guard model.notesOn else { model.route = nil; model.show("Turn on Notes in Settings → Features to open notes."); return }
            shell.module = .notes
            shell.notesScope = model.note(id)?.trashedUtc != nil ? .trash : .all
            shell.noteSelection = id
            model.route = nil
        case .event:
            shell.module = .calendar // CalendarView opens the editor and clears the route
        }
    }

    // MARK: Header (56 pt)

    func header(_ p: Palette) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: 8) {
                BrandImages.logo.resizable().frame(width: 26, height: 26).accessibilityHidden(true)
                Text("Hey Genda").appFont(17, .semibold).foregroundStyle(p.text)
                Text("Dev").font(.caption).padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(p.selected)).foregroundStyle(p.accent)
                    .accessibilityLabel("Development version")
            }
            .padding(.trailing, 10)
            ForEach(Module.visible(model)) { m in moduleTab(m, p) }
            Spacer(minLength: 12)
            searchBox(p)
            SyncBadge().padding(.horizontal, 6)
            Button { shell.showPlan = true } label: { Image(systemName: "sparkles").frame(width: 34, height: 34) }
                .buttonStyle(.plain).foregroundStyle(p.text).help("Plan for me").accessibilityLabel("Plan for me")
            Button { openSettings() } label: { Image(systemName: "gearshape").frame(width: 34, height: 34) }
                .buttonStyle(.plain).foregroundStyle(p.text).help("Settings").accessibilityLabel("Settings")
        }
        .padding(.leading, 84) // native window controls
        .padding(.trailing, 12)
        .frame(height: 56)
    }

    func moduleTab(_ m: Module, _ p: Palette) -> some View {
        let active = shell.module == m
        return Button { shell.module = m } label: {
            HStack(spacing: 8) {
                Image(systemName: m.symbol)
                Text(m.rawValue)
            }
            .appFont(13, .medium)
            .padding(.horizontal, 14).frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(active ? p.selected : p.panel.opacity(0.35)))
            .foregroundStyle(active ? p.accent : p.text)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(m.rawValue)
        .accessibilityAddTraits(active ? .isSelected : [])
        .help("\(m.rawValue) (⌘\(String(m.shortcut(model).character)))")
    }

    func searchBox(_ p: Palette) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(p.muted)
            TextField(searchPrompt, text: Binding(get: { shell.search }, set: { shell.search = $0 }))
                .textFieldStyle(.plain).focused($searchFocused)
                .onExitCommand { shell.search = ""; searchFocused = false }
                .accessibilityLabel(searchPrompt)
            if !shell.search.isEmpty {
                Button { shell.search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(p.muted) }.buttonStyle(.plain).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12).frame(width: 300, height: 36)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(p.panel.opacity(0.85)))
        .overlay(alignment: .top) {
            if !shell.search.trimmingCharacters(in: .whitespaces).isEmpty {
                SearchView(query: Binding(get: { shell.search }, set: { shell.search = $0 }), scope: searchScope) { hit in
                    shell.search = ""
                    switch hit.kind {
                    case .task: model.route = .task(hit.objectId)
                    case .note: model.route = .note(hit.objectId)
                    case .event: model.route = .event(hit.objectId)
                    default: model.route = nil
                    }
                }
                .frame(width: 420, height: 380)
                .background(RoundedRectangle(cornerRadius: 12).fill(p.panel).shadow(radius: 16, y: 6))
                .offset(x: -60, y: 44)
            }
        }
        .zIndex(10)
    }

    var searchPrompt: String {
        switch shell.module {
        case .todo: return "Search tasks"
        case .notes: return "Search notes"
        case .calendar: return "Search events"
        default: return "Search Hey Genda"
        }
    }

    var searchScope: Kind? {
        switch shell.module {
        case .todo: return .task
        case .notes: return .note
        case .calendar: return .event
        default: return nil
        }
    }

    // MARK: Modules

    @ViewBuilder var content: some View {
        if let page = shell.settingsPage {
            Panel { SettingsView(compact: false, page: page) }
        } else {
        switch Module.visible(model).contains(shell.module) ? shell.module : .todo {
        case .todo: TodoModule()
        case .notes: NotesModule()
        case .calendar: Panel { CalendarView(compact: false) { id in model.route = .task(id) } }
        case .contacts: ContactsView(source: contacts, compact: false)
        case .mail: Panel { MailUnavailableView() }
        }
        }
    }
}

/// To-do: lists sidebar · task list · details, resizable (HSplitView), drag a task onto a list to move it.
struct TodoModule: View {
    @Environment(AppModel.self) var model
    @Environment(ShellState.self) var shell
    @Environment(\.palette) var p
    @Environment(\.openSettings) var openSettings

    var body: some View {
        HSplitView {
            Panel { sidebar }
                .frame(minWidth: 200, idealWidth: 248, maxWidth: 360)
                .padding(.trailing, 4)
            Panel {
                if shell.source == .view(.planned) {
                    // Planned: compact month with the day's agenda, or the list (AL1-SPEC-0023 §5).
                    PlannedView(compact: false, selectedTask: shell.taskSelection) { shell.taskSelection = $0 }
                } else {
                    TaskListView(source: shell.source, selection: Binding(get: { shell.taskSelection }, set: { shell.taskSelection = $0 }), compact: false)
                }
            }
            .frame(minWidth: 420)
            .padding(.horizontal, 4)
            if shell.taskSelection != nil {
                Panel { TaskDetailView(taskId: shell.taskSelection ?? "").id(shell.taskSelection) }
                    .frame(minWidth: 320, idealWidth: 380, maxWidth: 520)
                    .padding(.leading, 4)
            }
        }
        .onDeleteCommand { if let id = shell.taskSelection, let t = model.task(id) { model.delete(t); shell.taskSelection = nil } }
    }

    /// AL1-SPEC-0024 §4: views, My lists and groups, Shared lists, Plan for me, More views (HeyGendaUI TodoNavigation).
    var sidebar: some View {
        TodoNavigation(selected: shell.source, touch: false,
                       open: { s in if s != shell.source { shell.source = s; shell.taskSelection = nil } },
                       plan: { shell.showPlan = true },
                       settings: { page in model.settingsRequest = page; openSettings() })
    }
}

/// Notes: views and folders · notes · editor.
struct NotesModule: View {
    @Environment(AppModel.self) var model
    @Environment(ShellState.self) var shell

    var body: some View {
        HSplitView {
            Panel { NotesScopes(scope: Binding(get: { shell.notesScope }, set: { shell.notesScope = $0 })) }
                .frame(minWidth: 200, idealWidth: 230, maxWidth: 320).padding(.trailing, 4)
            Panel { NotesList(scope: shell.notesScope, selection: Binding(get: { shell.noteSelection }, set: { shell.noteSelection = $0 }), compact: false) }
                .frame(minWidth: 300, idealWidth: 360, maxWidth: 520).padding(.horizontal, 4)
            Panel {
                if let id = shell.noteSelection { NavigationStack { NoteScreen(noteId: id, touch: false) } }
                else { EmptyState(symbol: "note.text", title: "No note selected", message: "Choose a note or press ⌘N.").frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            .frame(minWidth: 420).padding(.leading, 4)
        }
    }
}
