import Foundation
import os

/// PERF-107-IOS17-P0-FIX-001 (P0-b): the bounded "appearance ended" diagnostic
/// entries.
///
/// The writer owns the two artifacts the extension produces when its
/// appearance ends:
///
/// 1. a journal entry, using the **existing** `presentation.frame` event code
///    and the **existing** bounded field vocabulary — no new `DiagnosticEvent`
///    case, no new field kind and no change to `DiagnosticEvent*`;
/// 2. a `Logger` line, using the existing logger API of this target.
///
/// Everything it writes is content-free: the phase and the reason come from
/// closed vocabularies, and the only other values are the bounded appearance
/// ordinal and the appearance id.
///
/// The writer is thread-safe so the `deinit` path (which Swift 6 does not
/// guarantee to run on the main actor) can use it as well.
public final class KeyboardAppearanceTerminationWriter: Sendable {
    /// The journal event code used for the appearance-boundary entries. It is
    /// the code the keyboard already uses for the appearance frame, so the
    /// structured side stays inside the pinned vocabulary.
    public static let eventCode = DiagnosticEvent.Code.presentationFrame

    private let journal = OSAllocatedUnfairLock<DiagnosticsJournalRuntime?>(initialState: nil)
    private let appearanceID = OSAllocatedUnfairLock<UUID?>(initialState: nil)

    public init(journal: DiagnosticsJournalRuntime? = nil) {
        self.journal.withLock { $0 = journal }
    }

    /// Attaches the journal runtime. The extension creates the writer before
    /// `super.init`, so the runtime can only be handed over afterwards.
    public func attach(journal: DiagnosticsJournalRuntime?) {
        self.journal.withLock { $0 = journal }
    }

    /// Publishes the appearance id the entries carry, so the "began" and
    /// "ended" halves of a pair can be correlated in the journal.
    public func setAppearanceID(_ id: UUID?) {
        appearanceID.withLock { $0 = id }
    }

    /// Writes the "appearance began" entry.
    public func recordAppearanceBegan() {
        write(phase: "appearance_began", reason: nil, outcome: nil)
    }

    /// Writes the "appearance ended" entry.
    public func recordAppearanceEnded(reason: KeyboardAppearanceTerminationReason) {
        write(phase: "appearance_ended", reason: reason.rawValue, outcome: nil)
    }

    /// Writes the "previous session outcome" entry.
    public func recordPreviousSessionOutcome(_ outcome: KeyboardAppearanceTerminationOutcome) {
        write(phase: "previous_session_outcome", reason: outcome.rawValue, outcome: outcome)
    }

    private func write(
        phase: String,
        reason: String?,
        outcome: KeyboardAppearanceTerminationOutcome?
    ) {
        var fields: [DiagnosticEvent.Field] = [
            .count(.appearanceOrdinal, DiagnosticEvent.clampAppearanceOrdinal(1))
        ]
        if let outcome {
            // The outcome is a closed vocabulary; the flag carries whether the
            // previous session looked like an abnormal termination.
            fields.append(
                .flag(.isHighFidelityEnabled, outcome == .suspectedAbnormalTermination))
        }
        journal.withLock { $0 }?.record(
            code: Self.eventCode,
            category: .display,
            appearanceID: appearanceID.withLock { $0 },
            fields: fields
        )
        var message = "appearance_terminated phase=\(phase)"
        if let reason {
            message += " reason=\(reason)"
        }
        if let outcome {
            message += " outcome=\(outcome.rawValue)"
        }
        Logger.shared.info(message, category: .display)
    }
}
