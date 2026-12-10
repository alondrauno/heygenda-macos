import HeyGendaKit
import SwiftUI

// AL1-SPEC-0024 §4 "Navigation: personal lists first" for the Apple clients: the pinned views (My Day, Important and
// Planned by default), My lists with groups, Shared lists, Plan for me, and More views (collapsed) for the other views.
// Views are pinned, moved and hidden from their context menu; lists and groups are renamed, moved up or down and moved
// into or out of groups from theirs or by drag and drop (the menu is the keyboard alternative). Hidden views
// come back in Settings → Navigation. Same semantics as heygenda-web src/ui/Sidebar.tsx.

public extension AppModel {
    /// Lists in no existing group, in their order (the default list first).
    var ungroupedLists: [TaskList] {
        let ids = Set(groups.map(\.id))
        return lists.filter { l in l.groupId.map { !ids.contains($0) } ?? true }
    }

    func lists(inGroup id: String) -> [TaskList] { lists.filter { $0.groupId == id } }

    /// The lists shown next to this one (its group's, or the ungrouped lists).
    func siblings(of l: TaskList) -> [TaskList] {
        if let g = l.groupId, groups.contains(where: { $0.id == g }) { return lists(inGroup: g) }
        return ungroupedLists
    }

    private func scope(of l: TaskList) -> String? {
        l.groupId.flatMap { g in groups.contains(where: { $0.id == g }) ? g : nil }
    }

    /// A list moves within its group or the ungrouped lists; the default list stays first and does not move.
    func canStepList(_ l: TaskList, by delta: Int) -> Bool {
        guard !l.isDefault else { return false }
        let sib = siblings(of: l).filter { !$0.isDefault }
        guard let i = sib.firstIndex(where: { $0.id == l.id }) else { return false }
        return sib.indices.contains(i + delta)
    }

    func stepList(_ l: TaskList, by delta: Int) {
        guard canStepList(l, by: delta) else { return }
        if case .before(let before) = NavOrder.step(siblings(of: l).filter { !$0.isDefault }.map(\.id), id: l.id, by: delta) {
            workspace.moveList(l.id, toGroup: scope(of: l), before: before)
        }
    }

    func stepGroup(_ g: ListGroup, by delta: Int) {
        if case .before(let before) = NavOrder.step(groups.map(\.id), id: g.id, by: delta) { workspace.moveGroup(g.id, before: before) }
    }

    /// Where a list or group dragged in the navigation lands (AL1-SPEC-0024 §4.2, the drag-and-drop counterpart of
    /// Move up/down and Move to group; same synced `position` semantics). A list dropped on a list takes its place in that
    /// list's group (after it when dragged downwards in the same group, before it otherwise; never before the default
    /// list); a list dropped on a group goes to the end of that group; a group dropped on a group takes its place.
    /// Returns false when the drop changes nothing or is not a navigation item.
    @discardableResult
    func dropNav(_ payload: String, on target: NavDropTarget) -> Bool {
        if let id = NavDrag.listId(payload), let moving = list(id), !moving.isDefault {
            switch target {
            case .group(let g):
                guard groups.contains(where: { $0.id == g }) else { return false }
                workspace.moveList(id, toGroup: g, before: nil)
                return true
            case .list(let t):
                guard t != id, let onto = list(t) else { return false }
                let sib = siblings(of: onto).filter { !$0.isDefault && $0.id != id }
                let before: String?
                if onto.isDefault {
                    before = sib.first?.id
                } else if scope(of: moving) == scope(of: onto),
                          let from = siblings(of: onto).firstIndex(where: { $0.id == id }), let to = siblings(of: onto).firstIndex(where: { $0.id == t }), from < to {
                    before = sib.firstIndex(where: { $0.id == t }).flatMap { sib.indices.contains($0 + 1) ? sib[$0 + 1].id : nil }
                } else {
                    before = t
                }
                workspace.moveList(id, toGroup: scope(of: onto), before: before)
                return true
            }
        }
        if let id = NavDrag.groupId(payload), case .group(let t) = target, t != id {
            let ids = groups.map(\.id)
            guard let from = ids.firstIndex(of: id), let to = ids.firstIndex(of: t) else { return false }
            let rest = ids.filter { $0 != id }
            let before = from < to ? rest.firstIndex(of: t).flatMap { rest.indices.contains($0 + 1) ? rest[$0 + 1] : nil } : t
            workspace.moveGroup(id, before: before)
            return true
        }
        return false
    }
}

