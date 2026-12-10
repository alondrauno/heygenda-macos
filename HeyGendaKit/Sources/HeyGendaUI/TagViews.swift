import HeyGendaKit
import SwiftUI

/// Find, check or uncheck, and create a tag from what was typed (TAG-02).
public struct TagPicker: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    @Environment(\.dismiss) var dismiss
    let objectType: String
    let ref: String
    @State private var query = ""

    public init(objectType: String, ref: String) { self.objectType = objectType; self.ref = ref }

    public var body: some View {
        let assigned = Set(model.tags(on: objectType, ref).map(\.id))
        let key = TagRules.nameKey(query)
        let shown = model.tags.filter { key.isEmpty || $0.nameKey.contains(key) }
        NavigationStack {
            List {
                if !query.trimmingCharacters(in: .whitespaces).isEmpty, !model.tags.contains(where: { $0.nameKey == key }) {
                    Button { model.attempt { let t = try model.workspace.createTag(name: query); try model.assignTag(t.id, objectType: objectType, ref: ref); query = "" } } label: {
                        Label("Create “\(query.trimmingCharacters(in: .whitespaces))”", systemImage: "plus")
                    }
                }
                ForEach(shown) { tag in
                    let on = assigned.contains(tag.id)
                    Button {
                        if on { model.workspace.unassign(tagId: tag.id, objectType: objectType, ref: ref) }
                        else { model.attempt { try model.assignTag(tag.id, objectType: objectType, ref: ref) } }
                    } label: {
                        HStack {
                            Circle().fill(p.tag(tag.color)).frame(width: 10, height: 10)
                            Text(tag.name).foregroundStyle(p.text)
                            Spacer()
                            if on { Image(systemName: "checkmark").foregroundStyle(p.accent) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
                if model.tags.isEmpty && query.isEmpty {
                    Text("Type a name to create your first tag.").foregroundStyle(p.muted)
                }
            }
            .searchable(text: $query, prompt: "Find or create a tag")
            .navigationTitle("Tags")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .frame(minWidth: 320, minHeight: 360)
    }
}

/// Settings → Tags: add, rename, color, delete (with usage in words); deleting keeps the items (TAG-04).
public struct TagsSettings: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    @State private var newName = ""
    @State private var renaming: Tag?
    @State private var renameText = ""
    @State private var deleting: Tag?
    @State private var showing: Tag?

    public init() {}

    public var body: some View {
        List {
            Section {
                HStack {
                    TextField("New tag", text: $newName).onSubmit { model.attempt { _ = try model.workspace.createTag(name: newName); newName = "" } }
                        .accessibilityLabel("New tag name")
                    Button("Add") { model.attempt { _ = try model.workspace.createTag(name: newName); newName = "" } }.disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            Section("\(model.tags.count) of \(TagRules.maxTags) tags") {
                ForEach(model.tags) { tag in
                    HStack {
                        Circle().fill(p.tag(tag.color)).frame(width: 10, height: 10).accessibilityHidden(true)
                        VStack(alignment: .leading) {
                            Text(tag.name).foregroundStyle(p.text)
                            Text(TagRules.describeUsage(model.workspace.usage(of: tag.id))).font(.caption).foregroundStyle(p.muted)
                        }
                        Spacer()
                        Menu {
                            Button("Show items") { showing = tag }
                            Button("Rename") { renaming = tag; renameText = tag.name }
                            Menu("Color") {
                                Button("None") { model.workspace.setTagColor(tag.id, nil) }
                                ForEach(TagRules.colors, id: \.self) { c in Button(c.capitalized) { model.workspace.setTagColor(tag.id, c) } }
                            }
                            Button("Delete…", role: .destructive) { deleting = tag }
                        } label: { Image(systemName: "ellipsis.circle").foregroundStyle(p.muted) }
                            .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Actions for tag \(tag.name)")
                    }
                }
            }
        }
        .navigationTitle("Tags")
        .alert("Rename tag", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Save") { if let t = renaming { model.attempt { try model.workspace.renameTag(t.id, to: renameText) } } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete the tag “\(deleting?.name ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete tag", role: .destructive) { if let t = deleting { model.workspace.deleteTag(t.id) } }
        } message: {
            Text("It is removed from \(TagRules.describeUsage(model.workspace.usage(of: deleting?.id ?? "")).lowercased()). The items themselves are kept.")
        }
        .sheet(item: $showing) { tag in TagItemsView(tag: tag) }
    }
}

/// Everything with a tag across To-do, Notes and Calendar (TAG-05).
struct TagItemsView: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    @Environment(\.dismiss) var dismiss
    let tag: Tag
    var body: some View {
        let links = model.tagLinks.filter { $0.tagId == tag.id }
        NavigationStack {
            List {
                ForEach(links) { l in
                    switch l.objectType {
                    case "task": if let t = model.task(l.objectRef) { Button { model.route = .task(t.id); dismiss() } label: { Label(t.title, systemImage: "checklist") } }
                    case "note": if model.notesOn, let n = model.note(l.objectRef) { Button { model.route = .note(n.id); dismiss() } label: { Label(n.displayTitle, systemImage: "note.text") } }
                    case "event": if let e = model.event(l.objectRef) { Button { model.route = .event(e.id); dismiss() } label: { Label(e.title, systemImage: "calendar") } }
                    case "mail": Label("A message in the Windows app", systemImage: "envelope").foregroundStyle(p.muted)
                    default: EmptyView()
                    }
                }
                if links.isEmpty { Text("Nothing has this tag yet.").foregroundStyle(p.muted) }
            }
            .navigationTitle("#" + tag.name)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .frame(minWidth: 320, minHeight: 360)
    }
}
