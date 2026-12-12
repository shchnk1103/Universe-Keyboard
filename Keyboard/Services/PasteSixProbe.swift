import Foundation
import KeyboardPreviewUI
import UIKit
import os

#if DEBUG
    /// Process-local fence that keeps the product preview reader out of the pasteboard during a probe.
    nonisolated final class PasteSixProbeAccessGate: Sendable {
        static let shared = PasteSixProbeAccessGate()

        private let state = OSAllocatedUnfairLock(initialState: false)

        var isActive: Bool {
            state.withLock { $0 }
        }

        func setActive(_ active: Bool) {
            state.withLock { $0 = active }
        }
    }

    nonisolated enum PasteSixProbeMode: String, CaseIterable {
        case hasStrings = "A"
        case changeCount = "B"
        case detectPatterns = "C"
        case fullRead = "D"
        case changedNotification = "E"
        case foregroundPolling = "F"

        var title: String {
            switch self {
            case .hasStrings: return "A 字符串"
            case .changeCount: return "B 版本号"
            case .detectPatterns: return "C 模式检测"
            case .fullRead: return "D 单次整读"
            case .changedNotification: return "E 通知"
            case .foregroundPolling: return "F 轮询"
            }
        }
    }

    /// A visible, in-memory-only runner. Each pasteboard operation starts only after Run is tapped.
    @MainActor
    final class PasteSixProbeRunner {
        var onUpdate: ((String) -> Void)?
        var isFullAccessAvailable: () -> Bool = { false }
        var isForegroundAndVisible: () -> Bool = { false }

        private let pasteboard: any PasteSixProbeReading
        private let pollingInterval: Duration
        private let pollingLimit: TimeInterval
        private(set) var selectedMode: PasteSixProbeMode = .hasStrings
        private var notificationToken: NSObjectProtocol?
        private var pollingTask: Task<Void, Never>?
        private var detectionTask: Task<Void, Never>?
        private var previousChangeCount: Int?
        private var notificationCount = 0
        private var pollingSampleCount = 0
        private var latestChange: (old: Int, new: Int)?
        private var detectionGeneration: UInt64 = 0
        private var notificationGeneration: UInt64 = 0

        init(
            pasteboard: any PasteSixProbeReading = SystemPasteSixProbePasteboard(),
            pollingInterval: Duration = .milliseconds(500),
            pollingLimit: TimeInterval = 60
        ) {
            self.pasteboard = pasteboard
            self.pollingInterval = pollingInterval
            self.pollingLimit = pollingLimit
        }

        func select(_ mode: PasteSixProbeMode) {
            stop()
            selectedMode = mode
            publish("已选 \(mode.title)。点击 Run 才会访问剪贴板。")
        }

        func runSelectedMode() {
            stop()
            guard isFullAccessAvailable() else {
                publish("需要开启键盘完全访问。")
                return
            }
            guard isForegroundAndVisible() else {
                publish("键盘需要处于前台且可见。")
                return
            }
            switch selectedMode {
            case .hasStrings:
                publish("A hasStrings=\(pasteboard.hasStrings)")
            case .changeCount:
                publish("B changeCount=\(pasteboard.changeCount)")
            case .detectPatterns:
                detectionGeneration &+= 1
                let generation = detectionGeneration
                detectionTask = Task { @MainActor [weak self] in
                    guard let self, self.canReadPasteboard else { return }
                    do {
                        let count = try await self.pasteboard.detectProbableWebURLPatterns()
                        guard !Task.isCancelled, generation == self.detectionGeneration,
                            self.canReadPasteboard
                        else { return }
                        self.publish("C probableWebURLPatterns=\(count)")
                    } catch {
                        guard !Task.isCancelled, generation == self.detectionGeneration else { return }
                        self.publish("C 检测失败（未记录剪贴板内容）。")
                    }
                }
            case .fullRead:
                // The returned text is used only for this nil check and is never retained or rendered.
                let containsString = pasteboard.hasStringAfterSingleRead()
                publish("D fullReadContainsString=\(containsString)")
            case .changedNotification:
                startNotificationCount()
            case .foregroundPolling:
                startForegroundPolling()
            }
        }

        func stop() {
            pollingTask?.cancel()
            pollingTask = nil
            detectionGeneration &+= 1
            notificationGeneration &+= 1
            detectionTask?.cancel()
            detectionTask = nil
            if let notificationToken {
                NotificationCenter.default.removeObserver(notificationToken)
                self.notificationToken = nil
            }
        }

        private var canReadPasteboard: Bool {
            isFullAccessAvailable() && isForegroundAndVisible()
        }

        private func startNotificationCount() {
            notificationGeneration &+= 1
            let generation = notificationGeneration
            notificationCount = 0
            notificationToken = pasteboard.observeChanged { [weak self] in
                Task { @MainActor in
                    guard let self, generation == self.notificationGeneration else { return }
                    guard self.isFullAccessAvailable(), self.isForegroundAndVisible() else {
                        self.publish("E 已停止：键盘不可见或完全访问已关闭。")
                        self.stop()
                        return
                    }
                    self.notificationCount += 1
                    self.publish("E changedNotification=\(self.notificationCount)")
                }
            }
            publish("E 正在被动计数；尚未读取剪贴板。点击 Stop 结束。")
        }

        private func startForegroundPolling() {
            guard canReadPasteboard else {
                publish("F 需要键盘处于前台且可见。")
                return
            }
            let start = Date()
            previousChangeCount = pasteboard.changeCount
            pollingSampleCount = 1
            latestChange = nil
            publish("F samples=1, changeCount=\(previousChangeCount ?? -1)；每 0.5 秒采样，最长 60 秒。")
            let interval = pollingInterval
            let limit = pollingLimit
            pollingTask = Task { @MainActor [weak self] in
                while !Task.isCancelled, Date().timeIntervalSince(start) < limit {
                    try? await Task.sleep(for: interval)
                    guard let self, !Task.isCancelled else { return }
                    guard self.canReadPasteboard else {
                        self.publish("F 已停止：键盘不可见、未处于前台或完全访问已关闭。")
                        self.stop()
                        return
                    }
                    let newCount = self.pasteboard.changeCount
                    self.pollingSampleCount += 1
                    let oldCount = self.previousChangeCount
                    if oldCount != newCount {
                        self.latestChange = (oldCount ?? -1, newCount)
                        self.previousChangeCount = newCount
                    }
                    // Two compact lines: the last transition first (what the tester
                    // needs), then the current reading and sample count. Avoids the
                    // truncated tail the device run hit with a single long line.
                    let change = self.latestChange.map { "\($0.old) → \($0.new)" } ?? "未变化"
                    self.publish(
                        "最近变化 \(change)\n当前 \(newCount) · 采样 \(self.pollingSampleCount)"
                    )
                }
                guard let self, !Task.isCancelled else { return }
                self.publish("F 已达到 60 秒上限。")
                self.stop()
            }
        }

        private func publish(_ message: String) {
            onUpdate?(message)
        }
    }

    /// Compact diagnostic controls placed over the candidate row; keyboard keys stay usable.
    @MainActor
    final class PasteSixProbePanel: UIView {
        let runner = PasteSixProbeRunner()
        private let statusLabel = UILabel()

        init(onClose: @escaping () -> Void) {
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = false
            backgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.98)
            layer.cornerRadius = 8
            layer.borderWidth = 1
            layer.borderColor = UIColor.separator.cgColor

            let title = UILabel()
            title.text = "剪贴板诊断（DEBUG）"
            title.font = .systemFont(ofSize: 12, weight: .semibold)

            let modes = UIStackView()
            modes.axis = .horizontal
            modes.distribution = .fillEqually
            modes.spacing = 3
            for mode in PasteSixProbeMode.allCases {
                let button = UIButton(type: .system)
                button.setTitle(mode.rawValue, for: .normal)
                button.accessibilityLabel = mode.title
                button.addAction(UIAction { [weak runner] _ in runner?.select(mode) }, for: .touchUpInside)
                modes.addArrangedSubview(button)
            }

            statusLabel.font = .systemFont(ofSize: 11)
            statusLabel.numberOfLines = 2
            statusLabel.text = "选择模式后点击 Run。"

            let run = UIButton(type: .system)
            run.setTitle("Run", for: .normal)
            run.accessibilityIdentifier = "pasteSixProbe.run"
            run.addAction(UIAction { [weak runner] _ in runner?.runSelectedMode() }, for: .touchUpInside)
            let stop = UIButton(type: .system)
            stop.setTitle("Stop", for: .normal)
            stop.addAction(UIAction { [weak runner] _ in runner?.stop() }, for: .touchUpInside)
            let close = UIButton(type: .system)
            close.setTitle("关闭", for: .normal)
            close.addAction(UIAction { _ in onClose() }, for: .touchUpInside)
            let actions = UIStackView(arrangedSubviews: [run, stop, close])
            actions.axis = .horizontal
            actions.distribution = .fillEqually
            actions.spacing = 4

            let content = UIStackView(arrangedSubviews: [title, modes, statusLabel, actions])
            content.axis = .vertical
            content.spacing = 2
            content.translatesAutoresizingMaskIntoConstraints = false
            addSubview(content)
            NSLayoutConstraint.activate([
                content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
                content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
                content.topAnchor.constraint(equalTo: topAnchor, constant: 3),
                content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
                modes.heightAnchor.constraint(equalToConstant: 24),
                actions.heightAnchor.constraint(equalToConstant: 25),
            ])
            runner.onUpdate = { [weak statusLabel] in statusLabel?.text = $0 }
        }

        required init?(coder: NSCoder) { nil }
    }

    @MainActor
    enum PasteSixProbeChrome {
        /// DEBUG-only build stamp so a device run can name the exact binary.
        /// Installed beside the PB6 entry (bottom-right chrome); production builds
        /// never compile this.
        static func installBuildStamp(
            in rootView: UIView,
            beside anchorView: UIView,
            text: String
        ) -> UILabel {
            let stamp = UILabel()
            stamp.text = text
            stamp.font = .monospacedDigitSystemFont(ofSize: 9, weight: .semibold)
            stamp.textColor = UIColor.secondaryLabel
            stamp.backgroundColor = UIColor.tertiarySystemBackground.withAlphaComponent(0.7)
            stamp.layer.cornerRadius = 4
            stamp.layer.masksToBounds = true
            stamp.textAlignment = .center
            stamp.accessibilityIdentifier = "keyboard.buildStamp"
            stamp.translatesAutoresizingMaskIntoConstraints = false
            rootView.addSubview(stamp)
            NSLayoutConstraint.activate([
                stamp.heightAnchor.constraint(equalToConstant: 16),
                stamp.widthAnchor.constraint(greaterThanOrEqualToConstant: 26),
                stamp.leadingAnchor.constraint(equalTo: anchorView.trailingAnchor, constant: 4),
                stamp.centerYAnchor.constraint(equalTo: anchorView.centerYAnchor),
            ])
            rootView.bringSubviewToFront(stamp)
            return stamp
        }
        /// A root-view sibling bypasses CandidateBarView's candidate-first hitTest routing.
        static func installEntryButton(
            in rootView: UIView,
            beside bar: CandidateBarView,
            action: @escaping () -> Void
        ) -> UIButton {
            let button = UIButton(type: .system)
            button.setTitle("PB6", for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 10, weight: .bold)
            button.backgroundColor = UIColor.tertiarySystemBackground
            button.layer.cornerRadius = 6
            button.accessibilityLabel = "打开六种剪贴板诊断"
            button.accessibilityIdentifier = "pasteSixProbe.open"
            button.addAction(UIAction { _ in action() }, for: .touchUpInside)
            button.translatesAutoresizingMaskIntoConstraints = false
            rootView.addSubview(button)
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: 38),
                button.heightAnchor.constraint(equalToConstant: 25),
                button.leadingAnchor.constraint(
                    equalTo: bar.ukQuickMenuEntryButton.trailingAnchor,
                    constant: 2
                ),
                button.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            ])
            rootView.bringSubviewToFront(button)
            return button
        }
    }
#endif
