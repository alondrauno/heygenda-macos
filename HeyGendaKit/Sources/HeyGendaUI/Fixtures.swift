import HeyGendaKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Deterministic synthetic data for onboarding examples, UI tests and screenshots. Everything is invented: no real
/// people, addresses or credentials. Dates are relative to the fixed fixture day so screenshots are reproducible.
public enum Fixtures {
    /// The fixture clock: Monday 2026-11-23, 10:00 in Europe/Berlin (documented in docs/SCREENSHOTS.md).
    public static let now = Instant.parse("2026-11-23T09:00:00Z")!
    public static let zone = TimeZone(identifier: "Europe/Berlin")!

    /// A few example tasks for the first-run welcome (SHELL-ONB-01).
    public static func examples(into ws: Workspace) {
        let today = ws.today
        _ = try? ws.addTask(title: "Try adding a task below", myDay: true)
        _ = try? ws.addTask(title: "Star something important", important: true)
        _ = try? ws.addTask(title: "Plan the week", due: today.adding(days: 1))
    }

    public static func seed(_ ws: Workspace) {
        let today = ws.today
        let d = { (n: Int) in today.adding(days: n) }
        let inbox = ws.ensureDefaultList()
        let work = try! ws.addGroup(name: "Work")
        var groceries = try! ws.addList(name: "🛒 Groceries"); groceries.color = "#16803C"; ws.save(groceries)
        var launch = try! ws.addList(name: "🚀 Launch", groupId: work.id); launch.color = "#6C6DB0"; ws.save(launch)
        var reviews = try! ws.addList(name: "Reviews", groupId: work.id); reviews.color = "#B0306E"; ws.save(reviews)
        _ = try! ws.addList(name: "Home")

        let travel = try! ws.createTag(name: "Travel", color: "blue")
        let focus = try! ws.createTag(name: "Focus", color: "purple")
        let family = try! ws.createTag(name: "Family", color: "green")
        // Color tags (AL1-SPEC-0023 §6): ordinary tags named after a palette color paint the task's label.
        let red = try! ws.createTag(name: "Red")
        let green = try! ws.createTag(name: "green")

        var agenda = try! ws.addTask(title: "Send the workshop agenda", listId: launch.id, myDay: true, due: d(0))
        agenda.dueTime = LocalTime(hour: 16, minute: 0)
        var s1 = Subtask(title: "Collect topics"); s1.completed = true
        agenda.subtasks = [s1, Subtask(title: "Book the room"), Subtask(title: "Share with the team")]
        agenda.notes = "Keep it to one page. Ask Lena about the demo slot."
        agenda.reminders = [TaskReminder(at: d(0).at(LocalTime(hour: 15, minute: 0)))]
        ws.save(agenda)
        _ = try? ws.attach(samplePDF(), fileName: "workshop-outline.pdf", to: agenda.id)
        try? ws.assign(tagId: focus.id, objectType: "task", ref: agenda.id)

        var handoff = try! ws.addTask(title: "Confirm the handoff owner", listId: inbox.id, myDay: true, important: true, due: d(0))
        handoff.dueTime = LocalTime(hour: 11, minute: 30); ws.save(handoff)
        var passport = try! ws.addTask(title: "Renew passport", listId: inbox.id, myDay: true, due: d(3))
        passport.subtasks = [Subtask(title: "Photos"), Subtask(title: "Application form")]; ws.save(passport)
        try? ws.assign(tagId: travel.id, objectType: "task", ref: passport.id)
        var plants = try! ws.addTask(title: "Water the plants", listId: inbox.id, due: d(1))
        plants.recurrence = RecurrenceRule(frequency: .weekly, interval: 1, daysOfWeek: [.tuesday, .friday], anchor: d(1)); ws.save(plants)
        try? ws.assign(tagId: green.id, objectType: "task", ref: plants.id)
        var books = try! ws.addTask(title: "Close the books", listId: launch.id, important: true, due: today.adding(months: 1).adding(days: -today.day))
        books.recurrence = RecurrenceRule(frequency: .monthly, anchor: books.dueDate); ws.save(books)
        _ = try! ws.addTask(title: "Review the onboarding copy", listId: reviews.id, due: d(-1))
        let notes = try! ws.addTask(title: "Design review notes", listId: reviews.id, due: d(2))
        try? ws.assign(tagId: red.id, objectType: "task", ref: notes.id)
        for item in ["Oat milk", "Lemons", "Coffee beans", "Basil"] { _ = try! ws.addTask(title: item, listId: groceries.id) }
        var gift = try! ws.addTask(title: "Birthday gift for Mia", listId: inbox.id, due: d(5)); gift.important = true; ws.save(gift)
        try? ws.assign(tagId: family.id, objectType: "task", ref: gift.id)
        let done = try! ws.addTask(title: "Book train to Lyon", listId: inbox.id)
        ws.setCompleted(done.id, true)
        _ = try! ws.addTask(title: "Fix the bike light", listId: inbox.id)

        // Events this week (timed in the fixture zone; one all-day trip)
        func at(_ day: CalendarDate, _ h: Int, _ m: Int = 0) -> Date { day.at(LocalTime(hour: h, minute: m)).instant(in: ws.zone) }
        var standup = CalendarEvent.timed(title: "Team stand-up", start: at(d(0), 9, 30), end: at(d(0), 9, 45), zone: ws.zone, now: ws.now())
        standup.reminderMinutes = 5
        try? ws.save(standup)
        var review = CalendarEvent.timed(title: "Design review", start: at(d(0), 14), end: at(d(0), 15), zone: ws.zone, now: ws.now())
        review.description = "Navigation concepts and the new settings layout."
        try? ws.save(review)
        try? ws.save(CalendarEvent.timed(title: "Dentist", start: at(d(2), 8, 15), end: at(d(2), 9), zone: ws.zone, now: ws.now()))
        try? ws.save(CalendarEvent.timed(title: "Workshop", start: at(d(3), 10), end: at(d(3), 12, 30), zone: ws.zone, now: ws.now()))
        let trip = CalendarEvent.allDay(title: "Weekend in Lyon", start: d(5), end: d(6), zone: ws.zone, now: ws.now())
        try? ws.save(trip)
        try? ws.assign(tagId: travel.id, objectType: "event", ref: trip.id)
        try? ws.save(CalendarEvent.timed(title: "Call with Sam", start: at(d(8), 17), end: at(d(8), 17, 30), zone: ws.zone, now: ws.now()))

        // Notes: rich text with a heading, checklist, table and a picture
        let picture = try? ws.storePicture(samplePNG())
        let folder = try! ws.addFolder(name: "Trips")
        let ideas = try! ws.addFolder(name: "Ideas")
        var content: [JSONValue] = [
            ["type": "heading", "attrs": ["level": 1], "content": [["type": "text", "text": "Weekend in Lyon"]]],
            ["type": "paragraph", "content": [["type": "text", "text": "Train leaves at "], ["type": "text", "text": "08:42", "marks": [["type": "bold"]]], ["type": "text", "text": " from platform 7."]]],
            ["type": "heading", "attrs": ["level": 2], "content": [["type": "text", "text": "Packing"]]],
            ["type": "taskList", "content": [
                ["type": "taskItem", "attrs": ["checked": true], "content": [["type": "paragraph", "content": [["type": "text", "text": "Passport"]]]]],
                ["type": "taskItem", "attrs": ["checked": false], "content": [["type": "paragraph", "content": [["type": "text", "text": "Rain jacket"]]]]],
                ["type": "taskItem", "attrs": ["checked": false], "content": [["type": "paragraph", "content": [["type": "text", "text": "Charger"]]]]],
            ]],
            ["type": "heading", "attrs": ["level": 2], "content": [["type": "text", "text": "Plan"]]],
            ["type": "table", "content": [
                row(["Day", "Morning", "Evening"], header: true),
                row(["Saturday", "Old town walk", "Bouchon dinner"]),
                row(["Sunday", "Market", "Train home"]),
            ]],
        ]
        if let picture {
            content.append(["type": "image", "attrs": ["assetId": .string(picture.sha), "width": 480, "alignment": "center", "alt": "Sketch of the river"]])
        }
        let doc: JSONObject = ["type": "doc", "schemaVersion": 1, "content": .array(content)]
        var lyon = ws.addNote(folderId: folder.id, title: "Weekend in Lyon", doc: doc, body: NoteDocument.text(doc))
        lyon.favorite = true
        lyon.assets = picture.map { [$0.sha] } ?? []
        lyon.links = [NoteLink(type: "event", id: trip.id, label: trip.title)]
        ws.save(lyon)
        try? ws.assign(tagId: travel.id, objectType: "note", ref: lyon.id)
        ws.addNote(folderId: ideas.id, title: "Newsletter ideas", doc: NoteDocument.paragraphs("Behind the scenes of the launch\nReader questions\nA short how-to on tags"),
                   body: "Behind the scenes of the launch\nReader questions\nA short how-to on tags")
        ws.addNote(title: "Book list", doc: NoteDocument.paragraphs("The Left Hand of Darkness\nPiranesi\nThe Overstory"), body: "The Left Hand of Darkness\nPiranesi\nThe Overstory")
        if let n = ws.meetingNote(for: review.id) { try? ws.assign(tagId: focus.id, objectType: "note", ref: n.id) }
    }

