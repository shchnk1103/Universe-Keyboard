#if DEBUG
    import KeyboardCore
    import UIKit

    /// Diagnostic-only probe runner that exercises exactly one pasteboard API
    /// per keyboard appearance when `PasteProbeSettings.currentMode` is non-off.
    @MainActor
    final class PasteProbeRunner {
        private let pasteboard: any PasteboardProbing
        private(set) var appearanceSequence: Int = 0
        /// Length only; full-read mode never retains pasteboard text.
        private(set) var lastRecordedLength: Int?

        init(pasteboard: any PasteboardProbing = SystemPasteboardProbe()) {
            self.pasteboard = pasteboard
        }

        func runIfEnabled(defaults: UserDefaults?) {
            let raw = defaults?.string(forKey: PasteProbeSettings.modeKey)
            let mode = PasteProbeSettings.currentMode(defaults: defaults)
            // Only known settings may enter logs; unknown values could contain user data.
            let safeRaw = raw.map { PasteProbeMode(rawValue: $0)?.rawValue ?? "<invalid>" } ?? "<missing>"
            Logger.shared.info("paste.probe.decision raw=\(safeRaw) mode=\(mode.logLabel)", category: .display)
            Logger.shared.requestFlush()
            guard mode != .off else { return }

            appearanceSequence += 1
            let seq = appearanceSequence

            switch mode {
            case .off:
                return
            case .hasStrings:
                let value = pasteboard.hasStrings
                Logger.shared.info(
                    Self.formatJournalLine(mode: mode, sequence: seq, value: value ? "true" : "false"),
                    category: .display
                )
            case .changeCount:
                let count = pasteboard.changeCount
                Logger.shared.info(
                    Self.formatJournalLine(mode: mode, sequence: seq, value: "\(count)"),
                    category: .display
                )
            case .detectPatterns:
                Task { @MainActor [pasteboard] in
                    let value: String
                    do {
                        let count = try await pasteboard.detectProbableWebURLPattern()
                        value = "patterns:\(count)"
                    } catch {
                        value = "error"
                    }
                    Logger.shared.info(
                        Self.formatJournalLine(mode: mode, sequence: seq, value: value),
                        category: .display
                    )
                }
            case .fullRead:
                let length = pasteboard.readString()?.count
                lastRecordedLength = length
                Logger.shared.info(
                    Self.formatJournalLine(
                        mode: mode,
                        sequence: seq,
                        value: length.map { "len:\($0)" } ?? "nil"
                    ),
                    category: .display
                )
            }
        }

        nonisolated static func formatJournalLine(mode: PasteProbeMode, sequence: Int, value: String) -> String {
            "paste.probe mode=\(mode.logLabel) seq=\(sequence) value=\(value)"
        }
    }
#endif
