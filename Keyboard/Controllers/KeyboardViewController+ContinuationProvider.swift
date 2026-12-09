import KeyboardCore
import RimeBridge
import UIKit

/// PREDICT-PHASE2-001 composition root.
///
/// `predict.db` is the primary continuation source; the bundled JSON lexicon
/// stays as the fallback. The whole graph sits behind PERF-106's already-lazy
/// `DeferredContinuationSuggestionProvider`, so no file is opened before the
/// first post-commit lookup and no second lazy layer is introduced.
///
/// Memory pressure only closes the database snapshot. The next lookup reopens
/// it lazily; `releaseRecoverableResourcesAfterMemoryWarning` (owned by
/// PERF-106) is not touched.
///
/// PERF-107-IOS17-P0-FIX-001 (P0-a): the predict database is now opened on a
/// background queue. The first post-commit lookup therefore returns an empty
/// page while the snapshot is still opening. The provider's one-shot
/// `onLoaded` hook hops back to the main actor and refreshes the visible
/// continuation candidates exactly once.
@MainActor
final class PredictContinuationComposition {
    let provider: any ContinuationSuggestionProviding
    private let predictProvider: PredictContinuationProvider
    private var memoryWarningObserver: NSObjectProtocol?

    init(databasePaths: [String]) {
        predictProvider = PredictContinuationProvider(databasePaths: databasePaths)
        let bundled = BundledContinuationSuggestionProvider.shared
        let composite = CompositeContinuationSuggestionProvider([
            predictProvider, bundled,
        ])
        provider = DeferredContinuationSuggestionProvider { composite }
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak predictProvider] _ in
            predictProvider?.close()
        }
    }

    /// PERF-107-IOS17-P0-FIX-001 (P0-a): installs the refresh hook. The
    /// callback fires on the provider's background load queue, so the hop to
    /// the main actor happens here — the provider itself never touches UI.
    func installLoadRefreshHook(_ refresh: @escaping @MainActor @Sendable () -> Void) {
        predictProvider.setOnLoaded {
            Task { @MainActor in refresh() }
        }
    }
}

extension KeyboardViewController {
    /// Builds the continuation graph. Paths are strings only; no I/O happens
    /// here, and a missing App Group simply yields an empty predict source.
    func makeContinuationProvider() -> any ContinuationSuggestionProviding {
        var databasePaths: [String] = []
        if let (sharedDataDir, userDataDir) = RimeConfigManager.runtimeDirectories() {
            databasePaths = [
                (userDataDir as NSString).appendingPathComponent("predict.db"),
                (sharedDataDir as NSString).appendingPathComponent("predict.db"),
            ]
        }
        let composition = PredictContinuationComposition(databasePaths: databasePaths)
        predictContinuationComposition = composition
        return composition.provider
    }

    /// PERF-107-IOS17-P0-FIX-001 (P0-a): wires the background load completion
    /// to a candidate refresh. Called once the controller exists, because the
    /// refresh needs the controller's continuation state.
    func installPredictLoadRefreshHook() {
        guard let composition = predictContinuationComposition else { return }
        composition.installLoadRefreshHook { [weak self] in
            guard let self else { return }
            self.controller.onContinuationSourcesLoaded?()
            let effects = self.controller.refreshContinuationSuggestions()
            guard !effects.isEmpty else { return }
            self.syncUI(with: effects)
        }
    }
}
