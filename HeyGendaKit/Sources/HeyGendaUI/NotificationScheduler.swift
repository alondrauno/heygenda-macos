import HeyGendaKit
import Foundation
import UserNotifications

/// Local notifications for task reminders and events: one pending request per reminder and per event, replanned on
/// edits, cancelled on complete or delete. Delivery is best effort (the OS decides); nothing claims guaranteed timing.
/// Permission is requested only when a reminder is turned on (REM-PERM-01).
public final class NotificationScheduler: ReminderScheduler, @unchecked Sendable {
    /// Lock-screen privacy: only "Hey Genda reminder" is shown (on by default, like Android).
    public var privacy = true
    private var center: UNUserNotificationCenter? {
        // Notifications need an app bundle: unit tests (`xctest`, which on the iOS Simulator has a bundle identifier but
        // asserts in `current()`) and command-line runs get none.
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" ? UNUserNotificationCenter.current() : nil
    }

    public init() {}

    public func requestPermission() async -> Bool {
        guard let center else { return false }
        return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    public func authorizationDenied() async -> Bool {
        guard let center else { return false }
        return await center.notificationSettings().authorizationStatus == .denied
    }

    private func content(title: String, body: String, category: String, route: String) -> UNMutableNotificationContent {
        let c = UNMutableNotificationContent()
        c.title = privacy ? "Hey Genda reminder" : title
        if !privacy { c.body = body }
        c.sound = .default
        c.threadIdentifier = category
        c.userInfo = ["route": route]
        return c
    }

    private func trigger(at moment: LocalDateTime) -> UNCalendarNotificationTrigger {
        // Wall-clock components in the device zone: follows travel and DST like the Windows and Android apps.
        let comps = DateComponents(year: moment.date.year, month: moment.date.month, day: moment.date.day,
                                   hour: moment.time.hour, minute: moment.time.minute, second: moment.time.second)
        return UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
    }

    public func sync(task: TodoTask) {
        guard let center else { return }
        cancel(taskId: task.id)
        guard !task.completed else { return }
        let now = LocalDateTime(Date())
        for r in task.reminders {
            guard let at = r.at, at > now else { continue }
            let req = UNNotificationRequest(identifier: "task.\(task.id).\(r.id)",
                                            content: content(title: task.title, body: task.dueDate.map { "Due " + Format.mediumDate($0) } ?? "Reminder", category: "task", route: "alondra1://task/\(task.id)"),
                                            trigger: trigger(at: at))
            center.add(req)
        }
    }

    public func cancel(taskId: String) {
        guard let center else { return }
        center.getPendingNotificationRequests { reqs in
            center.removePendingNotificationRequests(withIdentifiers: reqs.map(\.identifier).filter { $0.hasPrefix("task.\(taskId).") })
        }
    }

    public func sync(event: CalendarEvent) {
        guard let center else { return }
        cancel(eventId: event.id)
        guard let at = EventRules.reminderTime(event), at > LocalDateTime(Date()) else { return }
        let when = event.allDay ? "All day" : event.startUtc.map { Format.time($0) } ?? ""
        center.add(UNNotificationRequest(identifier: "event.\(event.id)", content: content(title: event.title, body: when, category: "event", route: "alondra1://event/\(event.id)"),
                                         trigger: trigger(at: at)))
    }

    public func cancel(eventId: String) {
        center?.removePendingNotificationRequests(withIdentifiers: ["event.\(eventId)"])
    }

    public func cancelAll() { center?.removeAllPendingNotificationRequests() }

    public func rescheduleAll(tasks: [TodoTask], events: [CalendarEvent]) {
        cancelAll()
        tasks.forEach(sync(task:))
        events.forEach(sync(event:))
    }
}
