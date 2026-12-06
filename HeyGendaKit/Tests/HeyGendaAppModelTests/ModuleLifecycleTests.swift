import Foundation
import Testing
import HeyGendaKit
@testable import HeyGendaUI

/// Optional modules on the app model of the Mac (Todo-first desktop spec §11): T10 saving before Notes is turned off,
/// T12 the choice across a restart, T20 no Notes work while Notes is off, T21 Notes that cannot start leave To-do
/// working and say so. Each test has its own temporary data folder and preferences; nothing is synced.
@MainActor
@Suite("Optional modules on the app model", .serialized)
struct ModuleLifecycleTests {
    final class Box<T> { var value: T; init(_ value: T) { self.value = value } }

    static func folder() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("heygenda-module-tests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func prefs() -> UserDefaults { UserDefaults(suiteName: "heygenda.module.tests.\(UUID().uuidString)")! }

    static func model(root: URL, prefs: UserDefaults, features: FeatureState? = nil, editor: URL? = NotesEditorFiles.bundled) -> AppModel {
        AppModel(root: root, environment: .current(platform: "macos"), secrets: MemorySecrets(), prefs: prefs, features: features,
                 notesEditorDirectory: editor)
    }

    @Test func t10_turningNotesOffSavesTheOpenNoteFirst() async {
        let prefs = Self.prefs()
        let model = Self.model(root: Self.folder(), prefs: prefs)
        #expect(model.features == .todoOnly(.default), "a new installation starts with To-do only")
        await model.switchModule(.notes, on: true)
        #expect(model.notesOn)
        let note = model.workspace.addNote(title: "Draft")
        let notesOnWhileSaving = Box<Bool?>(nil)
        let saves = Box(0)
        // What the notes editor does when asked to save: its unsaved text goes to the store.
        model.saveOpenNote = { [model] in
            saves.value += 1
            notesOnWhileSaving.value = model.notesOn
            guard var edited = model.workspace.note(note.id) else { return }
            edited.title = "Typed just before Notes was turned off"
            model.workspace.save(edited)
        }

        await model.switchModule(.notes, on: false)

        #expect(saves.value == 1)
        #expect(notesOnWhileSaving.value == true, "saved while Notes was still on")
        #expect(!model.notesOn)
        #expect(model.workspace.note(note.id)?.title == "Typed just before Notes was turned off")
        #expect(FeatureStore(prefs: prefs).load().state == FeatureState(mail: false, notes: false, origin: .settings))

        // Turning Mail on or off never asks the notes editor to save.
        await model.switchModule(.mail, on: true)
        #expect(saves.value == 1)
    }

    @Test func t12_theChoiceSurvivesARestart() async {
        let root = Self.folder(), prefs = Self.prefs()
        let first = Self.model(root: root, prefs: prefs)
        await first.switchModule(.notes, on: true)
        let second = Self.model(root: root, prefs: prefs)
        #expect(second.notesOn && !second.mailOn)
        #expect(second.features.origin == .settings)
        await second.switchModule(.notes, on: false)
        let third = Self.model(root: root, prefs: prefs)
        #expect(!third.notesOn && !third.mailOn)
    }

    @Test func t20_oldTrashIsEmptiedOnlyWhileNotesIsOn() {
        let root = Self.folder()
        let setup = Self.model(root: root, prefs: Self.prefs(), features: .todoOnly(.session))
        var old = setup.workspace.addNote(title: "In Trash for 40 days")
        old.trashedUtc = Date().addingTimeInterval(-40 * 86_400)
        setup.workspace.save(old)

        let off = Self.model(root: root, prefs: Self.prefs(), features: .todoOnly(.session))
        #expect(off.workspace.note(old.id) != nil, "Notes off: the Trash is left alone")

        let on = Self.model(root: root, prefs: Self.prefs(), features: FeatureState(mail: false, notes: true, origin: .session))
        #expect(on.workspace.note(old.id) == nil, "Notes on: notes older than 30 days in Trash are removed at start")
    }

    @Test func t21_notesThatCannotStartLeaveTodoWorkingAndSaySo() throws {
        let damaged = Self.folder() // an app whose note editor files are missing
        let model = Self.model(root: Self.folder(), prefs: Self.prefs(), features: FeatureState(mail: false, notes: true, origin: .session), editor: damaged)
        let problem = try #require(model.notesProblem)
        #expect(problem.hasPrefix("Notes could not start: the note editor file editor.html is missing."))
        #expect(problem.contains("turn Notes off in Settings → Features"))

        let task = try model.workspace.addTask(title: "To-do still works")
        model.reload()
        #expect(model.tasks.contains { $0.id == task.id })

        // Nothing to tell while Notes is off, and the real app has its editor.
        #expect(Self.model(root: Self.folder(), prefs: Self.prefs(), features: .todoOnly(.session), editor: damaged).notesProblem == nil)
        #expect(Self.model(root: Self.folder(), prefs: Self.prefs(), features: FeatureState(mail: false, notes: true, origin: .session)).notesProblem == nil)
        #expect(NotesEditorFiles.problem(in: nil) != nil)
    }
}
