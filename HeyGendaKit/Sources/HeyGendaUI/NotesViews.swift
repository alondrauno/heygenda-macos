import HeyGendaKit
import PhotosUI
import SwiftUI

public enum NotesScope: Hashable, Sendable {
    case all, favorites, archive, trash
    case folder(String)
}

public enum NoteSort: String, CaseIterable, Identifiable, Sendable {
    case edited = "Last edited", created = "Created", title = "Title"
    public var id: String { rawValue }
}

public extension AppModel {
    func notes(in scope: NotesScope, sort: NoteSort = .edited, tag: String? = nil, query: String = "") -> [Note] {
        var out = notes.filter { n in
            switch scope {
            case .all: return n.trashedUtc == nil && n.archivedUtc == nil
            case .favorites: return n.trashedUtc == nil && n.favorite
            case .archive: return n.trashedUtc == nil && n.archivedUtc != nil
            case .trash: return n.trashedUtc != nil
            case .folder(let id): return n.trashedUtc == nil && n.archivedUtc == nil && n.folderId == id
            }
        }
        if let tag {
            let ids = Set(tagLinks.filter { $0.tagId == tag && $0.objectType == "note" }.map(\.objectRef))
            out = out.filter { ids.contains($0.id) }
        }
        if !query.trimmingCharacters(in: .whitespaces).isEmpty {
            let hits = Set(workspace.store.search(query).filter { $0.kind == .note }.map(\.id))
            out = out.filter { hits.contains($0.id) }
        }
        // Ties (same time) fall back to the title, then the id, so the order never depends on the store's order.
        return out.sorted { a, b in
            if a.pinned != b.pinned { return a.pinned }
            switch sort {
            case .edited:
                let x = a.modifiedUtc ?? .distantPast, y = b.modifiedUtc ?? .distantPast
                if x != y { return x > y }
            case .created:
                let x = a.createdUtc ?? .distantPast, y = b.createdUtc ?? .distantPast
                if x != y { return x > y }
            case .title:
                let c = a.displayTitle.localizedCaseInsensitiveCompare(b.displayTitle)
                if c != .orderedSame { return c == .orderedAscending }
            }
            let t = a.displayTitle.localizedCaseInsensitiveCompare(b.displayTitle)
            return t != .orderedSame ? t == .orderedAscending : a.id < b.id
        }
    }

    func scopeTitle(_ s: NotesScope) -> String {
        switch s {
        case .all: return "All notes"
        case .favorites: return "Favorites"
        case .archive: return "Archive"
        case .trash: return "Trash"
        case .folder(let id): return folders.first { $0.id == id }?.name ?? "Folder"
        }
    }
}

