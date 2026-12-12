import Foundation

/// PASTE-BAR-LIVE-REFRESH-001: one cancellable, version-only monitor while the
/// keyboard is visible and active.
///
/// It samples `changeCount` at a fixed interval and forwards *only* the version
/// number. It never reads clipboard text; text reads stay on the explicit-tap
/// path. Callers must stop it on disappearance, host inactivity, preview switch
/// off, Full Access loss, diagnostic isolation and teardown.
@MainActor
final class PastePreviewLiveRefreshMonitor {
    /// Version-only reader. `changeCount()` must not touch clipboard contents.
    var reader: ClipboardPreviewReading
    var interval: Duration
    /// Gate re-checked on every tick; returning false stops the loop.
    var canRun: () -> Bool = { true }
    /// Receives every observed version. Deduplication belongs to the session.
    var onVersionChange: (Int) -> Void = { _ in }

    private var task: Task<Void, Never>?
    private var generation: UInt64 = 0
    private(set) var isRunning = false

    init(
        reader: ClipboardPreviewReading = ClipboardPreviewReader(),
        interval: Duration = .milliseconds(500)
    ) {
        self.reader = reader
        self.interval = interval
    }

    deinit {
        task?.cancel()
    }

    /// Idempotent: a second start while running is a no-op (no duplicate timers).
    func start() {
        guard canRun() else {
            stop()
            return
        }
        guard task == nil else { return }
        generation &+= 1
        let currentGeneration = generation
        isRunning = true
        let interval = interval
        task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard let self, !Task.isCancelled, currentGeneration == self.generation else {
                    return
                }
                guard self.canRun() else {
                    self.stop()
                    return
                }
                if let version = self.reader.changeCount() {
                    self.onVersionChange(version)
                }
            }
        }
    }

    func stop() {
        generation &+= 1
        task?.cancel()
        task = nil
        isRunning = false
    }

    /// One deterministic sample for tests and for the appearance reconcile.
    /// Returns nil when the gate is closed or the reader has no version.
    @discardableResult
    func sampleNow() -> Int? {
        guard canRun(), let version = reader.changeCount() else { return nil }
        onVersionChange(version)
        return version
    }
}
