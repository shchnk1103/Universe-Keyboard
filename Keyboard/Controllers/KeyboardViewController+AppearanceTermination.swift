import KeyboardCore
import os

/// PERF-107-IOS17-P0-FIX-001 (P0-b): extension termination visibility.
///
/// The keyboard extension can be killed by the watchdog or by JetSam without
/// ever running `viewWillDisappear` or `deinit`. This file owns the bounded
/// "appearance ended" diagnostic entries and the cold-start comparison that
/// tells a normal teardown from a suspected abnormal termination.
///
/// The bounded artifacts themselves live in
/// `KeyboardAppearanceTerminationWriter` (KeyboardCore), which writes the
/// journal entry (existing `presentation.frame` code, existing field
/// vocabulary) and the `Logger` line. The durable pairing state lives in
/// `KeyboardAppearanceTerminationMarker` (KeyboardCore): it stores one record
/// per appearance boundary in the App Group defaults, so the *next* cold start
/// can compare the previous session's record with the current process.
///
/// Swift 6 does not guarantee that `deinit` runs on the main actor, so every
/// helper here is `nonisolated` and touches only thread-safe state: the marker
/// (lock-guarded, `Sendable`), the writer (`Sendable`), the journal runtime
/// (`Sendable`) and the `Logger` singleton (`Sendable`).
extension KeyboardViewController {
    /// Records the "appearance began" half of the pair.
    nonisolated func recordAppearanceBegan() {
        guard let marker = appearanceTerminationMarkerSnapshot else { return }
        marker.recordAppearanceBegan(processInstanceID: appearanceTerminationProcessInstanceID)
        didRecordAppearanceEnded.withLock { $0 = false }
        appearanceTerminationWriter.recordAppearanceBegan()
    }

    /// Records the "appearance ended" half of the pair. Idempotent: the second
    /// call (typically `deinit` after `viewWillDisappear`) writes nothing.
    nonisolated func recordAppearanceEndedIfNeeded(reason: KeyboardAppearanceTerminationReason) {
        let alreadyEnded = didRecordAppearanceEnded.withLock { ended -> Bool in
            guard !ended else { return true }
            ended = true
            return false
        }
        guard !alreadyEnded else { return }
        guard let marker = appearanceTerminationMarkerSnapshot else { return }
        marker.recordAppearanceEnded(
            reason: reason,
            processInstanceID: appearanceTerminationProcessInstanceID)
        appearanceTerminationWriter.recordAppearanceEnded(reason: reason)
    }

    /// PERF-107-IOS17-P0-FIX-001 (P0-b): compares the previous session's record
    /// with the current process and reports the outcome once per cold start.
    ///
    /// A previous process that began an appearance and never ended it was
    /// terminated without running the graceful path — the watchdog/JetSam
    /// signature this task is about.
    nonisolated func reportPreviousAppearanceTerminationOutcomeIfNeeded() {
        let alreadyReported = didReportPreviousTerminationOutcome.withLock { reported -> Bool in
            guard !reported else { return true }
            reported = true
            return false
        }
        guard !alreadyReported else { return }
        guard let marker = appearanceTerminationMarkerSnapshot else { return }
        let outcome = marker.classifyPreviousSession()
        guard outcome != .unknown else { return }
        appearanceTerminationWriter.recordPreviousSessionOutcome(outcome)
        // The record has been consumed: the next cold start must not report
        // the same outcome a second time.
        marker.clearLastRecord()
    }
}
