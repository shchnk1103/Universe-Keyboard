import Foundation
import MetricKit

/// MetricKit diagnostic subscriber for launch failures (P2 of BUG-105-APP-LAUNCH-CRASH-001).
///
/// A launch crash or watchdog kill only produces evidence on the user's own device, and the
/// App Store copy arrives too late to pick a root cause for the next release. This
/// subscriber reduces every `MXCrashDiagnostic` / `MXHangDiagnostic` payload to a
/// content-free summary and appends it to the App Group launch breadcrumbs, with no user
/// interaction and without adding work to the launch path.
///
/// Payload details are read from `jsonRepresentation()` rather than from the typed
/// properties: the summary only needs scalar counts, and the JSON shape keeps the summary
/// stable across MetricKit revisions instead of depending on one SDK's field set.
///
/// Call stacks are reduced to frame counts. Binary names, offsets, host text and any other
/// user content are never copied out of the payload.
@MainActor
final class AppMetricKitDiagnostics: NSObject, MXMetricManagerSubscriber {
    static let shared = AppMetricKitDiagnostics()

    private var isRegistered = false

    private override init() {
        super.init()
    }

    /// Idempotent; safe to call from `App.init`.
    func start() {
        guard !isRegistered else { return }
        isRegistered = true
        MXMetricManager.shared.add(self)
    }

    nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            let crashCount = payload.crashDiagnostics?.count ?? 0
            let hangCount = payload.hangDiagnostics?.count ?? 0
            // Other diagnostic families (CPU exception, disk write) are not launch scoped.
            guard crashCount > 0 || hangCount > 0 else { continue }
            for summary in Self.summaries(from: payload.jsonRepresentation()) {
                LaunchBreadcrumbs.record(summary.stage, fields: summary.fields)
            }
        }
    }

    /// Reduces one payload to a bounded list of content-free stage lines.
    nonisolated static func summaries(
        from jsonRepresentation: Data
    ) -> [(stage: LaunchBreadcrumbs.Stage, fields: String)] {
        guard
            let payload = try? JSONSerialization.jsonObject(with: jsonRepresentation) as? [String: Any]
        else {
            // The payload existed but could not be read; still worth one line.
            return [(.metricKitPayload, "unreadable=1")]
        }
        // One payload never needs more than a few entries; the record stays bounded.
        let maximumSummariesPerPayload = 3
        var summaries: [(stage: LaunchBreadcrumbs.Stage, fields: String)] = []
        let crashes = payload["crashDiagnostics"] as? [[String: Any]] ?? []
        let hangs = payload["hangDiagnostics"] as? [[String: Any]] ?? []
        summaries.append((.metricKitDiagnostics, "crash=\(crashes.count) hang=\(hangs.count)"))

        for crash in crashes.prefix(maximumSummariesPerPayload) {
            summaries.append(
                (
                    .metricKitCrash,
                    "exceptionType=\(integerValue(crash["exceptionType"]))"
                        + " signal=\(integerValue(crash["signal"]))"
                        + " terminationReason=\(reasonValue(crash["terminationReason"]))"
                        + " callStackRoots=\(rootFrameCount(crash["callStackTree"]))"
                )
            )
        }
        for hang in hangs.prefix(maximumSummariesPerPayload) {
            summaries.append((.metricKitHang, "callStackRoots=\(rootFrameCount(hang["callStackTree"]))"))
        }
        return summaries
    }

    private nonisolated static func integerValue(_ value: Any?) -> Int {
        guard let number = value as? NSNumber else { return -1 }
        return number.intValue
    }

    /// Known MetricKit reason strings are enumerated; anything else is bucketed so a
    /// surprise value cannot smuggle variable content into the record.
    private nonisolated static func reasonValue(_ value: Any?) -> String {
        guard let text = value as? String else { return "none" }
        switch text.lowercased() {
        case "watchdog": return "watchdog"
        case "vmjettison": return "vmJettison"
        case "abnormal": return "abnormal"
        case "illegalinstruction": return "illegalInstruction"
        case "namespace": return "namespace"
        case "taskwatchdog": return "taskWatchdog"
        case "lockedfile": return "lockedFile"
        case "bad": return "bad"
        case "security": return "security"
        case "codesigning": return "codeSigning"
        default: return "other"
        }
    }

    private nonisolated static func rootFrameCount(_ tree: Any?) -> Int {
        guard
            let tree = tree as? [String: Any],
            let stacks = tree["callStacks"] as? [[String: Any]]
        else { return 0 }
        return stacks.reduce(0) { partial, stack in
            partial + ((stack["callStackRootFrames"] as? [[String: Any]])?.count ?? 0)
        }
    }
}
