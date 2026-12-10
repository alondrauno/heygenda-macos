import HeyGendaKit
@preconcurrency import Contacts
import SwiftUI

/// A contact as the app shows it.
public struct ContactItem: Identifiable, Hashable, Sendable {
    public var id: String
    public var givenName: String
    public var familyName: String
    public var organization: String
    public var phones: [(label: String, value: String)]
    public var emails: [(label: String, value: String)]
    public var addresses: [(label: String, value: String)]
    public var groups: [String]
    public var imageData: Data?

    public var displayName: String {
        let n = [givenName, familyName].filter { !$0.isEmpty }.joined(separator: " ")
        return n.isEmpty ? (organization.isEmpty ? (emails.first?.value ?? "No name") : organization) : n
    }
    public var initials: String { String((givenName.first.map(String.init) ?? "") + (familyName.first.map(String.init) ?? "")).uppercased() }

    public static func == (a: ContactItem, b: ContactItem) -> Bool { a.id == b.id && a.displayName == b.displayName && a.phones.map(\.value) == b.phones.map(\.value) }
    public func hash(into h: inout Hasher) { h.combine(id) }

    public init(id: String = UUID().uuidString, givenName: String, familyName: String, organization: String = "", phones: [(String, String)] = [],
                emails: [(String, String)] = [], addresses: [(String, String)] = [], groups: [String] = [], imageData: Data? = nil) {
        self.id = id; self.givenName = givenName; self.familyName = familyName; self.organization = organization
        self.phones = phones.map { (label: $0.0, value: $0.1) }; self.emails = emails.map { (label: $0.0, value: $0.1) }
        self.addresses = addresses.map { (label: $0.0, value: $0.1) }; self.groups = groups; self.imageData = imageData
    }
}

/// Where contacts come from: the device's Contacts (with permission), or fixtures in tests and screenshots.
/// Microsoft 365 / Google People contacts of the Windows app need provider sign-in that is not available on Apple yet.
@MainActor
public protocol ContactsSource: AnyObject {
    var authorized: Bool { get }
    func requestAccess() async -> Bool
    func all() -> [ContactItem]
    func save(_ c: ContactItem, isNew: Bool) throws
    func delete(_ id: String) throws
}

@MainActor
public final class AppleContacts: ContactsSource {
    let store = CNContactStore()
    public init() {}
    public var authorized: Bool {
        let s = CNContactStore.authorizationStatus(for: .contacts)
        #if os(iOS)
        if #available(iOS 18, *) { return s == .authorized || s == .limited }
        #endif
        return s == .authorized
    }
    public func requestAccess() async -> Bool { (try? await store.requestAccess(for: .contacts)) ?? false }

    static let keys: [CNKeyDescriptor] = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactOrganizationNameKey, CNContactPhoneNumbersKey,
                                          CNContactEmailAddressesKey, CNContactPostalAddressesKey, CNContactThumbnailImageDataKey, CNContactIdentifierKey] as [CNKeyDescriptor]

    public func all() -> [ContactItem] {
        guard authorized else { return [] }
        var groupsByContact: [String: [String]] = [:]
        for g in (try? store.groups(matching: nil)) ?? [] {
            let members = (try? store.unifiedContacts(matching: CNContact.predicateForContactsInGroup(withIdentifier: g.identifier), keysToFetch: [CNContactIdentifierKey as CNKeyDescriptor])) ?? []
            members.forEach { groupsByContact[$0.identifier, default: []].append(g.name) }
        }
        var out: [ContactItem] = []
        let req = CNContactFetchRequest(keysToFetch: AppleContacts.keys)
        req.sortOrder = .userDefault
        try? store.enumerateContacts(with: req) { c, _ in
            out.append(ContactItem(id: c.identifier, givenName: c.givenName, familyName: c.familyName, organization: c.organizationName,
                                   phones: c.phoneNumbers.map { (CNLabeledValue<NSString>.localizedString(forLabel: $0.label ?? ""), $0.value.stringValue) },
                                   emails: c.emailAddresses.map { (CNLabeledValue<NSString>.localizedString(forLabel: $0.label ?? ""), $0.value as String) },
                                   addresses: c.postalAddresses.map { (CNLabeledValue<NSString>.localizedString(forLabel: $0.label ?? ""), CNPostalAddressFormatter.string(from: $0.value, style: .mailingAddress)) },
                                   groups: groupsByContact[c.identifier] ?? [], imageData: c.thumbnailImageData))
        }
        return out
    }

    public func save(_ c: ContactItem, isNew: Bool) throws {
        let req = CNSaveRequest()
        let m: CNMutableContact
        if isNew { m = CNMutableContact() } else {
            guard let existing = try? store.unifiedContact(withIdentifier: c.id, keysToFetch: AppleContacts.keys), let mm = existing.mutableCopy() as? CNMutableContact else { return }
            m = mm
        }
        m.givenName = c.givenName; m.familyName = c.familyName; m.organizationName = c.organization
        m.phoneNumbers = c.phones.filter { !$0.value.isEmpty }.map { CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: $0.value)) }
        m.emailAddresses = c.emails.filter { !$0.value.isEmpty }.map { CNLabeledValue(label: CNLabelHome, value: $0.value as NSString) }
        if isNew { req.add(m, toContainerWithIdentifier: nil) } else { req.update(m) }
        try store.execute(req)
    }

    public func delete(_ id: String) throws {
        guard let c = try? store.unifiedContact(withIdentifier: id, keysToFetch: AppleContacts.keys), let m = c.mutableCopy() as? CNMutableContact else { return }
        let req = CNSaveRequest(); req.delete(m); try store.execute(req)
    }
}