/// A navigation row something is dropped on.
public enum NavDropTarget: Hashable, Sendable { case list(String), group(String) }

/// What a dragged list or group carries (plain text, so a task id dropped on a list is never mistaken for one).
public enum NavDrag {
    static let listPrefix = "heygenda-nav-list:", groupPrefix = "heygenda-nav-group:"
    public static func list(_ id: String) -> String { listPrefix + id }
    public static func group(_ id: String) -> String { groupPrefix + id }
    public static func listId(_ payload: String) -> String? { payload.hasPrefix(listPrefix) ? String(payload.dropFirst(listPrefix.count)) : nil }
    public static func groupId(_ payload: String) -> String? { payload.hasPrefix(groupPrefix) ? String(payload.dropFirst(groupPrefix.count)) : nil }
}

/// The To-do navigation: the Mac sidebar and the iPhone Lists screen (`touch`: 44-pt rows and system text sizes).
public struct TodoNavigation: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    let selected: TaskSource?
    let touch: Bool
    let open: (TaskSource) -> Void
    let plan: () -> Void
    let settings: (SettingsPage) -> Void

    @State private var naming: Naming?
    @State private var nameText = ""
    @State private var deleting: TaskList?
    @State private var removingGroup: ListGroup?
    @State private var sharedSheet: SharedSheet?
    @State private var leavingShared: SharedList?
    @FocusState private var listFocused: Bool

    /// The name being entered: a new list (optionally in a group), a new group, or a rename.
    enum Naming: Equatable {
        case newList(groupId: String?)
        case newGroup
        case rename(id: String, title: String)
        var isRename: Bool { if case .rename = self { return true }; return false }
        var title: String {
            switch self {
            case .newList: return "New list"
            case .newGroup: return "New group"
            case .rename(_, let title): return title
            }
        }
    }

    public init(selected: TaskSource?, touch: Bool, open: @escaping (TaskSource) -> Void, plan: @escaping () -> Void, settings: @escaping (SettingsPage) -> Void) {
        self.selected = selected; self.touch = touch; self.open = open; self.plan = plan; self.settings = settings
    }

    public var body: some View {
        let counts = model.counts()
        let listCounts = TaskRules.listCounts(model.tasks)
        navList {
            if model.nav.listsFirst {
                myLists(listCounts)
                views(counts)
            } else {
                views(counts)
                myLists(listCounts)
            }
            sharedLists
            Section {
                Button(action: plan) { NavRow(symbol: "sparkles", title: "Plan for me", touch: touch) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("nav-plan")
                    .modifier(RowBackground(selected: false, touch: touch))
            }
            moreViews(counts)
        }
        .scrollContentBackground(.hidden)
        .alert(naming?.title ?? "", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $nameText)
            Button(naming?.isRename == true ? "Save" : "Create") { commitName() }
            Button("Cancel", role: .cancel) { naming = nil }
        }
        .confirmationDialog("Delete “\(deleting?.name ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Move its tasks to Tasks and delete") { if let d = deleting { model.attempt { try model.deleteList(d.id, moveTasksToDefault: true) } } }
            Button("Delete the list and its tasks", role: .destructive) { if let d = deleting { model.attempt { try model.deleteList(d.id, moveTasksToDefault: false) } } }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: { Text("Moving the tasks to Tasks is recommended.") }
        .confirmationDialog("Remove the group “\(removingGroup?.name ?? "")”?", isPresented: Binding(get: { removingGroup != nil }, set: { if !$0 { removingGroup = nil } }), titleVisibility: .visible) {
            Button("Remove group (keep its lists)", role: .destructive) { if let g = removingGroup { model.workspace.deleteGroup(g.id) } }
            Button("Cancel", role: .cancel) { removingGroup = nil }
        } message: { Text("Its lists stay and move out of the group.") }
        .sheet(item: $sharedSheet) { sheet in
            Group {
                switch sheet {
                case .create: SharedCreateSheet()
                case .join: SharedJoinSheet()
                case .emails: SharedEmailSettingsSheet()
                }
            }
            .environment(model).environment(\.palette, p).preferredColorScheme(model.theme.colorScheme)
        }
        .sharedLeaveDialog($leavingShared) { left in if selected == .shared(left) { open(.view(.myDay)) } }
        // A list joined from an invitation (or created) opens here, on the Mac and in the iPhone's Lists tab.
        .onAppear(perform: openRequested)
        .onChange(of: model.shared.openRequest) { _, _ in openRequested() }
        .task(id: model.session?.userId) { if model.api.signedIn { await model.shared.refresh() } }
    }

    func openRequested() {
        guard let id = model.shared.openRequest else { return }
        model.shared.openRequest = nil
        open(.shared(id))
    }

    @ViewBuilder func navList<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        #if os(macOS)
        // Rows draw their own selection with the design tokens (AL1-SPEC-0014: the system highlight is grey in an
        // inactive window and the system accent in an active one, never the brand token); arrows move the selection.
        List { content() }
            .listStyle(.sidebar)
            .focusable()
            .focusEffectDisabled()
            .focused($listFocused)
            .onAppear { listFocused = true } // the sidebar has the keyboard first, as with a selectable list
            .onKeyPress(.downArrow) { step(1) }
            .onKeyPress(.upArrow) { step(-1) }
        #else
        List { content() }
            .listStyle(.insetGrouped)
        #endif
    }

    /// The navigable rows in display order: views and lists as shown, collapsed groups and More views skipped.
    var visibleSources: [TaskSource] {
        let views = model.nav.pinned.map { TaskSource.view($0) }
        var lists = model.ungroupedLists.map { TaskSource.list($0.id) }
        for g in model.groups where !g.collapsed { lists += model.lists(inGroup: g.id).map { TaskSource.list($0.id) } }
        let more = model.nav.moreOpen ? model.nav.moreViews.map { TaskSource.view($0) } : []
        let shared = model.api.signedIn ? model.shared.lists.map { TaskSource.shared($0.id) } : []
        return (model.nav.listsFirst ? lists + views : views + lists) + shared + more
    }

    #if os(macOS)
    func step(_ delta: Int) -> KeyPress.Result {
        let all = visibleSources
        guard !all.isEmpty else { return .ignored }
        let i = selected.flatMap { all.firstIndex(of: $0) } ?? (delta > 0 ? -1 : all.count)
        let next = min(max(i + delta, 0), all.count - 1)
        if all.indices.contains(next) { open(all[next]) }
        return .handled
    }
    #endif

    func commitName() {
        guard let n = naming else { return }
        let name = nameText
        naming = nil
        model.attempt {
            switch n {
            case .newList(let groupId):
                let l = try model.addList(name: name, groupId: groupId)
                if let groupId { model.workspace.setCollapsed(groupId, false) }
                open(.list(l.id))
            case .newGroup:
                _ = try model.workspace.addGroup(name: name)
            case .rename(let id, _):
                try model.workspace.rename(listOrGroup: id, to: name)
            }
        }
    }

    func startNaming(_ n: Naming, _ text: String = "") { nameText = text; naming = n }

    // MARK: Views

    @ViewBuilder func views(_ counts: [SmartView: Int]) -> some View {
        if !model.nav.pinned.isEmpty {
            Section {
                ForEach(model.nav.pinned) { v in viewItem(v, counts, pinned: true) }
            }
        }
    }

    @ViewBuilder func moreViews(_ counts: [SmartView: Int]) -> some View {
        let more = model.nav.moreViews
        if !more.isEmpty {
            Section {
                DisclosureGroup(isExpanded: Binding(get: { model.nav.moreOpen }, set: { model.nav.moreOpen = $0 })) {
                    ForEach(more) { v in viewItem(v, counts, pinned: false) }
                } label: {
                    Text("More views").appFont(touch ? 17 : 14, .medium).foregroundStyle(p.text)
                        .frame(minHeight: touch ? Space.touch : 30, alignment: .leading)
                        .accessibilityIdentifier("nav-more-views")
                }
            }
        }
    }

    func viewItem(_ v: SmartView, _ counts: [SmartView: Int], pinned: Bool) -> some View {
        let n = v == .completed ? 0 : counts[v] ?? 0
        let tint: Color? = v == .overdue && n > 0 ? p.overdue : nil
        return item(.view(v), NavRow(symbol: v.symbol, title: v.title, count: n, tint: tint, touch: touch)) {
            if pinned {
                Button("Move up") { model.nav = model.nav.movingPinned(v, by: -1) }.disabled(!model.nav.canMovePinned(v, by: -1))
                Button("Move down") { model.nav = model.nav.movingPinned(v, by: 1) }.disabled(!model.nav.canMovePinned(v, by: 1))
                Button("Move to More views") { model.nav = model.nav.unpinning(v) }
            } else {
                Button("Pin to top") { model.nav = model.nav.pinning(v) }
            }
            Button("Hide") { model.nav = model.nav.hiding(v) }
            Divider()
            Button("Customize navigation…") { settings(.navigation) }
        }
    }

    // MARK: My lists

    func myLists(_ counts: [String: Int]) -> some View {
        Section {
            ForEach(model.ungroupedLists) { l in listItem(l, counts) }
            ForEach(model.groups) { g in groupBlock(g, counts) }
        } header: {
            HStack(spacing: 2) {
                Text("My lists").accessibilityAddTraits(.isHeader)
                Spacer()
                headerButton("plus", "New list") { startNaming(.newList(groupId: nil)) }.accessibilityIdentifier("nav-new-list")
                headerButton("folder.badge.plus", "New group") { startNaming(.newGroup) }.accessibilityIdentifier("nav-new-group")
            }
        }
    }

    func headerButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: touch ? Space.touch : 24, height: touch ? Space.touch : 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(p.accent)
        .help(label)
        .accessibilityLabel(label)
    }

    func listItem(_ l: TaskList, _ counts: [String: Int]) -> some View {
        item(.list(l.id), NavRow(symbol: l.isDefault ? "house" : "list.bullet", title: l.name, count: counts[l.id] ?? 0,
                                 tint: l.color.flatMap(Color.init(hexString:)), touch: touch)) {
            Button("Rename…") { startNaming(.rename(id: l.id, title: "Rename list"), l.name) }
            if !l.isDefault {
                Button("Move up") { model.stepList(l, by: -1) }.disabled(!model.canStepList(l, by: -1))
                Button("Move down") { model.stepList(l, by: 1) }.disabled(!model.canStepList(l, by: 1))
                if !model.groups.isEmpty || l.groupId != nil {
                    Menu("Move to group") {
                        Button(l.groupId == nil ? "✓ No group" : "No group") { model.workspace.moveList(l.id, toGroup: nil, before: nil) }
                        ForEach(model.groups) { g in
                            Button(l.groupId == g.id ? "✓ \(g.name)" : g.name) { model.workspace.moveList(l.id, toGroup: g.id, before: nil) }
                        }
                    }
                }
                Menu("Color") {
                    ForEach([("None", nil), ("Lavender", "#6C6DB0"), ("Blue", "#3657D6"), ("Green", "#16803C"), ("Orange", "#B45309"), ("Pink", "#B0306E")], id: \.0) { name, hex in
                        Button(name) { var x = l; x.color = hex; model.workspace.save(x) }
                    }
                }
                Divider()
                Button("Delete list…", role: .destructive) { deleting = l }
            }
        }
        // Drag a list to reorder it or move it between groups (the menu above is the keyboard alternative).
        .modifier(NavDraggable(payload: l.isDefault ? nil : NavDrag.list(l.id), title: l.name))
        // Drop a list here to place it next to this one; on the Mac, drop a task here to move it to this list.
        .dropDestination(for: String.self) { items, _ in
            var handled = false
            for item in items {
                if NavDrag.listId(item) != nil || NavDrag.groupId(item) != nil {
                    handled = model.dropNav(item, on: .list(l.id)) || handled
                } else {
                    #if os(macOS)
                    if var t = model.task(item) { t.listId = l.id; model.workspace.save(t); handled = true }
                    #endif
                }
            }
            return handled
        }
    }

    func groupBlock(_ g: ListGroup, _ counts: [String: Int]) -> some View {
        let its = model.lists(inGroup: g.id)
        let index = model.groups.firstIndex(where: { $0.id == g.id }) ?? 0
        return DisclosureGroup(isExpanded: Binding(get: { !g.collapsed }, set: { model.workspace.setCollapsed(g.id, !$0) })) {
            ForEach(its) { l in listItem(l, counts) }
            if its.isEmpty {
                Text("Drag a list here, or use its menu.").font(.caption).foregroundStyle(p.muted)
                    .frame(minHeight: touch ? Space.touch : 26, alignment: .leading)
            }
        } label: {
            NavRow(symbol: "folder", title: g.name, count: g.collapsed ? its.reduce(0) { $0 + (counts[$1.id] ?? 0) } : 0, touch: touch)
                .contextMenu {
                    Button("Add a list here…") { startNaming(.newList(groupId: g.id)) }
                    Button("Rename…") { startNaming(.rename(id: g.id, title: "Rename group"), g.name) }
                    Button("Move up") { model.stepGroup(g, by: -1) }.disabled(index == 0)
                    Button("Move down") { model.stepGroup(g, by: 1) }.disabled(index >= model.groups.count - 1)
                    Divider()
                    Button("Remove group…", role: .destructive) { removingGroup = g }
                }
                .accessibilityHint(g.collapsed ? "Collapsed group" : "Expanded group")
                .accessibilityIdentifier("nav-group-" + g.id)
                // Drag a group to reorder the groups; drop a list here to move it into this group.
                .modifier(NavDraggable(payload: NavDrag.group(g.id), title: g.name))
                .dropDestination(for: String.self) { items, _ in
                    items.reduce(false) { done, item in model.dropNav(item, on: .group(g.id)) || done }
                }
        }
    }

    // MARK: Shared lists

    /// AL1-SPEC-0010 §3.7: the lists shared with this account, kept apart from My lists. Free with an account; signed
    /// out, a compact sign-in prompt. New shared list, Join with a code and Shared list emails are in the header.
    var sharedLists: some View {
        Section {
            if model.api.signedIn {
                ForEach(model.shared.lists) { l in sharedItem(l) }
                if let invite = model.shared.invite, !model.shared.presentingInvite {
                    Button { model.shared.showInvite(invite) } label: {
                        NavRow(symbol: "envelope.open", title: "Invitation waiting", touch: touch)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("nav-shared-invite")
                    .modifier(RowBackground(selected: false, touch: touch))
                }
                if let status = model.shared.statusLine {
                    Text(status).font(touch ? .footnote : .caption).foregroundStyle(p.muted)
                        .frame(minHeight: touch ? Space.touch : 26, alignment: .leading)
                        .accessibilityIdentifier("nav-shared-status")
                } else if model.shared.lists.isEmpty {
                    Text("Share a list with family and friends, or join one with the code from an invitation.")
                        .font(touch ? .footnote : .caption).foregroundStyle(p.muted)
                        .frame(minHeight: touch ? Space.touch : 26, alignment: .leading)
                }
            } else {
                Button { settings(.account) } label: {
                    Text("**Sign in** to share lists with others. It's free.")
                        .font(touch ? .footnote : .caption).foregroundStyle(p.muted)
                        .frame(maxWidth: .infinity, minHeight: touch ? Space.touch : 26, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Sign in to share lists with others")
                .accessibilityIdentifier("nav-shared-sign-in")
            }
        } header: {
            HStack(spacing: 2) {
                Text("Shared lists").accessibilityAddTraits(.isHeader)
                Spacer()
                if model.api.signedIn {
                    headerButton("plus", "New shared list") { sharedSheet = .create }.accessibilityIdentifier("nav-new-shared")
                    Menu {
                        Button("Join with a code…") { sharedSheet = .join }
                        Button("Shared list emails…") { sharedSheet = .emails }
                        Button("Refresh") { Task { await model.shared.refresh() } }
                    } label: {
                        Image(systemName: "ellipsis.circle").frame(width: touch ? Space.touch : 24, height: touch ? Space.touch : 24)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .foregroundStyle(p.accent)
                    .accessibilityLabel("More shared list actions")
                    .accessibilityIdentifier("nav-shared-more")
                }
            }
        }
    }

    func sharedItem(_ l: SharedList) -> some View {
        let open = model.shared.copies[l.id]?.tasks.filter { SharedListRules.state(of: $0, in: l.mode) != .completed }.count ?? 0
        return item(.shared(l.id), NavRow(symbol: l.muted ? "person.2.slash" : "person.2", title: l.name, count: open, touch: touch)) {
            Button(l.muted ? "Email me about this list" : "Mute emails for this list") { Task { await model.shared.setMuted(l.id, !l.muted) } }
            Divider()
            if l.role == .owner {
                Text("Delete the list from its page")
            } else {
                Button("Leave list…", role: .destructive) { leavingShared = l }
            }
        }
    }

    enum SharedSheet: String, Identifiable {
        case create, join, emails
        var id: String { rawValue }
    }

    // MARK: Rows

    /// A navigable row: selected through the sidebar's selection on the Mac, a button on the iPhone; same context menu.
    @ViewBuilder func item<M: View>(_ source: TaskSource, _ row: NavRow, @ViewBuilder menu: () -> M) -> some View {
        let id: String = {
            switch source {
            case .view(let v): return "nav-view-" + v.key
            case .list(let l): return "nav-list-" + l
            case .shared(let l): return "nav-shared-" + l
            }
        }()
        #if os(macOS)
        Button { open(source) } label: { row.selected(selected == source).modifier(SidebarSelection(selected: selected == source)) }
            .buttonStyle(.plain)
            .accessibilityIdentifier(id)
            .accessibilityAddTraits(selected == source ? .isSelected : [])
            .contextMenu { menu() }
        #else
        Button { open(source) } label: { row }
            .accessibilityIdentifier(id)
            .buttonStyle(.plain)
            .contextMenu { menu() }
            .modifier(RowBackground(selected: selected == source, touch: touch))
        #endif
    }
}

/// One navigation row: icon, name (one line, the full name on hover and for VoiceOver) and open count.
public struct NavRow: View {
    @Environment(\.palette) var p
    let symbol: String
    let title: String
    var count: Int = 0
    var tint: Color?
    let touch: Bool
    var isSelected = false

    /// The selected row's name uses the accent token (Windows `BlueBrush` on `SelectedBrush`).
    func selected(_ on: Bool) -> NavRow { var r = self; r.isSelected = on; return r }

    public var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: touch ? 17 : 15))
                .foregroundStyle(tint ?? p.accent)
                .frame(width: touch ? 26 : 20)
                .accessibilityHidden(true)
            Text(title).appFont(touch ? 17 : 14, isSelected ? .semibold : .regular).foregroundStyle(isSelected ? p.accent : p.text)
                .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
            if count > 0 {
                Text("\(count)").appFont(touch ? 15 : 12).foregroundStyle(tint ?? p.muted).monospacedDigit()
            }
        }
        .frame(minHeight: touch ? Space.touch : 30)
        .contentShape(Rectangle())
        .help(title)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(count > 0 ? "\(title), \(count)" : title)
    }
}

