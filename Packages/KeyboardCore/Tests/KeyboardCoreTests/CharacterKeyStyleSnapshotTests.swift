import XCTest

@testable import KeyboardCore

/// PERF-107-IOS17-P1-CACHE-001: `CharacterKeyStyle(snapshot:)` must produce the
/// exact same style as the `UserDefaults` initializer, so merging the three
/// appearance reads into one snapshot cannot change behaviour.
final class CharacterKeyStyleSnapshotTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let suite = "uk.character-key-style-snapshot-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    func testSnapshotStyleMatchesDefaultsStyle() {
        let defaults = makeDefaults()
        let style0 = CharacterKeyStyle(defaults: defaults)
        XCTAssertEqual(style0, CharacterKeyStyle(snapshot: SettingsSnapshot(defaults: defaults)))

        defaults.set(21, forKey: CharacterKeyStyle.sizeKey)
        defaults.set(true, forKey: CharacterKeyStyle.boldKey)
        defaults.set(CharacterKeyStyle.ChineseCase.lower.rawValue, forKey: CharacterKeyStyle.chinese26Key)
        defaults.set(CharacterKeyStyle.ChineseCase.lower.rawValue, forKey: CharacterKeyStyle.chinese9Key)
        defaults.set(CharacterKeyStyle.EnglishCase.upper.rawValue, forKey: CharacterKeyStyle.english26Key)

        let fromDefaults = CharacterKeyStyle(defaults: defaults)
        let fromSnapshot = CharacterKeyStyle(snapshot: SettingsSnapshot(defaults: defaults))
        XCTAssertEqual(fromDefaults, fromSnapshot)
        XCTAssertEqual(fromSnapshot.size, 21)
        XCTAssertTrue(fromSnapshot.bold)
        XCTAssertEqual(fromSnapshot.chinese26, .lower)
    }

    func testEmptySnapshotFallsBackToDefaults() {
        let defaults = makeDefaults()
        let style = CharacterKeyStyle(snapshot: SettingsSnapshot(defaults: defaults))
        XCTAssertEqual(style, CharacterKeyStyle(defaults: defaults))
    }
}