    static func row(_ cells: [String], header: Bool = false) -> JSONValue {
        ["type": "tableRow", "content": .array(cells.map { c in
            ["type": .string(header ? "tableHeader" : "tableCell"), "attrs": ["colspan": 1, "rowspan": 1], "content": [["type": "paragraph", "content": [["type": "text", "text": .string(c)]]]]]
        })]
    }

    public static let contacts: [ContactItem] = [
        ContactItem(id: "c1", givenName: "Maya", familyName: "Chen", organization: "Northwind Studio", phones: [("mobile", "+49 151 0000 1201")], emails: [("work", "maya.chen@example.com")], addresses: [("work", "Example Street 1\n10115 Berlin")], groups: ["Work"]),
        ContactItem(id: "c2", givenName: "Liam", familyName: "Weber", phones: [("mobile", "+49 151 0000 1202")], emails: [("home", "liam@example.org")], groups: ["Friends"]),
        ContactItem(id: "c3", givenName: "Ava", familyName: "Patel", organization: "Contoso", emails: [("work", "ava.patel@example.com")], groups: ["Work"]),
        ContactItem(id: "c4", givenName: "Nora", familyName: "Kim", phones: [("home", "+33 4 00 00 00 04")], emails: [("home", "nora.kim@example.net")], groups: ["Family"]),
        ContactItem(id: "c5", givenName: "Owen", familyName: "Clark", organization: "Fabrikam", emails: [("work", "owen@example.com")]),
        ContactItem(id: "c6", givenName: "Samira", familyName: "Ali", phones: [("mobile", "+49 151 0000 1206")], groups: ["Friends"]),
        ContactItem(id: "c7", givenName: "Lena", familyName: "Hoffmann", organization: "Northwind Studio", emails: [("work", "lena.h@example.com")], groups: ["Work"]),
    ]

