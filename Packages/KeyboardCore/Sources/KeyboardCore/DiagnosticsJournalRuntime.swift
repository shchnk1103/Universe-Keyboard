import Dispatch
import Foundation
import os

/// 一个 target 内的 typed journal 运行时。
///
/// 它负责 process identity、单调序列和 suspend health 的组装；调用方仍必须只
/// 提供经过审查的 event code/字段。它刻意不接收 `String`，也不桥接 legacy Logger。
public final class DiagnosticsJournalRuntime: Sendable {
    private final class SequenceCounter: Sendable {
        private let value = OSAllocatedUnfairLock<UInt64>(initialState: 0)

        func next() -> UInt64 {
            value.withLock { sequence in
                sequence &+= 1
                return sequence
            }
        }
    }

    private final class FlushRequestCounter: Sendable {
        private let value = OSAllocatedUnfairLock<Int>(initialState: 0)

        func increment() {
            value.withLock { $0 += 1 }
        }

        var count: Int {
            value.withLock { $0 }
        }
    }

    private let ingress: DiagnosticsJournalIngress
    private let origin: DiagnosticEvent.Origin
    private let processInstanceID: UUID
    private let writerVersion: DiagnosticsJournalWriterVersion
    private let nextSequence: SequenceCounter
    private let countedFlushRequest = FlushRequestCounter()

    public init(
        origin: DiagnosticEvent.Origin,
        processInstanceID: UUID = UUID(),
        isMainAppWriter: Bool,
        rootURL: @escaping @Sendable () -> URL?,
        isCategoryEnabled: @escaping @Sendable (Logger.Category) -> Bool,
        writerVersion: DiagnosticsJournalWriterVersion = .v5,
        flushDelay: TimeInterval = 0.25,
        closeGenerationProvider: (@Sendable () -> UInt64)? = nil
    ) {
        self.origin = origin
        self.processInstanceID = processInstanceID
        self.writerVersion = writerVersion
        let sequenceCounter = SequenceCounter()
        nextSequence = sequenceCounter
        ingress = DiagnosticsJournalIngress(
            origin: origin,
            processInstanceID: processInstanceID,
            isMainAppWriter: isMainAppWriter,
            writerVersion: writerVersion,
            rootURL: rootURL,
            isCategoryEnabled: isCategoryEnabled,
            makeHealthEvent: { reason, droppedCount in
                let sequence = sequenceCounter.next()
                return DiagnosticEvent(
                    utcTimestamp: Date(),
                    monotonicNanoseconds: DispatchTime.now().uptimeNanoseconds,
                    origin: origin,
                    processInstanceID: processInstanceID,
                    localSequence: sequence,
                    code: reason == .queueFull ? .journalDropped : .journalUnavailable,
                    level: .warning,
                    category: .general,
                    fields: [
                        .count(.droppedEventCount, droppedCount),
                        .reason(reason),
                    ]
                )
            },
            flushDelay: flushDelay,
            closeGenerationProvider: closeGenerationProvider
        )
    }

    /// 009 S1c: pump-only typed entry. Builds the closed v7 T9 event on the background queue
    /// (utcTimestamp = assembly time, monotonic = admission time) and hands it to ingress.
    /// Not `record(...)`: no free fields, no correlation, no raw text.
    @discardableResult
    func recordAdmittedT9(_ envelope: T9AdmittedEnvelope) -> Bool {
        let payload: DiagnosticEvent.T9Payload
        let code: DiagnosticEvent.Code
        switch envelope.payload {
        case .cycle(let cycle):
            payload = DiagnosticEvent.T9Payload(cycle: cycle)
            code = .t9CycleResult
        case .delete(let delete):
            payload = DiagnosticEvent.T9Payload(delete: delete)
            code = .t9DeletePath
        }
        guard writerVersion == .v7,
            let event = DiagnosticEvent.makeV7T9Event(
                payload: payload,
                code: code,
                utcTimestamp: Date(),
                monotonicNanoseconds: envelope.admittedMonotonicNanoseconds,
                origin: origin,
                processInstanceID: processInstanceID,
                localSequence: nextSequence.next()
            )
        else { return false }
        ingress.record(event)
        return true
    }