/// The views chooser: All notes, Favorites, folders, Archive, Trash, with counts (NOTE-ORG-02, -06).
public struct NotesScopes: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    @Binding var scope: NotesScope
    @State private var newFolder = false
    @State private var folderName = ""
    @State private var renaming: NoteFolder?
    @State private var deleting: NoteFolder?
    let onPick: () -> Void

    public init(scope: Binding<NotesScope>, onPick: @escaping () -> Void = {}) { _scope = scope; self.onPick = onPick }

    public var body: some View {
        List {
            Section {
                row(.all, "note.text")
                row(.favorites, "star")
            }
            Section("Folders") {
                ForEach(model.folders) { f in
                    row(.folder(f.id), "folder")
                        .contextMenu {
                            Button("Rename") { renaming = f; folderName = f.name }
                            Button("Delete folder (keeps notes)", role: .destructive) { deleting = f }
                        }
                }
                Button { newFolder = true; folderName = "" } label: { Label("New folder", systemImage: "folder.badge.plus") }
                    .buttonStyle(.plain).foregroundStyle(p.accent)
            }
            Section {
                row(.archive, "archivebox")
                row(.trash, "trash")
            }
        }
        .scrollContentBackground(.hidden)
        .alert(renaming == nil ? "New folder" : "Rename folder", isPresented: Binding(get: { newFolder || renaming != nil }, set: { if !$0 { newFolder = false; renaming = nil } })) {
            TextField("Name", text: $folderName)
            Button("Save") {
                if var f = renaming { f.name = folderName.trimmingCharacters(in: .whitespaces); if !f.name.isEmpty { model.workspace.save(f) } }
                else { model.attempt { let f = try model.workspace.addFolder(name: folderName); scope = .folder(f.id) } }
                renaming = nil; newFolder = false
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete the folder “\(deleting?.name ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete folder", role: .destructive) { if let f = deleting { model.workspace.deleteFolder(f.id); if scope == .folder(f.id) { scope = .all } } }
        } message: { Text("Its notes move to All notes.") }
    }

    func row(_ s: NotesScope, _ symbol: String) -> some View {
        let count = model.notes(in: s).count
        return Button { scope = s; onPick() } label: {
            HStack {
                Image(systemName: symbol).frame(width: 24).foregroundStyle(p.accent)
                Text(model.scopeTitle(s)).foregroundStyle(p.text)
                Spacer()
                if count > 0 { Text("\(count)").foregroundStyle(p.muted).monospacedDigit() }
            }
            .frame(minHeight: 40).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(scope == s ? p.selected : p.panel)
        .accessibilityAddTraits(scope == s ? .isSelected : [])
    }
}

/// Notes of one scope: search, sort, tag chips, previews with dates and picture thumbnails.
public struct NotesList: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    let scope: NotesScope
    @Binding var selection: String?
    @State private var sort: NoteSort = .edited
    @State private var tag: String?
    @State private var query = ""
    @State private var confirmEmpty = false
    let compact: Bool

    public init(scope: NotesScope, selection: Binding<String?>, compact: Bool) { self.scope = scope; _selection = selection; self.compact = compact }

    public var body: some View {
        let items = model.notes(in: scope, sort: sort, tag: tag, query: query)
        VStack(spacing: 0) {
            HStack {
                Text(model.scopeTitle(scope)).appFont(compact ? 28 : 22, .bold).foregroundStyle(p.text).accessibilityAddTraits(.isHeader)
                Spacer()
                Menu {
                    Picker("Sort", selection: $sort) { ForEach(NoteSort.allCases) { Text($0.rawValue).tag($0) } }
                    if scope == .trash { Button("Empty Trash…", role: .destructive) { confirmEmpty = true } }
                } label: { Image(systemName: "arrow.up.arrow.down").foregroundStyle(p.text).frame(width: 36, height: 36) }
                    .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Sort notes")
                if scope != .trash && scope != .archive {
                    IconButton("square.and.pencil", label: "New note") { newNote() }
                }
            }
            .padding(.horizontal, compact ? Space.screen : Space.l).padding(.top, compact ? Space.s : Space.l)
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(p.muted)
                TextField("Search notes", text: $query).textFieldStyle(.plain)
            }
            .padding(10).background(RoundedRectangle(cornerRadius: Radius.control).fill(p.raised))
            .padding(.horizontal, compact ? Space.screen - 4 : Space.l).padding(.vertical, Space.s)
            if !model.tags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(model.tags) { t in
                            Button { tag = tag == t.id ? nil : t.id } label: {
                                Text("#" + t.name).font(.caption).padding(.horizontal, 10).padding(.vertical, 5)
                                    .background(Capsule().fill(tag == t.id ? p.selected : p.raised)).foregroundStyle(tag == t.id ? p.accent : p.text)
                            }.buttonStyle(.plain)
                        }
                    }.padding(.horizontal, compact ? Space.screen : Space.l)
                }.padding(.bottom, Space.s)
            }
            if scope == .trash { Text("Notes in Trash are deleted for good after 30 days.").font(.caption).foregroundStyle(p.muted).padding(.bottom, 6) }
            ScrollView {
                LazyVStack(spacing: Space.s) {
                    if items.isEmpty {
                        EmptyState(symbol: scope == .trash ? "trash" : "note.text", title: query.isEmpty ? "No notes" : "No matches",
                                   message: scope == .trash ? "Trash is empty." : query.isEmpty ? "Create a note with the pencil button." : "Try other words.")
                            .padding(.top, 60)
                    }
                    ForEach(items) { n in
                        NoteRow(note: n, selected: selection == n.id)
                            .onTapGesture { selection = n.id }
                            .contextMenu { NoteMenu(note: n) }
                            .accessibilityAction(named: "Open") { selection = n.id }
                    }
                }
                .padding(.horizontal, compact ? Space.screen - 4 : Space.l).padding(.bottom, 40)
            }
        }
        .confirmationDialog("Empty Trash?", isPresented: $confirmEmpty, titleVisibility: .visible) {
            Button("Delete all notes in Trash", role: .destructive) { model.workspace.emptyTrash() }
        } message: { Text("This can't be undone.") }
    }

    func newNote() {
        var folder: String?
        if case .folder(let id) = scope { folder = id }
        let n = model.workspace.addNote(folderId: folder, favorite: scope == .favorites)
        selection = n.id
    }
}

