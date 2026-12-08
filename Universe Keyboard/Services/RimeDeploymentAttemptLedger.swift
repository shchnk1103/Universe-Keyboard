import Foundation

/// Per installed build (version + build) budget of automatic RIME deployment attempts.
///
/// BUG-105-APP-LAUNCH-CRASH-001: the first-launch deployment intent is re-seeded on every
/// launch whenever the shared container has no completed deployment, and the "automatic
/// retry suppressed" bit used to be written only *after* a deployment returned. A crash or
/// watchdog kill inside the deployment transaction therefore left nothing behind that could
/// stop the next launch from repeating the same work, which turns one bad launch into a
/// launch loop. The attempt is now persisted before any resource staging or librime work
/// starts, and a single build may only consume a bounded number of automatic attempts.
@MainActor
struct RimeDeploymentAttemptLedger {
    /// Automatic attempts a build gets. Reaching it latches the automatic retry suppressed;
    /// a manual "apply and redeploy" from keyboard settings starts a fresh budget.
    static let maximumAutomaticAttemptsPerBuild = 3

    private enum Keys {
        static let build = "rime_deploy_attempt_build"
        static let count = "rime_deploy_attempt_count"
    }

    private let persistence: any RimeSettingsPersisting
    let buildIdentifier: String

    init(
        persistence: any RimeSettingsPersisting,
        buildIdentifier: String = RimeDeploymentAttemptLedger.currentBuildIdentifier()
    ) {
        self.persistence = persistence
        self.buildIdentifier = buildIdentifier
    }

    /// `CFBundleShortVersionString` + `CFBundleVersion`. A new build starts with a fresh
    /// budget, so shipping a fix re-arms automatic deployment exactly once per build.
    nonisolated static func currentBuildIdentifier(bundle: Bundle = .main) -> String {
        let version =
            bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        return "\(version)(\(build))"
    }

    /// Counts only apply while the persisted identifier matches the installed build. State
    /// written by another build is ignored rather than deleted, so a downgrade stays honest.
    var attemptsForCurrentBuild: Int {
        guard persistence.string(forKey: Keys.build) == buildIdentifier else { return 0 }
        return max(0, persistence.integer(forKey: Keys.count))
    }

    var isAutomaticBudgetExhausted: Bool {
        attemptsForCurrentBuild >= Self.maximumAutomaticAttemptsPerBuild
    }

    /// Consumes one attempt and returns the new count.
    ///
    /// Callers must run this *before* the first staging/copy/hash step of the transaction
    /// and let it reach the shared store, so a process death still counts the attempt.
    @discardableResult
    func recordAttemptBeforeDeploy() -> Int {
        let next = attemptsForCurrentBuild + 1
        persistence.set(buildIdentifier, forKey: Keys.build)
        persistence.set(next, forKey: Keys.count)
        persistence.synchronize()
        return next
    }

    /// Restores the full budget. Only a manual redeploy or a verified success may call this.
    func resetBudget() {
        persistence.set(buildIdentifier, forKey: Keys.build)
        persistence.set(0, forKey: Keys.count)
        persistence.synchronize()
    }
}
