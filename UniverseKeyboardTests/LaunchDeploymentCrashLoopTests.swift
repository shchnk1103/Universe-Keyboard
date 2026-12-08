import Foundation
import XCTest

@testable import Universe_Keyboard

/// Regression cover for the launch crash loop of BUG-105-APP-LAUNCH-CRASH-001.
///
/// The 1.0.5 first-launch deployment wrote its retry-suppression bit only *after*
/// `deploymentService.deploy` returned, so a crash or watchdog kill inside the transaction
/// left `rime_needs_deploy` armed and the next launch repeated the same work. Each fixture
/// below reproduces one killed launch: the pre-deploy attempt write survives, the
/// in-progress marker survives, and the post-deploy bookkeeping never happens.
@MainActor
final class LaunchDeploymentCrashLoopTests: XCTestCase {
    private static let build = "1.0.6(1)"

    func testThirdInterruptedAttemptLatchesSuppressionAndFailedState() async {
        let settings = LaunchTestSettingsStore()
        let service = LaunchTestDeploymentService(succeeded: true)

        for attempt in 1...RimeDeploymentAttemptLedger.maximumAutomaticAttemptsPerBuild {
            let store = makeLaunchTestStore(
                settings: settings,
                persistence: settings,
                deploymentService: service,
                buildIdentifier: Self.build
            )
            store.load()

            // The launch gets as far as recording the attempt, then dies. Production
            // writes this before any staging, hashing or librime work.
            XCTAssertTrue(
                store.beginAutomaticDeploymentAttempt(),
                "attempt \(attempt) must still be allowed while the build has budget")
            XCTAssertEqual(
                settings.integer(forKey: "rime_deploy_attempt_count"), attempt,
                "the attempt counter is persisted before deployment work starts")

            // Kill: only the pre-deploy writes survive, no post-deploy bookkeeping runs.
            settings.set(true, forKey: "rime_deploying")
            settings.set(true, forKey: "rime_needs_deploy")
            settings.set(false, forKey: "rime_deployed")
            settings.removeObject(forKey: "rime_deploy_auto_retry_suppressed")
        }

        // Next launch after the third kill: the budget is gone, so nothing re-arms.
        let store = makeLaunchTestStore(
            settings: settings,
            persistence: settings,
            deploymentService: service,
            buildIdentifier: Self.build
        )
        store.load()
        await store.triggerPendingDeploymentIfNeeded()

        let requests = await service.requestCount()
        XCTAssertEqual(requests, 0, "an exhausted build must not deploy automatically")
        XCTAssertEqual(store.deploymentState, .failed)
        XCTAssertEqual(settings.bool(forKey: "rime_deploy_auto_retry_suppressed"), true)
        XCTAssertEqual(settings.bool(forKey: "rime_deploying"), false)
        XCTAssertEqual(settings.bool(forKey: "rime_needs_deploy"), true)
        XCTAssertFalse(store.beginAutomaticDeploymentAttempt())

        // The manual redeploy entry in keyboard settings stays available and, once the
        // deployment verifies, restores the automatic budget for later intents.
        await store.triggerDeployment()
        let retried = await service.requestCount()
        XCTAssertEqual(retried, 1, "manual redeploy must still reach the deployment service")
        XCTAssertEqual(store.deploymentState, .deployed)
        XCTAssertEqual(settings.integer(forKey: "rime_deploy_attempt_count"), 0)
        XCTAssertEqual(settings.bool(forKey: "rime_deploy_auto_retry_suppressed"), false)
    }

