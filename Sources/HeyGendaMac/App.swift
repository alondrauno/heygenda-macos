import HeyGendaKit
import HeyGendaUI
import AppKit
import SwiftUI
import UserNotifications
import WebKit

/// Launch options. HEYGENDA_FIXTURES=1 runs on deterministic synthetic data in a temporary folder with a fixed clock and
/// in-memory secrets (UI tests and screenshots); it never touches the user's data or Keychain.
struct LaunchOptions {
    let fixtures: Bool
    let theme: ThemeMode?
    let module: Module?
    let select: String?
    let screenshot: URL?
    let size: CGSize
    let settingsPage: SettingsPage?
    /// HEYGENDA_FEATURES=todo|mail|notes (comma separated): the modules of a fixtures run. Fixtures show all by default.
    let features: FeatureState?
    /// HEYGENDA_PROFILE=<name> (letters, digits, dashes): a clean first launch for UI tests, with empty data and
    /// preferences of its own under that name, so a test can start the same profile again (restart). Never the user's.
    let profile: String?
    /// HEYGENDA_STORE=1 with fixtures: App Store screenshot preparation (AL1-SPEC-0026 BRAND-16) hides the Dev badge,
    /// a legitimate capture configuration only; every other run, including all docs screenshots, shows it.
    let store: Bool

    /// Read from the environment (HEYGENDA_*), never from arguments: AppKit opens bare arguments as documents.
    static let current: LaunchOptions = {
        let env = ProcessInfo.processInfo.environment.filter { !$0.value.isEmpty }
        let size = env["HEYGENDA_SIZE"].map { $0.split(separator: "x").compactMap { Double($0) } }.flatMap { $0.count == 2 ? CGSize(width: $0[0], height: $0[1]) : nil }
        return LaunchOptions(fixtures: env["HEYGENDA_FIXTURES"] == "1", theme: env["HEYGENDA_THEME"].flatMap { ThemeMode(rawValue: $0.capitalized) },
                             module: env["HEYGENDA_MODULE"].flatMap { m in Module.allCases.first { $0.rawValue.lowercased().hasPrefix(m.lowercased()) } },
                             select: env["HEYGENDA_SELECT"], screenshot: env["HEYGENDA_SCREENSHOT"].map { URL(fileURLWithPath: $0) },
                             size: size ?? CGSize(width: 1440, height: 900),
                             settingsPage: env["HEYGENDA_SETTINGS"].flatMap { s in SettingsPage.allCases.first { $0.rawValue.lowercased().hasPrefix(s.lowercased()) } },
                             features: env["HEYGENDA_FEATURES"].flatMap { FeatureFile.parseModuleList($0, origin: .session) },
                             profile: env["HEYGENDA_PROFILE"].flatMap { $0.range(of: "^[A-Za-z0-9-]{1,64}$", options: .regularExpression) != nil ? $0 : nil },
                             store: env["HEYGENDA_STORE"] == "1" && env["HEYGENDA_FIXTURES"] == "1")
    }()
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    static var model: AppModel!
    func applicationWillFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.regular)
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.activate()
        if Bundle.main.bundleIdentifier != nil { UNUserNotificationCenter.current().delegate = self }
        if LaunchOptions.current.screenshot != nil { Screenshotter.schedule() }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let route = response.notification.request.content.userInfo["route"] as? String
        await MainActor.run { if let route, let url = URL(string: route) { AppDelegate.open(url) } }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .sound] }

    /// Deep links alondra1://task|note|event/{id} (SHELL-NAV-03), and shared-list invitations
    /// (heygenda://shared/join#<code>, also the legacy schemes): previewed in the app, never joined by the link alone.
    static func open(_ url: URL) {
        if model.openLink(url) { return }
        let id = url.lastPathComponent
        switch url.host {
        case "task": model.route = .task(id)
        case "note": model.route = .note(id)
        case "event": model.route = .event(id)
        default: break
        }
    }
}

