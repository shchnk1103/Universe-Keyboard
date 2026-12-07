import Foundation
import XCTest

@testable import KeyboardCore

/// PERF-106-PHASE1-001 code-r2: the Tier A anchors must survive the memory
/// sample fields appended by `recordFirstKeyAppearanceAnchor` /
/// `recordFirstKeyEngineReady`, and a low-headroom sample must trigger the
/// proactive lexicon release.
///
/// F1 pins the exact anchor composition: appearance-ordinal / device-class /
/// durations plus the four `ExtensionMemorySample.diagnosticFields()` fields
/// must produce non-nil v7 events that pass the pinned wire validator — the
/// hard gate is that the anchor field lists still persist (recordFirstKey
/// returns true).
final class AnchorMemoryCompositionTests: XCTestCase {

    private static let processInstanceID = UUID(
        uuidString: "00000000-0000-0000-0000-000000000106")!
    private static let appearanceID = UUID(
        uuidString: "00000000-0000-0000-0000-000000000206")!

    @MainActor
    func testAnchorRecordsReturnTrueOnTheRealJournal() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let journal = makeJournal(rootURL: root)
        XCTAssertTrue(
            journal.recordFirstKey(
                code: .presentationAppeared,
                fields: appearanceAnchorFields(),
                appearanceID: Self.appearanceID
            ),
            "the appearance anchor must persist through the real v7 writer"
        )
        XCTAssertTrue(
            journal.recordFirstKey(
                code: .rimeOwnerPublished,
                fields: engineReadyAnchorFields(),
                appearanceID: Self.appearanceID
            ),
            "the engine-ready anchor must persist through the real v7 writer"
        )
    }

    private func makeJournal(rootURL: URL) -> DiagnosticsJournalRuntime {
        DiagnosticsJournalRuntime(
            origin: .keyboardExtension,
            processInstanceID: Self.processInstanceID,
            isMainAppWriter: true,
            rootURL: { rootURL },
            isCategoryEnabled: { _ in true },
            writerVersion: .v7,
            flushDelay: 5
        )
    }

    private func makeRoot() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "perf106-anchor-compose-\(UUID().uuidString)"
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// The exact field list the appearance anchor builds on top of the base
    /// REL-106 fields (durations depend on runtime samples, so the worst case
    /// list is pinned here: every optional duration present).
    private func appearanceAnchorFields() -> [DiagnosticEvent.Field] {
        [
            .count(.appearanceOrdinal, 1),
            .deviceClass(.a14A15),
            .duration(.processToFirstAppearance, 4_800),
            .duration(.sinceProcessStart, 4_800),
            .flag(.prewarmDetermined, true),
            .flag(.prewarmed, false),
            .reason(.prewarmUnknown),
        ] + ExtensionMemorySample.capture().diagnosticFields()
    }

    /// The exact field list the engine-ready anchor builds.
    private func engineReadyAnchorFields() -> [DiagnosticEvent.Field] {
        [
            .count(.appearanceOrdinal, 1),
            .duration(.engineSetup, 3),
            .duration(.engineInitialize, 120),
            .duration(.engineSession, 2),
            .duration(.engineSchema, 40),
            .duration(.sinceAppearance, 240),
        ] + ExtensionMemorySample.capture().diagnosticFields()
    }

    // MARK: - F1 anchor composition

    func testAppearanceAnchorFieldListProducesAPersistedEvent() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let journal = makeJournal(rootURL: root)

        XCTAssertTrue(
            journal.recordFirstKey(
                code: .presentationAppeared,
                fields: appearanceAnchorFields(),
                appearanceID: Self.appearanceID
            ),
            "the appearance anchor must persist with the memory fields attached"
        )
    }

    func testEngineReadyAnchorFieldListProducesAPersistedEvent() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let journal = makeJournal(rootURL: root)

        XCTAssertTrue(
            journal.recordFirstKey(
                code: .rimeOwnerPublished,
                fields: engineReadyAnchorFields(),
                appearanceID: Self.appearanceID
            ),
            "the engine-ready anchor must persist with the memory fields attached"
        )
    }

    func testAnchorFieldListsRoundTripThroughThePinnedWireValidator() throws {
        for (code, fields) in [
            (DiagnosticEvent.Code.presentationAppeared, appearanceAnchorFields()),
            (DiagnosticEvent.Code.rimeOwnerPublished, engineReadyAnchorFields()),
        ] {
            let event = try XCTUnwrap(
                DiagnosticEvent.makeV7FirstKeyEvent(
                    code: code,
                    fields: fields,
                    utcTimestamp: Date(timeIntervalSince1970: 1_765_000_000),
                    monotonicNanoseconds: 1,
                    origin: .keyboardExtension,
                    processInstanceID: Self.processInstanceID,
                    localSequence: 1,
                    appearanceID: Self.appearanceID
                ),
                "\(code) must accept its full anchor field list"
            )
            let data = try JSONEncoder().encode(event)
            XCTAssertNil(
                DiagnosticEventWireValidator.rejectionReason(for: data),
                "a \(code) event carrying the memory sample must pass the wire validator"
            )
        }
    }

    // MARK: - F2 low-headroom proactive release

    /// A loaded english table plus a non-english state: a low-headroom sample
    /// must release it, an english-active state must keep it. The deferred
    /// wrapper is built directly (public `init(loader:)`) with a stub loader so
    /// no bundled decode runs, and injected into the controller.
    @MainActor
    private func makeLoadedController(
        inputMode: InputMode
    ) throws -> (KeyboardController, DeferredEnglishCandidateProvider) {
        let deferred = DeferredEnglishCandidateProvider {
            BundledEnglishCandidateProvider(words: ["apple"], sourceVersion: "probe-loaded")
        }
        let controller = KeyboardController(
            state: KeyboardState(inputMode: inputMode),
            englishCandidateProvider: deferred
        )
        deferred.loadNow()
        return (controller, deferred)
    }

    @MainActor
    func testLowHeadroomSampleTriggersProactiveRelease() throws {
        let (controller, deferred) = try makeLoadedController(inputMode: .chinese)
        XCTAssertTrue(deferred.isLoaded, "precondition: the english table is loaded")

        let lowSample = ExtensionMemorySample(
            physFootprintBytes: 60 * 1_024 * 1_024,
            availableMemoryBytes: 10 * 1_024 * 1_024,
            thermalBucket: .nominal,
            isLowPowerModeEnabled: false
        )
        XCTAssertTrue(lowSample.isMemoryHeadroomLow)
        controller.releaseLexiconMemoryForSampleIfLowHeadroom(lowSample)

        XCTAssertFalse(
            deferred.isLoaded,
            "a headroom at or below 15 MB must release the loaded english table"
        )
    }

    @MainActor
    func testEnglishActiveSampleDoesNotTriggerProactiveRelease() throws {
        let (controller, deferred) = try makeLoadedController(inputMode: .english)
        XCTAssertTrue(deferred.isLoaded, "precondition: the english table is loaded")

        let lowSample = ExtensionMemorySample(
            physFootprintBytes: 60 * 1_024 * 1_024,
            availableMemoryBytes: 10 * 1_024 * 1_024,
            thermalBucket: .nominal,
            isLowPowerModeEnabled: false
        )
        controller.releaseLexiconMemoryForSampleIfLowHeadroom(lowSample)

        XCTAssertTrue(
            deferred.isLoaded,
            "an english-active session keeps its loaded table even at low headroom"
        )
    }

    @MainActor
    func testHealthyHeadroomSampleDoesNotTriggerProactiveRelease() throws {
        let (controller, deferred) = try makeLoadedController(inputMode: .chinese)
        XCTAssertTrue(deferred.isLoaded, "precondition: the english table is loaded")

        let healthySample = ExtensionMemorySample(
            physFootprintBytes: 60 * 1_024 * 1_024,
            availableMemoryBytes: 40 * 1_024 * 1_024,
            thermalBucket: .nominal,
            isLowPowerModeEnabled: false
        )
        XCTAssertFalse(healthySample.isMemoryHeadroomLow)
        controller.releaseLexiconMemoryForSampleIfLowHeadroom(healthySample)

        XCTAssertTrue(
            deferred.isLoaded,
            "a healthy headroom must not release the loaded english table"
        )
    }
}
