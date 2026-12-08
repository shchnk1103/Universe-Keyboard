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
}
