import AppKit
import GhosttyKit
import Testing
@testable import HerdingGhosts

@MainActor
struct ColorSchemeTests {
    @Test(arguments: [
        (NSAppearance.Name.aqua, GHOSTTY_COLOR_SCHEME_LIGHT),
        (.vibrantLight, GHOSTTY_COLOR_SCHEME_LIGHT),
        (.accessibilityHighContrastAqua, GHOSTTY_COLOR_SCHEME_LIGHT),
        (.darkAqua, GHOSTTY_COLOR_SCHEME_DARK),
        (.vibrantDark, GHOSTTY_COLOR_SCHEME_DARK),
        (.accessibilityHighContrastDarkAqua, GHOSTTY_COLOR_SCHEME_DARK),
    ])
    func schemeFollowsAppearance(name: NSAppearance.Name, expected: ghostty_color_scheme_e) throws {
        let appearance = try #require(NSAppearance(named: name))
        #expect(GhosttyRuntime.colorScheme(for: appearance) == expected)
    }
}
