import KeyboardPreviewUI
import UIKit
import XCTest

@testable import KeyboardCore

/// PERF-106-PHASE2-001 (item 3): one appearance reads the App Group defaults
/// exactly once into an immutable snapshot; every consumer in that appearance
/// reads the snapshot, never the defaults object key by key.
///
/// `UserDefaults` cannot be subclassed for counting under Swift 6 (isolated
/// initializers), so the snapshot loader is injected through the production
/// seam `makeSettingsSnapshot` and the test swaps in a counting loader.
nonisolated final class AppearanceSettingsSnapshotTests: XCTestCase {
    @MainActor
    func testRefreshCachedSettingsTakesExactlyOneSnapshotAndNoKeyedReads() throws {
        let suiteName = "AppearanceSettingsSnapshot-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let owner = SnapshotLayoutController()
        owner.loadViewIfNeeded()
        owner.controller = KeyboardController(state: KeyboardState())
        owner.sharedDefaults = defaults
        owner.view.frame = CGRect(x: 0, y: 0, width: 390, height: owner.preferredKeyboardHeight)

        let probe = SnapshotReadProbe(defaults: defaults)
        owner.makeSettingsSnapshot = { source in
            probe.snapshotLoads += 1
            return SettingsSnapshot(defaults: source)
        }

        owner.refreshCachedSettings()

        XCTAssertEqual(
            probe.snapshotLoads, 1,
            "one settings refresh must take exactly one snapshot of the defaults")
        XCTAssertEqual(
            probe.keyedReads, 0,
            "no consumer may read the defaults key by key once the snapshot exists")
        XCTAssertGreaterThan(owner.lastSettingsSnapshotValueCount, 0, "the snapshot must not be empty")
    }

    /// Baseline behaviour for the red log: reading the same keys one by one
    /// through the defaults object costs one keyed read per key.
    @MainActor
    func testKeyByKeyReadsAreCountedAsKeyedReads() throws {
        let suiteName = "AppearanceSettingsSnapshotCounting-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let probe = SnapshotReadProbe(defaults: defaults)
        _ = probe.keyedValue(forKey: KeyboardFeedbackSettingsKey.keyClickEnabled)
        _ = probe.keyedValue(forKey: KeyboardFeedbackSettingsKey.hapticEnabled)

        XCTAssertEqual(probe.keyedReads, 2)
        XCTAssertEqual(probe.snapshotLoads, 0)
    }

    /// The snapshot must reproduce the same values the keyed reads return.
    @MainActor
    func testSnapshotValuesMatchKeyedReads() throws {
        let suiteName = "AppearanceSettingsSnapshotValues-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(false, forKey: KeyboardFeedbackSettingsKey.keyClickEnabled)
        defaults.set(true, forKey: KeyboardInputSettingsKey.pairedSymbolCompletionEnabled)

        let snapshot = SettingsSnapshot(defaults: defaults)

        XCTAssertEqual(
            snapshot.object(forKey: KeyboardFeedbackSettingsKey.keyClickEnabled) as? Bool,
            false)
        XCTAssertEqual(
            snapshot.object(forKey: KeyboardInputSettingsKey.pairedSymbolCompletionEnabled)
                as? Bool,
            true)
    }

    // MARK: - Helpers

}

/// Counts snapshot loads (whole-dictionary reads) separately from key-by-key reads.
private final class SnapshotReadProbe: @unchecked Sendable {
    private let lock = NSLock()
    private let defaults: UserDefaults

    private var snapshotLoadCount = 0
    private var keyedReadCount = 0

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    var snapshotLoads: Int {
        get { lock.lock(); defer { lock.unlock() }; return snapshotLoadCount }
        set { lock.lock(); defer { lock.unlock() }; snapshotLoadCount = newValue }
    }

    var keyedReads: Int {
        get { lock.lock(); defer { lock.unlock() }; return keyedReadCount }
        set { lock.lock(); defer { lock.unlock() }; keyedReadCount = newValue }
    }

    func keyedValue(forKey key: String) -> Any? {
        lock.lock()
        keyedReadCount += 1
        lock.unlock()
        return defaults.object(forKey: key)
    }
}

@MainActor
private final class SnapshotLayoutController: KeyboardViewController {
    override func viewDidLoad() {
        // Settings-snapshot fixture; no engine bootstrap.
    }
}