    func testInterruptedAttemptsBelowTheCapKeepRetryingAutomatically() async {
        let settings = LaunchTestSettingsStore()
        let service = LaunchTestDeploymentService(succeeded: true)

        // One killed launch, then a healthy launch: automatic retry must self-heal rather
        // than leave the user with a permanently failed state.
        let killed = makeLaunchTestStore(
            settings: settings,
            persistence: settings,
            deploymentService: service,
            buildIdentifier: Self.build
        )
        killed.load()
        XCTAssertTrue(killed.beginAutomaticDeploymentAttempt())
        settings.set(true, forKey: "rime_deploying")
        settings.set(true, forKey: "rime_needs_deploy")
        settings.removeObject(forKey: "rime_deploy_auto_retry_suppressed")

        let recovered = makeLaunchTestStore(
            settings: settings,
            persistence: settings,
            deploymentService: service,
            buildIdentifier: Self.build
        )
        recovered.load()
        XCTAssertEqual(
            recovered.deploymentState, .needsDeploy,
            "an interruption below the cap keeps the intent armed")
        XCTAssertEqual(settings.bool(forKey: "rime_deploy_auto_retry_suppressed"), false)

        await recovered.triggerPendingDeploymentIfNeeded()
        let requests = await service.requestCount()
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(recovered.deploymentState, .deployed)
        XCTAssertEqual(settings.integer(forKey: "rime_deploy_attempt_count"), 0)
    }

    func testAttemptBudgetIsScopedToTheInstalledBuild() async {
        let settings = LaunchTestSettingsStore()
        let service = LaunchTestDeploymentService(succeeded: true)

        for _ in 1...RimeDeploymentAttemptLedger.maximumAutomaticAttemptsPerBuild {
            let store = makeLaunchTestStore(
                settings: settings,
                persistence: settings,
                deploymentService: service,
                buildIdentifier: "1.0.5(105)"
            )
            store.load()
            XCTAssertTrue(store.beginAutomaticDeploymentAttempt())
        }
        XCTAssertEqual(
            settings.integer(forKey: "rime_deploy_attempt_count"),
            RimeDeploymentAttemptLedger.maximumAutomaticAttemptsPerBuild
        )

        // Shipping a new build re-arms automatic deployment exactly once per build.
        let upgraded = makeLaunchTestStore(
            settings: settings,
            persistence: settings,
            deploymentService: service,
            buildIdentifier: "1.0.6(1)"
        )
        let upgradedLedger = RimeDeploymentAttemptLedger(
            persistence: settings,
            buildIdentifier: "1.0.6(1)"
        )
        XCTAssertEqual(
            upgradedLedger.attemptsForCurrentBuild, 0,
            "another build's attempts must not count against this one")
        XCTAssertFalse(upgradedLedger.isAutomaticBudgetExhausted)

        upgraded.load()
        XCTAssertTrue(upgraded.beginAutomaticDeploymentAttempt())
        XCTAssertEqual(upgradedLedger.attemptsForCurrentBuild, 1)
        // The previous build's spent budget is still recorded, just not applied here.
        XCTAssertEqual(
            RimeDeploymentAttemptLedger(persistence: settings, buildIdentifier: "1.0.5(105)")
                .isAutomaticBudgetExhausted,
            false,
            "the stored counter now belongs to the new build")
    }

    func testExplicitCancelSuppressesAutomaticRetryImmediately() async {
        // A user cancellation is a human decision, not a crash: it must not spend the rest
        // of the budget before automatic work stops.
        let settings = LaunchTestSettingsStore(values: ["rime_needs_deploy": true])
        let service = LaunchTestDeploymentService(succeeded: false)
        let store = makeLaunchTestStore(
            settings: settings,
            persistence: settings,
            deploymentService: service,
            buildIdentifier: Self.build
        )

        store.load()
        XCTAssertTrue(store.beginAutomaticDeploymentAttempt())
        store.deploymentState = .deploying
        store.cancelDeployment()

        XCTAssertEqual(store.deploymentState, .failed)
        XCTAssertEqual(settings.bool(forKey: "rime_deploy_auto_retry_suppressed"), true)

        await store.triggerPendingDeploymentIfNeeded()
        let requests = await service.requestCount()
        XCTAssertEqual(requests, 0)
    }
}
