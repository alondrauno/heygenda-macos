import HeyGendaKit
import SwiftUI
import UniformTypeIdentifiers

public enum SettingsPage: String, CaseIterable, Identifiable, Hashable {
    case features = "Features"
    case account = "Account & Cloud", syncIssues = "Sync issues", appearance = "Appearance", general = "General", navigation = "Navigation"
    case tags = "Tags", notifications = "Notifications", usage = "Plans & usage", privacy = "Privacy & data", about = "About"
    public var id: String { rawValue }
    /// The pages of this app: Features only where there are optional modules (the Mac).
    @MainActor public static func pages(_ model: AppModel) -> [SettingsPage] { allCases.filter { $0 != .features || model.optionalModulesSupported } }
    public var symbol: String {
        switch self {
        case .features: return "square.grid.2x2"
        case .account: return "person.crop.circle"
        case .syncIssues: return "exclamationmark.arrow.triangle.2.circlepath"
        case .appearance: return "paintpalette"
        case .general: return "gearshape"
        case .navigation: return "sidebar.left"
        case .tags: return "tag"
        case .notifications: return "bell"
        case .usage: return "chart.bar"
        case .privacy: return "hand.raised"
        case .about: return "info.circle"
        }
    }
}

/// Settings as a list of pages (both apps; macOS shows it in its Settings window).
public struct SettingsView: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    @State private var page: SettingsPage?
    let compact: Bool

    public init(compact: Bool, page: SettingsPage? = nil) { self.compact = compact; _page = State(initialValue: page) }

    /// Shows the page another part of the app asked for (Settings → Navigation from the navigation's menu).
    func takeRequest() {
        guard let r = model.settingsRequest else { return }
        page = r
        model.settingsRequest = nil
    }

    public var body: some View {
        if compact {
            List {
                ForEach(SettingsPage.pages(model)) { pg in
                    NavigationLink(value: pg) { Label(pg.rawValue, systemImage: pg.symbol) }
                }
            }
            .navigationTitle("Settings")
            .navigationDestination(for: SettingsPage.self) { SettingsPageView(page: $0).navigationTitle($0.rawValue) }
        } else {
            NavigationSplitView {
                List(SettingsPage.pages(model), selection: $page) { pg in Label(pg.rawValue, systemImage: pg.symbol).tag(pg) }
                    .navigationSplitViewColumnWidth(200)
                    .onAppear { takeRequest() }
                    .onChange(of: model.settingsRequest) { _, _ in takeRequest() }
            } detail: {
                SettingsPageView(page: page ?? .account).navigationTitle((page ?? .account).rawValue)
            }
        }
    }
}

public struct SettingsPageView: View {
    @Environment(AppModel.self) var model
    let page: SettingsPage
    @Environment(\.palette) var p
    public init(page: SettingsPage) { self.page = page }
    public var body: some View {
        content.scrollContentBackground(.hidden).background(p.panel)
    }

    @ViewBuilder var content: some View {
        switch page {
        case .features: FeaturesSettings()
        case .account: AccountSettings()
        case .syncIssues: SyncIssuesView()
        case .appearance: AppearanceSettings()
        case .general: GeneralSettings()
        case .navigation: NavigationSettings()
        case .tags: TagsSettings()
        case .notifications: NotificationSettings()
        case .usage: UsageSettings()
        case .privacy: PrivacySettings()
        case .about: AboutSettings()
        }
    }
}

/// Settings → Features (Todo-first desktop spec SET-01..03, Mac only): To-do is always on; Mail and Notes are switched
/// for this macOS user at once. Off hides the module and stops its work; nothing is deleted.
struct FeaturesSettings: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model

    var body: some View {
        Form {
            Section {
                Text("Choose which tools are available on this Mac. Your choice stays on this Mac and is not synced.")
                    .font(.callout).foregroundStyle(p.muted)
                if model.features.origin == .recovered {
                    Text("Your earlier choice could not be read, so only To-do is on. Nothing was deleted: turn on the tools you use.")
                        .font(.callout).foregroundStyle(p.muted)
                }
            } header: { Text("Your Hey Genda experience") }
            Section {
                LabeledContent {
                    Text("Always on").foregroundStyle(p.muted)
                } label: {
                    described("To-do", "Organize your tasks, lists and daily plans.")
                }
                .accessibilityElement(children: .combine)
                Toggle(isOn: Binding(get: { model.features.mail }, set: { model.setModule(.mail, on: $0) })) {
                    described("Mail", "Manage your email from Hey Genda. Email is not available on the Mac yet: Mail shows a page that says so.")
                }
                .accessibilityIdentifier("FeatureMail")
                Toggle(isOn: Binding(get: { model.features.notes }, set: { model.setModule(.notes, on: $0) })) {
                    described("Notes", model.features.notes ? "Create and organize standalone notes."
                              : "Create and organize standalone notes. Your notes stay on this Mac and in your account while Notes is off; task notes are part of To-do.")
                }
                .accessibilityIdentifier("FeatureNotes")
                if let problem = model.notesProblem {
                    Text(problem).font(.callout).foregroundStyle(p.muted).accessibilityIdentifier("FeatureNotesProblem")
                }
            }
        }
        .formStyle(.grouped)
    }

    func described(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(detail).font(.caption).foregroundStyle(p.muted)
        }
    }
}

