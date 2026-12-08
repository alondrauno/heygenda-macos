import HeyGendaKit
import Combine
import Foundation
import Observation
import SwiftUI

/// What the app shows for an object opened from search, a link or a notification.
public enum Route: Hashable, Sendable {
    case task(String), note(String), event(String)
}

/// The undo snackbar (complete, delete, trash).
public struct UndoAction: Identifiable {
    public let id = UUID()
    public let message: String
    public let undo: () -> Void
}

/// Build-time environment. Only the dev environment exists for the Apple clients (no production deployment).
public struct BuildEnvironment: Sendable {
    public let name: String
    /// A fixed API address (the local devserver); when nil, signed discovery of the environment is used.
    public let fixedAPI: URL?
    public let feedbackURL: URL?
    public let platform: String

    public static func current(platform: String) -> BuildEnvironment {
        let env = ProcessInfo.processInfo.environment
        // A fixed address must be loopback or a host of the dev environment (same rule as Android CLOUD-CFG-01).
        var fixed: URL?
        if let raw = env["HEYGENDA_API_BASE_URL"] ?? (Bundle.main.object(forInfoDictionaryKey: "HeyGendaAPIBaseURL") as? String),
           let url = URL(string: raw), let host = url.host,
           ["127.0.0.1", "localhost"].contains(host) || ["heygenda.dev", "alondra1.dev"].contains(where: { host == "api.\($0)" || host.hasSuffix("-api.\($0)") }) {
            fixed = url
        }
        return BuildEnvironment(name: "dev", fixedAPI: fixed,
                                feedbackURL: URL(string: "https://github.com/alondrauno/heygenda-www/issues/new/choose"), platform: platform)
    }
}

@MainActor
@Observable
public final class AppModel {
    // Data snapshots (reloaded after every committed write)
    public private(set) var tasks: [TodoTask] = []
    public private(set) var lists: [TaskList] = []
    public private(set) var groups: [ListGroup] = []
    public private(set) var notes: [Note] = []
    public private(set) var folders: [NoteFolder] = []
    public private(set) var events: [CalendarEvent] = []
    public private(set) var tags: [Tag] = []
    public private(set) var tagLinks: [TagLink] = []
    public private(set) var syncIssues: [SyncIssue] = []
    public private(set) var outboxCount = 0
    public private(set) var revision = 0

    // State
    public var syncStatus = SyncStatus()
    public var route: Route?
    public var undo: UndoAction?
    public var toast: String?
    public var session: SessionInfo?
    public var entitlements: JSONObject?

    // Settings (device-local preferences)
    public var theme: ThemeMode { didSet { prefs.set(theme.rawValue, forKey: "theme") } }
    public var firstWeekday: Int { didSet { prefs.set(firstWeekday, forKey: "firstWeekday") } } // 1 = Sunday, 2 = Monday
    public var use24h: Bool { didSet { prefs.set(use24h, forKey: "use24h") } }
    public var showBackground: Bool { didSet { prefs.set(showBackground, forKey: "showBackground") } }
    public var lockScreenPrivacy: Bool { didSet { prefs.set(lockScreenPrivacy, forKey: "lockScreenPrivacy"); notifier.privacy = lockScreenPrivacy } }
    public var onboarded: Bool { didSet { prefs.set(onboarded, forKey: "onboarded") } }
    public var sortByView: [String: TaskSort] = [:]
    /// Navigation preferences (AL1-SPEC-0024 §4): pinned, hidden and More views; kept on this device.
    public var nav: NavPrefs { didSet { if nav != oldValue { prefs.set(nav.encoded(), forKey: NavPrefs.storageKey) } } }
    /// A Settings page to show next (set before opening the Settings window, e.g. from the navigation's menu).
    public var settingsRequest: SettingsPage?
    /// Planned's last mode on this device (AL1-SPEC-0023 §5.1): Month on the Mac, List on the iPhone until chosen.
    public var plannedMode: PlannedCalendar.Mode { didSet { prefs.set(plannedMode.rawValue, forKey: PlannedCalendar.modeKey) } }
    /// Planned shows completed tasks too (subdued).
    public var plannedShowDone: Bool { didSet { prefs.set(plannedShowDone, forKey: PlannedCalendar.doneKey) } }

    // Optional modules (Todo-first desktop spec): Mail and Notes on the Mac, chosen per macOS user; none on iOS.
    /// The Mac has optional modules; iOS has To-do only (no standalone Notes or Mail, no Features page).
    public let optionalModulesSupported: Bool
    public private(set) var features: FeatureState
    /// Standalone Notes are shown and active.
    public var notesOn: Bool { optionalModulesSupported && features.notes }
    /// The Mail module is shown (on Apple it is the "not available yet" page: there is no mail client there).
    public var mailOn: Bool { optionalModulesSupported && features.mail }
    /// A new Mac installation that has not chosen yet: the first-run setup asks (Choose your features).
    public var featureChoicePending: Bool { optionalModulesSupported && features.origin == .default && !onboarded }
    public var statusFilter: StatusFilter = .open

