import KeyboardPreviewUI
import UIKit

#if DEBUG
    enum T9PathBarTraceInstaller {
        static func install() {
            guard T9PathBarTraceHook.shared.forward == nil else { return }
            T9PathBarTraceHook.shared.forward = { stage, bar, label in
                let mapped: T9QA001DeviceTrace.Stage
                switch stage {
                case .row: mapped = .row
                case .bound: mapped = .bound
                case .label: mapped = .label
                case .pathLayout: mapped = .pathLayout
                }
                T9QA001DeviceTrace.shared.bar(mapped, bar: bar, label: label)
            }
        }
    }
#endif