struct NoteRow: View {
    func relative(_ d: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.dateTimeStyle = .named
        return f.localizedString(for: d, relativeTo: max(d, model.now))
    }
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    let note: Note
    let selected: Bool
    var body: some View {
        HStack(alignment: .top, spacing: Space.m) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if note.pinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(p.accent).accessibilityLabel("Pinned") }
                    Text(note.displayTitle).appFont(16, .semibold).foregroundStyle(p.text).lineLimit(1)
                    if note.favorite { Image(systemName: "star.fill").font(.caption).foregroundStyle(p.star).accessibilityLabel("Favorite") }
                }
                let preview = NoteRules.preview(note)
                if !preview.isEmpty { Text(preview).appFont(14).foregroundStyle(p.muted).lineLimit(2) }
                HStack(spacing: 6) {
                    if let m = note.modifiedUtc { Text(relative(m)).font(.caption).foregroundStyle(p.muted) }
                    ForEach(model.tags(on: "note", note.id).prefix(3)) { t in Text("#" + t.name).font(.caption).foregroundStyle(p.accent) }
                }
            }
            Spacer(minLength: 0)
            if let sha = note.assets.first, let data = model.workspace.blobData(.notePicture, sha), let img = PlatformImage.from(data) {
                img.resizable().aspectRatio(contentMode: .fill).frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.chip)).accessibilityHidden(true)
            }
        }
        .padding(Space.m)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(selected ? p.selected : p.panel))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

extension PlatformImage {
    static func from(_ data: Data) -> Image? {
        #if canImport(UIKit)
        return UIImage(data: data).map { Image(uiImage: $0) }
        #else
        return NSImage(data: data).map { Image(nsImage: $0) }
        #endif
    }
}

struct NoteMenu: View {
    @Environment(AppModel.self) var model
    let note: Note
    var body: some View {
        if note.trashedUtc != nil {
            Button("Restore") { model.workspace.setTrashed(note.id, false) }
            Button("Delete permanently", role: .destructive) { model.workspace.deleteNotePermanently(note.id) }
        } else {
            Button(note.favorite ? "Remove from Favorites" : "Add to Favorites") { var n = note; n.favorite.toggle(); model.workspace.save(n) }
            Button(note.pinned ? "Unpin" : "Pin") { var n = note; n.pinned.toggle(); model.workspace.save(n) }
            Button(note.archivedUtc == nil ? "Archive" : "Unarchive") { model.workspace.setArchived(note.id, note.archivedUtc == nil) }
            Menu("Move to folder") {
                Button("No folder") { var n = note; n.folderId = nil; model.workspace.save(n) }
                ForEach(model.folders) { f in Button(f.name) { var n = note; n.folderId = f.id; model.workspace.save(n) } }
            }
            ShareLink(item: note.displayTitle + "\n\n" + note.body) { Label("Share as text", systemImage: "square.and.arrow.up") }
            Divider()
            Button("Move to Trash", role: .destructive) { model.trash(note) }
        }
    }
}