/// The Mac sidebar's selection: the `selected` token as a rounded fill (Windows `SelectedBrush`), in both themes and
/// whether or not the window is active.
struct SidebarSelection: ViewModifier {
    @Environment(\.palette) var p
    let selected: Bool
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 8)
            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(selected ? p.selected : Color.clear))
    }
}

/// Makes a navigation row draggable (lists and groups; nil for the default list, which never moves). The preview is
/// the row's name.
struct NavDraggable: ViewModifier {
    @Environment(\.palette) var p
    let payload: String?
    let title: String
    func body(content: Content) -> some View {
        if let payload {
            content.draggable(payload) {
                Text(title).appFont(14, .medium).foregroundStyle(p.text).padding(.horizontal, 10).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(p.selected))
            }
        } else {
            content
        }
    }
}

struct RowBackground: ViewModifier {
    @Environment(\.palette) var p
    let selected: Bool
    let touch: Bool
    func body(content: Content) -> some View {
        #if os(macOS)
        content
        #else
        content.listRowBackground(selected ? p.selected : p.panel)
        #endif
    }
}

/// Settings → Navigation (AL1-SPEC-0024 §4.2): where each view appears (top, More views or hidden), the order of the
/// top views, lists before views, and a reset. Hidden views always come back here. Kept on this device.
struct NavigationSettings: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model

    var body: some View {
        let nav = model.nav
        let ordered = nav.pinned + SmartView.allCases.filter { !nav.pinned.contains($0) }
        Form {
            Section {
                Text("Choose which views sit at the top of your lists, which wait under More views, and which are hidden. Reorder your lists and groups by dragging them or from their menu. Kept on this device.")
                    .font(.callout).foregroundStyle(p.muted)
            }
            Section("Views") {
                ForEach(ordered) { v in
                    HStack(spacing: 8) {
                        Label(v.title, systemImage: v.symbol)
                        Spacer()
                        if nav.pinned.contains(v) {
                            Button { model.nav = model.nav.movingPinned(v, by: -1) } label: { Image(systemName: "arrow.up") }
                                .buttonStyle(.borderless).disabled(!nav.canMovePinned(v, by: -1)).accessibilityLabel("Move \(v.title) up")
                            Button { model.nav = model.nav.movingPinned(v, by: 1) } label: { Image(systemName: "arrow.down") }
                                .buttonStyle(.borderless).disabled(!nav.canMovePinned(v, by: 1)).accessibilityLabel("Move \(v.title) down")
                        }
                        Picker("Where \(v.title) appears", selection: Binding(get: { model.nav.place(of: v) }, set: { model.nav = model.nav.placing(v, $0) })) {
                            ForEach(NavPrefs.Place.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                        .accessibilityLabel("Where \(v.title) appears")
                    }
                    .accessibilityIdentifier("nav-setting-\(v.key)")
                }
            }
            Section {
                Toggle("Show my lists above the views", isOn: Binding(get: { model.nav.listsFirst }, set: { model.nav.listsFirst = $0 }))
                Button("Reset navigation") { model.nav = .default }
                    .accessibilityIdentifier("nav-reset")
            }
        }
        .formStyle(.grouped)
    }
}
