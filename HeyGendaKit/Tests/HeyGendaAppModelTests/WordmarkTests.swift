import SwiftUI
import Testing
@testable import HeyGendaUI

/// The two-tone wordmark (D-029, AL1-SPEC-0026 BRAND-06/08/20): "Hey" in the primary text token, "Genda" in the
/// accent-text (link) token of every palette, so both themes and both platforms read the same, with no new color.
@MainActor
@Suite("Wordmark")
struct WordmarkTests {
    static let palettes: [(String, Palette)] = [
        ("desktop light", .desktopLight), ("desktop dark", .desktopDark), ("phone light", .phoneLight), ("phone dark", .phoneDark),
    ]

    @Test func readsHeyGendaWithOneAccessibleName() {
        #expect(Wordmark.name == "Hey Genda")
        for (_, p) in Self.palettes {
            #expect(Wordmark.parts(p).map(\.text).joined(separator: " ") == Wordmark.name)
        }
    }

    @Test func heyUsesTheTextTokenAndGendaTheAccentToken() {
        for (name, p) in Self.palettes {
            let parts = Wordmark.parts(p)
            #expect(parts.count == 2, "\(name)")
            #expect(parts[0].color == p.text, "\(name): Hey uses the primary text token")
            #expect(parts[1].color == p.accent, "\(name): Genda uses the accent-text (link) token")
            #expect(p.text != p.accent, "\(name): two tones")
        }
    }
}
