import HeyGendaKit
import SwiftUI

/// One search across tasks, notes (full text), events and tags; opens the matching object (SHELL-SRCH-01).
public struct SearchView: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    @Binding var query: String
    let scope: Kind?
    let open: (SearchHit) -> Void

    public init(query: Binding<String>, scope: Kind? = nil, open: @escaping (SearchHit) -> Void) {
        _query = query; self.scope = scope; self.open = open
    }

    public var body: some View {
        // Notes that are not shown (Notes off on the Mac, or iOS) are not searched either.
        let hits = model.workspace.search(query).filter { (scope == nil || $0.kind == scope) && ($0.kind != .note || model.notesOn) }
        List {
            if query.trimmingCharacters(in: .whitespaces).isEmpty {
                Text(model.notesOn ? "Search tasks, notes, events and #tags." : "Search tasks, events and #tags.").foregroundStyle(p.muted).listRowBackground(Color.clear)
            } else if hits.isEmpty {
                Text("No matches for “\(query)”").foregroundStyle(p.muted).listRowBackground(Color.clear)
            }
            ForEach(groups(hits), id: \.0) { title, items in
                Section(title) {
                    ForEach(items) { hit in
                        Button { open(hit) } label: {
                            HStack {
                                Image(systemName: symbol(hit.kind)).frame(width: 24).foregroundStyle(p.accent)
                                VStack(alignment: .leading) {
                                    Text(hit.title).foregroundStyle(p.text).lineLimit(1)
                                    if !hit.detail.isEmpty { Text(hit.detail).font(.caption).foregroundStyle(p.muted).lineLimit(1) }
                                }
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(p.panel)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
    }

    func groups(_ hits: [SearchHit]) -> [(String, [SearchHit])] {
        [("Tasks", Kind.task), ("Notes", .note), ("Events", .event), ("Tags", .tag)].compactMap { title, k in
            let items = hits.filter { $0.kind == k }
            return items.isEmpty ? nil : (title, items)
        }
    }

    func symbol(_ k: Kind) -> String {
        switch k {
        case .task: return "checklist"
        case .note: return "note.text"
        case .event: return "calendar"
        default: return "tag"
        }
    }
}

/// "Plan for me": topic → server-generated preview → add as tasks. Shows allowance and limit errors. Guests and plans
/// without Plan for me see the unlock banner instead of a working form, and no generate request is sent (analytics spec
/// §8.1–8.2).
public struct PlanForMeView: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    @Environment(\.dismiss) var dismiss
    @State private var topic = ""
    @State private var period = "automatic"
    @State private var detail = "balanced"
    @State private var plan: PlanPreview?
    @State private var quota: PlanQuota?
    @State private var access: PlanAccess?
    @State private var error: String?
    @State private var busy = false
    @State private var requestId = UUID().uuidString
    @State private var listId: String?
    @State private var showAccount = false
    @State private var showPlans = false

    public init() {}

    var gate: MagicGate? { model.api.signedIn ? access?.gate : .account }
    var ready: Bool { if case .ready? = access { return true }; return false }

    public var body: some View {
        NavigationStack {
            Form {
                if let gate {
                    Section {
                        MagicGateBanner(gate: gate, signIn: { showAccount = true }, viewPlans: { showPlans = true })
                    }
                } else if let plan {
                    Section(plan.title) {
                        if !plan.description.isEmpty { Text(plan.description).foregroundStyle(p.muted) }
                        ForEach(plan.tasks) { item in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    if item.high { Image(systemName: "star.fill").foregroundStyle(p.star).accessibilityLabel("Important") }
                                    Text(item.title).foregroundStyle(p.text)
                                }
                                HStack(spacing: 8) {
                                    if let d = item.suggestedDate { Text(Format.relativeDay(d, today: model.today)) }
                                    if let m = item.estimatedMinutes { Text("\(m) min") }
                                    if !item.subtasks.isEmpty { Text("\(item.subtasks.count) steps") }
                                }
                                .font(.caption).foregroundStyle(p.muted)
                            }
                        }
                    }
                    Section {
                        Picker("Add to", selection: Binding(get: { listId ?? model.workspace.defaultListForNewTasks().id }, set: { listId = $0 })) {
                            ForEach(model.lists) { Text($0.name).tag($0.id) }
                        }
                        Button("Add \(plan.tasks.count) tasks") {
                            model.attempt {
                                let added = try model.workspace.addPlan(plan, to: listId)
                                model.track(.planResult(.saved))
                                model.show("Added \(added.count) tasks"); dismiss()
                            }
                        }
                        Button("Try another plan") { self.plan = nil; requestId = UUID().uuidString; model.track(.planResult(.discarded)) }
                    }
                } else {
                    Section {
                        TextField("What do you want to plan?", text: $topic, axis: .vertical).lineLimit(2...6)
                            .accessibilityLabel("Plan topic")
                        Picker("When", selection: $period) {
                            Text("Automatic").tag("automatic"); Text("Today").tag("today"); Text("Tomorrow").tag("tomorrow")
                            Text("This week").tag("this_week"); Text("Weekend").tag("weekend"); Text("No dates").tag("none")
                        }
                        Picker("Detail", selection: $detail) { Text("Quick").tag("quick"); Text("Balanced").tag("balanced"); Text("Detailed").tag("detailed") }
                    } footer: {
                        Text("Your topic is sent to the Hey Genda cloud to generate a preview. Nothing is saved until you add the tasks.")
                    }
                    Section {
                        Button {
                            guard let access else { return }
                            busy = true; error = nil
                            Task {
                                do {
                                    let (preview, q) = try await Planner(api: model.api).generate(access: access, topic: topic, period: period, detail: detail, requestId: requestId)
                                    plan = preview; quota = q
                                } catch let e as PlanningError {
                                    if let g = e.gate { self.access = .gate(g) } else { self.error = e.localizedDescription }
                                } catch { self.error = error.localizedDescription }
                                busy = false
                            }
                        } label: { HStack { Text("Make a plan"); if busy { Spacer(); ProgressView() } } }
                        .disabled(topic.trimmingCharacters(in: .whitespaces).isEmpty || busy || !ready)
                    }
                }
                if let error { Section { Text(error).foregroundStyle(p.danger) } }
                if gate == nil, let quota { Section("This month") { QuotaRow(quota: quota) } }
                if access == .off { Section { Text("Plan for me is turned off for now.").foregroundStyle(p.muted) } }
                if case .unavailable(let m)? = access { Section { Text(m).foregroundStyle(p.muted) } }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden).background(p.panel).tint(p.accent)
            .navigationTitle("Plan for me")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.tint(p.accent) } }
            .navigationDestination(isPresented: $showAccount) { AccountSettings().navigationTitle("Account & Cloud") }
            .navigationDestination(isPresented: $showPlans) { PlansCatalogView().navigationTitle("Plans") }
            // Evaluated again after signing in or out (never a request for a guest; nothing is generated on its own).
            .task(id: model.session?.tenantId) {
                let a = await Planner(api: model.api).access()
                access = a
                if case .ready(let q) = a { quota = q }
            }
        }
        .macSheetFrame(minWidth: 440, minHeight: 520)
    }
}