/// Synthetic contacts for UI tests and screenshots (never real data).
@MainActor
public final class FixtureContacts: ContactsSource {
    var items: [ContactItem]
    public init(_ items: [ContactItem]) { self.items = items }
    public var authorized: Bool { true }
    public func requestAccess() async -> Bool { true }
    public func all() -> [ContactItem] { items.sorted { $0.displayName < $1.displayName } }
    public func save(_ c: ContactItem, isNew: Bool) throws { items.removeAll { $0.id == c.id }; items.append(c) }
    public func delete(_ id: String) throws { items.removeAll { $0.id == id } }
}

public struct ContactsView: View {
    @Environment(\.palette) var p
    let source: ContactsSource
    @State private var items: [ContactItem] = []
    @State private var query = ""
    @State private var group: String?
    @State private var selection: ContactItem?
    @State private var editing: ContactItem?
    @State private var isNew = false
    @State private var authorized = false
    let compact: Bool

    public init(source: ContactsSource, compact: Bool) { self.source = source; self.compact = compact }

    public var body: some View {
        let q = query.lowercased()
        let shown = items.filter { c in
            (group == nil || c.groups.contains(group!)) &&
            (q.isEmpty || c.displayName.lowercased().contains(q) || c.emails.contains { $0.value.lowercased().contains(q) } || c.phones.contains { $0.value.contains(q) })
        }
        Group {
            if !authorized {
                VStack(spacing: Space.l) {
                    EmptyState(symbol: "person.crop.circle", title: "Contacts on this device",
                               message: "Hey Genda can show and edit the contacts on this device. They stay in Contacts; nothing is uploaded.")
                    Button("Allow access to Contacts") { Task { authorized = await source.requestAccess(); reload() } }.buttonStyle(.borderedProminent).tint(p.brand)
                    Text("Microsoft 365 and Google contacts are available in the Windows app.").font(.caption).foregroundStyle(p.muted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if compact {
                list(shown)
                    .navigationDestination(item: $selection) { c in ContactDetail(contact: c, edit: { editing = c; isNew = false }, delete: { try? source.delete(c.id); selection = nil; reload() }) }
            } else {
                HStack(spacing: Space.s) {
                    Panel { list(shown) }.frame(width: 340)
                    Panel {
                        if let c = selection { ContactDetail(contact: c, edit: { editing = c; isNew = false }, delete: { try? source.delete(c.id); selection = nil; reload() }) }
                        else { EmptyState(symbol: "person", title: "No contact selected", message: "\(items.count) contacts").frame(maxWidth: .infinity, maxHeight: .infinity) }
                    }
                }
            }
        }
        .onAppear { authorized = source.authorized; reload() }
        .sheet(item: $editing) { c in
            ContactEditor(contact: c, isNew: isNew) { saved in try? source.save(saved, isNew: isNew); reload(); selection = items.first { $0.id == saved.id } ?? selection }
        }
    }

    func reload() { items = source.all() }

    func list(_ shown: [ContactItem]) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("Contacts").appFont(compact ? 28 : 22, .bold).foregroundStyle(p.text)
                Spacer()
                Text("\(shown.count)").foregroundStyle(p.muted)
                IconButton("plus", label: "New contact") { isNew = true; editing = ContactItem(givenName: "", familyName: "") }
            }
            .padding(.horizontal, Space.l).padding(.top, Space.m)
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(p.muted)
                TextField("Search contacts", text: $query).textFieldStyle(.plain)
            }
            .padding(10).background(RoundedRectangle(cornerRadius: Radius.control).fill(p.raised)).padding(Space.m)
            let groups = Array(Set(items.flatMap(\.groups))).sorted()
            if !groups.isEmpty {
                Picker("Group", selection: $group) { Text("All").tag(String?.none); ForEach(groups, id: \.self) { Text($0).tag(String?.some($0)) } }
                    .pickerStyle(.menu).padding(.horizontal, Space.m)
            }
            List(shown) { c in
                Button { selection = c } label: {
                    HStack(spacing: Space.m) {
                        Avatar(contact: c, size: 36)
                        VStack(alignment: .leading) {
                            Text(c.displayName).foregroundStyle(p.text)
                            if let e = c.emails.first?.value ?? c.phones.first?.value { Text(e).font(.caption).foregroundStyle(p.muted) }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(selection?.id == c.id ? p.selected : Color.clear)
            }
            .scrollContentBackground(.hidden)
            .overlay { if shown.isEmpty { Text(query.isEmpty ? "No contacts" : "No matches").foregroundStyle(p.muted) } }
        }
    }
}

struct Avatar: View {
    @Environment(\.palette) var p
    let contact: ContactItem
    let size: CGFloat
    var body: some View {
        Group {
            if let d = contact.imageData, let img = PlatformImage.from(d) { img.resizable().scaledToFill() }
            else { Text(contact.initials.isEmpty ? "?" : contact.initials).appFont(size * 0.4, .semibold).foregroundStyle(p.accent) }
        }
        .frame(width: size, height: size).background(Circle().fill(p.selected)).clipShape(Circle())
        .accessibilityHidden(true)
    }
}

struct ContactDetail: View {
    @Environment(\.palette) var p
    let contact: ContactItem
    let edit: () -> Void
    let delete: () -> Void
    @State private var confirm = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.l) {
                HStack(spacing: Space.l) {
                    Avatar(contact: contact, size: 72)
                    VStack(alignment: .leading) {
                        Text(contact.displayName).font(.title2.bold()).foregroundStyle(p.text)
                        if !contact.organization.isEmpty { Text(contact.organization).foregroundStyle(p.muted) }
                    }
                    Spacer()
                    Button("Edit", action: edit)
                }
                ForEach(contact.phones.indices, id: \.self) { i in field(contact.phones[i].label, contact.phones[i].value, url: URL(string: "tel:" + contact.phones[i].value.filter { !$0.isWhitespace })) }
                ForEach(contact.emails.indices, id: \.self) { i in field(contact.emails[i].label, contact.emails[i].value, url: URL(string: "mailto:" + contact.emails[i].value)) }
                ForEach(contact.addresses.indices, id: \.self) { i in field(contact.addresses[i].label, contact.addresses[i].value, url: nil) }
                if !contact.groups.isEmpty { field("Groups", contact.groups.joined(separator: ", "), url: nil) }
                Button("Delete contact", role: .destructive) { confirm = true }.padding(.top, Space.l)
            }
            .padding(Space.xl)
        }
        .confirmationDialog("Delete \(contact.displayName)?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Delete", role: .destructive, action: delete)
        } message: { Text("It is removed from Contacts on this device.") }
    }

    func field(_ label: String, _ value: String, url: URL?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.isEmpty ? " " : label).font(.caption).foregroundStyle(p.muted)
            if let url { Link(value, destination: url).foregroundStyle(p.accent) } else { Text(value).foregroundStyle(p.text).textSelection(.enabled) }
        }
    }
}

