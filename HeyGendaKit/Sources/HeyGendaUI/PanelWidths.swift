import Foundation
import CoreGraphics

/// A resizable panel whose width is kept on this device across restarts (AL1-SPEC-0024 §4: the To-do sidebar; the
/// Notes columns), measured as the split view lays them out (the panel and its 4-pt gutter). Widths outside the panel's range (an older layout, a damaged value) are clamped.
public struct PanelWidth: Sendable, Equatable {
    public let key: String
    public let range: ClosedRange<CGFloat>

    public init(key: String, range: ClosedRange<CGFloat>) { self.key = key; self.range = range }

    public static let todoSidebar = PanelWidth(key: "panel.todo.sidebar", range: 204...364)
    public static let notesScopes = PanelWidth(key: "panel.notes.scopes", range: 204...324)
    public static let notesList = PanelWidth(key: "panel.notes.list", range: 308...528)

    func clamped(_ width: CGFloat) -> CGFloat? {
        guard width.isFinite, width > 0 else { return nil }
        return min(max(width, range.lowerBound), range.upperBound).rounded()
    }
}

public extension AppModel {
    /// The width the user last gave this panel, or nil (the layout's ideal width).
    func savedWidth(_ panel: PanelWidth) -> CGFloat? {
        guard let value = prefs.object(forKey: panel.key) as? Double else { return nil }
        return panel.clamped(CGFloat(value))
    }

    func saveWidth(_ width: CGFloat, for panel: PanelWidth) {
        guard let w = panel.clamped(width), savedWidth(panel) != w else { return }
        prefs.set(Double(w), forKey: panel.key)
    }
}
