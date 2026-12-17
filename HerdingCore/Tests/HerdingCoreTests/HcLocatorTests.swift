import Foundation
import Testing
@testable import HerdingCore

struct HcLocatorTests {
    @Test func locatorPrefersEnv() {
        let url = HcLocator.resolve(env: ["HC_PATH": "/opt/hc"], loginShellLookup: { "/usr/local/bin/hc" }, isExecutable: { _ in true })
        #expect(url == URL(filePath: "/opt/hc"))
    }

    @Test func locatorFallsBackToLoginShell() {
        let url = HcLocator.resolve(env: [:], loginShellLookup: { "/Users/me/.local/bin/hc\n" }, isExecutable: { _ in true })
        #expect(url == URL(filePath: "/Users/me/.local/bin/hc"))
    }

    @Test func locatorSkipsNonExecutable() {
        let url = HcLocator.resolve(env: ["HC_PATH": "/opt/broken"], loginShellLookup: { "/usr/local/bin/hc" }, isExecutable: { $0 != "/opt/broken" })
        #expect(url == URL(filePath: "/usr/local/bin/hc"))
    }

    @Test func locatorReturnsNilWhenNotFound() {
        #expect(HcLocator.resolve(env: [:], loginShellLookup: { nil }, isExecutable: { _ in true }) == nil)
        #expect(HcLocator.resolve(env: ["HC_PATH": "/opt/hc"], loginShellLookup: { "/x/hc" }, isExecutable: { _ in false }) == nil)
    }

    @Test func locatorIgnoresRelativeOrEmptyCandidates() {
        #expect(HcLocator.resolve(env: ["HC_PATH": ""], loginShellLookup: { "hc" }, isExecutable: { _ in true }) == nil)
    }
}