    public let environment: BuildEnvironment
    public let partitions: Partitions
    public private(set) var workspace: Workspace
    public private(set) var api: APIClient
    public private(set) var sync: SyncEngine
    let prefs: UserDefaults
    let secrets: SecretStore
    public let notifier: NotificationScheduler
    private var observer: NSObjectProtocol?
    private var syncTask: Task<Void, Never>?
    private var reloadScheduled = false

    /// `root` holds the partitions; `now` and `zone` are fixed for screenshots and UI tests.
    /// `features`: the modules for this run only, never saved (screenshots and UI tests); nil uses the saved choice.
    public init(root: URL, environment: BuildEnvironment, secrets: SecretStore, prefs: UserDefaults = .standard,
                now: (() -> Date)? = nil, zone: TimeZone = .current, features sessionFeatures: FeatureState? = nil,
                notesEditorDirectory: URL? = NotesEditorFiles.bundled) {
        self.notesEditorDirectory = notesEditorDirectory
        self.environment = environment
        self.prefs = prefs
        self.secrets = secrets
        theme = ThemeMode(rawValue: prefs.string(forKey: "theme") ?? "") ?? .dark
        firstWeekday = prefs.object(forKey: "firstWeekday") as? Int ?? Calendar.current.firstWeekday
        use24h = prefs.object(forKey: "use24h") as? Bool ?? !(DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? "").contains("a")
        showBackground = prefs.object(forKey: "showBackground") as? Bool ?? true
        lockScreenPrivacy = prefs.object(forKey: "lockScreenPrivacy") as? Bool ?? true
        onboarded = prefs.bool(forKey: "onboarded")
        nav = NavPrefs.decode(prefs.data(forKey: NavPrefs.storageKey))
        #if os(macOS)
        plannedMode = PlannedCalendar.Mode(rawValue: prefs.string(forKey: PlannedCalendar.modeKey) ?? "") ?? .month
        #else
        plannedMode = PlannedCalendar.Mode(rawValue: prefs.string(forKey: PlannedCalendar.modeKey) ?? "") ?? .list
        #endif
        plannedShowDone = prefs.bool(forKey: PlannedCalendar.doneKey)
        partitions = Partitions(root: root)
        notifier = NotificationScheduler()
        notifier.privacy = prefs.object(forKey: "lockScreenPrivacy") as? Bool ?? true
        let store = (try? Store(directory: partitions.directory(partitions.active.name))) ?? (try! Store(directory: nil))
        let ws = Workspace(store: store, reminders: notifier, now: now ?? Date.init, zone: zone)
        // Decided before any view or sync runs. An earlier installation (onboarded) keeps Notes if it has notes.
        optionalModulesSupported = environment.platform == "macos"
        if !optionalModulesSupported {
            features = .todoOnly(.session)
        } else if let sessionFeatures {
            features = sessionFeatures
        } else {
            features = FeatureBootstrap.resolve(store: FeatureStore(prefs: prefs), existingInstall: prefs.bool(forKey: "onboarded"),
                                                noteCount: { ws.notes().count })
        }
        let client = APIClient(baseURLs: environment.fixedAPI.map { [$0] } ?? [], secrets: secrets, platform: environment.platform)
        workspace = ws
        api = client
        sync = SyncEngine(workspace: ws, api: client)
        session = api.session
        workspace.ensureDefaultList()
        // Emptying old notes from Trash is Notes work: only while Notes is on (Todo-first desktop spec LIFE-01, T20).
        if notesOn { workspace.purgeOldTrash() }
        observe()
        reload()
        Task { await configureSync() }
    }

