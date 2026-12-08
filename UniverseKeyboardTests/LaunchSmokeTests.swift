import Foundation
import XCTest

@testable import Universe_Keyboard

/// Launch-equivalent bootstrap for BUG-105-APP-LAUNCH-CRASH-001.
///
/// These fixtures drive the exact sequence `ContentView.task` runs on a cold start —
/// `RimeSettingsStore.load()` followed by `triggerPendingDeploymentIfNeeded()` — against a
/// shared container in every state a real upgrade or interrupted install can produce. The
/// assertions are behavioural: no trap, bounded automatic work, and an app that stays usable
/// when deployment cannot finish.
@MainActor
final class LaunchSmokeTests: XCTestCase {
    private static let build = "1.0.6(1)"

    func testCleanAppGroupSeedsOneIntentAndDeploysOnce() async {
        let settings = LaunchTestSettingsStore()
        let service = LaunchTestDeploymentService(succeeded: true)
        let store = makeLaunchTestStore(
            settings: settings,
            persistence: settings,
            deploymentService: service,
            buildIdentifier: Self.build
        )

        store.load()
        XCTAssertEqual(settings.bool(forKey: "rime_needs_deploy"), true)

        await store.triggerPendingDeploymentIfNeeded()
        await store.triggerPendingDeploymentIfNeeded()

        let requests = await service.requestCount()
        XCTAssertEqual(requests, 1, "a seeded intent must produce exactly one automatic attempt")
        XCTAssertEqual(store.deploymentState, .deployed)
        XCTAssertEqual(settings.bool(forKey: "rime_deployed"), true)
        XCTAssertEqual(
            settings.integer(forKey: "rime_deploy_attempt_count"), 0,
            "a verified deployment restores the automatic budget")
    }

    func testAlreadyDeployedAppGroupDoesNotArmAnotherAttempt() async {
        let settings = LaunchTestSettingsStore(values: ["rime_deployed": true])
        let service = LaunchTestDeploymentService(succeeded: true)
        let store = makeLaunchTestStore(
            settings: settings,
            persistence: settings,
            deploymentService: service,
            buildIdentifier: Self.build
        )

        store.load()
        await store.triggerPendingDeploymentIfNeeded()

        let requests = await service.requestCount()
        XCTAssertEqual(requests, 0)
        XCTAssertEqual(store.deploymentState, .deployed)
    }

    func testArmedIntentSurvivesRelaunchWithoutDuplicatingWork() async {
        let settings = LaunchTestSettingsStore(values: ["rime_needs_deploy": true])
        let service = LaunchTestDeploymentService(succeeded: true)
        let store = makeLaunchTestStore(
            settings: settings,
            persistence: settings,
            deploymentService: service,
            buildIdentifier: Self.build
        )

        // Two launches of the same process boundary; the first one completes the deploy.
        store.load()
        await store.triggerPendingDeploymentIfNeeded()
        let relaunched = makeLaunchTestStore(
            settings: settings,
            persistence: settings,
            deploymentService: service,
            buildIdentifier: Self.build
        )
        relaunched.load()
        await relaunched.triggerPendingDeploymentIfNeeded()

        let requests = await service.requestCount()
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(relaunched.deploymentState, .deployed)
    }

    func testOrphanedInProgressFlagFromOlderBuildFailsClosed() async {
        // A build that predates the attempt ledger can leave `rime_deploying` behind with
        // no recorded attempt. Unknown provenance must not arm work on its own.
        let settings = LaunchTestSettingsStore(values: [
            "rime_deploying": true,
            "rime_needs_deploy": true,
        ])
        let service = LaunchTestDeploymentService(succeeded: true)
        let store = makeLaunchTestStore(
            settings: settings,
            persistence: settings,
            deploymentService: service,
            buildIdentifier: Self.build
        )

        store.load()
        await store.triggerPendingDeploymentIfNeeded()

        let requests = await service.requestCount()
        XCTAssertEqual(requests, 0)
        XCTAssertEqual(store.deploymentState, .failed)
        XCTAssertTrue(store.deploymentState.allowsCancel)
        XCTAssertEqual(settings.bool(forKey: "rime_deploying"), false)
        XCTAssertEqual(settings.bool(forKey: "rime_needs_deploy"), true)
    }

    func testFailedDeploymentLeavesManualRedeployAvailable() async {
        let settings = LaunchTestSettingsStore(values: ["rime_needs_deploy": true])
        let service = LaunchTestDeploymentService(succeeded: false)
        let store = makeLaunchTestStore(
            settings: settings,
            persistence: settings,
            deploymentService: service,
            buildIdentifier: Self.build
        )

        store.load()
        await store.triggerPendingDeploymentIfNeeded()

        XCTAssertEqual(store.deploymentState, .failed)
        XCTAssertTrue(store.deploymentState.allowsCancel)

        // The keyboard settings entry point must still work after an automatic failure.
        await store.triggerDeployment()
        let retried = await service.requestCount()
        XCTAssertEqual(retried, 2)
        XCTAssertEqual(store.deploymentState, .failed)
    }

