import XCTest

@testable import RimeBridge

final class RimeRuntimeAppearanceReResolveTests: XCTestCase {
    func testNilPendingWithoutActivationAttemptsResolveOnce() {
        var resolveCount = 0
        let result = RimeRuntimeAppearanceReResolve.resolvePendingDirectories(
            pendingDirectoriesAreNil: true,
            hasActivatedVisibleRimeRuntime: false,
            resolve: {
                resolveCount += 1
                return (sharedDir: "/tmp/shared", userDir: "/tmp/user")
            }
        )
        XCTAssertTrue(result.didAttempt)
        XCTAssertEqual(result.directories?.sharedDir, "/tmp/shared")
        XCTAssertEqual(result.directories?.userDir, "/tmp/user")
        XCTAssertEqual(resolveCount, 1)
    }

    func testExistingPendingDoesNotResolveAgain() {
        var resolveCount = 0
        let result = RimeRuntimeAppearanceReResolve.resolvePendingDirectories(
            pendingDirectoriesAreNil: false,
            hasActivatedVisibleRimeRuntime: false,
            resolve: {
                resolveCount += 1
                return (sharedDir: "/tmp/shared", userDir: "/tmp/user")
            }
        )
        XCTAssertFalse(result.didAttempt)
        XCTAssertNil(result.directories)
        XCTAssertEqual(resolveCount, 0)
    }

    func testAlreadyActivatedNeverDoubleInstallsResolve() {
        var resolveCount = 0
        let result = RimeRuntimeAppearanceReResolve.resolvePendingDirectories(
            pendingDirectoriesAreNil: true,
            hasActivatedVisibleRimeRuntime: true,
            resolve: {
                resolveCount += 1
                return (sharedDir: "/tmp/shared", userDir: "/tmp/user")
            }
        )
        XCTAssertFalse(result.didAttempt)
        XCTAssertNil(result.directories)
        XCTAssertEqual(resolveCount, 0)
    }

    func testNilToStillUnavailableKeepsFakeEnginePath() {
        let result = RimeRuntimeAppearanceReResolve.resolvePendingDirectories(
            pendingDirectoriesAreNil: true,
            hasActivatedVisibleRimeRuntime: false,
            resolve: { nil }
        )
        XCTAssertTrue(result.didAttempt)
        XCTAssertNil(result.directories)
    }

    func testShouldReResolveMatchesPackagePredicate() {
        XCTAssertTrue(
            RimeRuntimeAppearanceReResolve.shouldReResolve(
                pendingDirectoriesAreNil: true,
                hasActivatedVisibleRimeRuntime: false
            )
        )
        XCTAssertFalse(
            RimeRuntimeAppearanceReResolve.shouldReResolve(
                pendingDirectoriesAreNil: false,
                hasActivatedVisibleRimeRuntime: false
            )
        )
        XCTAssertFalse(
            RimeRuntimeAppearanceReResolve.shouldReResolve(
                pendingDirectoriesAreNil: true,
                hasActivatedVisibleRimeRuntime: true
            )
        )
    }
}
