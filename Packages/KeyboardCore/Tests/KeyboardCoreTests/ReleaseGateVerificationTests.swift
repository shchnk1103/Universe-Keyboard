import XCTest

@testable import KeyboardCore

/// PERF-106-PHASE2-001 (item 1): verification only, no semantic change. The
/// Release default must stay ON and must reach the bootstrap arm path without
/// being short-circuited by the legacy Debug opt-in chain.
final class ReleaseGateVerificationTests: XCTestCase {
    func testReleaseDefaultIsOnAndArmsWithoutDebugOrCompileFlag() {
        XCTAssertTrue(
            ResponsiveRimePreflight.productGateReleaseDefaultOn,
            "Release configuration must request the dual-gate path by default"
        )

        // `isDebugBuild: false` is the Release-equivalent evaluation: the
        // Product Gate default alone must arm the gate, with no Debug
        // UserDefaults opt-in and no compile flag involved.
        let armedInRelease = ResponsiveRimePreflight.shouldArmDualGate(
            defaults: nil,
            isDebugBuild: false,
            compileFlagEnabled: false
        )
        XCTAssertTrue(
            armedInRelease,
            "Release must not fall through to the legacy Debug-only arm"
        )
    }

    /// The bootstrap call site must pass the gate constant straight through to
    /// `shouldArmDualGate` (not a hard-coded false, not another flag).
    func testBootstrapPassesTheProductGateConstantToTheArmDecision() throws {
        let bootstrap = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()  // KeyboardCoreTests
                .deletingLastPathComponent()  // Tests
                .deletingLastPathComponent()  // Packages/KeyboardCore
                .deletingLastPathComponent()  // Packages
                .deletingLastPathComponent()  // worktree
                .appendingPathComponent(
                    "Keyboard/Controllers/KeyboardViewController+Bootstrap.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(
            bootstrap.contains(
                "productDefaultOn: ResponsiveRimePreflight.productGateReleaseDefaultOn"),
            "the bootstrap arm must consume productGateReleaseDefaultOn"
        )
        XCTAssertTrue(
            bootstrap.contains("guard dualGateRequested else { return false }"),
            "the arm decision must not be short-circuited before the guard"
        )
    }
}
