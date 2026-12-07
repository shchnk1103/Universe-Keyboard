import XCTest

@testable import KeyboardCore

/// PERF-106-PHASE1-001: bounded, content-free memory/thermal sampling helper.
final class ExtensionMemorySampleTests: XCTestCase {
    func testCaptureReturnsFiniteBoundedValues() {
        let sample = ExtensionMemorySample.capture()

        XCTAssertGreaterThan(sample.physFootprintBytes, 0)
        XCTAssertGreaterThanOrEqual(
            sample.physFootprintMB, 0,
            "phys_footprint must stay a bounded non-negative integer."
        )
        XCTAssertLessThanOrEqual(
            sample.physFootprintMB, ExtensionMemorySample.maximumReportedMegabytes
        )
        XCTAssertGreaterThanOrEqual(sample.availableMemoryMB, 0)
        XCTAssertLessThanOrEqual(
            sample.availableMemoryMB, ExtensionMemorySample.maximumReportedMegabytes
        )
    }

    func testDiagnosticFieldsAreBoundedAndTyped() {
        let sample = ExtensionMemorySample(
            physFootprintBytes: 60 * 1_024 * 1_024,
            availableMemoryBytes: 20 * 1_024 * 1_024,
            thermalBucket: .nominal,
            isLowPowerModeEnabled: false
        )

        XCTAssertEqual(sample.physFootprintMB, 60)
        XCTAssertEqual(sample.availableMemoryMB, 20)
        XCTAssertFalse(sample.isMemoryHeadroomLow)

        let fields = sample.diagnosticFields()
        XCTAssertEqual(fields.count, 4)
        XCTAssertTrue(
            fields.contains(.count(.physFootprintMB, 60)),
            "phys_footprint_mb must be a bounded count field."
        )
        XCTAssertTrue(fields.contains(.count(.availableMemoryMB, 20)))
        XCTAssertTrue(fields.contains(.flag(.thermalElevated, false)))
        XCTAssertTrue(fields.contains(.flag(.lowPowerModeEnabled, false)))
    }

    func testMegabyteClampingStaysInsideTierABound() {
        XCTAssertEqual(ExtensionMemorySample.clampedMegabytes(fromBytes: 0), 0)
        XCTAssertEqual(
            ExtensionMemorySample.clampedMegabytes(
                fromBytes: UInt64(ExtensionMemorySample.maximumReportedMegabytes) * 1_024 * 1_024
            ),
            ExtensionMemorySample.maximumReportedMegabytes
        )
        XCTAssertEqual(
            ExtensionMemorySample.clampedMegabytes(fromBytes: UInt64.max),
            ExtensionMemorySample.maximumReportedMegabytes
        )
    }

    func testThermalBucketMappingAndElevation() {
        XCTAssertEqual(
            ExtensionMemorySample.ThermalBucket(thermalState: .nominal), .nominal
        )
        XCTAssertEqual(ExtensionMemorySample.ThermalBucket(thermalState: .fair), .fair)
        XCTAssertEqual(ExtensionMemorySample.ThermalBucket(thermalState: .serious), .serious)
        XCTAssertEqual(ExtensionMemorySample.ThermalBucket(thermalState: .critical), .critical)

        XCTAssertFalse(ExtensionMemorySample.ThermalBucket.nominal.isElevated)
        XCTAssertFalse(ExtensionMemorySample.ThermalBucket.fair.isElevated)
        XCTAssertTrue(ExtensionMemorySample.ThermalBucket.serious.isElevated)
        XCTAssertTrue(ExtensionMemorySample.ThermalBucket.critical.isElevated)
    }

    func testLowHeadroomThresholdFlagsFifteenMegabytesOrLess() {
        let low = ExtensionMemorySample(
            physFootprintBytes: 60 * 1_024 * 1_024,
            availableMemoryBytes: UInt64(ExtensionMemorySample.lowHeadroomThresholdMB) * 1_024 * 1_024,
            thermalBucket: .nominal,
            isLowPowerModeEnabled: false
        )
        let healthy = ExtensionMemorySample(
            physFootprintBytes: 60 * 1_024 * 1_024,
            availableMemoryBytes: 40 * 1_024 * 1_024,
            thermalBucket: .fair,
            isLowPowerModeEnabled: true
        )

        XCTAssertTrue(low.isMemoryHeadroomLow)
        XCTAssertFalse(healthy.isMemoryHeadroomLow)
    }
}