    /// 009 S1c awareness forwarder (pump queue only).
    @discardableResult
    func observeCloseGeneration() -> Int {
        ingress.observeCloseGeneration()
    }

    /// 热路径只构造一个有限的 value-type event 并投入 ingress；不触及开关、
    /// App Group、JSON 或文件系统。
    public func record(
        code: DiagnosticEvent.Code,
        level: Logger.Level = .info,
        category: Logger.Category,
        appearanceID: UUID? = nil,
        actionSequence: UInt64? = nil,
        fields: [DiagnosticEvent.Field] = []
    ) {
        guard !DiagnosticEvent.isWakeMarkerCode(code) else { return }
        let sequence = nextSequence.next()
        ingress.record(
            DiagnosticEvent(
                utcTimestamp: Date(),
                monotonicNanoseconds: DispatchTime.now().uptimeNanoseconds,
                origin: origin,
                processInstanceID: processInstanceID,
                localSequence: sequence,
                appearanceID: appearanceID,
                actionSequence: actionSequence,
                code: code,
                level: level,
                category: category,
                fields: fields
            )
        )
    }

    /// Returns whether a marker submission was attempted. The bounded ingress may still drop it.
    @discardableResult
    public func recordKeyboardLifecycle(
        _ phase: DiagnosticEvent.KeyboardLifecyclePhase,
        appearanceID: UUID? = nil
    ) -> Bool {
        guard writerVersion == .v6 || writerVersion == .v7, origin == .keyboardExtension else { return false }
        let sequence = nextSequence.next()
        guard
            let event = DiagnosticEvent.makeV6KeyboardLifecycleEvent(
                phase: phase,
                utcTimestamp: Date(),
                monotonicNanoseconds: DispatchTime.now().uptimeNanoseconds,
                origin: origin,
                processInstanceID: processInstanceID,
                localSequence: sequence,
                appearanceID: appearanceID
            )
        else { return false }
        ingress.record(event)
        return true
    }

    /// Failure presence must match `.failed`; the return value only reports an ingress attempt.
    @discardableResult
    public func recordRimeResume(
        _ phase: DiagnosticEvent.RimeResumePhase,
        failure: DiagnosticEvent.RimeResumeFailure? = nil,
        sessionEpoch: UInt64? = nil,
        revision: UInt64? = nil,
        appearanceID: UUID? = nil
    ) -> Bool {
        guard
            writerVersion == .v6 || writerVersion == .v7,
            origin == .keyboardExtension,
            (phase == .failed) == (failure != nil)
        else { return false }

        let sequence = nextSequence.next()
        guard
            let event = DiagnosticEvent.makeV6RimeResumeEvent(
                phase: phase,
                failure: failure,
                sessionEpoch: sessionEpoch,
                revision: revision,
                utcTimestamp: Date(),
                monotonicNanoseconds: DispatchTime.now().uptimeNanoseconds,
                origin: origin,
                processInstanceID: processInstanceID,
                localSequence: sequence,
                appearanceID: appearanceID
            )
        else { return false }
        ingress.record(event)
        return true
    }

    /// Returns whether a marker submission was attempted. The bounded ingress may still drop it.
    @discardableResult
    public func recordTextProxyOperation(
        operation: DiagnosticEvent.TextProxyOperation,
        phase: DiagnosticEvent.TextProxyPhase,
        appearanceID: UUID? = nil,
        actionSequence: UInt64? = nil
    ) -> Bool {
        guard writerVersion == .v6 || writerVersion == .v7, origin == .keyboardExtension else { return false }
        let sequence = nextSequence.next()
        guard
            let event = DiagnosticEvent.makeV6TextProxyEvent(
                operation: operation,
                phase: phase,
                actionSequence: actionSequence,
                utcTimestamp: Date(),
                monotonicNanoseconds: DispatchTime.now().uptimeNanoseconds,
                origin: origin,
                processInstanceID: processInstanceID,
                localSequence: sequence,
                appearanceID: appearanceID
            )
        else { return false }
        ingress.record(event)
        return true
    }

