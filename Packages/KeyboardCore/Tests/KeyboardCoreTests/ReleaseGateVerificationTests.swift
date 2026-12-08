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

        // Release-equivalent evaluation: the Product Gate default alone must
        // arm the gate with no Debug UserDefaults opt-in and no compile flag.
        XCTAssertTrue(
            ResponsiveRimePreflight.shouldArmDualGate(
                defaults: nil, isDebugBuild: false, compileFlagEnabled: false),
            "Release must not fall through to the legacy Debug-only arm")
    }

    /// The gate decision keeps `productDefaultOn` dominant: with the gate ON
    /// the arm fires regardless of the legacy inputs; with the gate OFF a
    /// Release-equivalent build cannot arm at all (no defaults, no compile
    /// flag) — exactly the fail-closed shape the bootstrap consumes.
    func testGateDecisionOrderKeepsProductDefaultDominant() {
        XCTAssertTrue(
            ResponsiveRimePreflight.shouldArmDualGate(
                defaults: nil, isDebugBuild: false, compileFlagEnabled: false,
                productDefaultOn: true))
        XCTAssertFalse(
            ResponsiveRimePreflight.shouldArmDualGate(
                defaults: nil, isDebugBuild: false, compileFlagEnabled: false,
                productDefaultOn: false))
        XCTAssertFalse(
            ResponsiveRimePreflight.shouldArmDualGate(
                defaults: nil, isDebugBuild: true, compileFlagEnabled: false,
                productDefaultOn: false))
    }
}
