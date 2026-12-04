import XCTest

@testable import Universe_Keyboard

final class UniverseKeyboardSettingsRouteTests: XCTestCase {
    func testParserAcceptsOnlyTheSettingsURL() throws {
        let accepted = try XCTUnwrap(URL(string: "universekeyboard://settings"))
        XCTAssertTrue(UniverseKeyboardSettingsRoute.selectsSettings(for: accepted))
        XCTAssertTrue(
            UniverseKeyboardSettingsRoute.selectsSettings(
                for: try XCTUnwrap(URL(string: "UniverseKeyboard://Settings"))))

        let rejected = [
            "https://settings",
            "universekeyboard://other",
            "universekeyboard://settings/extra",
            "universekeyboard://settings/",
            "universekeyboard://settings?tab=home",
            "universekeyboard://settings#fragment",
            "universekeyboard://ada@settings",
            "universekeyboard://settings:",
            "universekeyboard://settings:443",
            "universekeyboard://settings/settings",
        ]
        for raw in rejected {
            let url = try XCTUnwrap(URL(string: raw), raw)
            XCTAssertFalse(UniverseKeyboardSettingsRoute.selectsSettings(for: url), raw)
        }
        var credentials = URLComponents()
        credentials.scheme = "universekeyboard"
        credentials.host = "settings"
        credentials.user = "ada"
        credentials.password = "nope"
        XCTAssertFalse(UniverseKeyboardSettingsRoute.selectsSettings(for: try XCTUnwrap(credentials.url)))
    }

    @MainActor
    func testRouteCenterSelectsSettingsOnceAndIgnoresOtherURLs() throws {
        let center = UniverseKeyboardSettingsRouteCenter()
        center.receive(try XCTUnwrap(URL(string: "https://example.com")))
        XCTAssertFalse(center.consumeLatestRequest())
        let settings = try XCTUnwrap(URL(string: "universekeyboard://settings"))
        center.receive(settings)
        center.receive(settings)
        XCTAssertTrue(center.consumeLatestRequest())
        XCTAssertFalse(center.consumeLatestRequest())
        center.receive(try XCTUnwrap(URL(string: "universekeyboard://settings/nope")))
        XCTAssertFalse(center.consumeLatestRequest())
        center.receive(settings)
        XCTAssertTrue(center.consumeLatestRequest())
    }

    func testAppAndContentViewWireTheStrictRouteWithoutDismissingTheActivationSheet() throws {
        let app = try source("Universe Keyboard/App/Universe_KeyboardApp.swift")
        let content = try source("Universe Keyboard/App/ContentView.swift")
        XCTAssertTrue(app.contains(".onOpenURL"))
        XCTAssertTrue(content.contains(".onOpenURL"))
        XCTAssertTrue(content.contains("UniverseKeyboardSettingsRouteCenter"))
        XCTAssertTrue(content.contains("selectedTab = .settings"))
        let handler = try body(ofFunction: "func applyIncomingSettingsURL", in: content)
        XCTAssertFalse(handler.contains("showActivationGuide"))
        let plist = try source("config/Info.plist")
        XCTAssertTrue(plist.contains("CFBundleURLTypes"))
        XCTAssertTrue(plist.contains("universekeyboard"))
        XCTAssertTrue(plist.contains("com.DoubleShy0N.Universe-Keyboard.settings"))
    }

    private func source(_ relativePath: String) throws -> String {
        let testsDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let projectRoot = testsDirectory.deletingLastPathComponent()
        return try String(contentsOf: projectRoot.appendingPathComponent(relativePath), encoding: .utf8)
    }

    private func body(ofFunction declaration: String, in source: String) throws -> String {
        guard let start = source.range(of: declaration)?.lowerBound,
            let openBrace = source[start...].firstIndex(of: "{")
        else { throw missing(declaration) }
        var depth = 0
        var index = openBrace
        while index < source.endIndex {
            let character = source[index]
            if character == "{" { depth += 1 }
            if character == "}" {
                depth -= 1
                if depth == 0 {
                    return String(source[start..<source.index(after: index)])
                }
            }
            index = source.index(after: index)
        }
        throw missing(declaration)
    }

    private func missing(_ declaration: String) -> NSError {
        NSError(
            domain: "UniverseKeyboardSettingsRouteTests", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "missing \(declaration)"])
    }
}
