import Foundation

/// Sidebar navigation preferences (AL1-SPEC-0024 §4), the same semantics as heygenda-web src/domain/navigation.ts:
/// which smart views sit at the top (pinned, in the user's order), which are hidden, whether "More views" is open and
/// whether the user's lists come before the pinned views. Kept on this device (UserDefaults, key `heygendaNav`): the
/// backend has no preference sync. List and group order is not here: it is the lists' and groups' own synced
/// `position`; a group's collapsed state is the group's device-local `collapsed` field.
public struct NavPrefs: Equatable, Sendable {
    public var pinned: [SmartView]
    public var hidden: [SmartView]
    public var moreOpen: Bool
    public var listsFirst: Bool

    public static let version = 1
    public static let defaultPinned: [SmartView] = [.myDay, .important, .planned]
    /// UserDefaults key of the encoded preferences.
    public static let storageKey = "heygendaNav"

    public init(pinned: [SmartView] = NavPrefs.defaultPinned, hidden: [SmartView] = [], moreOpen: Bool = false, listsFirst: Bool = false) {
        self.pinned = pinned
        self.hidden = hidden
        self.moreOpen = moreOpen
        self.listsFirst = listsFirst
    }

    public static var `default`: NavPrefs { NavPrefs() }

    /// Accepts anything (old, partial or damaged settings) and returns valid preferences; unknown values fall back to
    /// the defaults, valid choices are kept (an explicit empty pinned list too).
    public static func normalize(_ raw: Any?) -> NavPrefs {
        guard let r = raw as? [String: Any] else { return .default }
        func views(_ x: Any?) -> [SmartView]? {
            guard let xs = x as? [Any] else { return nil }
            var out: [SmartView] = []
            for case let s as String in xs { if let v = SmartView(key: s), !out.contains(v) { out.append(v) } }
            return out
        }
        let hidden = views(r["hidden"]) ?? []
        let pinned = (views(r["pinned"]) ?? defaultPinned).filter { !hidden.contains($0) }
        return NavPrefs(pinned: pinned, hidden: hidden, moreOpen: (r["moreOpen"] as? Bool) == true, listsFirst: (r["listsFirst"] as? Bool) == true)
    }

    /// Decodes stored preferences (JSON); anything unreadable gives the defaults.
    public static func decode(_ data: Data?) -> NavPrefs {
        guard let data, let raw = try? JSONSerialization.jsonObject(with: data) else { return .default }
        return normalize(raw)
    }

    /// The stored form, the same shape as the web's (`v`, view ids such as `myday`).
    public func encoded() -> Data {
        let obj: [String: Any] = ["v": NavPrefs.version, "pinned": pinned.map(\.key), "hidden": hidden.map(\.key), "moreOpen": moreOpen, "listsFirst": listsFirst]
        return (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data()
    }

    /// Views under "More views": neither pinned nor hidden, in the standard order.
    public var moreViews: [SmartView] { SmartView.allCases.filter { !pinned.contains($0) && !hidden.contains($0) } }

    /// Where a view appears.
    public enum Place: String, CaseIterable, Sendable, Identifiable {
        case top = "Top of the list", more = "More views", hidden = "Hidden"
        public var id: String { rawValue }
    }

    public func place(of v: SmartView) -> Place { pinned.contains(v) ? .top : hidden.contains(v) ? .hidden : .more }

    public func placing(_ v: SmartView, _ place: Place) -> NavPrefs {
        switch place {
        case .top: return pinning(v)
        case .hidden: return hiding(v)
        case .more: return showing(v).unpinning(v)
        }
    }

    public func pinning(_ v: SmartView) -> NavPrefs {
        guard !pinned.contains(v) else { return self }
        var p = self
        p.pinned.append(v)
        p.hidden.removeAll { $0 == v }
        return p
    }

    public func unpinning(_ v: SmartView) -> NavPrefs {
        var p = self
        p.pinned.removeAll { $0 == v }
        return p
    }

    public func hiding(_ v: SmartView) -> NavPrefs {
        var p = self
        p.pinned.removeAll { $0 == v }
        if !p.hidden.contains(v) { p.hidden.append(v) }
        return p
    }

    public func showing(_ v: SmartView) -> NavPrefs {
        var p = self
        p.hidden.removeAll { $0 == v }
        return p
    }

    /// Moves a pinned view up (-1) or down (+1) among the pinned views; unchanged when it cannot move.
    public func movingPinned(_ v: SmartView, by delta: Int) -> NavPrefs {
        guard let i = pinned.firstIndex(of: v), pinned.indices.contains(i + delta) else { return self }
        var p = self
        p.pinned.swapAt(i, i + delta)
        return p
    }

    public func canMovePinned(_ v: SmartView, by delta: Int) -> Bool {
        guard let i = pinned.firstIndex(of: v) else { return false }
        return pinned.indices.contains(i + delta)
    }
}

public extension SmartView {
    /// Stable identifier shared with the web client's preferences (`myday`, `important`, …).
    var key: String {
        switch self {
        case .myDay: return "myday"
        case .important: return "important"
        case .planned: return "planned"
        case .upcoming: return "upcoming"
        case .overdue: return "overdue"
        case .all: return "all"
        case .completed: return "completed"
        case .unscheduled: return "unscheduled"
        }
    }

    init?(key: String) {
        guard let v = SmartView.allCases.first(where: { $0.key == key }) else { return nil }
        self = v
    }
}

/// Ordering of lists and groups by their synced `position` (AL1-SPEC-0024 §4.2).
public enum NavOrder {
    /// Where an item goes when moved one step.
    public enum Step: Equatable, Sendable {
        /// It cannot move that way.
        case none
        /// Place it just before this id (nil: at the end).
        case before(String?)
    }

    /// New positions after moving `id` within `ordered` (the items as shown, in one scope: the ungrouped lists, one
    /// group's lists, or the groups) so that it ends up just before `beforeId` (nil: at the end). Returns only the items
    /// whose position changes, numbered 1…n in the new order, so a move writes as few records as possible.
    public static func positionsAfterMove(_ ordered: [(id: String, position: Double)], id: String, before beforeId: String?) -> [(id: String, position: Double)] {
        guard id != beforeId, let moved = ordered.first(where: { $0.id == id }) else { return [] }
        var rest = ordered.filter { $0.id != id }
        let at: Int
        if let beforeId {
            guard let i = rest.firstIndex(where: { $0.id == beforeId }) else { return [] }
            at = i
        } else {
            at = rest.count
        }
        rest.insert(moved, at: at)
        return rest.enumerated().compactMap { n, x in x.position == Double(n + 1) ? nil : (x.id, Double(n + 1)) }
    }

    /// Where to place `id` to move it one step up (-1) or down (+1) in `ordered`.
    public static func step(_ ordered: [String], id: String, by delta: Int) -> Step {
        guard let i = ordered.firstIndex(of: id) else { return .none }
        if delta < 0 { return i == 0 ? .none : .before(ordered[i - 1]) }
        if i == ordered.count - 1 { return .none }
        return .before(i + 2 < ordered.count ? ordered[i + 2] : nil)
    }
}
