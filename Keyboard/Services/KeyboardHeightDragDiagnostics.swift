import Foundation
import os

/// Debug-level trace for the height drag hit chain.
///
/// The hit view, its coordinates and the first displacement are invisible in
/// the UI, so a physical-device run can only prove zero-threshold delivery by
/// reading them. Everything is logged at `.debug`: normal runs emit nothing
/// and pay no formatting cost, and no text content is recorded.
enum KeyboardHeightDragDiagnostics {
    static let logger = Logger(
        subsystem: "com.DoubleShy0N.Universe-Keyboard",
        category: "KeyboardHeightDrag"
    )

    static func trace(_ message: @escaping @autoclosure () -> String) {
        guard logger.isEnabled(type: .debug) else { return }
        logger.debug("\(message(), privacy: .public)")
    }
}