/// Passwordless sign-in (6-digit email code, unified registration), plan, Cloud Sync with merge preview, sign-out.
struct AccountSettings: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    @State private var email = ""
    @State private var code = ""
    @State private var challenge: APIClient.Challenge?
    @State private var busy = false
    @State private var error: String?
    @State private var preview: MergePreview?
    @State private var confirmSignOut = false
    @State private var confirmDeleteAccount = false

    var body: some View {
        Form {
            if let s = model.session, model.api.signedIn {
                Section("Signed in") {
                    LabeledContent("Account", value: s.email)
                    LabeledContent("Space", value: s.tenantName ?? "Personal")
                    if let e = model.entitlements {
                        LabeledContent("Plan", value: e.string("plan_name") ?? e.string("plan") ?? "—")
                        LabeledContent("Status", value: (e.string("entitlement_state") ?? "—").replacingOccurrences(of: "_", with: " ").capitalized)
                    }
                }
                Section("Cloud Sync") {
                    HStack { SyncBadge(); Spacer(); if let d = model.syncStatus.lastSynced { Text("Last synced \(d.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(p.muted) } }
                    if let m = model.syncStatus.message { Text(m).font(.callout).foregroundStyle(p.muted) }
                    Text("Tasks, lists, groups, notes with pictures, note folders, events and tags sync. Background sync is best effort: the system decides when it runs.")
                        .font(.caption).foregroundStyle(p.muted)
                    if s.syncEnabled {
                        Button("Sync now") { Task { await model.syncNow() } }
                        Button("Pause Cloud Sync") { Task { await model.pauseSync() } }
                    } else if let preview {
                        Text("This device has \(preview.localTasks) tasks, \(preview.localLists) lists, \(preview.localNotes) notes and \(preview.localEvents) events. They are merged with your cloud data: nothing is replaced or deleted.")
                            .font(.callout)
                        Button("Turn on Cloud Sync") { busy = true; Task { await model.enableSync(); busy = false; self.preview = nil } }.disabled(busy)
                        Button("Cancel", role: .cancel) { self.preview = nil }
                    } else {
                        Button("Turn on Cloud Sync…") { Task { preview = await model.mergePreview() } }
                    }
                }
                Section {
                    Button("Sign out…") { confirmSignOut = true }
                    Button("Delete account…", role: .destructive) { confirmDeleteAccount = true }
                }
            } else {
                Section {
                    Text("Hey Genda works fully on this device. Sign in to sync with your other devices and to use Plan for me. There is no password: we email you a 6-digit code.")
                        .font(.callout).foregroundStyle(p.muted)
                }
                Section("Sign in or create an account") {
                    TextField("Email address", text: $email)
                        .textContentType(.emailAddress)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .keyboardType(.emailAddress).textInputAutocapitalization(.never)
                        #endif
                        .disabled(challenge != nil)
                    if challenge != nil {
                        TextField("6-digit code", text: $code)
                            .textContentType(.oneTimeCode)
                            #if os(iOS)
                            .keyboardType(.numberPad)
                            #endif
                            .onChange(of: code) { _, v in code = String(v.filter(\.isNumber).prefix(6)) }
                        Button("Sign in") { verify() }.disabled(code.count != 6 || busy)
                        Button("Use another address") { challenge = nil; code = "" }
                    } else {
                        Button("Email me a code") { start() }.disabled(!email.contains("@") || busy)
                    }
                    if busy { ProgressView() }
                }
                Section { Text("Development build: connects to the Hey Genda Dev cloud only.").font(.caption).foregroundStyle(p.muted) }
            }
            if let error { Section { Text(error).foregroundStyle(p.danger) } }
        }
        .formStyle(.grouped)
        .task { await model.refreshAccount() }
        .confirmationDialog("Sign out of Hey Genda?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign out and keep data on this device") { Task { await model.signOut(removeData: false) } }
            Button("Sign out and remove this account's data", role: .destructive) { Task { await model.signOut(removeData: true) } }
        } message: { Text("Kept data comes back only when this account signs in again. Unsent changes are kept with it.") }
        .confirmationDialog("Delete your Hey Genda account?", isPresented: $confirmDeleteAccount, titleVisibility: .visible) {
            Button("Delete account", role: .destructive) {
                Task {
                    do { try await model.api.deleteAccount(); await model.signOut(removeData: false) }
                    catch { self.error = error.localizedDescription }
                }
            }
        } message: { Text("Your cloud data is deleted. Data on this device stays until you delete it in Privacy & data.") }
    }

    func start() {
        busy = true; error = nil
        Task {
            do { challenge = try await model.startSignIn(email: email.trimmingCharacters(in: .whitespaces)) }
            catch { self.error = (error as? APIError)?.code == "RATE_LIMITED" ? "Please wait a minute before asking for another code." : error.localizedDescription }
            busy = false
        }
    }

    func verify() {
        guard let challenge else { return }
        busy = true; error = nil
        Task {
            do { try await model.verify(email: email.trimmingCharacters(in: .whitespaces), code: code, challenge: challenge); self.challenge = nil; code = "" }
            catch { self.error = (error as? APIError)?.code == "INVALID_CODE" ? "That code didn't work. Check it, or ask for a new one." : error.localizedDescription }
            busy = false
        }
    }
}

/// Sync issues: OK to dismiss; Compare for notes (SYNC-CONF-02, NOTE-SYNC-03).
struct SyncIssuesView: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    @State private var comparing: SyncIssue?
    var body: some View {
        List {
            if model.syncIssues.isEmpty { Text("No sync issues.").foregroundStyle(p.muted) }
            ForEach(model.syncIssues) { issue in
                VStack(alignment: .leading, spacing: 4) {
                    Text(issue.title).font(.headline).foregroundStyle(p.text)
                    Text(issue.message).font(.callout).foregroundStyle(p.muted)
                    HStack {
                        if issue.copyId != nil { Button("Compare") { comparing = issue } }
                        Button("OK") { model.workspace.store.dismissIssue(issue) }
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.vertical, 4)
            }
        }
        .sheet(item: $comparing) { NoteConflictView(issue: $0) }
    }
}

struct AppearanceSettings: View {
    @Environment(AppModel.self) var model
    var body: some View {
        @Bindable var m = model
        Form {
            Picker("Theme", selection: $m.theme) { ForEach(ThemeMode.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.inline)
            Toggle("Background picture", isOn: $m.showBackground)
        }
        .formStyle(.grouped)
    }
}

struct GeneralSettings: View {
    @Environment(AppModel.self) var model
    var body: some View {
        @Bindable var m = model
        Form {
            Picker("First day of the week", selection: $m.firstWeekday) {
                Text("Sunday").tag(1); Text("Monday").tag(2); Text("Saturday").tag(7)
            }
            Toggle("24-hour time", isOn: $m.use24h)
            Picker("New tasks go to", selection: Binding(
                get: { model.workspace.defaultListForNewTasks().id },
                set: { model.workspace.store.setValue($0, for: "pref.defaultList"); model.reload() })) {
                ForEach(model.lists) { Text($0.name).tag($0.id) }
            }
        }
        .formStyle(.grouped)
    }
}

struct NotificationSettings: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    @State private var denied = false
    var body: some View {
        @Bindable var m = model
        Form {
            Toggle("Hide details on the lock screen", isOn: $m.lockScreenPrivacy)
            Text("With this on, reminders only say “Hey Genda reminder”. Reminders are scheduled on this device; the system decides the exact delivery time.")
                .font(.caption).foregroundStyle(p.muted)
            if denied { Text("Notifications are turned off for Hey Genda in System Settings.").foregroundStyle(p.danger) }
            Button("Allow notifications") { Task { _ = await model.notifier.requestPermission(); denied = await model.notifier.authorizationDenied() } }
        }
        .formStyle(.grouped)
        .task { denied = await model.notifier.authorizationDenied() }
    }
}

/// Plans and entitlements from the server, storage and Plan for me usage. No purchases in the app.
struct UsageSettings: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    @State private var quota: PlanQuota?
    @State private var plans: [JSONObject] = []
    var body: some View {
        Form {
            if let e = model.entitlements {
                Section("Your plan") {
                    LabeledContent("Plan", value: e.string("plan_name") ?? "—")
                    ForEach((e.object("limits") ?? [:]).sorted(by: { $0.key < $1.key }), id: \.key) { k, v in
                        LabeledContent(k.replacingOccurrences(of: "_", with: " ").capitalized, value: v.int.map { "\($0)" } ?? "Limit not available")
                    }
                    ForEach((e.object("usage") ?? [:]).sorted(by: { $0.key < $1.key }), id: \.key) { k, v in
                        LabeledContent("Used: " + k.replacingOccurrences(of: "_", with: " "), value: k.contains("bytes") ? Format.bytes(v.int ?? 0) : "\(v.int ?? 0)")
                    }
                }
            } else {
                Section { Text(model.api.signedIn ? "Loading…" : "Sign in to see your plan and usage.").foregroundStyle(p.muted) }
            }
            if let quota { Section("Plan for me") { QuotaRow(quota: quota) } }
            if !plans.isEmpty {
                Section("Plans") {
                    ForEach(plans.indices, id: \.self) { i in
                        LabeledContent(plans[i].string("name") ?? plans[i].string("id") ?? "", value: plans[i].string("price_status") == "pending_approval" ? "Price not yet available" : "")
                    }
                    Text("Plans are managed on the Hey Genda website. The app makes no purchases.").font(.caption).foregroundStyle(p.muted)
                }
            }
        }
        .formStyle(.grouped)
        .task {
            await model.refreshAccount()
            if model.api.signedIn { quota = try? await Planner(api: model.api).quota().quota }
            if model.api.configured { plans = ((try? await model.api.plans())?.array("plans") ?? []).compactMap(\.object) }
        }
    }
}