/// One note: the shared editor, link chips, tags, conflict banner and actions.
public struct NoteScreen: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    @Environment(\.scenePhase) var phase
    let noteId: String
    @State private var editor: EditorController?
    @State private var showTags = false
    @State private var showLink = false
    @State private var pickingPhoto = false
    @State private var photo: PhotosPickerItem?
    @State private var pickingFile = false
    @State private var comparing: SyncIssue?
    @State private var confirmDelete = false
    let touch: Bool

    public init(noteId: String, touch: Bool) { self.noteId = noteId; self.touch = touch }

    public var body: some View {
        if let note = model.note(noteId) {
            VStack(spacing: 0) {
                if let issue = model.syncIssues.first(where: { $0.kind == .note && ($0.objectId == note.id || $0.copyId == note.id) && $0.copyId != nil }) {
                    HStack {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(p.star)
                        Text("This note was changed on two devices.").font(.subheadline).foregroundStyle(p.text)
                        Spacer()
                        Button("Compare") { comparing = issue }.buttonStyle(.borderedProminent).tint(p.brand)
                    }
                    .padding(Space.m).background(p.raised)
                }
                if !note.links.isEmpty || !model.tags(on: "note", note.id).isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(note.links, id: \.self) { link in linkChip(note, link) }
                            ForEach(model.tags(on: "note", note.id)) { t in TagChip(t) { model.workspace.unassign(tagId: t.id, objectType: "note", ref: note.id) } }
                        }
                        .padding(.horizontal, Space.l).padding(.vertical, 6)
                    }
                }
                if let problem = model.notesProblem {
                    // Notes cannot start (T21): say so instead of an empty editor; To-do is not affected.
                    EmptyState(symbol: "exclamationmark.triangle", title: "Notes could not start", message: problem)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityIdentifier("notes-problem")
                } else if let editor {
                    EditorWebView(controller: editor)
                        .background(p.chrome)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(p.chrome)
            .toolbar { toolbar(note) }
            .onAppear { setUp(note) }
            .onChange(of: noteId) { old, new in
                Task { await editor?.flush(); if let n = model.note(new) { editor?.open(n) } }
            }
            .onChange(of: model.palette.isDark) { _, dark in editor?.setTheme(dark: dark) }
            .onChange(of: phase) { _, ph in if ph != .active { Task { await editor?.flush() } } }
            .onDisappear { Task { await editor?.flush() } }
            .sheet(isPresented: $showTags) { TagPicker(objectType: "note", ref: note.id) }
            .sheet(isPresented: $showLink) { LinkPicker(noteId: note.id) }
            .sheet(item: $comparing) { issue in NoteConflictView(issue: issue) }
            .photosPicker(isPresented: $pickingPhoto, selection: $photo, matching: .images)
            .onChange(of: photo) { _, item in
                guard let item else { return }
                Task { if let data = try? await item.loadTransferable(type: Data.self) { editor?.insertPicture(data, name: "Picture") }; photo = nil }
            }
            .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.image]) { result in
                guard case .success(let url) = result else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) { editor?.insertPicture(data, name: url.lastPathComponent) }
            }
            .confirmationDialog("Delete this note permanently?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete permanently", role: .destructive) { model.workspace.deleteNotePermanently(note.id) }
            } message: { Text("This can't be undone.") }
        } else {
            EmptyState(symbol: "note.text", title: "No note selected", message: "Choose a note or create a new one.")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    func setUp(_ note: Note) {
        if editor == nil {
            let c = EditorController(model: model, touch: touch)
            c.onPickImage = { [touch] in if touch { pickingPhoto = true } else { pickingFile = true } }
            editor = c
            // Turning Notes off saves what is typed here first (T10).
            model.saveOpenNote = { [weak c] in await c?.flush() }
        }
        editor?.open(note)
    }

    func linkChip(_ note: Note, _ link: NoteLink) -> some View {
        let available: Bool
        let title: String
        switch link.type {
        case "task": available = model.task(link.id) != nil; title = model.task(link.id)?.title ?? link.label ?? "Task"
        case "event": available = model.event(link.id) != nil; title = model.event(link.id)?.title ?? link.label ?? "Event"
        default: available = false; title = link.label ?? link.type.capitalized
        }
        return HStack(spacing: 4) {
            Button {
                if link.type == "task" { model.route = .task(link.id) } else if link.type == "event" { model.route = .event(link.id) }
            } label: {
                Label(available ? title : title + " (unavailable)", systemImage: link.type == "task" ? "checklist" : link.type == "event" ? "calendar" : "link")
                    .font(.caption).foregroundStyle(available ? p.accent : p.muted)
            }
            .buttonStyle(.plain).disabled(!available)
            Button { model.workspace.unlink(noteId: note.id, type: link.type, id: link.id) } label: { Image(systemName: "xmark").appFont(9, .bold) }
                .buttonStyle(.plain).foregroundStyle(p.muted).accessibilityLabel("Remove link to \(title)")
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Capsule().fill(p.raised))
    }

    @ToolbarContentBuilder func toolbar(_ note: Note) -> some ToolbarContent {
        ToolbarItemGroup {
            if note.trashedUtc != nil {
                Button("Restore") { model.workspace.setTrashed(note.id, false) }
                Button(role: .destructive) { confirmDelete = true } label: { Label("Delete permanently", systemImage: "trash") }
            } else {
                Button { var n = note; n.favorite.toggle(); model.workspace.save(n) } label: {
                    Label(note.favorite ? "Remove from Favorites" : "Add to Favorites", systemImage: note.favorite ? "star.fill" : "star")
                }
                Menu {
                    Button { showTags = true } label: { Label("Tags", systemImage: "tag") }
                    Button { showLink = true } label: { Label("Link a task or event", systemImage: "link") }
                    Button { if touch { pickingPhoto = true } else { pickingFile = true } } label: { Label("Add picture", systemImage: "photo") }
                    Divider()
                    NoteMenu(note: note)
                } label: { Label("More", systemImage: "ellipsis.circle") }
            }
        }
    }
}

