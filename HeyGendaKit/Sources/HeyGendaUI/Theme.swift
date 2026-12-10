import SwiftUI
#if canImport(UIKit)
import UIKit
public typealias PlatformImage = UIImage
#else
import AppKit
public typealias PlatformImage = NSImage
#endif

public extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255, opacity: alpha)
    }

    init?(hexString: String) {
        let s = hexString.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(hex: v)
    }
}

/// Brand and theme tokens of design system 1.0.0 (heygenda-strategy design-system/tokens, pinned in design/tokens).
/// design/token-map.json says which token each field is; tools/design_lint.py checks the values, the tag palette and
/// the contrast of the pairs drawn on each other, and refuses color literals elsewhere. The desktop palette follows
/// Windows and the phone palette follows Android; both apps now use the same design-system tokens.
public struct Palette: Sendable {
    public let chrome: Color      // application base
    public let panel: Color       // cards and panels
    public let raised: Color      // composer, raised blocks, inputs
    public let line: Color        // borders and dividers
    public let text: Color
    public let muted: Color
    public let accent: Color      // accent text and selected icons
    public let brand: Color       // primary buttons and focus
    public let selected: Color    // selection and active navigation
    public let hover: Color
    public let star: Color
    public let danger: Color
    public let overdue: Color
    public let event: Color
    public let task: Color
    public let progress: Color
    public let onAccent: Color    // text on an accent fill (selected calendar day)
    public let inverse: Color     // snackbar and undo bar
    public let onInverse: Color   // text on the inverse surface
    public let inverseLink: Color // action text on the inverse surface
    public let isDark: Bool

    public static let phoneDark = Palette(
        chrome: Color(hex: 0x16151F), panel: Color(hex: 0x1E1D2A), raised: Color(hex: 0x252434), line: Color(hex: 0x33324A),
        text: Color(hex: 0xECEBF5), muted: Color(hex: 0xA4A3BE), accent: Color(hex: 0xBEBFF2), brand: Color(hex: 0x6C6DB0),
        selected: Color(hex: 0x302F54), hover: Color(hex: 0x2A293B), star: Color(hex: 0xF2C14E), danger: Color(hex: 0xFF7A7A),
        overdue: Color(hex: 0xFF7A7A), event: Color(hex: 0x6E8BFF), task: Color(hex: 0x5FD08A), progress: Color(hex: 0x7589FF),
        onAccent: Color(hex: 0x16151F), inverse: Color(hex: 0xECEBF5), onInverse: Color(hex: 0x16151F), inverseLink: Color(hex: 0x55569E), isDark: true)

    public static let phoneLight = Palette(
        chrome: Color(hex: 0xF6F4FA), panel: Color(hex: 0xFFFFFF), raised: Color(hex: 0xFAF9FD), line: Color(hex: 0xE2DFEE),
        text: Color(hex: 0x2A2940), muted: Color(hex: 0x5F5E7A), accent: Color(hex: 0x55569E), brand: Color(hex: 0x6C6DB0),
        selected: Color(hex: 0xE7E5F6), hover: Color(hex: 0xF0EEF8), star: Color(hex: 0xB26A00), danger: Color(hex: 0xC42B1C),
        overdue: Color(hex: 0xC42B1C), event: Color(hex: 0x3657D6), task: Color(hex: 0x16803C), progress: Color(hex: 0x3F55D6),
        onAccent: Color(hex: 0xFFFFFF), inverse: Color(hex: 0x2A2940), onInverse: Color(hex: 0xFFFFFF), inverseLink: Color(hex: 0xBEBFF2), isDark: false)

    public static let desktopDark = Palette(
        chrome: Color(hex: 0x16151F), panel: Color(hex: 0x1E1D2A), raised: Color(hex: 0x252434), line: Color(hex: 0x33324A),
        text: Color(hex: 0xECEBF5), muted: Color(hex: 0xA4A3BE), accent: Color(hex: 0xBEBFF2), brand: Color(hex: 0x6C6DB0),
        selected: Color(hex: 0x302F54), hover: Color(hex: 0x2A293B), star: Color(hex: 0xF2C14E), danger: Color(hex: 0xFF7A7A),
        overdue: Color(hex: 0xFF7A7A), event: Color(hex: 0x6E8BFF), task: Color(hex: 0x5FD08A), progress: Color(hex: 0x7589FF),
        onAccent: Color(hex: 0x16151F), inverse: Color(hex: 0xECEBF5), onInverse: Color(hex: 0x16151F), inverseLink: Color(hex: 0x55569E), isDark: true)

