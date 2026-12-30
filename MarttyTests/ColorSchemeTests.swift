import AppKit
import GhosttyKit
import Testing
@testable import Martty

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

    // Ghostty queues callbacks with an unretained runtime pointer, so keep it alive for the test process.
    private static let runtime = Result { try GhosttyRuntime(configFiles: []) }

    @Test func schemeChangesReattachAllViewersOnce() async throws {
        let runtime = try Self.runtime.get()
        runtime.setColorScheme(GHOSTTY_COLOR_SCHEME_DARK)
        let views = (0..<2).map { _ in runtime.makeSurface(command: "/bin/sleep 30", workingDirectory: nil) }
        let disconnected = runtime.makeSurface(command: "/usr/bin/true", workingDirectory: nil)
        defer {
            views.forEach { $0.free() }
            disconnected.free()
        }
        let exitedGeneration = disconnected.generation
        var exited = false
        disconnected.onChildExited = { _ in exited = true }
        let deadline = ContinuousClock.now + .seconds(5)
        while !exited, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(exited)

        for scheme in [GHOSTTY_COLOR_SCHEME_LIGHT, GHOSTTY_COLOR_SCHEME_DARK] {
            let previous = views.map(\.generation)
            try #require(!previous.contains(0))
            runtime.setColorScheme(scheme)
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
            #expect(disconnected.generation == exitedGeneration)
            let current = views.map(\.generation)
            #expect(!current.contains(0))
            #expect(Set(previous).isDisjoint(with: current))
            runtime.setColorScheme(scheme)
            #expect(views.map(\.generation) == current)
        }
    }
}
