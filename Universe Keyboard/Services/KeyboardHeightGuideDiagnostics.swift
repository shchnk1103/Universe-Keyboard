import CoreGraphics
import Foundation
import os

/// Debug trace for the height page guide geometry.
///
/// The guide, the handle and the real keyboard window share one Y, but that Y is derived
/// from three independent sources (the scene height, the system keyboard frame and the
/// extension's self-reported total height). When the guide stops following the real
/// keyboard top nothing in the UI explains which source won, so every input and the
/// derived result are logged at `.debug` — silent in normal runs, available with
/// `log stream --level debug`.
enum KeyboardHeightGuideDiagnostics {
    static let logger = Logger(
        subsystem: "com.DoubleShy0N.Universe-Keyboard", category: "KeyboardHeightGuide")

    /// Emits one line only when debug logging is enabled, so the formatting cost is not
    /// paid in normal runs. `os.Logger` cannot interpolate arbitrary expressions, so the
    /// message is built first and logged with `privacy: .public`.
    static func trace(_ message: @escaping @autoclosure () -> String) {
        guard logger.isEnabled(type: .debug) else { return }
        logger.debug("\(message(), privacy: .public)")
    }

    static func format(_ value: CGFloat?) -> String {
        guard let value, value.isFinite else { return "nil" }
        return String(format: "%.1f", value)
    }

    static func format(_ value: CGFloat) -> String {
        value.isFinite ? String(format: "%.1f", value) : "nan"
    }

    static func format(_ point: CGPoint) -> String {
        "x=\(format(point.x)) y=\(format(point.y))"
    }
}