    public static let desktopLight = Palette(
        chrome: Color(hex: 0xF6F4FA), panel: Color(hex: 0xFFFFFF), raised: Color(hex: 0xFAF9FD), line: Color(hex: 0xE2DFEE),
        text: Color(hex: 0x2A2940), muted: Color(hex: 0x5F5E7A), accent: Color(hex: 0x55569E), brand: Color(hex: 0x6C6DB0),
        selected: Color(hex: 0xE7E5F6), hover: Color(hex: 0xF0EEF8), star: Color(hex: 0xB26A00), danger: Color(hex: 0xC42B1C),
        overdue: Color(hex: 0xC42B1C), event: Color(hex: 0x3657D6), task: Color(hex: 0x16803C), progress: Color(hex: 0x3F55D6),
        onAccent: Color(hex: 0xFFFFFF), inverse: Color(hex: 0x2A2940), onInverse: Color(hex: 0xFFFFFF), inverseLink: Color(hex: 0xBEBFF2), isDark: false)

    public static func current(dark: Bool) -> Palette {
        #if os(macOS)
        return dark ? desktopDark : desktopLight
        #else
        return dark ? phoneDark : phoneLight
        #endif
    }

    /// Tag colors: the per-theme tag palette shared with Windows, Web and Android (3:1 on the panel); never meaning alone
    /// (the name is always shown). Cyan and black complete the color-tag palette (AL1-SPEC-0023 §6); black is light in
    /// the dark theme so it stays visible.
    public func tag(_ name: String?) -> Color {
        switch name {
        case "gray": return Color(hex: isDark ? 0xA0A7B3 : 0x6B7280)
        case "red": return Color(hex: isDark ? 0xEF6B6B : 0xC62828)
        case "orange": return Color(hex: isDark ? 0xF0A640 : 0xC25400)
        case "yellow": return Color(hex: isDark ? 0xE6C84F : 0x9A7400)
        case "green": return Color(hex: isDark ? 0x6FCF74 : 0x2E7D32)
        case "teal": return Color(hex: isDark ? 0x4FC3B5 : 0x00796B)
        case "blue": return Color(hex: isDark ? 0x6C9CF0 : 0x2F6FDE)
        case "purple": return Color(hex: isDark ? 0xB28CF0 : 0x7B3FC4)
        case "pink": return Color(hex: isDark ? 0xF06BA5 : 0xC2185B)
        case "cyan": return Color(hex: isDark ? 0x4DD0E1 : 0x00838F)
        case "black": return Color(hex: isDark ? 0xC9CDD6 : 0x23232B)
        default: return muted
        }
    }
}

private struct PaletteKey: EnvironmentKey { static let defaultValue = Palette.phoneDark }

public extension EnvironmentValues {
    var palette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}

/// Spacing (4-pt grid) and radii shared by both apps.
public enum Space {
    public static let xs: CGFloat = 4, s: CGFloat = 8, m: CGFloat = 12, l: CGFloat = 16, xl: CGFloat = 20, xxl: CGFloat = 24
    public static let screen: CGFloat = 20 // horizontal phone screen padding
    public static let cardGap: CGFloat = 10
    public static let touch: CGFloat = 44  // smallest interactive target on iPhone (Android uses 48 dp)
}

public enum Radius {
    #if os(macOS)
    public static let card: CGFloat = 12, panel: CGFloat = 16, control: CGFloat = 10, chip: CGFloat = 8
    #else
    public static let card: CGFloat = 20, panel: CGFloat = 20, control: CGFloat = 14, chip: CGFloat = 10
    #endif
}

