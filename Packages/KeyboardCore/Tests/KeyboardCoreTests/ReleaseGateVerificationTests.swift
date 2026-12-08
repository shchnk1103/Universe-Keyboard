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

    /// The gate must arm for every legacy combination too, and the short-
    /// circuit order must keep `productDefaultOn` dominant: a Debug build with
    /// the opt-in flag stored but the Product Gate OFF still arms only through
    /// the legacy path, which is exactly the fail-closed shape the arm
    /// consumes (productDefaultOn is the first condition checked).
    func testGateDecisionOrderKeepsProductDefaultDominant() {
        // Product Gate ON arms regardless of the legacy inputs.
        XCTAssertTrue(
            ResponsiveRimePreflight.shouldArmDualGate(
                defaults: nil, isDebugBuild: false, compileFlagEnabled: false,
                productDefaultOn: true))
        // Product Gate OFF falls through to the legacy Debug opt-in chain:
        // a Release build cannot arm, a Debug build with the opt-in can.
        XCTAssertFalse(
            ResponsiveRimePreflight.shouldArmDualGate(
                defaults: nil, isDebugBuild: false, compileFlagEnabled: false,
                productDefaultOn: false))
        XCTAssertFalse(
            ResponsiveRimePreflight.shouldArmDualGate(
                defaults: nil, isDebugBuild: true, compileFlagEnabled: false,
                productDefaultOn: false))
        XCTAssertTrue(
            ResponsiveRimePreflight.shouldArmDualGate(
                defaults: UserDefaults(), isDebugBuild: true,
                compileFlagEnabled: false, productDefaultOn: false))
    }
}