    private func observe() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = NotificationCenter.default.addObserver(forName: .heygendaStoreChanged, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, (note.object as? Store) === self.workspace.store else { return }
                self.scheduleReload()
                self.scheduleSync()
            }
        }
    }

    private func scheduleReload() {
        guard !reloadScheduled else { return }
        reloadScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.reloadScheduled = false
            self?.reload()
        }
    }

    public func reload() {
        tasks = workspace.tasks()
        lists = workspace.lists()
        groups = workspace.groups()
        notes = workspace.notes()
        folders = workspace.folders()
        events = workspace.events()
        tags = workspace.tags()
        tagLinks = workspace.links()
        syncIssues = workspace.store.syncIssues()
        outboxCount = workspace.store.outbox().count
        revision += 1
    }

    public var palette: Palette { Palette.current(dark: theme == .dark || (theme == .system && systemIsDark)) }
    public var systemIsDark = true
    public var now: Date { workspace.now() }
    public var today: CalendarDate { workspace.today }
    public var zone: TimeZone { workspace.zone }

    // MARK: - Undo and messages

    public func offerUndo(_ message: String, _ undo: @escaping () -> Void) {
        self.undo = UndoAction(message: message, undo: undo)
    }

    public func show(_ message: String) { toast = message }

    public func attempt(_ body: () throws -> Void) {
        do { try body() } catch { show(error.localizedDescription) }
    }

    // MARK: - Common task actions (with Undo)

    public func complete(_ task: TodoTask) {
        let before = task.json
        let completing = !task.completed
        workspace.setCompleted(task.id, completing)
        if completing {
            offerUndo(task.recurrence != nil && task.dueDate != nil ? "Moved to the next occurrence" : "Completed") { [weak self] in
                guard let self else { return }
                self.workspace.restore(.task, before)
                if !completing { return }
                try? self.workspace.store.write { try $0.execute(sql: "DELETE FROM completions WHERE id = (SELECT id FROM completions WHERE task_id = ? AND sent = 0 ORDER BY rowid DESC LIMIT 1)", arguments: [task.id]) }
            }
        }
    }

    public func delete(_ task: TodoTask) {
        guard let json = workspace.deleteTask(task.id) else { return }
        offerUndo("Task deleted") { [weak self] in self?.workspace.restore(.task, json) }
    }

    public func trash(_ note: Note) {
        workspace.setTrashed(note.id, true)
        offerUndo("Moved to Trash") { [weak self] in self?.workspace.setTrashed(note.id, false) }
    }

    public func delete(_ event: CalendarEvent) {
        guard let json = workspace.deleteEvent(event.id) else { return }
        offerUndo("Event deleted") { [weak self] in self?.workspace.restore(.event, json) }
    }

    /// Turns an optional module on or off for this macOS user, at once (no restart). Off hides it and stops its work
    /// (Notes: no picture downloads); nothing is deleted, and on again brings everything back.
    public func setModule(_ module: OptionalModule, on: Bool) {
        Task { await switchModule(module, on: on) }
    }

    /// Saves the note open in the editor (the notes view registers it while it shows a note). Called before Notes is
    /// turned off, so nothing typed is lost (spec SET-03, T10).
    public var saveOpenNote: (@MainActor () async -> Void)?

    /// ``setModule(_:on:)`` that finishes when the change is in effect. Turning Notes off saves the open note first.
    public func switchModule(_ module: OptionalModule, on: Bool) async {
        guard optionalModulesSupported, features.isOn(module) != on || features.origin == .recovered else { return }
        if module == .notes, !on, let saveOpenNote { await saveOpenNote() }
        features = features.with(module, on, origin: features.origin == .session ? .session : .settings)
        if features.origin != .session { FeatureStore(prefs: prefs).save(features) }
        if case .note = route, !notesOn { route = nil }
        await sync.setNotesActive(notesOn)
    }

    /// Where the notes editor's files are (a test points elsewhere to simulate a damaged app).
    let notesEditorDirectory: URL?

    /// Notes is on but cannot start (spec SET-02, T21): what the user is told, or nil. To-do is not affected; Settings →
    /// Features offers to turn Notes off.
    public var notesProblem: String? {
        guard notesOn, let missing = NotesEditorFiles.problem(in: notesEditorDirectory) else { return nil }
        return "Notes could not start: \(missing) Reinstall Hey Genda to repair it, or turn Notes off in Settings → Features. To-do works as usual."
    }

    /// The first-run setup's choice (Choose your features). Never called again once chosen.
    public func chooseFeatures(mail: Bool, notes: Bool) {
        guard optionalModulesSupported else { return }
        features = FeatureState(mail: mail, notes: notes, origin: .setup)
        FeatureStore(prefs: prefs).save(features)
        let active = notesOn
        Task { await sync.setNotesActive(active) }
    }

    public func list(_ id: String) -> TaskList? { lists.first { $0.id == id } }
    public func task(_ id: String) -> TodoTask? { tasks.first { $0.id == id } }
    public func note(_ id: String) -> Note? { notes.first { $0.id == id } }
    public func event(_ id: String) -> CalendarEvent? { events.first { $0.id == id } }

    public func tags(on type: String, _ ref: String) -> [Tag] {
        let ids = Set(tagLinks.filter { $0.objectType == type && $0.objectRef == ref }.map(\.tagId))
        return tags.filter { ids.contains($0.id) }
    }

    public func counts() -> [SmartView: Int] { TaskRules.counts(tasks, now: now, zone: zone) }

    // MARK: - Cloud account

    public var cloudAvailable: Bool { true }

    private func configureSync() async {
        if api.baseURLs.isEmpty, api.signedIn {
            api.baseURLs = await EndpointResolver(cacheURL: partitions.root.appendingPathComponent("discovery-cache.json")).resolve()
        }
        await sync.setStatusHandler { status in
            Task { @MainActor [weak self] in self?.syncStatus = status; self?.reload() }
        }
        await sync.setNotesActive(notesOn)
        if api.signedIn { scheduleSync(delay: 0.5) }
    }

    /// Endpoints are looked up only once the user starts using the cloud (opt-in, ADR 0001).
    func ensureEndpoints() async throws {
        if api.baseURLs.isEmpty {
            api.baseURLs = await EndpointResolver(cacheURL: partitions.root.appendingPathComponent("discovery-cache.json")).resolve()
        }
        if api.baseURLs.isEmpty { throw APIError.network("The Hey Genda cloud can't be reached. Check the connection and try again.") }
    }

    public func scheduleSync(delay: TimeInterval = 1.5) {
        guard api.signedIn, api.session?.syncEnabled == true else { return }
        syncTask?.cancel()
        syncTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            await self.sync.syncNow()
        }
    }

    public func syncNow() async {
        let s = await sync.syncNow()
        syncStatus = s
    }

    public func startSignIn(email: String) async throws -> APIClient.Challenge {
        try await ensureEndpoints()
        return try await api.startSignIn(email: email)
    }

    /// After the code is verified: switch to this account's partition (isolation), then load the plan.
    public func verify(email: String, code: String, challenge: APIClient.Challenge) async throws {
        try await api.verify(email: email, code: code, challengeId: challenge.id, deviceName: deviceName)
        guard let s = api.session else { return }
        let entry = partitions.select(forUser: s.userId)
        if workspace.store.directory?.lastPathComponent != entry.name { try switchPartition(to: entry.name) }
        session = s
        let space = try await api.personalSpace()
        var info = s
        info.tenantId = space.id
        info.tenantName = space.name
        api.session = info
        session = info
        entitlements = try? await api.entitlements(tenant: space.id)
        syncStatus = SyncStatus(state: .readyOff)
    }

    public func mergePreview() async -> MergePreview { await sync.preview() }

    public func enableSync() async {
        guard let tenant = api.session?.tenantId else { return }
        partitions.bind(tenantId: tenant)
        syncStatus = await sync.enable(tenantId: tenant)
        session = api.session
    }

    public func pauseSync() async {
        await sync.pause()
        session = api.session
        syncStatus = SyncStatus(state: .paused)
    }

    public func refreshAccount() async {
        guard let tenant = api.session?.tenantId else { return }
        entitlements = try? await api.entitlements(tenant: tenant)
    }

    /// Ends the session on the server and here. `removeData` deletes this account's local copy (user-controlled).
    public func signOut(removeData: Bool) async {
        await api.signOut()
        session = nil
        entitlements = nil
        partitions.signedOut(removeData: removeData)
        try? switchPartition(to: partitions.active.name)
        syncStatus = SyncStatus(state: .signInRequired)
    }

    /// Settings → Delete local data: removes this partition's database and files, then starts empty.
    public func deleteLocalData() {
        let name = partitions.active.name
        notifier.cancelAll()
        workspace = Workspace(store: try! Store(directory: nil), reminders: notifier)
        partitions.wipe(name)
        try? switchPartition(to: name)
    }

    private func switchPartition(to name: String) throws {
        let store = try Store(directory: partitions.directory(name))
        let ws = Workspace(store: store, reminders: notifier, now: workspace.now, zone: workspace.zone)
        workspace = ws
        sync = SyncEngine(workspace: ws, api: api)
        let notesActive = notesOn
        Task { await sync.setStatusHandler { status in Task { @MainActor [weak self] in self?.syncStatus = status; self?.reload() } }; await sync.setNotesActive(notesActive) }
        ws.ensureDefaultList()
        observe()
        reload()
        notifier.rescheduleAll(tasks: ws.tasks(), events: ws.events())
    }

    var deviceName: String {
        #if os(macOS)
        return "Hey Genda for Mac"
        #else
        return "Hey Genda for iPhone"
        #endif
    }

    // MARK: - Diagnostics (no email address, ids or contents)

    public func diagnostics() -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        let c = workspace.store.counts()
        return """
        Hey Genda \(info["CFBundleShortVersionString"] as? String ?? "dev") (\(info["CFBundleVersion"] as? String ?? "0")) · \(environment.platform) · environment \(environment.name)
        OS \(ProcessInfo.processInfo.operatingSystemVersionString)
        Cloud: \(api.signedIn ? "signed in" : "not signed in"), sync \(syncStatus.state.rawValue), \(outboxCount) waiting, \(syncIssues.count) issues
        Items: \(c[.task] ?? 0) tasks, \(c[.list] ?? 0) lists, \(c[.note] ?? 0) notes, \(c[.event] ?? 0) events, \(c[.tag] ?? 0) tags
        """
    }
}