@main
struct HeyGendaMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @State private var model: AppModel
    @State private var shell: ShellState
    let contacts: ContactsSource

    init() {
        let options = LaunchOptions.current
        let model: AppModel
        if options.fixtures {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("heygenda-fixtures-\(UUID().uuidString)")
            let prefs = UserDefaults(suiteName: "heygenda.fixtures.\(UUID().uuidString)")!
            prefs.set(true, forKey: "onboarded")
            prefs.set(2, forKey: "firstWeekday")
            prefs.set(true, forKey: "use24h")
            model = AppModel(root: root, environment: .current(platform: "macos"), secrets: MemorySecrets(), prefs: prefs, now: { Fixtures.now }, zone: Fixtures.zone,
                             features: options.features ?? FeatureState(mail: true, notes: true, origin: .session))
            Fixtures.seed(model.workspace)
            model.reload()
            contacts = FixtureContacts(Fixtures.contacts)
        } else if let profile = options.profile {
            // The real first-run decision (FeatureBootstrap) on empty storage; in-memory secrets, no device contacts.
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("heygenda-uitest-\(profile)")
            let prefs = UserDefaults(suiteName: "heygenda.uitest.\(profile)")!
            model = AppModel(root: root, environment: .current(platform: "macos"), secrets: MemorySecrets(), prefs: prefs)
            contacts = FixtureContacts([])
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Alondra1 Dev")
            model = AppModel(root: support, environment: .current(platform: "macos"), secrets: KeychainSecrets(service: "com.alondra1.mac.dev"))
            contacts = AppleContacts()
        }
        if let t = options.theme { model.theme = t }
        _model = State(initialValue: model)
        AppDelegate.model = model
        let s = ShellState()
        if let m = options.module { s.module = m }
        s.settingsPage = options.settingsPage
        if let sel = options.select {
            if sel.hasPrefix("search:") { s.search = String(sel.dropFirst(7)) }
            else if let t = model.tasks.first(where: { $0.title == sel }) { s.taskSelection = t.id; s.source = t.myDayDate == model.today ? .view(.myDay) : .list(t.listId) }
            else if let n = model.notes.first(where: { $0.title == sel }) { s.noteSelection = n.id }
            else if let src = SmartView.allCases.first(where: { $0.title == sel }) { s.source = .view(src) }
        }
        _shell = State(initialValue: s)
    }

    var body: some Scene {
        WindowGroup("Hey Genda", id: "main") {
            Group {
                MacShell(contacts: contacts)
            }
            .environment(model)
            .environment(shell)
            .frame(minWidth: 960, minHeight: 600)
            .onOpenURL { AppDelegate.open($0) }
            .background(WindowConfigurator(size: LaunchOptions.current.screenshot != nil ? LaunchOptions.current.size : nil))
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
        .commands { AppCommands(model: model, shell: shell) }

        Settings {
            SettingsView(compact: false)
                .environment(model)
                .environment(\.palette, model.palette)
                .preferredColorScheme(model.theme.colorScheme)
                .frame(minWidth: 720, minHeight: 520)
        }
    }
}

