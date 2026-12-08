import HeyGendaKit
import SwiftUI

// AL1-SPEC-0024 §4 "Navigation: personal lists first" for the Apple clients: the pinned views (My Day, Important and
// Planned by default), My lists with groups, Shared lists, Plan for me, and More views (collapsed) for the other views.
// Views are pinned, moved and hidden from their context menu; lists and groups are renamed, moved up or down and moved
// into or out of groups from theirs (the menu is the keyboard and pointer alternative to drag and drop). Hidden views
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
            Button("Move its tasks to Tasks and delete") { if let d = deleting { model.attempt { try model.workspace.deleteList(d.id, moveTasksToDefault: true) } } }
            Button("Delete the list and its tasks", role: .destructive) { if let d = deleting { model.attempt { try model.workspace.deleteList(d.id, moveTasksToDefault: false) } } }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: { Text("Moving the tasks to Tasks is recommended.") }
        .confirmationDialog("Remove the group “\(removingGroup?.name ?? "")”?", isPresented: Binding(get: { removingGroup != nil }, set: { if !$0 { removingGroup = nil } }), titleVisibility: .visible) {
            Button("Remove group (keep its lists)", role: .destructive) { if let g = removingGroup { model.workspace.deleteGroup(g.id) } }
            Button("Cancel", role: .cancel) { removingGroup = nil }
        } message: { Text("Its lists stay and move out of the group.") }
    }

    @ViewBuilder func navList<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        #if os(macOS)
        List(selection: Binding(get: { selected }, set: { if let s = $0 { open(s) } })) { content() }
            .listStyle(.sidebar)
        #else
        List { content() }
            .listStyle(.insetGrouped)
        #endif
    }

    func commitName() {
        guard let n = naming else { return }
        let name = nameText
        naming = nil
        model.attempt {
            switch n {
            case .newList(let groupId):
                let l = try model.workspace.addList(name: name, groupId: groupId)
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
        #if os(macOS)
        // Drag a task onto a list to move it there.
        .dropDestination(for: String.self) { ids, _ in
            for id in ids { if var t = model.task(id) { t.listId = l.id; model.workspace.save(t) } }
            return !ids.isEmpty
        }
        #endif
    }

    func groupBlock(_ g: ListGroup, _ counts: [String: Int]) -> some View {
        let its = model.lists(inGroup: g.id)
        let index = model.groups.firstIndex(where: { $0.id == g.id }) ?? 0
        return DisclosureGroup(isExpanded: Binding(get: { !g.collapsed }, set: { model.workspace.setCollapsed(g.id, !$0) })) {
            ForEach(its) { l in listItem(l, counts) }
            if its.isEmpty {
                Text("Move a list here from its menu.").font(.caption).foregroundStyle(p.muted)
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
        }
    }

    // MARK: Shared lists

    /// Shared lists live in the Hey Genda cloud; these apps do not open them yet. Entitlements are unchanged: a compact
    /// sign-in prompt when signed out, a pointer to the web app when signed in.
    var sharedLists: some View {
        Section {
            if model.api.signedIn {
                Text("Lists shared with you open in Hey Genda on the web.")
                    .font(touch ? .footnote : .caption).foregroundStyle(p.muted)
                    .frame(minHeight: touch ? Space.touch : 26, alignment: .leading)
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
            Text("Shared lists").accessibilityAddTraits(.isHeader)
        }
    }

    // MARK: Rows

    /// A navigable row: selected through the sidebar's selection on the Mac, a button on the iPhone; same context menu.
    @ViewBuilder func item<M: View>(_ source: TaskSource, _ row: NavRow, @ViewBuilder menu: () -> M) -> some View {
        let id: String = {
            switch source {
            case .view(let v): return "nav-view-" + v.key
            case .list(let l): return "nav-list-" + l
            }
        }()
        #if os(macOS)
        row.accessibilityIdentifier(id).tag(source).contextMenu { menu() }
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

    public var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: touch ? 17 : 15))
                .foregroundStyle(tint ?? p.accent)
                .frame(width: touch ? 26 : 20)
                .accessibilityHidden(true)
            Text(title).appFont(touch ? 17 : 14).foregroundStyle(p.text).lineLimit(1).truncationMode(.tail)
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
                Text("Choose which views sit at the top of your lists, which wait under More views, and which are hidden. Reorder your lists and groups from their menu. Kept on this device.")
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