    /// A tiny valid PDF (synthetic).
    static func samplePDF() -> Data {
        Data("%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj 2 0 obj<</Type/Pages/Kids[]/Count 0>>endobj\ntrailer<</Root 1 0 R>>\n%%EOF\n".utf8)
    }

    /// A drawn picture (river and hills in brand colors), PNG-encoded.
    public static func samplePNG(width: Int = 640, height: Int = 360) -> Data {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let w = CGFloat(width), h = CGFloat(height)
        let sky = CGGradient(colorsSpace: cs, colors: [CGColor(red: 0.86, green: 0.85, blue: 0.95, alpha: 1), CGColor(red: 0.98, green: 0.86, blue: 0.81, alpha: 1)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(sky, start: CGPoint(x: 0, y: h), end: CGPoint(x: 0, y: 0), options: [])
        func hill(_ y: CGFloat, _ amp: CGFloat, _ color: CGColor) {
            ctx.setFillColor(color)
            ctx.move(to: CGPoint(x: 0, y: 0))
            ctx.addLine(to: CGPoint(x: 0, y: y))
            for x in stride(from: CGFloat(0), through: w, by: 8) { ctx.addLine(to: CGPoint(x: x, y: y + amp * sin(x / w * 2 * .pi * 1.3))) }
            ctx.addLine(to: CGPoint(x: w, y: 0)); ctx.closePath(); ctx.fillPath()
        }
        hill(h * 0.55, 24, CGColor(red: 0.65, green: 0.66, blue: 0.81, alpha: 1))
        hill(h * 0.38, 18, CGColor(red: 0.42, green: 0.43, blue: 0.69, alpha: 1))
        hill(h * 0.20, 10, CGColor(red: 0.33, green: 0.32, blue: 0.56, alpha: 1))
        ctx.setFillColor(CGColor(red: 0.97, green: 0.84, blue: 0.80, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: w * 0.72, y: h * 0.68, width: 54, height: 54))
        let image = ctx.makeImage()!
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
        return data as Data
    }
}

/// First run: welcome, optionally start with example tasks (SHELL-ONB-01).
import SwiftUI

public struct WelcomeView: View {
    @Environment(\.palette) var p
    @Environment(AppModel.self) var model
    // Choose your features (Mac first run, Todo-first desktop spec INST-03): both off until the user ticks them.
    @State private var mail = false
    @State private var notes = false
    public init() {}
    public var body: some View {
        VStack(spacing: Space.xl) {
            Spacer()
            BrandImages.logo.resizable().frame(width: 96, height: 96).accessibilityHidden(true)
            Text("Welcome to Hey Genda").font(.largeTitle.bold()).foregroundStyle(p.text).multilineTextAlignment(.center)
            Text("Your personal to-do app: tasks, lists and daily plans in one calm place. Everything works on this device; the cloud is optional.")
                .foregroundStyle(p.muted).multilineTextAlignment(.center).frame(maxWidth: 420)
            if model.featureChoicePending { featureChoice }
            Spacer()
            VStack(spacing: Space.m) {
                Button { start(); Fixtures.examples(into: model.workspace); model.onboarded = true } label: {
                    Text("Start with example tasks").frame(maxWidth: 360, minHeight: 44)
                }
                .buttonStyle(.borderedProminent).tint(p.brand)
                Button { start(); model.onboarded = true } label: { Text("Start empty").frame(maxWidth: 360, minHeight: 44) }
                    .buttonStyle(.bordered)
            }
            .padding(.bottom, Space.xxl)
        }
        .padding(Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WorkspaceBackground(enabled: model.showBackground))
    }

    private func start() {
        if model.featureChoicePending { model.chooseFeatures(mail: mail, notes: notes) }
    }

    var featureChoice: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text("Choose your features").font(.headline).foregroundStyle(p.text)
            Text("Hey Genda is ready for your tasks. Add optional tools if you want to use more of Hey Genda on this computer. You can change these anytime in Settings.")
                .font(.callout).foregroundStyle(p.muted)
            Toggle(isOn: .constant(true)) { Text("To-do · Organize your tasks, lists and daily plans.") }
                .disabled(true).accessibilityHint("Always included")
            Toggle(isOn: $mail) { Text("Mail · Manage your email from Hey Genda.") }.accessibilityIdentifier("SetupMail")
            Toggle(isOn: $notes) { Text("Notes · Create and organize standalone notes.") }.accessibilityIdentifier("SetupNotes")
        }
        #if os(macOS)
        .toggleStyle(.checkbox)
        #endif
        .frame(maxWidth: 420, alignment: .leading)
    }
}