/// Menu bar commands and keyboard shortcuts.
struct AppCommands: Commands {
    let model: AppModel
    let shell: ShellState
    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Task") {
                shell.module = .todo
                if let t = model.addTask("New task", in: shell.source) { shell.taskSelection = t.id }
            }.keyboardShortcut("n")
            if model.notesOn {
                Button("New Note") { shell.module = .notes; shell.noteSelection = model.workspace.addNote().id }.keyboardShortcut("n", modifiers: [.command, .shift])
            }
            Button("New List") { model.attempt { let l = try model.addList(name: "Untitled list"); shell.module = .todo; shell.source = .list(l.id) } }
                .keyboardShortcut("l", modifiers: [.command, .shift])
            Button("Plan for Me…") { shell.showPlan = true }.keyboardShortcut("p", modifiers: [.command, .shift])
        }
        CommandGroup(after: .textEditing) {
            Button("Search") { shell.focusSearch = true }.keyboardShortcut("e")
        }
        CommandMenu("Go") {
            ForEach(Module.visible(model)) { m in Button(m.rawValue) { shell.module = m }.keyboardShortcut(m.shortcut(model)) }
            Divider()
            Button("My Day") { shell.module = .todo; shell.source = .view(.myDay) }.keyboardShortcut("d", modifiers: [.command, .option])
            Button("Planned") { shell.module = .todo; shell.source = .view(.planned) }.keyboardShortcut("p", modifiers: [.command, .option])
            Divider()
            // Keyboard alternative to dragging lists (AL1-SPEC-0024 §4.2): moves the open list within its group.
            Button("Move List Up") { if case .list(let id) = shell.source, let l = model.list(id) { model.stepList(l, by: -1) } }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            Button("Move List Down") { if case .list(let id) = shell.source, let l = model.list(id) { model.stepList(l, by: 1) } }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
        }
        CommandMenu("Task") {
            Button("Complete") { if let id = shell.taskSelection, let t = model.task(id) { model.complete(t) } }.keyboardShortcut(.return, modifiers: .command)
            Button("Mark Important") { if let id = shell.taskSelection { model.workspace.toggleImportant(id) } }.keyboardShortcut("i", modifiers: [.command, .shift])
            Button("Add to My Day") { if let id = shell.taskSelection { model.workspace.toggleMyDay(id) } }.keyboardShortcut("t", modifiers: [.command, .shift])
            Divider()
            Button("Undo Last Action") { model.undo?.undo(); model.undo = nil }.keyboardShortcut("z", modifiers: [.command, .option])
        }
        CommandMenu("Sync") {
            Button("Sync Now") { Task { await model.syncNow() } }.keyboardShortcut("r")
        }
    }
}

/// Window chrome: transparent title bar with the native controls over the app header; fixed size for screenshots.
struct WindowConfigurator: NSViewRepresentable {
    let size: CGSize?
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async {
            guard let w = v.window else { return }
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.styleMask.insert(.fullSizeContentView)
            w.tabbingMode = .disallowed
            if let size { w.setContentSize(size); w.center() }
        }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// Captures the running app's own window (its real view tree, plus WKWebView snapshots for the notes editor) as a
/// lossless PNG at the screen's backing scale. Used by scripts/screenshots.sh; no screen-recording permission needed.
@MainActor
enum Screenshotter {
    static func schedule(attempt: Int = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + (attempt == 0 ? 4.0 : 1.0)) {
            let ready = NSApp.windows.contains { $0.isVisible && $0.contentView != nil && !($0 is NSPanel) && $0.frame.width > 400 }
            if ready || attempt > 20 { capture() } else { schedule(attempt: attempt + 1) }
        }
    }

    static func capture() {
        FileHandle.standardError.write(Data("screenshot: windows \(NSApp.windows.map { "\(type(of: $0)) visible=\($0.isVisible) \($0.frame)" })\n".utf8))
        guard let url = LaunchOptions.current.screenshot,
              let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && !($0 is NSPanel) && $0.frame.width > 400 }),
              let root = window.contentView else { NSApp.terminate(nil); return }
        let scale = window.backingScaleFactor
        let bounds = root.bounds
        guard let rep = root.bitmapImageRepForCachingDisplay(in: bounds) else { NSApp.terminate(nil); return }
        root.cacheDisplay(in: bounds, to: rep)
        let webViews = allWebViews(in: root)
        _ = scale
        guard !webViews.isEmpty else { write(rep, to: url); return }
        var pending = webViews.count
        var snapshots: [(NSRect, NSImage)] = []
        for wv in webViews {
            wv.takeSnapshot(with: nil) { image, _ in
                MainActor.assumeIsolated {
                    if let image { snapshots.append((wv.convert(wv.bounds, to: root), image)) }
                    pending -= 1
                    if pending == 0 {
                        NSGraphicsContext.saveGraphicsState()
                        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                        for (rect, image) in snapshots {
                            let r = root.isFlipped ? NSRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height) : rect
                            image.draw(in: r)
                        }
                        NSGraphicsContext.restoreGraphicsState()
                        write(rep, to: url)
                    }
                }
            }
        }
    }

    static func allWebViews(in view: NSView) -> [WKWebView] {
        (view as? WKWebView).map { [$0] } ?? view.subviews.flatMap(allWebViews)
    }

    static func write(_ rep: NSBitmapImageRep, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        NSApp.terminate(nil)
    }
}
