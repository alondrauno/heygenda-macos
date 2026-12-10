import Foundation

/// What quick add read from a typed line: the title and any due date, time, repeat and importance it named.
public struct ParsedTaskInput: Equatable, Sendable {
    public var title: String
    public var dueDate: CalendarDate?
    public var dueTime: LocalTime?
    public var recurrence: RecurrenceRule?
    public var important = false

    public var hasSchedule: Bool { dueDate != nil || dueTime != nil || recurrence != nil }
}

/// Offline, English-keyword parser for quick add (BL-030, TODO-ADD-01): "Pay rent every month on the 1st", "Call Sam
/// tomorrow at 3pm", "Report next friday !". A port of Windows `NaturalDateParser` with the same rules and test vectors;
/// it never contacts a service. A line that would leave no title is kept as typed.
public enum NaturalDateParser {
    static let dayNames = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    static let monthNames = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]

    /// `dayFirst`: numeric dates such as 3/12 read day first (from the locale's short date order when nil).
    public static func parse(_ input: String, now: Date, zone: TimeZone = .current, locale: Locale = .current, dayFirst: Bool? = nil) -> ParsedTaskInput {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let today = CalendarDate(now, in: zone)
        var text = " " + trimmed + " "
        var date: CalendarDate?
        var time: LocalTime?
        var rule: RecurrenceRule?
        var important = false
        let localeOrder = (DateFormatter.dateFormat(fromTemplate: "yMd", options: 0, locale: locale) ?? "M").first { "dMy".contains($0) }
        let dayFirst = dayFirst ?? (localeOrder == "d")

        if let m = first(importantPattern, text) { important = true; text = cut(text, m) }
        if let m = first(everyPattern, text) { rule = readRecurrence(m, text); text = cut(text, m) }
        if let m = first(timePattern, text), let t = readTime(m, text) { time = t; text = cut(text, m) }
        for reader in dateReaders {
            guard let m = first(reader.pattern, text), let value = reader.read(Groups(match: m, text: text), today, dayFirst) else { continue }
            date = value.date
            if time == nil { time = value.time }
            text = cut(text, m)
            break
        }

        let title = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: ",;-")).trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return ParsedTaskInput(title: trimmed) }

        if var r = rule {
            if date == nil {
                date = r.frequency == .weekly && !r.daysOfWeek.isEmpty ? nextOnOrAfter(today, r.daysOfWeek) : today
            }
            r.anchor = date
            rule = r
        } else if let time, date == nil {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = zone
            let c = cal.dateComponents([.hour, .minute, .second], from: now)
            date = LocalTime(hour: c.hour!, minute: c.minute!, second: c.second!) < time ? today : today.adding(days: 1)
        }
        return ParsedTaskInput(title: title, dueDate: date, dueTime: time, recurrence: rule, important: important)
    }

    // MARK: - Patterns (the Windows parser's)

    static let months = "jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?"
    static let importantPattern = regex(#"\s(?:!|!important|!!)\s*$"#)
    static let everyPattern = regex(#"\s(?:(?:repeat(?:s|ing)?\s+)?every\s+(?:(?<other>other)\s+|(?<n>\d{1,3})\s+)?(?<word>days?|weeks?|months?|years?|weekdays?|mon(?:day)?|tue(?:sday)?|wed(?:nesday)?|thu(?:rsday)?|fri(?:day)?|sat(?:urday)?|sun(?:day)?)|(?<word2>daily|weekly|monthly|yearly|annually))\s"#)
    static let timePattern = regex(#"\s(?:at\s+)?(?:(?<noon>noon|midnight)|(?<h>\d{1,2})(?::(?<m>\d{2}))?\s*(?<ap>am|pm|a\.m\.|p\.m\.)|(?:at\s+)(?<h2>\d{1,2}):(?<m2>\d{2})|(?<h3>[01]?\d|2[0-3]):(?<m3>[0-5]\d))\s"#)

    struct Groups {
        let match: NSTextCheckingResult
        let text: String
        func callAsFunction(_ name: String) -> String? {
            let r = match.range(withName: name)
            guard r.location != NSNotFound, let range = Range(r, in: text) else { return nil }
            return String(text[range])
        }
    }

    struct DateReader {
        let pattern: NSRegularExpression
        let read: (Groups, CalendarDate, Bool) -> (date: CalendarDate, time: LocalTime?)?
    }

    static let dateReaders: [DateReader] = [
        DateReader(pattern: regex(#"\s(?:due\s+|by\s+)?(?:the\s+)?day\s+after\s+tomorrow\s"#)) { _, today, _ in (today.adding(days: 2), nil) },
        DateReader(pattern: regex(#"\s(?:due\s+|by\s+)?(?<w>today|tonight|tomorrow|tmrw|tmr)\s"#)) { g, today, _ in
            switch g("w")?.lowercased() {
            case "today": return (today, nil)
            case "tonight": return (today, LocalTime(hour: 20, minute: 0))
            default: return (today.adding(days: 1), nil)
            }
        },
        DateReader(pattern: regex(#"\s(?:due\s+|by\s+)?in\s+(?<n>\d{1,3})\s+(?<u>days?|weeks?|months?|years?)\s"#)) { g, today, _ in
            guard let n = g("n").flatMap(Int.init), let u = g("u")?.lowercased().first else { return nil }
            switch u {
            case "d": return (today.adding(days: n), nil)
            case "w": return (today.adding(days: 7 * n), nil)
            case "m": return (today.adding(months: n), nil)
            default: return (today.adding(months: 12 * n), nil)
            }
        },
        DateReader(pattern: regex(#"\s(?:due\s+|by\s+)?next\s+(?<u>week|month|year)\s"#)) { g, today, _ in
            switch g("u")?.lowercased() {
            case "week": return (Recurrence.weekStart(today).adding(days: 7), nil)
            case "month": return (CalendarDate(year: today.year, month: today.month, day: 1).adding(months: 1), nil)
            default: return (CalendarDate(year: today.year + 1, month: 1, day: 1), nil)
            }
        },
        DateReader(pattern: regex(#"\s(?:due\s+|by\s+)?(?:this\s+)?weekend\s"#)) { _, today, _ in
            ([1, 7].contains(today.weekday) ? today : nextOnOrAfter(today, [.saturday]), nil)
        },
        DateReader(pattern: regex(#"\s(?:due\s+|by\s+|on\s+)?(?<next>next\s+|this\s+)?(?<d>monday|tuesday|wednesday|thursday|friday|saturday|sunday)\s"#), read: readWeekday),
        DateReader(pattern: regex(#"\s(?:due\s+|by\s+|on\s+|(?<next>next\s+|this\s+))(?<d>mon|tues?|wed|thur?s?|fri|sat|sun)\s"#), read: readWeekday),
        DateReader(pattern: regex(#"\s(?:due\s+|by\s+|on\s+)?(?<y>\d{4})-(?<mo>\d{1,2})-(?<d>\d{1,2})\s"#)) { g, _, _ in
            guard let y = g("y").flatMap(Int.init), let mo = g("mo").flatMap(Int.init), let d = g("d").flatMap(Int.init), let date = build(y, mo, d) else { return nil }
            return (date, nil)
        },
        DateReader(pattern: regex(#"\s(?:due\s+|by\s+|on\s+)?(?<mn>"# + months + #")\.?\s+(?<d>\d{1,2})(?:st|nd|rd|th)?(?:,?\s+(?<y>\d{4}))?\s"#)) { g, today, _ in
            fromParts(today, monthIndex(g("mn") ?? ""), g("d") ?? "", g("y"))
        },
        DateReader(pattern: regex(#"\s(?:due\s+|by\s+|on\s+)?(?:the\s+)?(?<d>\d{1,2})(?:st|nd|rd|th)?\s+(?:of\s+)?(?<mn>"# + months + #")\.?(?:,?\s+(?<y>\d{4}))?\s"#)) { g, today, _ in
            fromParts(today, monthIndex(g("mn") ?? ""), g("d") ?? "", g("y"))
        },
        DateReader(pattern: regex(#"\s(?:due\s+|by\s+|on\s+)(?<a>\d{1,2})[/.](?<b>\d{1,2})(?:[/.](?<y>\d{2,4}))?\s"#)) { g, today, dayFirst in
            guard let a = g("a"), let b = g("b"), let month = Int(dayFirst ? b : a) else { return nil }
            var year = g("y")
            if year?.count == 2 { year = "20" + year! }
            return fromParts(today, month, dayFirst ? a : b, year)
        },
        DateReader(pattern: regex(#"\s(?:due\s+|by\s+)?on\s+the\s+(?<d>\d{1,2})(?:st|nd|rd|th)\s"#)) { g, today, _ in
            guard let day = g("d").flatMap(Int.init) else { return nil }
            if let date = build(today.year, today.month, day), date >= today { return (date, nil) }
            let next = CalendarDate(year: today.year, month: today.month, day: 1).adding(months: 1)
            return build(next.year, next.month, day).map { ($0, nil) }
        },
    ]

    // MARK: - Readers

    static func readRecurrence(_ m: NSTextCheckingResult, _ text: String) -> RecurrenceRule {
        let g = Groups(match: m, text: text)
        let word = (g("word") ?? g("word2") ?? "").lowercased()
        var interval = g("n").flatMap(Int.init) ?? 1
        if g("other") != nil { interval = 2 }
        interval = min(max(interval, 1), 999)
        var rule = RecurrenceRule(frequency: .weekly, interval: interval)
        switch word {
        case "daily", "day", "days": rule.frequency = .daily
        case "weekly", "week", "weeks": rule.frequency = .weekly
        case "monthly", "month", "months": rule.frequency = .monthly
        case "yearly", "annually", "year", "years": rule.frequency = .yearly
        case "weekday", "weekdays": rule.daysOfWeek = [.monday, .tuesday, .wednesday, .thursday, .friday]
        default: if let day = dayIndex(word) { rule.daysOfWeek = [day] }
        }
        return rule
    }

    static func readTime(_ m: NSTextCheckingResult, _ text: String) -> LocalTime? {
        let g = Groups(match: m, text: text)
        if let noon = g("noon") { return noon.lowercased() == "noon" ? LocalTime(hour: 12, minute: 0) : LocalTime(hour: 0, minute: 0) }
        guard var hour = (g("h") ?? g("h2") ?? g("h3")).flatMap(Int.init) else { return nil }
        let minuteText = g("m") ?? g("m2") ?? g("m3")
        let minute = minuteText.flatMap(Int.init) ?? 0
        let meridiem = (g("ap") ?? "").lowercased()
        if !meridiem.isEmpty {
            guard (1...12).contains(hour) else { return nil }
            hour = hour % 12 + (meridiem.hasPrefix("p") ? 12 : 0)
        } else if minuteText == nil {
            return nil
        }
        return (0..<24).contains(hour) && (0..<60).contains(minute) ? LocalTime(hour: hour, minute: minute) : nil
    }

    static func readWeekday(_ g: Groups, _ today: CalendarDate, _: Bool) -> (date: CalendarDate, time: LocalTime?)? {
        guard let day = dayIndex(g("d") ?? "") else { return nil }
        if g("next")?.trimmingCharacters(in: .whitespaces).lowercased() == "next" {
            return (nextOnOrAfter(Recurrence.weekStart(today).adding(days: 7), [day]), nil)
        }
        return (nextOnOrAfter(today.adding(days: 1), [day]), nil)
    }

    static func fromParts(_ today: CalendarDate, _ month: Int, _ dayText: String, _ yearText: String?) -> (date: CalendarDate, time: LocalTime?)? {
        guard let day = Int(dayText) else { return nil }
        if let yearText, let year = Int(yearText) { return build(year, month, day).map { ($0, nil) } }
        guard var date = build(today.year, month, day) else { return nil }
        if date < today { date = build(today.year + 1, month, day) ?? date }
        return (date, nil)
    }

    static func build(_ year: Int, _ month: Int, _ day: Int) -> CalendarDate? {
        guard (1900...9999).contains(year), (1...12).contains(month), day >= 1, day <= CalendarDate.daysIn(year: year, month: month) else { return nil }
        return CalendarDate(year: year, month: month, day: day)
    }

    static func nextOnOrAfter(_ start: CalendarDate, _ days: Set<Weekday>) -> CalendarDate {
        for offset in 0..<7 {
            let candidate = start.adding(days: offset)
            if days.contains(Weekday(number: candidate.weekday)) { return candidate }
        }
        return start
    }

    static func dayIndex(_ text: String) -> Weekday? {
        let lower = text.lowercased()
        guard lower.count >= 3 else { return nil }
        guard let i = dayNames.firstIndex(where: { $0.hasPrefix(String(lower.prefix(3))) }) else { return nil }
        return Weekday(number: i + 1)
    }

    static func monthIndex(_ text: String) -> Int {
        let prefix = String(text.lowercased().prefix(3))
        return (monthNames.firstIndex { $0.hasPrefix(prefix) } ?? 0) + 1
    }

    // MARK: - Helpers

    static func regex(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) }

    static func first(_ re: NSRegularExpression, _ text: String) -> NSTextCheckingResult? {
        re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
    }

    /// Removes the match, leaving a space so the words around it stay apart.
    static func cut(_ text: String, _ m: NSTextCheckingResult) -> String {
        guard let range = Range(m.range, in: text) else { return text }
        return text.replacingCharacters(in: range, with: " ")
    }
}
