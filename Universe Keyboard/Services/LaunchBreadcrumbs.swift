import Dispatch
import Foundation
import KeyboardCore
import os

/// Content-free launch breadcrumbs for the App Group diagnostics log.
///
/// P2 of BUG-105-APP-LAUNCH-CRASH-001: an online report of "the app keeps crashing when I
/// open it" carried no information about how far launch actually got. Every launch stage is
/// therefore persisted synchronously into a bounded App Group record and mirrored into the
/// regular diagnostics log, which a reporter usually keeps disabled.
///
/// The record is deliberately closed: a reviewed stage name, a monotonic offset, and at most
/// a few closed `key=value` tokens. No host text, candidate, schema ID, file name, path or
/// error string may pass through here, so the record stays safe to attach to a report.
nonisolated enum LaunchBreadcrumbs {
    /// Reviewed launch stages. Adding a case is the only way to add a stage string.
    enum Stage: String {
        case appLaunchBegin = "app.launch.begin"
        case rimeClosureStage = "rime.closure.stage"
        case rimeInstallBegin = "rime.install.begin"
        case rimeInstallEnd = "rime.install.end"
        case rimeDeployBegin = "rime.deploy.begin"
        case rimeDeployEnd = "rime.deploy.end"
        case metricKitDiagnostics = "metrickit.diagnostics"
        case metricKitCrash = "metrickit.crash"
        case metricKitHang = "metrickit.hang"
        case metricKitPayload = "metrickit.payload"
    }

    static let appGroupID = "group.com.DoubleShy0N.Universe-Keyboard"
    static let storageKey = "rime_launch_breadcrumbs"
    /// Bounded ring, so a launch loop cannot grow the record without limit.
    static let maximumLineCount = 48

    /// Serialises read-modify-write of the record. Launch stages, the deployment
    /// transaction and the MetricKit background queue all write here.
    private static let writer = DispatchQueue(label: "com.DoubleShy0N.Universe-Keyboard.launch-breadcrumbs")

    /// Monotonic offset origin for this process; set by the first breadcrumb.
    private static let origin = OSAllocatedUnfairLock<UInt64?>(initialState: nil)

    /// Records one stage. `fields` must be pre-assembled `key=value` tokens from a closed
    /// set (counts, ordinals, enumerated reasons); never interpolation of user content.
    /// `defaults` is injectable so tests stay out of the shared container.
    static func record(
        _ stage: Stage,
        fields: String = "",
        defaults: UserDefaults? = UserDefaults(suiteName: appGroupID)
    ) {
        // Read the clock before entering the serial queue so the offset describes the
        // moment the stage happened, not the moment it reached the writer.
        let now = DispatchTime.now().uptimeNanoseconds
        let offsetMilliseconds = origin.withLock { origin -> UInt64 in
            let start = origin ?? now
            origin = start
            return (now &- start) / 1_000_000
        }
        var line = "launch \(stage.rawValue) t+\(offsetMilliseconds)ms"
        if !fields.isEmpty {
            line += " " + fields
        }
        writer.sync {
            appendLocked(line, defaults: defaults)
        }
        // Mirror into the regular App Group diagnostics log so the stages appear next to
        // deployment lines in the Diagnostics screen whenever that log is enabled.
        Logger.shared.info(line, category: .deployment)
    }

    /// Retained lines, oldest first.
    static func recordedLines(defaults: UserDefaults? = UserDefaults(suiteName: appGroupID)) -> [String] {
        guard let text = defaults?.string(forKey: storageKey), !text.isEmpty else { return [] }
        return text.components(separatedBy: "\n")
    }

    /// Clears the record, e.g. after the user exports it.
    static func clear(defaults: UserDefaults? = UserDefaults(suiteName: appGroupID)) {
        writer.sync {
            defaults?.removeObject(forKey: storageKey)
            defaults?.synchronize()
        }
    }

    /// Must run on `writer`.
    private static func appendLocked(_ line: String, defaults: UserDefaults?) {
        guard let defaults else { return }
        var lines = (defaults.string(forKey: storageKey) ?? "").components(separatedBy: "\n")
        lines.removeAll(where: \.isEmpty)
        lines.append(line)
        if lines.count > maximumLineCount {
            lines.removeFirst(lines.count - maximumLineCount)
        }
        defaults.set(lines.joined(separator: "\n"), forKey: storageKey)
        // Surviving a kill is the whole point: do not leave the line in the write-back cache.
        defaults.synchronize()
    }
}