/// Local data: counts, export, delete with typed confirmation (SET-PRIV-01); no analytics, no OS cloud backup.
struct PrivacySettings: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    @State private var typed = ""
    @State private var exporting = false
    @State private var importing = false
    var body: some View {
        let c = model.workspace.store.counts()
        Form {
            Section("On this device") {
                Text("\(c[.task] ?? 0) tasks, \(c[.list] ?? 0) lists, \(c[.note] ?? 0) notes, \(c[.event] ?? 0) events, \(c[.tag] ?? 0) tags")
                Text("Hey Genda has no analytics, crash upload or ads. Its data is excluded from iCloud backup; sign-in tokens stay in the Keychain on this device only.")
                    .font(.caption).foregroundStyle(p.muted)
            }
            Section("To-do export") {
                Button("Export tasks (alondra1-todo JSON)…") { exporting = true }
                Button("Import tasks…") { importing = true }
            }
            Section("Delete local data") {
                Text("Type DELETE to remove everything stored on this device for the current account. Cloud data is not affected.").font(.callout)
                TextField("DELETE", text: $typed).autocorrectionDisabled()
                Button("Delete local data", role: .destructive) { model.deleteLocalData(); typed = "" }.disabled(typed != "DELETE")
            }
        }
        .formStyle(.grouped)
        .fileExporter(isPresented: $exporting, document: JSONFile(json: .object(TodoTransfer.export(model.workspace))), contentType: .json, defaultFilename: "heygenda-tasks.json") { _ in }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            model.attempt {
                guard let doc = try JSONValue.parse(Data(contentsOf: url)).object else { throw WorkspaceError("This file is not an Hey Genda to-do export.") }
                try TodoTransfer.import(doc, into: model.workspace)
                model.show("Tasks imported")
            }
        }
    }
}

struct JSONFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let json: JSONValue
    init(json: JSONValue) { self.json = json }
    init(configuration: ReadConfiguration) throws { json = try JSONValue.parse(configuration.file.regularFileContents ?? Data()) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: json.data(pretty: true)) }
}

/// Version, environment, Copy diagnostics (no email address, ids or contents), Send feedback (dev).
struct AboutSettings: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    @State private var copied = false
    var body: some View {
        Form {
            HStack(spacing: Space.m) {
                BrandImages.logo.resizable().frame(width: 48, height: 48).accessibilityHidden(true)
                VStack(alignment: .leading) {
                    Text("Hey Genda").font(.title2.bold())
                    Text("Development and test version").foregroundStyle(p.muted)
                }
            }
            LabeledContent("Version", value: (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "dev")
            LabeledContent("Environment", value: model.environment.name)
            Button(copied ? "Copied" : "Copy diagnostics") {
                #if canImport(UIKit)
                UIPasteboard.general.string = model.diagnostics()
                #else
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(model.diagnostics(), forType: .string)
                #endif
                copied = true
            }
            if let url = model.environment.feedbackURL { Link("Send feedback", destination: url) }
        }
        .formStyle(.grouped)
    }
}
