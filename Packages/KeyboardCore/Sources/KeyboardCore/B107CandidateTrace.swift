#if DEBUG || T9_AUTO_ANCHOR_DEVICE_PREFLIGHT
    import Foundation

    /// BUG-107 candidate-band evidence tool. Diagnostic builds only; compiled out
    /// of release unless the device-preflight flag is set.
    ///
    /// 目的：回答一个问题——用户在 22 后预选 b 时，候选带从 吧… 变到 補充…，
    /// 究竟是预选本身重查了引擎，还是后续某个刷新又触发了一次引擎查询。
    /// 本工具只观测，绝不改动任何候选、raw 或显示行为；默认关闭，通过
    /// 主 App 的诊断键点亮。
    ///
    /// 每条事件走同一个 Logger 落盘通道，前缀 B107，带单调序号，可在诊断页
    /// 查到「预选前 → 引擎往返 → UI 发布 → UI 候选」的完整链。
    ///
    /// 放在 KeyboardCore 而不是 Extension 里，是为了让预选路径上的每一次
    /// 引擎往返（含 setOption 内部的隐式 replaceInput）都能打到同一条日志。
    @MainActor
    public enum B107CandidateTrace {
        public static let armedKey = "b107_trace_armed"
        public static let stamp = "B107-CANDIDATE-DIAG-20261211a"
        private static var sequence: UInt64 = 0

        private static var defaults: UserDefaults? {
            UserDefaults(suiteName: Logger.appGroupID)
        }

        public static var isArmed: Bool {
            defaults?.bool(forKey: armedKey) ?? false
        }

        /// 点亮诊断开关，并保证落盘前提：总开关 + ENGINE 分类。
        ///
        /// 普通 info 受 logging_enabled / 分类过滤约束；候选原文不能走
        /// content-free 的 devicePreflightPerformance，所以这里显式把
        /// ENGINE 分类打开，确保 B107 行不会被静默丢掉。
        @discardableResult
        public static func setArmed(_ armed: Bool) -> Bool {
            defaults?.set(armed, forKey: armedKey)
            if armed {
                defaults?.set(true, forKey: Logger.toggleKey)
                defaults?.set(true, forKey: Logger.categoryToggleKey(for: .engine))
                defaults?.set(true, forKey: Logger.categoryToggleKey(for: .display))
            }
            let state = isArmed
            log("ARM", "armed=\(state)", category: .engine)
            return state
        }

        public static func log(
            _ event: String,
            _ body: String,
            category: Logger.Category = .engine
        ) {
            guard isArmed else { return }
            sequence += 1
            Logger.shared.info(
                "B107 \(stamp) n=\(sequence) \(event) \(body)",
                category: category
            )
            Logger.shared.requestFlush()
        }

        public static func describeCandidates(_ candidates: [RimeCandidate]) -> String {
            candidates.map { $0.text }.joined(separator: " | ")
        }

        /// 一次引擎往返的观测记录：谁发起、给了什么 raw、引擎回了什么。
        ///
        /// 只读 result，绝不重新查询。`recomputed` 表示这次调用本身就向引擎
        /// 要了一份新的 composition/candidates（replaceInput 一定是 true）。
        public static func logEngineRoundTrip(
            reason: String,
            requestedRaw: String,
            result: RimeOutput
        ) {
            guard isArmed else { return }
            let raw = result.rawInput ?? "nil"
            let band = describeCandidates(result.candidates)
            log(
                "ENGINE_ROUNDTRIP",
                "reason=\(reason) requestedRaw=\(requestedRaw) "
                    + "returnedRaw=\(raw) recomputed=1 band=[\(band)]",
                category: .engine
            )
        }
    }
#endif