public enum ThemeMode: String, CaseIterable, Identifiable, Sendable {
    case dark = "Dark", light = "Light", system = "System"
    public var id: String { rawValue }
    public var colorScheme: ColorScheme? {
        switch self {
        case .dark: return .dark
        case .light: return .light
        case .system: return nil
        }
    }
}

public enum BrandImages {
    public static func image(_ name: String) -> PlatformImage? {
        guard let url = UIResources.bundle.url(forResource: "Images/" + name, withExtension: nil) else { return nil }
        #if canImport(UIKit)
        return UIImage(contentsOfFile: url.path)
        #else
        return NSImage(contentsOf: url)
        #endif
    }

    public static var logo: Image {
        if let img = image("heygenda_logo.png") {
            #if canImport(UIKit)
            return Image(uiImage: img)
            #else
            return Image(nsImage: img)
            #endif
        }
        return Image(systemName: "bird")
    }

    public static var mountains: Image? {
        guard let img = image("bg_mountains.jpg") else { return nil }
        #if canImport(UIKit)
        return Image(uiImage: img)
        #else
        return Image(nsImage: img)
        #endif
    }
}

/// The two-tone text wordmark (D-029, AL1-SPEC-0026): "Hey" in the primary text token, "Genda" in the accent-text
/// (link) token of the current theme, live text in the system typeface at semibold, never an image. Compact chrome
/// (the Mac header, the iPhone toolbar) shows the wordmark alone; the bird stays for the app icon, welcome, About and
/// empty states. One accessibility element named "Hey Genda".
public struct Wordmark: View {
    public static let name = "Hey Genda"
    /// The two parts and their palette colors, in reading order (the tests check them against the tokens).
    public static func parts(_ p: Palette) -> [(text: String, color: Color)] { [("Hey", p.text), ("Genda", p.accent)] }

    @Environment(\.palette) private var p
    let size: CGFloat
    public init(size: CGFloat = 17) { self.size = size }

    public var body: some View {
        let parts = Wordmark.parts(p)
        Text("\(Text(parts[0].text).foregroundStyle(parts[0].color)) \(Text(parts[1].text).foregroundStyle(parts[1].color))")
            .appFont(size, .semibold)
            .lineLimit(1)
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Wordmark.name)
            .accessibilityIdentifier("wordmark")
    }
}

/// The workspace background: misty mountains behind the panels, darkened or lifted for legibility (Windows default).
public struct WorkspaceBackground: View {
    @Environment(\.palette) var p
    let enabled: Bool
    public init(enabled: Bool = true) { self.enabled = enabled }
    public var body: some View {
        ZStack {
            p.chrome
            if enabled, let m = BrandImages.mountains {
                m.resizable().aspectRatio(contentMode: .fill)
                    .saturation(0.9)
                    .opacity(p.isDark ? 0.22 : 0.30)
                    .blur(radius: 1.5)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .ignoresSafeArea()
    }
}

/// Fixed design sizes that still follow Dynamic Type on iPhone (scaled relative to a text style); on the Mac, which has
/// no Dynamic Type, the size stays as designed.
public struct AppFont: ViewModifier {
    @ScaledMetric var size: CGFloat
    let weight: Font.Weight
    public init(size: CGFloat, weight: Font.Weight, relativeTo style: Font.TextStyle) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: style)
        self.weight = weight
    }
    public func body(content: Content) -> some View { content.font(.system(size: size, weight: weight)) }
}

public extension View {
    /// The smallest size of a sheet on the Mac, where sheets size to their content. iPhone sheets fill the screen, so
    /// nothing is set there (a 440-point minimum cut the left edge off on a 375-point iPhone SE).
    @ViewBuilder func macSheetFrame(minWidth: CGFloat, minHeight: CGFloat) -> some View {
        #if os(macOS)
        frame(minWidth: minWidth, minHeight: minHeight)
        #else
        self
        #endif
    }

    func appFont(_ size: CGFloat, _ weight: Font.Weight = .regular) -> some View {
        let style: Font.TextStyle = size >= 26 ? .largeTitle : size >= 20 ? .title2 : size >= 16 ? .body : size >= 13 ? .subheadline : .caption
        return modifier(AppFont(size: size, weight: weight, relativeTo: style))
    }
}