/// The inline unlock banner (analytics spec §8.2) with the shared words. Counted once per display; leaving it without a
/// choice counts as dismissed (only with usage statistics on).
struct MagicGateBanner: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    let gate: MagicGate
    let signIn: () -> Void
    let viewPlans: () -> Void
    @State private var chose = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Label(MagicGateText.title(gate), systemImage: "lock").font(.headline).foregroundStyle(p.text)
            Text(MagicGateText.body(gate)).font(.callout).foregroundStyle(p.muted)
            HStack(spacing: Space.m) {
                if gate == .account {
                    Button(MagicGateText.signIn) { chose = true; model.track(.gateClicked(gate, .signIn)); signIn() }
                        .buttonStyle(.borderedProminent).accessibilityIdentifier("MagicGateSignIn")
                }
                Button(MagicGateText.viewPlans) { chose = true; model.track(.gateClicked(gate, .viewPlans)); viewPlans() }
                    .buttonStyle(.bordered).accessibilityIdentifier("MagicGateViewPlans")
            }
        }
        .padding(.vertical, Space.xs)
        .accessibilityIdentifier("MagicGate")
        .onAppear { chose = false; model.track(.gateShown(gate)) }
        .onDisappear { if !chose { model.track(.gateDismissed(gate)) } }
    }
}

/// The published plans with their approved prices, read only (no checkout, no purchase, no store products: D-006).
struct PlansCatalogView: View {
    var body: some View { Form { PlansSection() }.formStyle(.grouped) }
}

struct PlansSection: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    @State private var catalog: PlanCatalog?
    @State private var failed = false

    var body: some View {
        Section {
            if let catalog {
                ForEach(catalog.plans) { plan in
                    VStack(alignment: .leading, spacing: 2) {
                        LabeledContent(plan.name, value: plan.priceText())
                        if !plan.description.isEmpty { Text(plan.description).font(.caption).foregroundStyle(p.muted) }
                    }
                    .accessibilityElement(children: .combine)
                }
            } else {
                Text(failed ? "Plans can't be shown right now. Check the connection and try again." : "Loading…").foregroundStyle(p.muted)
            }
        } header: { Text("Plans") } footer: {
            Text("Prices include VAT. " + PlanCatalog.notForSale)
        }
        .task {
            do {
                try await model.ensureEndpoints()
                catalog = try await model.api.planCatalog()
            } catch { failed = true }
        }
    }
}

struct QuotaRow: View {
    @Environment(\.palette) var p
    let quota: PlanQuota
    var body: some View {
        if let limit = quota.limit, let used = quota.used {
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: Double(min(used, limit)), total: Double(max(limit, 1))).tint(p.progress)
                Text("\(used) of \(limit) plans used" + (quota.resetsAt.map { " · resets \($0.formatted(date: .abbreviated, time: .omitted))" } ?? ""))
                    .font(.caption).foregroundStyle(p.muted)
            }
        } else {
            Text("Limit not available").foregroundStyle(p.muted) // never "Unlimited" (openapi Entitlements)
        }
    }
}
