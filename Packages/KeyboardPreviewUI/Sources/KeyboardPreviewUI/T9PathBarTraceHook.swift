import UIKit

#if DEBUG
    /// Debug-only bridge so the extracted path bar can report geometry without
    /// importing the keyboard extension or starting an input session.
    @MainActor
    public final class T9PathBarTraceHook: NSObject {
        public static let shared = T9PathBarTraceHook()
        public enum Stage {
            case row
            case bound
            case label
            case pathLayout
        }

        public var forward: ((Stage, T9PinyinPathBarView, UILabel?) -> Void)?

        public func bar(_ stage: Stage, bar: T9PinyinPathBarView, label: UILabel? = nil) {
            forward?(stage, bar, label)
        }
    }
#endif
