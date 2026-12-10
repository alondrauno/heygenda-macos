import Foundation
import Testing
@testable import HeyGendaKit

/// BL-030 / TODO-ADD-01: the Windows `NaturalDateParser` test vectors (heygenda-windows `TodoTests.Natural_language_*`),
/// with the same clock: Saturday 2026-11-21 10:00.
@Suite("Natural-language quick add")
struct NaturalDateParserTests {
    static let zone = TimeZone(identifier: "UTC")!
    static let now = Instant.parse("2026-11-21T10:00:00Z")!

    static func parse(_ s: String, dayFirst: Bool = false) -> ParsedTaskInput {
        NaturalDateParser.parse(s, now: now, zone: zone, locale: Locale(identifier: "en_US"), dayFirst: dayFirst)
    }

    @Test(arguments: [
        ("Call Sam tomorrow at 3pm", "Call Sam", "2026-11-22", "15:00:00"),
        ("Call Sam tomorrow 3pm", "Call Sam", "2026-11-22", "15:00:00"),
        ("Report due friday", "Report", "2026-11-27", nil),
        ("Report next friday", "Report", "2026-11-27", nil),
        ("Report next tue", "Report", "2026-11-24", nil),
        ("Dentist on dec 3", "Dentist", "2026-12-03", nil),
        ("Taxes 15 April", "Taxes", "2027-04-15", nil),
        ("Launch 2027-01-05 at 09:30", "Launch", "2027-01-05", "09:30:00"),
        ("Renew passport in 2 weeks", "Renew passport", "2026-12-05", nil),
        ("Plan sprint next week", "Plan sprint", "2026-11-23", nil),
        ("Read today", "Read", "2026-11-21", nil),
        ("Movie tonight", "Movie", "2026-11-21", "20:00:00"),
        ("Standup 9:15", "Standup", "2026-11-22", "09:15:00"),
        ("Buy sun cream", "Buy sun cream", nil, nil),
        ("Sat exam prep", "Sat exam prep", nil, nil),
        ("tomorrow", "tomorrow", nil, nil),
        ("Call the plumber", "Call the plumber", nil, nil),
    ] as [(String, String, String?, String?)])
    func datesAndTimes(_ input: String, _ title: String, _ date: String?, _ time: String?) {
        let p = Self.parse(input)
        #expect(p.title == title)
        #expect(p.dueDate?.description == date)
        #expect(p.dueTime?.description == time)
    }

    @Test func recurrenceImportanceAndNumericDates() {
        let rent = Self.parse("Pay rent every month on the 1st")
        #expect(rent.title == "Pay rent")
        #expect(rent.recurrence?.frequency == .monthly)
        #expect(rent.dueDate == CalendarDate("2026-12-01"))
        #expect(rent.recurrence?.anchor == CalendarDate("2026-12-01"))

        let gym = Self.parse("Gym every monday !")
        #expect(gym.title == "Gym" && gym.important)
        #expect(gym.recurrence?.daysOfWeek == [.monday])
        #expect(gym.dueDate == CalendarDate("2026-11-23"))

        let payroll = Self.parse("Payroll every 2 weeks")
        #expect(payroll.recurrence?.interval == 2 && payroll.recurrence?.frequency == .weekly)
        #expect(payroll.dueDate == CalendarDate("2026-11-21"))

        #expect(Self.parse("Party on 3/12", dayFirst: true).dueDate == CalendarDate("2026-12-03"))
        #expect(Self.parse("Party on 3/12", dayFirst: false).dueDate == CalendarDate("2027-03-12"))
        #expect(Self.parse("Review every weekday").recurrence?.frequency == .weekly)
        #expect(Self.parse("Review every weekday").recurrence?.daysOfWeek.count == 5)
        #expect(Self.parse("Water plants daily").recurrence?.frequency == .daily)
        #expect(Self.parse("Backup every other day").recurrence?.interval == 2)
        // The locale decides numeric dates when not given.
        #expect(NaturalDateParser.parse("Party on 3/12", now: Self.now, zone: Self.zone, locale: Locale(identifier: "en_GB")).dueDate == CalendarDate("2026-12-03"))
        #expect(NaturalDateParser.parse("Party on 3/12", now: Self.now, zone: Self.zone, locale: Locale(identifier: "en_US")).dueDate == CalendarDate("2027-03-12"))
    }
}