    func testDamagedResourceClosureFailsWithoutTrapping() async {
        // A damaged signed closure makes the staging transaction throw before anything is
        // written. Deployment must report failure and keep the app usable, not crash.
        let settings = LaunchTestSettingsStore(values: ["rime_needs_deploy": true])
        let service = LaunchTestDeploymentService(succeeded: true)
        let store = makeLaunchTestStore(
            settings: settings,
            persistence: settings,
            deploymentService: service,
            buildIdentifier: Self.build,
            archiveInstaller: LaunchTestArchiveInstaller(failsDeploymentDirectories: true)
        )

        store.load()
        await store.triggerPendingDeploymentIfNeeded()

        let requests = await service.requestCount()
        XCTAssertEqual(requests, 0, "a failed preparation must not reach librime")
        XCTAssertEqual(store.deploymentState, .failed)
        XCTAssertTrue(store.deploymentState.allowsCancel)
        XCTAssertEqual(settings.bool(forKey: "rime_deployed"), false)
        XCTAssertEqual(settings.bool(forKey: "rime_deploying"), false)
        XCTAssertEqual(settings.bool(forKey: "rime_needs_deploy"), true)
    }

    func testDeploymentReasonStringsStayContentFree() {
        // The breadcrumb record is meant to be attachable to a report: it holds closed
        // stage names and tokens only.
        let defaults = UserDefaults(suiteName: "launch-breadcrumbs-\(UUID().uuidString)")
        defer { LaunchBreadcrumbs.clear(defaults: defaults) }

        LaunchBreadcrumbs.record(.appLaunchBegin, defaults: defaults)
        LaunchBreadcrumbs.record(.rimeInstallBegin, defaults: defaults)
        LaunchBreadcrumbs.record(.rimeInstallEnd, fields: "result=ok", defaults: defaults)
        LaunchBreadcrumbs.record(.rimeDeployBegin, defaults: defaults)
        LaunchBreadcrumbs.record(.rimeDeployEnd, fields: "result=failed", defaults: defaults)

        let lines = LaunchBreadcrumbs.recordedLines(defaults: defaults)
        XCTAssertEqual(lines.count, 5)
        XCTAssertTrue(lines[0].hasPrefix("launch app.launch.begin t+"))
        XCTAssertTrue(lines[1].hasPrefix("launch rime.install.begin t+"))
        XCTAssertTrue(lines[2].contains("result=ok"))
        XCTAssertTrue(lines[4].contains("result=failed"))
    }

    func testBreadcrumbRecordStaysBounded() {
        let defaults = UserDefaults(suiteName: "launch-breadcrumbs-\(UUID().uuidString)")
        defer { LaunchBreadcrumbs.clear(defaults: defaults) }

        for _ in 0..<(LaunchBreadcrumbs.maximumLineCount + 20) {
            LaunchBreadcrumbs.record(.rimeClosureStage, fields: "stage=validated", defaults: defaults)
        }

        let lines = LaunchBreadcrumbs.recordedLines(defaults: defaults)
        XCTAssertEqual(lines.count, LaunchBreadcrumbs.maximumLineCount)
    }

    func testBackgroundTaskIdentifierFollowsTheRunningBundle() {
        guard let bundleIdentifier = Bundle.main.bundleIdentifier else {
            return XCTFail("the XCTest host must have a bundle identifier")
        }
        XCTAssertEqual(
            RimeAutomaticSyncScheduler.taskIdentifier(),
            "\(bundleIdentifier).rime-standard-sync"
        )
        // Permitted is either the derived identifier or nil — never a frozen literal, and
        // never a value that would make BGTaskScheduler raise at launch.
        if let permitted = RimeAutomaticSyncScheduler.permittedTaskIdentifier() {
            XCTAssertEqual(permitted, "\(bundleIdentifier).rime-standard-sync")
        }
    }

    func testMetricKitSummaryIsBoundedAndContentFree() {
        let unreadable = AppMetricKitDiagnostics.summaries(from: Data("not json".utf8))
        XCTAssertEqual(unreadable.count, 1)
        XCTAssertEqual(unreadable.first?.stage, .metricKitPayload)
        XCTAssertEqual(unreadable.first?.fields, "unreadable=1")

        let payload = Data(
            """
            {
              "crashDiagnostics": [
                {"exceptionType": 1, "signal": 9, "terminationReason": "Watchdog",
                 "callStackTree": {"callStacks": [{"callStackRootFrames": [{"binaryName": "x"}, {"binaryName": "y"}]}]}}
              ],
              "hangDiagnostics": [{"callStackTree": {"callStacks": [{"callStackRootFrames": [{"binaryName": "z"}]}]}}]
            }
            """.utf8
        )
        let summaries = AppMetricKitDiagnostics.summaries(from: payload)

        XCTAssertEqual(summaries.first?.stage, .metricKitDiagnostics)
        XCTAssertEqual(summaries.first?.fields, "crash=1 hang=1")
        XCTAssertTrue(
            summaries.contains {
                $0.stage == .metricKitCrash
                    && $0.fields.contains("exceptionType=1 signal=9 terminationReason=watchdog")
                    && $0.fields.contains("callStackRoots=2")
            }
        )
        XCTAssertTrue(
            summaries.contains { $0.stage == .metricKitHang && $0.fields == "callStackRoots=1" })
        XCTAssertTrue(
            summaries.allSatisfy { !$0.fields.contains("binaryName") },
            "payload content must stay in the closed summary vocabulary")
    }
}