struct ContactEditor: View {
    @Environment(\.dismiss) var dismiss
    @State var contact: ContactItem
    let isNew: Bool
    let onSave: (ContactItem) -> Void
    @State private var phone = ""
    @State private var email = ""
    var body: some View {
        NavigationStack {
            Form {
                TextField("First name", text: $contact.givenName)
                TextField("Last name", text: $contact.familyName)
                TextField("Company", text: $contact.organization)
                Section("Phone numbers") {
                    ForEach(contact.phones.indices, id: \.self) { i in TextField("Phone", text: Binding(get: { contact.phones[i].value }, set: { contact.phones[i].value = $0 })) }
                    HStack { TextField("Add phone", text: $phone); Button("Add") { contact.phones.append((label: "mobile", value: phone)); phone = "" }.disabled(phone.isEmpty) }
                }
                Section("Email addresses") {
                    ForEach(contact.emails.indices, id: \.self) { i in TextField("Email", text: Binding(get: { contact.emails[i].value }, set: { contact.emails[i].value = $0 })) }
                    HStack { TextField("Add email", text: $email); Button("Add") { contact.emails.append((label: "home", value: email)); email = "" }.disabled(email.isEmpty) }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(isNew ? "New contact" : "Edit contact")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { onSave(contact); dismiss() }.disabled(contact.displayName == "No name") }
            }
        }
        .macSheetFrame(minWidth: 380, minHeight: 460)
    }
}

/// Mail is a Windows-only capability today: provider sign-in (Microsoft 365, Google) needs OAuth client registrations for
/// the Apple bundle ids, and IMAP/SMTP needs a vetted client library. The module says so instead of pretending.
public struct MailUnavailableView: View {
    @Environment(\.palette) var p
    public init() {}
    public var body: some View {
        VStack(spacing: Space.l) {
            EmptyState(symbol: "envelope", title: "Mail isn't available on this device yet",
                       message: "Mail, mail rules and blocked senders work in the Hey Genda app for Windows. Your tasks, notes, calendar and tags sync here.")
            Text("Mail tags from Windows are counted under Settings → Tags.").font(.caption).foregroundStyle(p.muted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
