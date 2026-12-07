import Foundation
import XCTest
import os

@testable import KeyboardCore

/// REL-106 Tier A first-key latency contract.
///
/// These tests pin the schema additions, the v7 factory vocabulary, the wire
/// validator gate, the write-path rejection, the per-appearance caps, the
/// key-path cost contract (no defaults / file / JSON work) and the flush policy.
final class FirstKeyDiagnosticsTests: XCTestCase {

    // MARK: - v7 round-trip through the pinned validator

    func testV7FirstKeyEventRoundTripsThroughThePinnedWireValidator() throws {
        let event = try XCTUnwrap(
            DiagnosticEvent.makeV7FirstKeyEvent(
                code: .inputAction,
                fields: Self.everyFirstKeyField,
                utcTimestamp: Date(timeIntervalSince1970: 1_765_000_000),
                monotonicNanoseconds: 42,
                origin: .keyboardExtension,
                processInstanceID: Self.processInstanceID,
                localSequence: 7,
                appearanceID: Self.appearanceID,
                actionSequence: 3
            )
        )
        XCTAssertEqual(event.schemaVersion, 7)
        XCTAssertFalse(DiagnosticEvent.supportsFirstKeyDiagnostics(schemaVersion: 6))
        XCTAssertFalse(DiagnosticEvent.supportsFirstKeyDiagnostics(schemaVersion: 5))
        XCTAssertTrue(DiagnosticEvent.supportsFirstKeyDiagnostics(schemaVersion: 7))
        XCTAssertEqual(event.fields.count, Self.everyFirstKeyField.count)

        let data = try JSONEncoder().encode(event)
        XCTAssertNil(
            DiagnosticEventWireValidator.rejectionReason(for: data),
            "a v7 first-key event must pass the pinned validator unchanged"
        )

        let decoded = try JSONDecoder().decode(DiagnosticEvent.self, from: data)
        XCTAssertEqual(decoded.schemaVersion, 7)
        XCTAssertEqual(decoded.code, .inputAction)
        XCTAssertEqual(decoded.origin, .keyboardExtension)
        XCTAssertEqual(decoded.appearanceID, Self.appearanceID)
        XCTAssertEqual(decoded.actionSequence, 3)
        XCTAssertEqual(decoded.fields, event.fields)
    }

    func testEveryFirstKeyEventCodeIsAdmittedByTheValidator() throws {
        for code in DiagnosticEvent.firstKeyEventCodes {
            let event = try XCTUnwrap(
                DiagnosticEvent.makeV7FirstKeyEvent(
                    code: code,
                    fields: [.count(.appearanceOrdinal, 1)],
                    utcTimestamp: Date(timeIntervalSince1970: 1_765_000_000),
                    monotonicNanoseconds: 1,
                    origin: .keyboardExtension,
                    processInstanceID: Self.processInstanceID,
                    localSequence: 1,
                    appearanceID: Self.appearanceID
                )
            )
            let data = try JSONEncoder().encode(event)
            XCTAssertNil(
                DiagnosticEventWireValidator.rejectionReason(for: data),
                "\(code.rawValue) must pass the validator"
            )
        }
    }