    /// Records one reviewed composite delivery payload. Journal availability,
    /// filtering and backpressure remain completely outside business control.
    public func recordSchemeDelivery(
        _ payload: DiagnosticEvent.SchemeDeliveryPayload,
        level: Logger.Level = .info
    ) {
        let sequence = nextSequence.next()
        ingress.record(
            DiagnosticEvent(
                utcTimestamp: Date(),
                monotonicNanoseconds: DispatchTime.now().uptimeNanoseconds,
                origin: origin,
                processInstanceID: processInstanceID,
                localSequence: sequence,
                code: payload.code,
                level: level,
                category: .deployment,
                schemeDeliveryPayload: payload
            )
        )
    }

    /// Records a finite Main-App runtime-route transition without coupling its
    /// journal availability to uninstall or rollback behavior.
    public func recordRuntimeRoute(
        _ payload: DiagnosticEvent.RuntimeRoutePhaseEvent,
        level: Logger.Level = .info
    ) {
        let sequence = nextSequence.next()
        ingress.record(
            DiagnosticEvent(
                utcTimestamp: Date(),
                monotonicNanoseconds: DispatchTime.now().uptimeNanoseconds,
                origin: origin,
                processInstanceID: processInstanceID,
                localSequence: sequence,
                code: .runtimeRoutePhaseChanged,
                level: level,
                category: .deployment,
                runtimeRoutePayload: payload
            )
        )
    }

    /// Records one reviewed automatic-sync payload. The payload contains only
    /// finite enums and an opaque operation UUID; business execution never
    /// waits for journal persistence.
    public func recordRimeSync(
        _ payload: DiagnosticEvent.RimeSyncPayload,
        level: Logger.Level = .info
    ) {
        let sequence = nextSequence.next()
        ingress.record(
            DiagnosticEvent(
                utcTimestamp: Date(),
                monotonicNanoseconds: DispatchTime.now().uptimeNanoseconds,
                origin: origin,
                processInstanceID: processInstanceID,
                localSequence: sequence,
                code: payload.code,
                level: level,
                category: .config,
                rimeSyncPayload: payload
            )
        )
    }

    /// REL-105-D3A (G-A1/G-A2): records one content-free schema-switch anchor
    /// on the v1 journal. Category is caller-supplied so the anchor lands in
    /// the same bucket as its legacy Logger line (config / deployment / engine).
    public func recordSchemaSwitch(
        _ payload: DiagnosticEvent.SchemaSwitchPayload,
        level: Logger.Level = .info,
        category: Logger.Category
    ) {
        let sequence = nextSequence.next()
        ingress.record(
            DiagnosticEvent(
                utcTimestamp: Date(),
                monotonicNanoseconds: DispatchTime.now().uptimeNanoseconds,
                origin: origin,
                processInstanceID: processInstanceID,
                localSequence: sequence,
                code: payload.code,
                level: level,
                category: category,
                schemaSwitchPayload: payload
            )
        )
    }

    public func requestFlush() {
        ingress.requestFlush()
    }

