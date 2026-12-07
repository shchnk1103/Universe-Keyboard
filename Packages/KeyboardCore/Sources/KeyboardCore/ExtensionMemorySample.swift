import Foundation

/// PERF-106-PHASE1-001: a bounded, content-free memory and thermal sample for
/// keyboard-extension diagnostics.
///
/// `phys_footprint` comes from `task_vm_info` and available headroom from
/// `os_proc_available_memory()`; both are reported as whole megabytes clamped
/// to `0...4095` so every persisted value stays inside the Tier A bounded
/// integer field. No user input, no host text, no paths ever enter this type.
public struct ExtensionMemorySample: Equatable, Sendable {
    /// Coarse, bounded thermal bucket mirroring `ProcessInfo.ThermalState`.
    public enum ThermalBucket: Int, Equatable, Sendable, CaseIterable {
        case nominal = 0
        case fair = 1
        case serious = 2
        case critical = 3

        public init(thermalState: ProcessInfo.ThermalState) {
            switch thermalState {
            case .nominal: self = .nominal
            case .fair: self = .fair
            case .serious: self = .serious
            case .critical: self = .critical
            @unknown default: self = .nominal
            }
        }

        /// PERF-106-PHASE1-001: `.serious` / `.critical` are the buckets that
        /// trigger graceful degradation of non-essential visuals and prefetch.
        public var isElevated: Bool {
            self == .serious || self == .critical
        }
    }

    /// Tier A bound: megabyte fields are clamped to this ceiling.
    public static let maximumReportedMegabytes = 4_095
    /// PERF-106-PHASE1-001: below this headroom the extension treats its
    /// memory state as critical and releases recoverable caches proactively.
    public static let lowHeadroomThresholdMB = 15

    public let physFootprintBytes: UInt64
    public let availableMemoryBytes: UInt64
    public let thermalBucket: ThermalBucket
    public let isLowPowerModeEnabled: Bool

    public init(
        physFootprintBytes: UInt64,
        availableMemoryBytes: UInt64,
        thermalBucket: ThermalBucket,
        isLowPowerModeEnabled: Bool
    ) {
        self.physFootprintBytes = physFootprintBytes
        self.availableMemoryBytes = availableMemoryBytes
        self.thermalBucket = thermalBucket
        self.isLowPowerModeEnabled = isLowPowerModeEnabled
    }

    public var physFootprintMB: Int {
        Self.clampedMegabytes(fromBytes: physFootprintBytes)
    }

    public var availableMemoryMB: Int {
        Self.clampedMegabytes(fromBytes: availableMemoryBytes)
    }

    public var isThermallyElevated: Bool {
        thermalBucket.isElevated
    }

    /// `true` when available headroom sits at or below the 15 MB guardrail.
    public var isMemoryHeadroomLow: Bool {
        availableMemoryMB <= Self.lowHeadroomThresholdMB
    }

    public static func capture(processInfo: ProcessInfo = .processInfo) -> ExtensionMemorySample {
        ExtensionMemorySample(
            physFootprintBytes: currentPhysFootprintBytes() ?? 0,
            availableMemoryBytes: currentAvailableMemoryBytes(),
            thermalBucket: ThermalBucket(thermalState: processInfo.thermalState),
            isLowPowerModeEnabled: processInfo.isLowPowerModeEnabled
        )
    }

    /// Bounded, content-free diagnostic fields for the Tier A anchors.
    public func diagnosticFields() -> [DiagnosticEvent.Field] {
        [
            .count(.physFootprintMB, physFootprintMB),
            .count(.availableMemoryMB, availableMemoryMB),
            .flag(.thermalElevated, isThermallyElevated),
            .flag(.lowPowerModeEnabled, isLowPowerModeEnabled),
        ]
    }

    static func clampedMegabytes(fromBytes bytes: UInt64) -> Int {
        let megabytes = bytes / (1_024 * 1_024)
        return megabytes > UInt64(maximumReportedMegabytes)
            ? maximumReportedMegabytes
            : Int(megabytes)
    }

    /// `task_vm_info.phys_footprint` — the metric the system uses for the
    /// extension'sJetsam footprint. `nil` when the kernel call fails.
    public static func currentPhysFootprintBytes() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return info.phys_footprint
    }

    /// `os_proc_available_memory()` in bytes on iOS. The API is unavailable in
    /// macOS, so host builds (package unit tests) approximate headroom with the
    /// mach host free-page count — same bounded, content-free shape.
    public static func currentAvailableMemoryBytes() -> UInt64 {
        #if os(iOS)
            return UInt64(os_proc_available_memory())
        #else
            var stats = vm_statistics64_data_t()
            var count = mach_msg_type_number_t(
                MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<natural_t>.size
            )
            let result = withUnsafeMutablePointer(to: &stats) { pointer in
                pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
                }
            }
            guard result == KERN_SUCCESS else { return 0 }
            let pageSize: UInt64 = 16_384  // arm64 kernel page size (fixed on all supported hosts)
            let freePages = UInt64(stats.free_count) + UInt64(stats.purgeable_count)
            return freePages * pageSize
        #endif
    }
}
