import KeyboardCore
import XCTest

import struct os.OSAllocatedUnfairLock

@testable import RimeBridge

final class RimePostDeploySmokeGateTests: XCTestCase {
    func testUnchangedLuaAssetsSkipLuaSmokeButKeepActiveSchemaSmoke() async throws {
        let fixture = try makeIceFixture(luaBody: "return 1\n")
        defer { try? FileManager.default.removeItem(at: fixture.rootURL) }

        let fingerprint = try XCTUnwrap(
            RimePostDeploySmokeFingerprint.luaAssetsFingerprint(sharedDataURL: fixture.sharedURL)
        )
        RimePostDeploySmokeFingerprint.writeLuaReceipt(
            sharedDataURL: fixture.sharedURL,
            fingerprint: fingerprint,
            passed: true
        )

        let schemaSmokeCount = OSAllocatedUnfairLock(initialState: 0)
        let luaSmokeCount = OSAllocatedUnfairLock(initialState: 0)
        let service = RimeDeploymentService(
            deployOperation: { _, _ in
                RimeDeploymentService.MaintenanceResult(succeeded: true, librimeVersion: "test")
            },
            schemaSmokeOperation: { _, _, _ in
                schemaSmokeCount.withLock { $0 += 1 }
                return Self.passingSchemaSmoke
            },
            luaSmokeOperation: { _, _, _ in
                luaSmokeCount.withLock { $0 += 1 }
                return Self.passingLuaSmoke
            }
        )

        let result = try await service.deploy(
            RimeDeploymentRequest(
                mode: .fullCheck,
                sharedDataURL: fixture.sharedURL,
                userDataURL: fixture.userURL,
                runtimeSmokeSchemaID: "rime_ice"
            )
        )

        XCTAssertTrue(result.succeeded)
        XCTAssertEqual(result.runtimeSmokePassed, true)
        XCTAssertEqual(result.luaRuntimeSmokePassed, true)
        XCTAssertEqual(schemaSmokeCount.withLock { $0 }, 1, "active-schema runtime smoke must never be skipped")
        XCTAssertEqual(luaSmokeCount.withLock { $0 }, 0, "unchanged lua assets must skip the lua probe")
    }

    func testChangedLuaAssetsForceLuaSmoke() async throws {
        let fixture = try makeIceFixture(luaBody: "return 1\n")
        defer { try? FileManager.default.removeItem(at: fixture.rootURL) }

        RimePostDeploySmokeFingerprint.writeLuaReceipt(
            sharedDataURL: fixture.sharedURL,
            fingerprint: "stale-fingerprint",
            passed: true
        )

        let luaSmokeCount = OSAllocatedUnfairLock(initialState: 0)
        let service = RimeDeploymentService(
            deployOperation: { _, _ in
                RimeDeploymentService.MaintenanceResult(succeeded: true, librimeVersion: "test")
            },
            schemaSmokeOperation: { _, _, _ in Self.passingSchemaSmoke },
            luaSmokeOperation: { _, _, _ in
                luaSmokeCount.withLock { $0 += 1 }
                return Self.passingLuaSmoke
            }
        )

        let result = try await service.deploy(
            RimeDeploymentRequest(
                mode: .fullCheck,
                sharedDataURL: fixture.sharedURL,
                userDataURL: fixture.userURL,
                runtimeSmokeSchemaID: "rime_ice"
            )
        )

        XCTAssertTrue(result.succeeded)
        XCTAssertEqual(result.luaRuntimeSmokePassed, true)
        XCTAssertEqual(luaSmokeCount.withLock { $0 }, 1)
        let stored = try XCTUnwrap(
            RimePostDeploySmokeFingerprint.loadLuaReceipt(sharedDataURL: fixture.sharedURL)
        )
        XCTAssertEqual(
            stored.fingerprint,
            RimePostDeploySmokeFingerprint.luaAssetsFingerprint(sharedDataURL: fixture.sharedURL)
        )
    }

    func testNonIceSchemaNeverRunsLuaSmoke() async throws {
        let fixture = try makeIceFixture(luaBody: "return 1\n", schemaID: "wanxiang")
        defer { try? FileManager.default.removeItem(at: fixture.rootURL) }

        let luaSmokeCount = OSAllocatedUnfairLock(initialState: 0)
        let service = RimeDeploymentService(
            deployOperation: { _, _ in
                RimeDeploymentService.MaintenanceResult(succeeded: true, librimeVersion: "test")
            },
            schemaSmokeOperation: { _, _, _ in Self.passingSchemaSmoke },
            luaSmokeOperation: { _, _, _ in
                luaSmokeCount.withLock { $0 += 1 }
                return Self.passingLuaSmoke
            }
        )

        let result = try await service.deploy(
            RimeDeploymentRequest(
                mode: .fullCheck,
                sharedDataURL: fixture.sharedURL,
                userDataURL: fixture.userURL,
                runtimeSmokeSchemaID: "wanxiang"
            )
        )

        XCTAssertTrue(result.succeeded)
        XCTAssertNil(result.luaRuntimeSmokePassed)
        XCTAssertEqual(luaSmokeCount.withLock { $0 }, 0)
    }

    private func makeIceFixture(
        luaBody: String,
        schemaID: String = "rime_ice"
    ) throws -> (rootURL: URL, sharedURL: URL, userURL: URL) {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("rime-smoke-gate-\(UUID().uuidString)")
        let sharedURL = rootURL.appendingPathComponent("shared")
        let userURL = rootURL.appendingPathComponent("user")
        try FileManager.default.createDirectory(at: sharedURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: userURL, withIntermediateDirectories: true)
        try "schema:\n  schema_id: \(schemaID)\n".write(
            to: sharedURL.appendingPathComponent("\(schemaID).schema.yaml"),
            atomically: true,
            encoding: .utf8
        )
        try "patch:\n  schema_list:\n    - schema: \(schemaID)\n".write(
            to: userURL.appendingPathComponent("default.custom.yaml"),
            atomically: true,
            encoding: .utf8
        )
        try FileManager.default.createDirectory(
            at: sharedURL.appendingPathComponent("opencc", isDirectory: true),
            withIntermediateDirectories: true
        )
        for name in ["opencc/t2s.json", "opencc/TSCharacters.ocd2", "opencc/TSPhrases.ocd2"] {
            try Data("fixture-opencc-data".utf8).write(to: sharedURL.appendingPathComponent(name))
        }
        try FileManager.default.createDirectory(
            at: sharedURL.appendingPathComponent("lua", isDirectory: true),
            withIntermediateDirectories: true
        )
        try luaBody.write(
            to: sharedURL.appendingPathComponent("rime.lua"),
            atomically: true,
            encoding: .utf8
        )
        try "return true\n".write(
            to: sharedURL.appendingPathComponent("lua/date_translator.lua"),
            atomically: true,
            encoding: .utf8
        )
        return (rootURL, sharedURL, userURL)
    }

    private static let passingSchemaSmoke = RimeSchemaRuntimeSmokeProbe.Result(
        selectedRequestedSchema: true,
        compositionPresent: true,
        rawInputMatched: true,
        candidateCount: 3,
        hasHanCandidate: true,
        unexpectedCommit: false
    )

    private static let passingLuaSmoke = RimeLuaRuntimeSmokeProbe.Result(
        selectedRequestedSchema: true,
        luaModuleRegistered: true,
        caseResults: []
    )
}