    /// REL-106 Tier A: one content-free first-key event through the typed v7
    /// factory. Returns false when the factory rejects the vocabulary (nothing is
    /// enqueued) or when this writer does not persist v7 at all.
    ///
    /// Enablement is decided by the utility writer, exactly like every other v1
    /// record: this method never reads the App Group switch, the container URL,
    /// or the file system. The only side effect beyond the bounded ingress append
    /// is the single asynchronous flush for the first-key event itself, which iOS
    /// may lose to an extension kill a few keystrokes later.
    @discardableResult
    public func recordFirstKey(
        code: DiagnosticEvent.Code,
        fields: [DiagnosticEvent.Field],
        appearanceID: UUID? = nil,
        actionSequence: UInt64? = nil
    ) -> Bool {
        guard writerVersion == .v7 else { return false }
        let sequence = nextSequence.next()
        guard
            let event = DiagnosticEvent.makeV7FirstKeyEvent(
                code: code,
                fields: fields,
                utcTimestamp: Date(),
                monotonicNanoseconds: DispatchTime.now().uptimeNanoseconds,
                origin: origin,
                processInstanceID: processInstanceID,
                localSequence: sequence,
                appearanceID: appearanceID,
                actionSequence: actionSequence
            )
        else { return false }
        ingress.record(event)
        guard code == .inputAction else { return true }
        countedFlushRequest.increment()
        ingress.requestFlush()
        return true
    }

    #if DEBUG
        /// Counts the asynchronous flushes requested by first-key events.
        internal func firstKeyFlushRequestCountForTesting() -> Int {
            countedFlushRequest.count
        }
    #endif

    #if DEBUG
        internal func installBatchWriterFactoryForTesting(
            _ factory: @escaping @Sendable (URL) -> any DiagnosticsJournalBatchWriting
        ) {
            ingress.installBatchWriterFactoryForTesting(factory)
        }

        internal func testingFlushSnapshotForTesting() -> DiagnosticsJournalIngress.FlushWaitTestingSnapshot {
            ingress.testingSnapshotForTesting()
        }

        /// 测试屏障的对外入口。完成语义只有 Ingress 一份；这里只转发。
        /// 未取消的正常完成才表示调用前已接受的事件终结；取消返回不证明终结。
        /// 终结不保证 reader 可见，也不是 fsync。前后累计快照非原子，既不是该次屏障的
        /// 精确上界也不是逐 ticket 对账，不能从总数相等推断覆盖范围。
        /// 计数按首个终结原因归类，dropped 合并多种原因，不是物理 I/O 审计。
        /// 历史读到零条与合同相容但违反测试数量断言，根因 UNKNOWN。
        @discardableResult
        internal func flushAndWaitForTesting() async -> DiagnosticsJournalFlushBarrierOutcome {
            await ingress.flushAndWaitForTesting()
        }

        internal func productionWriterForTesting() -> DiagnosticsJournalWriter? {
            ingress.productionWriterForTesting()
        }
    #endif

    /// 在 Extension 可见性结束时立即丢弃未开始的尾批，不等待后台 I/O。
    public func suspendForExtensionLifecycle() {
        ingress.suspendForExtensionLifecycle()
    }

    /// 在同一 process 再次可见时，首先尽力补报此前 suspend 丢弃数量。若诊断
    /// 开关关闭，此 event 和其它普通 event 一样会在后台过滤，绝不影响输入。
    public func resumeForExtensionLifecycle() {
        reportResumedDrops(ingress.resumeForExtensionLifecycle())
    }

    internal func applyProcessLifecycle(active: Bool, generation: UInt64) {
        reportResumedDrops(ingress.applyProcessLifecycle(active: active, generation: generation))
    }

    internal func closeAppendAdmission() {
        ingress.closeAppendAdmission()
    }

    internal func drainAppends(
        cancellation: @escaping @Sendable () -> Bool
    ) async -> DiagnosticsAppendDrainOutcome {
        await ingress.drainClosedAppends(cancellation: cancellation)
    }

    private func reportResumedDrops(_ droppedEventCount: Int) {
        guard droppedEventCount > 0 else { return }
        record(
            code: .journalResumed,
            category: .general,
            fields: [
                .count(.droppedEventCount, droppedEventCount),
                .reason(.suspended),
            ]
        )
    }
}