    func testDeviceClassFieldUsesThePinnedWireShape() throws {
        let data = try JSONEncoder().encode(DiagnosticEvent.Field.deviceClass(.a14A15))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["type"] as? String, "deviceClass")
        XCTAssertEqual(object["name"] as? String, "device_class")
        XCTAssertEqual(object["integerValue"] as? Int, 2)
        XCTAssertEqual(Set(object.keys), ["type", "name", "integerValue"])
        XCTAssertEqual(
            try JSONDecoder().decode(DiagnosticEvent.Field.self, from: data),
            .deviceClass(.a14A15)
        )
    }

    // MARK: - Older schemas reject the new wire kind

    func testV6WireValidationRejectsDeviceClass() throws {
        let data = try JSONEncoder().encode(try makeCarrierEvent())
        XCTAssertNil(DiagnosticEventWireValidator.rejectionReason(for: data))
        for version in [3, 4, 5, 6] {
            let relabeled = try relabel(data, schemaVersion: version)
            XCTAssertEqual(
                DiagnosticEventWireValidator.rejectionReason(for: relabeled),
                .unknownValue,
                "deviceClass must be unknown to schema v\(version)"
            )
        }
    }

    func testV6WireValidationRejectsAnOutOfRangeDeviceClassBucket() throws {
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(makeCarrierEvent()))
                as? [String: Any]
        )
        var fields = try XCTUnwrap(object["fields"] as? [[String: Any]])
        fields[0]["integerValue"] = 99
        fields[1]["name"] = "device-class"
        object["fields"] = [fields[0]]
        let badValue = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        XCTAssertEqual(DiagnosticEventWireValidator.rejectionReason(for: badValue), .unknownValue)

        var wrongName = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(makeCarrierEvent()))
                as? [String: Any]
        )
        var wrongNameFields = try XCTUnwrap(wrongName["fields"] as? [[String: Any]])
        wrongNameFields[0]["name"] = "device_class_bucket"
        wrongName["fields"] = [wrongNameFields[0]]
        let badName = try JSONSerialization.data(withJSONObject: wrongName, options: [.sortedKeys])
        XCTAssertEqual(DiagnosticEventWireValidator.rejectionReason(for: badName), .unknownValue)
    }

    func testWritePathRejectsAnOutOfVocabularyFieldAndPersistsNothing() async throws {
        let rootURL = makeFirstKeyTemporaryDirectory()
        defer { removeFirstKeyJournalRoot(rootURL) }
        try await prepareFirstKeyRoot(at: rootURL)

        let writer = DiagnosticsJournalWriter(
            rootURL: rootURL,
            origin: .keyboardExtension,
            processInstanceID: Self.processInstanceID,
            isMainAppWriter: false,
            writerVersion: .v6
        )
        // A default-factory event is stamped v5, so the v6 writer adopts it and the
        // validator sees a v6 line carrying the v7-only deviceClass kind.
        let outOfVocabulary = DiagnosticEvent(
            utcTimestamp: Date(timeIntervalSince1970: 1_765_000_000),
            monotonicNanoseconds: 9,
            origin: .keyboardExtension,
            processInstanceID: Self.processInstanceID,
            localSequence: 1,
            code: .presentationAppeared,
            level: .info,
            category: .display,
            fields: [.deviceClass(.a14A15)]
        )

        do {
            try await writer.append([outOfVocabulary])
            XCTFail("a v6 writer must reject the v7-only deviceClass field")
        } catch let error as DiagnosticsJournalError {
            XCTAssertEqual(error, .writeFailed)
        }

        let snapshot = try await DiagnosticsJournalReader(rootURL: rootURL).latest()
        XCTAssertTrue(
            snapshot.events.isEmpty,
            "nothing may be persisted when the write-path validator rejects the line"
        )
    }

    // MARK: - Factory vocabulary

    func testFirstKeyFactoryRejectsOutOfVocabularyEvents() throws {
        XCTAssertNil(makeEvent(code: .uiApplied, fields: [.count(.appearanceOrdinal, 1)]))
        XCTAssertNil(makeEvent(code: .touchTerminal, fields: [.flag(.prewarmed, true)]))
        XCTAssertNil(makeEvent(code: .inputAction, fields: [.count(.candidateCount, 1)]))
        XCTAssertNil(makeEvent(code: .inputAction, fields: [.count(.appearanceOrdinal, 1), .reason(.queueFull)]))
        XCTAssertNil(makeEvent(code: .inputAction, fields: [.flag(.hapticEnabledCached, true)]))
        XCTAssertNil(makeEvent(code: .inputAction, fields: [.duration(.elapsedMilliseconds, 12)]))
        XCTAssertNotNil(
            makeEvent(code: .inputAction, fields: [.flag(.prewarmed, true), .flag(.prewarmDetermined, true)]))
        XCTAssertNil(makeEvent(code: .inputAction, fields: [.duration(.commit, -1)]))
        XCTAssertNil(
            makeEvent(
                code: .inputAction,
                fields: [.duration(.commit, 5), .duration(.commit, 6)]
            ),
            "a duplicated metric must be rejected"
        )
        XCTAssertNil(
            makeEvent(
                code: .inputAction,
                fields: [
                    .typoRecallQuery(
                        DiagnosticEvent.TypoRecallQueryPayload(
                            operationOrdinal: 1,
                            stage: .stageOne,
                            readiness: .ready,
                            resultState: .candidatesReturned,
                            returnedCandidateBucket: .zero,
                            disposition: .applied,
                            facadeElapsedMicroseconds: 3,
                            durationState: .measured
                        )
                    )
                ]
            )
        )
        XCTAssertNil(
            DiagnosticEvent.makeV7FirstKeyEvent(
                code: .inputAction,
                fields: [.count(.appearanceOrdinal, 1)],
                utcTimestamp: Date(),
                monotonicNanoseconds: 1,
                origin: .mainApp,
                processInstanceID: Self.processInstanceID,
                localSequence: 1
            ),
            "the first-key event is extension-origin only"
        )
    }

    func testFirstKeyFactoryClampsAppearanceOrdinalToOneThroughTwoFiftyFive() throws {
        for (input, expected) in [(0, 1), (-7, 1), (1, 1), (2, 2), (254, 254), (255, 255), (256, 255), (9_000, 255)] {
            let event = try XCTUnwrap(
                makeEvent(code: .presentationAppeared, fields: [.count(.appearanceOrdinal, input)]))
            XCTAssertEqual(event.fields, [.count(.appearanceOrdinal, expected)])
        }
        XCTAssertEqual(DiagnosticEvent.clampAppearanceOrdinal(0), 1)
        XCTAssertEqual(DiagnosticEvent.clampAppearanceOrdinal(1_000), 255)
    }

    func testDeviceClassPrefixTableIsClosedAndUnmatchedFallsToUnknown() throws {
        XCTAssertEqual(DiagnosticEvent.DeviceClass.allCases.count, 6)
        XCTAssertEqual(DiagnosticEvent.DeviceClass.a11Older.rawValue, 0)
        XCTAssertEqual(DiagnosticEvent.DeviceClass.a12A13.rawValue, 1)
        XCTAssertEqual(DiagnosticEvent.DeviceClass.a14A15.rawValue, 2)
        XCTAssertEqual(DiagnosticEvent.DeviceClass.a16Plus.rawValue, 3)
        XCTAssertEqual(DiagnosticEvent.DeviceClass.simulator.rawValue, 4)
        XCTAssertEqual(DiagnosticEvent.DeviceClass.unknown.rawValue, 5)
        XCTAssertEqual(DiagnosticEvent.DeviceClass.classify(machineIdentifier: nil), .unknown)
        XCTAssertEqual(DiagnosticEvent.DeviceClass.classify(machineIdentifier: ""), .unknown)
        XCTAssertEqual(DiagnosticEvent.DeviceClass.classify(machineIdentifier: "x86_64"), .simulator)
        XCTAssertEqual(DiagnosticEvent.DeviceClass.classify(machineIdentifier: "arm64"), .simulator)
        XCTAssertEqual(DiagnosticEvent.DeviceClass.classify(machineIdentifier: "i386"), .simulator)
        XCTAssertEqual(DiagnosticEvent.DeviceClass.classify(machineIdentifier: "iPhone10,3"), .a11Older)
        XCTAssertEqual(DiagnosticEvent.DeviceClass.classify(machineIdentifier: "iPhone11,2"), .a12A13)
        XCTAssertEqual(DiagnosticEvent.DeviceClass.classify(machineIdentifier: "iPhone12,1"), .a12A13)
        XCTAssertEqual(DiagnosticEvent.DeviceClass.classify(machineIdentifier: "iPhone13,2"), .a14A15)
        XCTAssertEqual(DiagnosticEvent.DeviceClass.classify(machineIdentifier: "iPhone14,2"), .a14A15)
        XCTAssertEqual(DiagnosticEvent.DeviceClass.classify(machineIdentifier: "iPhone15,2"), .a16Plus)
        XCTAssertEqual(DiagnosticEvent.DeviceClass.classify(machineIdentifier: "iPhone17,1"), .a16Plus)
        XCTAssertEqual(DiagnosticEvent.DeviceClass.classify(machineIdentifier: "iPad13,1"), .unknown)
        XCTAssertEqual(DiagnosticEvent.DeviceClass.classify(machineIdentifier: "iPhone"), .unknown)
        XCTAssertEqual(DiagnosticEvent.DeviceClass.classify(machineIdentifier: "iPhone99,1"), .unknown)
    }

    func testS0AnchorValidationRefusesCrossDomainSubtraction() throws {
        let tolerance = Double(DiagnosticEvent.firstKeyAnchorDeviationToleranceMilliseconds)
        // Wall elapsed since boot and the awake-only clock agree: the anchor stands.
        let validated = try XCTUnwrap(
            DiagnosticEvent.validatedFirstKeyProcessStartSinceBootSeconds(
                processStartWallSeconds: 5_000.100,
                bootWallSeconds: 5_000.000,
                monotonicAtBootstrapSeconds: 0.140
            )
        )
        XCTAssertEqual(validated, 0.100, accuracy: 0.0001)
        // The device slept before the process started: the age is negative.
        XCTAssertNil(
            DiagnosticEvent.validatedFirstKeyProcessStartSinceBootSeconds(
                processStartWallSeconds: 9_000.000,
                bootWallSeconds: 5_000.000,
                monotonicAtBootstrapSeconds: 0.140
            )
        )
        // The wall domains disagree inside tolerance: still usable.
        XCTAssertNotNil(
            DiagnosticEvent.validatedFirstKeyProcessStartSinceBootSeconds(
                processStartWallSeconds: 5_000.000,
                bootWallSeconds: 5_000.000,
                monotonicAtBootstrapSeconds: (tolerance - 1) / 1_000
            )
        )
        // The deviation exceeds tolerance: S0 is unavailable, never zero.
        XCTAssertNil(
            DiagnosticEvent.validatedFirstKeyProcessStartSinceBootSeconds(
                processStartWallSeconds: 5_000.000,
                bootWallSeconds: 5_000.000,
                monotonicAtBootstrapSeconds: (tolerance + 1) / 1_000
            )
        )
        XCTAssertNil(
            DiagnosticEvent.validatedFirstKeyProcessStartSinceBootSeconds(
                processStartWallSeconds: .nan,
                bootWallSeconds: 5_000.000,
                monotonicAtBootstrapSeconds: 0.140
            )
        )
        XCTAssertNil(
            DiagnosticEvent.validatedFirstKeyProcessStartSinceBootSeconds(
                processStartWallSeconds: 4_000.000,
                bootWallSeconds: 5_000.000,
                monotonicAtBootstrapSeconds: 0.140
            )
        )
        XCTAssertNil(DiagnosticEvent.firstKeyMilliseconds(fromSeconds: -0.5))
        XCTAssertNil(DiagnosticEvent.firstKeyMilliseconds(fromSeconds: .infinity))
        XCTAssertEqual(DiagnosticEvent.firstKeyMilliseconds(fromSeconds: 0), 0)
        XCTAssertEqual(DiagnosticEvent.firstKeyMilliseconds(fromSeconds: 0.0006), 1)
        XCTAssertEqual(DiagnosticEvent.firstKeyMilliseconds(fromSeconds: 0.0004), 0)
    }

    func testPrewarmClassificationUsesTheTwoSecondThresholdAndStaysUndeterminedWhenUnknown() throws {
        XCTAssertEqual(DiagnosticEvent.firstKeyPrewarmThresholdMilliseconds, 2_000)
        XCTAssertEqual(
            DiagnosticEvent.classifyFirstKeyPrewarm(processToFirstAppearanceMilliseconds: 1_999),
            DiagnosticEvent.FirstKeyPrewarmClassification(isDetermined: true, isPrewarmed: false)
        )
        XCTAssertEqual(
            DiagnosticEvent.classifyFirstKeyPrewarm(processToFirstAppearanceMilliseconds: 2_000),
            DiagnosticEvent.FirstKeyPrewarmClassification(isDetermined: true, isPrewarmed: true)
        )
        XCTAssertEqual(
            DiagnosticEvent.classifyFirstKeyPrewarm(processToFirstAppearanceMilliseconds: nil),
            DiagnosticEvent.FirstKeyPrewarmClassification(isDetermined: false, isPrewarmed: false)
        )
    }

    // MARK: - Tier A release policy

    func testLoggingDisabledWritesZeroTierAEvents() async throws {
        let rootURL = makeFirstKeyTemporaryDirectory()
        defer { removeFirstKeyJournalRoot(rootURL) }
        try await prepareFirstKeyRoot(at: rootURL)

        let runtime = DiagnosticsJournalRuntime(
            origin: .keyboardExtension,
            processInstanceID: Self.processInstanceID,
            isMainAppWriter: false,
            rootURL: { rootURL },
            isCategoryEnabled: { _ in false },
            writerVersion: .v7,
            flushDelay: 5
        )
        var budget = DiagnosticEvent.FirstKeyEmissionBudget()
        XCTAssertTrue(
            emitAllTierAEvents(runtime: runtime, budget: &budget, appearanceID: Self.appearanceID)
        )
        XCTAssertFalse(
            emitAllTierAEvents(runtime: runtime, budget: &budget, appearanceID: Self.appearanceID),
            "the per-appearance caps must refuse the second round of Tier A events"
        )
        runtime.requestFlush()

        let snapshot = try await waitForFirstKeyFlush(runtime: runtime, at: rootURL)
        XCTAssertTrue(
            snapshot.events.isEmpty,
            "logging disabled must write no Tier A events, got \(snapshot.events.map(\.code))"
        )
    }

    func testForcedThreeAppearanceFixtureObeysPerAppearanceCaps() async throws {
        let rootURL = makeFirstKeyTemporaryDirectory()
        defer { removeFirstKeyJournalRoot(rootURL) }
        try await prepareFirstKeyRoot(at: rootURL)

        let runtime = DiagnosticsJournalRuntime(
            origin: .keyboardExtension,
            processInstanceID: Self.processInstanceID,
            isMainAppWriter: false,
            rootURL: { rootURL },
            isCategoryEnabled: { _ in true },
            writerVersion: .v7,
            flushDelay: 5
        )
        var budget = DiagnosticEvent.FirstKeyEmissionBudget()
        var expectedAppearances: [UUID] = []
        for _ in 1...3 {
            let appearanceID = UUID()
            expectedAppearances.append(appearanceID)
            // Five keys in one appearance: only the first may emit `.input.action`.
            for _ in 1...5 {
                emitFirstKey(runtime: runtime, budget: &budget, code: .inputAction, appearanceID: appearanceID)
            }
            // Repeated attempts at the other three kinds are refused after the first.
            for _ in 1...2 {
                emitFirstKey(runtime: runtime, budget: &budget, code: .presentationAppeared, appearanceID: appearanceID)
                emitFirstKey(runtime: runtime, budget: &budget, code: .rimeOwnerPublished, appearanceID: appearanceID)
                emitFirstKey(runtime: runtime, budget: &budget, code: .presentationFrame, appearanceID: appearanceID)
            }
            budget.reset()
        }
        runtime.requestFlush()

        let snapshot = try await waitForFirstKeyFlush(runtime: runtime, at: rootURL)
        XCTAssertEqual(snapshot.events.count, 3 * 4)
        for appearanceID in expectedAppearances {
            let codes = snapshot.events.filter { $0.appearanceID == appearanceID }.map(\.code)
            XCTAssertEqual(codes.filter { $0 == .presentationAppeared }.count, 1)
            XCTAssertEqual(codes.filter { $0 == .rimeOwnerPublished }.count, 1)
            XCTAssertEqual(codes.filter { $0 == .inputAction }.count, 1)
            XCTAssertEqual(codes.filter { $0 == .presentationFrame }.count, 1)
            XCTAssertEqual(codes.count, 4)
        }
        XCTAssertEqual(
            Set(snapshot.events.map(\.schemaVersion)),
            [7],
            "Tier A events are persisted as v7 records"
        )
        XCTAssertTrue(snapshot.events.allSatisfy { $0.origin == .keyboardExtension })
    }

    func testFirstKeyEmissionPerformsNoUserDefaultsFileOrJSONWorkOnTheKeyPath() throws {
        let rootURL = makeFirstKeyTemporaryDirectory()
        defer { removeFirstKeyJournalRoot(rootURL) }
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)

        let rootReads = OSAllocatedUnfairLock<Int>(initialState: 0)
        let gateReads = OSAllocatedUnfairLock<Int>(initialState: 0)
        let runtime = DiagnosticsJournalRuntime(
            origin: .keyboardExtension,
            processInstanceID: Self.processInstanceID,
            isMainAppWriter: false,
            rootURL: {
                rootReads.withLock { $0 += 1 }
                return rootURL
            },
            isCategoryEnabled: { _ in
                gateReads.withLock { $0 += 1 }
                return true
            },
            writerVersion: .v7,
            flushDelay: 5
        )

        var budget = DiagnosticEvent.FirstKeyEmissionBudget()
        // Every Tier A kind except `.input.action`, which deliberately requests a flush.
        XCTAssertTrue(
            emitFirstKey(
                runtime: runtime, budget: &budget, code: .presentationAppeared, appearanceID: Self.appearanceID)
        )
        XCTAssertTrue(
            emitFirstKey(runtime: runtime, budget: &budget, code: .rimeOwnerPublished, appearanceID: Self.appearanceID)
        )
        XCTAssertTrue(
            emitFirstKey(runtime: runtime, budget: &budget, code: .presentationFrame, appearanceID: Self.appearanceID)
        )

        XCTAssertEqual(
            rootReads.withLock { $0 }, 0,
            "the key path must not resolve or touch the App Group container"
        )
        XCTAssertEqual(
            gateReads.withLock { $0 }, 0,
            "the key path must not read the master logging switch (UserDefaults)"
        )
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: rootURL.path),
            [],
            "the key path must not write or encode journal records"
        )
    }

    func testFirstKeyEventRequestsExactlyOneAsynchronousFlush() async throws {
        let rootURL = makeFirstKeyTemporaryDirectory()
        defer { removeFirstKeyJournalRoot(rootURL) }
        try await prepareFirstKeyRoot(at: rootURL)

        let writerEntered = OSAllocatedUnfairLock<Bool>(initialState: false)
        let releaseWriter = DispatchSemaphore(value: 0)
        let runtime = DiagnosticsJournalRuntime(
            origin: .keyboardExtension,
            processInstanceID: Self.processInstanceID,
            isMainAppWriter: false,
            rootURL: {
                writerEntered.withLock { $0 = true }
                _ = releaseWriter.wait(timeout: .now() + 1)
                return rootURL
            },
            isCategoryEnabled: { _ in true },
            writerVersion: .v7,
            flushDelay: 5
        )
        defer { releaseWriter.signal() }

        var budget = DiagnosticEvent.FirstKeyEmissionBudget()
        XCTAssertTrue(
            emitFirstKey(
                runtime: runtime, budget: &budget, code: .presentationAppeared, appearanceID: Self.appearanceID)
        )
        XCTAssertEqual(runtime.firstKeyFlushRequestCountForTesting(), 0)
        XCTAssertTrue(
            emitFirstKey(runtime: runtime, budget: &budget, code: .rimeOwnerPublished, appearanceID: Self.appearanceID)
        )
        XCTAssertEqual(runtime.firstKeyFlushRequestCountForTesting(), 0)

        // Park the writer inside `rootURL`; a synchronous flush would block here.
        runtime.requestFlush()
        let parked = try await waitUntilFirstKey(seconds: 2) { writerEntered.withLock { $0 } }
        XCTAssertTrue(parked, "the utility writer must run off the caller's thread")

        let started = CACurrentMediaTime()
        XCTAssertTrue(
            emitFirstKey(runtime: runtime, budget: &budget, code: .inputAction, appearanceID: Self.appearanceID)
        )
        let elapsed = CACurrentMediaTime() - started
        XCTAssertEqual(
            runtime.firstKeyFlushRequestCountForTesting(), 1,
            "the first-key event must request exactly one flush"
        )
        XCTAssertLessThan(elapsed, 0.25, "the first-key flush must not block the key path")

        releaseWriter.signal()
        _ = try await waitForFirstKeyFlush(runtime: runtime, at: rootURL)
    }

    func testFirstKeyBudgetRefusesEachKindOncePerAppearance() throws {
        var budget = DiagnosticEvent.FirstKeyEmissionBudget()
        for slot in DiagnosticEvent.FirstKeyEmissionBudget.Slot.allCases {
            XCTAssertTrue(budget.take(slot))
            XCTAssertTrue(budget.hasTaken(slot))
            XCTAssertFalse(budget.take(slot))
        }
        budget.reset()
        for slot in DiagnosticEvent.FirstKeyEmissionBudget.Slot.allCases {
            XCTAssertFalse(budget.hasTaken(slot))
            XCTAssertTrue(budget.take(slot))
        }
        XCTAssertEqual(
            DiagnosticEvent.FirstKeyEmissionBudget.slot(for: .inputAction),
            .inputAction
        )
        XCTAssertEqual(
            DiagnosticEvent.FirstKeyEmissionBudget.slot(for: .rimeOwnerPublished),
            .engineReady
        )
        XCTAssertEqual(
            DiagnosticEvent.FirstKeyEmissionBudget.slot(for: .presentationAppeared),
            .appeared
        )
        XCTAssertEqual(
            DiagnosticEvent.FirstKeyEmissionBudget.slot(for: .presentationFrame),
            .commitFrame
        )
        XCTAssertNil(DiagnosticEvent.FirstKeyEmissionBudget.slot(for: .uiApplied))
    }

    // MARK: - Fixtures

    private static let processInstanceID = UUID(uuidString: "00000000-0000-0000-0000-00000000A106")!
    private static let appearanceID = UUID(uuidString: "00000000-0000-0000-0000-00000000B106")!

    private static let everyFirstKeyField: [DiagnosticEvent.Field] = [
        .duration(.firstKeyTotal, 412),
        .duration(.sinceProcessStart, 5_100),
        .duration(.sinceAppearance, 240),
        .duration(.processToFirstAppearance, 4_800),
        .duration(.rimeProcessKey, 31),
        .duration(.rimeOutputCollect, 2),
        .duration(.uiApply, 9),
        .duration(.commit, 4),
        .duration(.commitToNextFrame, 16),
        .duration(.engineSetup, 3),
        .duration(.engineInitialize, 120),
        .duration(.engineSession, 2),
        .duration(.engineSchema, 40),
        .duration(.dictionaryLoad, 0),
        .count(.appearanceOrdinal, 2),
        .deviceClass(.a14A15),
        .flag(.prewarmed, true),
        .flag(.prewarmDetermined, true),
        .reason(.prewarmUnknown),
    ]

    private func makeCarrierEvent() throws -> DiagnosticEvent {
        try XCTUnwrap(
            DiagnosticEvent.makeV7FirstKeyEvent(
                code: .presentationAppeared,
                fields: [.deviceClass(.a16Plus), .count(.appearanceOrdinal, 3)],
                utcTimestamp: Date(timeIntervalSince1970: 1_765_000_000),
                monotonicNanoseconds: 4,
                origin: .keyboardExtension,
                processInstanceID: Self.processInstanceID,
                localSequence: 2,
                appearanceID: Self.appearanceID
            )
        )
    }

    private func makeEvent(
        code: DiagnosticEvent.Code,
        fields: [DiagnosticEvent.Field]
    ) -> DiagnosticEvent? {
        DiagnosticEvent.makeV7FirstKeyEvent(
            code: code,
            fields: fields,
            utcTimestamp: Date(timeIntervalSince1970: 1_765_000_000),
            monotonicNanoseconds: 5,
            origin: .keyboardExtension,
            processInstanceID: Self.processInstanceID,
            localSequence: 1,
            appearanceID: Self.appearanceID
        )
    }

    /// Returns whether every Tier A kind was accepted in this appearance.
    @discardableResult
    private func emitAllTierAEvents(
        runtime: DiagnosticsJournalRuntime,
        budget: inout DiagnosticEvent.FirstKeyEmissionBudget,
        appearanceID: UUID
    ) -> Bool {
        var accepted = true
        for code in DiagnosticEvent.firstKeyEventCodes.sorted(by: { $0.rawValue < $1.rawValue }) {
            accepted =
                emitFirstKey(runtime: runtime, budget: &budget, code: code, appearanceID: appearanceID)
                && accepted
        }
        return accepted
    }

    @discardableResult
    private func emitFirstKey(
        runtime: DiagnosticsJournalRuntime,
        budget: inout DiagnosticEvent.FirstKeyEmissionBudget,
        code: DiagnosticEvent.Code,
        appearanceID: UUID
    ) -> Bool {
        guard let slot = DiagnosticEvent.FirstKeyEmissionBudget.slot(for: code), budget.take(slot) else {
            return false
        }
        return runtime.recordFirstKey(
            code: code,
            fields: [.count(.appearanceOrdinal, 1), .deviceClass(.a14A15)],
            appearanceID: appearanceID
        )
    }

    private func relabel(_ data: Data, schemaVersion: Int) throws -> Data {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["schemaVersion"] = schemaVersion
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    private func makeFirstKeyTemporaryDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "rel106-first-key-\(UUID().uuidString)"
        )
        try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func removeFirstKeyJournalRoot(_ root: URL) {
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        do {
            try FileManager.default.removeItem(at: root)
        } catch {
            XCTFail("failed to clean the first-key journal root: \(error)")
        }
    }

    private func prepareFirstKeyRoot(at rootURL: URL) async throws {
        let rootWriter = DiagnosticsJournalWriter(
            rootURL: rootURL,
            origin: .mainApp,
            isMainAppWriter: true
        )
        try await rootWriter.prepareRootIfOwnedByMainApp()
    }

    private func waitForFirstKeyFlush(
        runtime: DiagnosticsJournalRuntime,
        at rootURL: URL
    ) async throws -> DiagnosticsJournalSnapshot {
        await runtime.flushAndWaitForTesting()
        return try await DiagnosticsJournalReader(rootURL: rootURL).latest()
    }

    private func waitUntilFirstKey(
        seconds: Double,
        _ condition: @Sendable () -> Bool
    ) async throws -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            try await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }
}