/// Link a task or an event to a note (NOTE-LINK-01).
struct LinkPicker: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    @Environment(\.dismiss) var dismiss
    let noteId: String
    @State private var query = ""
    var body: some View {
        let q = query.lowercased()
        NavigationStack {
            List {
                Section("Tasks") {
                    ForEach(model.tasks.filter { !$0.completed && (q.isEmpty || $0.title.lowercased().contains(q)) }.prefix(30)) { t in
                        Button { model.workspace.link(noteId: noteId, to: NoteLink(type: "task", id: t.id, label: t.title)); dismiss() } label: { Label(t.title, systemImage: "checklist") }
                    }
                }
                Section("Events") {
                    ForEach(model.events.filter { q.isEmpty || $0.title.lowercased().contains(q) }.prefix(30)) { e in
                        Button { model.workspace.link(noteId: noteId, to: NoteLink(type: "event", id: e.id, label: e.title)); dismiss() } label: { Label(e.title, systemImage: "calendar") }
                    }
                }
            }
            .searchable(text: $query)
            .navigationTitle("Link a task or event")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .frame(minWidth: 360, minHeight: 420)
    }
}

/// Compare two versions of a note and keep either, combine both, or keep both (NOTE-SYNC-04/05).
public struct NoteConflictView: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    @Environment(\.dismiss) var dismiss
    let issue: SyncIssue

    public init(issue: SyncIssue) { self.issue = issue }

    public var body: some View {
        let other = model.note(issue.objectId)
        let mine = issue.copyId.flatMap { model.note($0) }
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Lines only on the other device are marked “−”, lines only here are marked “+”.").font(.caption).foregroundStyle(p.muted).padding(.bottom, Space.s)
                    ForEach(Array(NoteMerge.diffLines(other: other?.body ?? "", mine: mine?.body ?? "").enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .top, spacing: 6) {
                            Text(line.side == .onlyOther ? "−" : line.side == .onlyMine ? "+" : " ").monospaced().foregroundStyle(p.muted)
                            Text(line.text.isEmpty ? " " : line.text).foregroundStyle(p.text)
                        }
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(line.side == .onlyOther ? p.overdue.opacity(0.15) : line.side == .onlyMine ? p.task.opacity(0.15) : .clear)
                        .accessibilityLabel((line.side == .onlyOther ? "Only on the other device: " : line.side == .onlyMine ? "Only on this device: " : "") + line.text)
                    }
                }
                .padding(Space.l)
            }
            .navigationTitle("Compare versions")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: Space.s) {
                    Button("Keep the other device's version") { resolve(.keepOther, other, mine) }
                    Button("Keep this device's version") { resolve(.keepMine, other, mine) }
                    Button("Combine both") { resolve(.combine, other, mine) }
                    Button("Keep both notes") { resolve(.keepBoth, other, mine) }
                }
                .buttonStyle(.bordered)
                .padding()
                .disabled(other == nil || mine == nil)
            }
        }
        .frame(minWidth: 420, minHeight: 480)
    }

    func resolve(_ choice: NoteConflictChoice, _ other: Note?, _ mine: Note?) {
        guard var o = other, let m = mine else { return }
        switch choice {
        case .keepOther: model.workspace.setTrashed(m.id, true)
        case .keepMine:
            o.doc = m.doc; o.body = m.body; o.title = NoteMerge.originalTitle(m.title); o.assets = m.assets
            model.workspace.save(o); model.workspace.setTrashed(m.id, true)
        case .combine:
            o.doc = NoteMerge.combineDocuments(other: o.doc, otherText: o.body, mine: m.doc, mineText: m.body)
            o.body = NoteMerge.combineText(other: o.body, mine: m.body)
            o.assets = Array(Set(o.assets + m.assets)).sorted()
            model.workspace.save(o); model.workspace.setTrashed(m.id, true)
        case .keepBoth: break
        }
        model.workspace.store.dismissIssue(issue)
        dismiss()
    }
}
