import KeyboardCore
import XCTest

import struct os.OSAllocatedUnfairLock

@testable import RimeBridge

/// RIME-PERF-107-SWITCH-SKIP-001: the active-schema runtime smoke is gated on
/// its compiled-artifact fingerprint instead of running on every deploy.
final class RimeSchemaSmokeFingerprintTests: XCTestCase {
    func testUnchangedArtifactsSkipSchemaSmokeAndChangesRerunIt() async throws {
        let fixture = try makeGatePassingTree()
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let smokeCount = OSAllocatedUnfairLock(initialState: 0)
        let service = RimeDeploymentService(
            deployOperation: { _, _ in
                RimeDeploymentService.MaintenanceResult(succeeded: true, librimeVersion: "test")
            },
            schemaSmokeOperation: { _, _, _ in
                smokeCount.withLock { $0 += 1 }
                return Self.passingSchemaSmoke
            },
            luaSmokeOperation: { _, _, _ in
                RimeLuaRuntimeSmokeProbe.Result(
                    selectedRequestedSchema: true, luaModuleRegistered: true, caseResults: [])
            }
        )

        func deploy() async throws -> RimeDeploymentResult {
            try await service.deploy(
                RimeDeploymentRequest(
                    mode: .fullCheck,
                    sharedDataURL: fixture.shared,
                    userDataURL: fixture.user,
                    runtimeSmokeSchemaID: "luna_pinyin"
                ))
        }

        let first = try await deploy()
        XCTAssertEqual(smokeCount.withLock { $0 }, 1, "the first deploy must run the smoke")
        XCTAssertEqual(first.runtimeSmokePassed, true)

        let second = try await deploy()
        XCTAssertEqual(smokeCount.withLock { $0 }, 1, "matching fingerprint must skip the smoke")
        XCTAssertEqual(second.runtimeSmokePassed, true, "a skipped smoke carries the prior pass")

        try Data("recompiled".utf8).write(
            to: fixture.build.appendingPathComponent("luna_pinyin.table.bin"))
        _ = try await deploy()
        XCTAssertEqual(smokeCount.withLock { $0 }, 2, "changed artifacts must rerun the smoke")

        try? FileManager.default.removeItem(
            at: fixture.shared.appendingPathComponent(
                RimePostDeploySmokeFingerprint.schemaReceiptFileName))
        _ = try await deploy()
        XCTAssertEqual(smokeCount.withLock { $0 }, 3, "a missing receipt must rerun the smoke")
    }

    func testFailedSmokeNeverAuthorizesASkip() async throws {
        let fixture = try makeGatePassingTree()
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let smokeCount = OSAllocatedUnfairLock(initialState: 0)
        let service = RimeDeploymentService(
            deployOperation: { _, _ in
                RimeDeploymentService.MaintenanceResult(succeeded: true, librimeVersion: "test")
            },
            schemaSmokeOperation: { _, _, _ in
                smokeCount.withLock { $0 += 1 }
                return RimeSchemaRuntimeSmokeProbe.Result(
                    selectedRequestedSchema: true,
                    compositionPresent: false,
                    rawInputMatched: false,
                    candidateCount: 0,
                    hasHanCandidate: false,
                    unexpectedCommit: false
                )
            },
            luaSmokeOperation: { _, _, _ in
                RimeLuaRuntimeSmokeProbe.Result(
                    selectedRequestedSchema: true, luaModuleRegistered: true, caseResults: [])
            }
        )

        func deploy() async throws {
            _ = try await service.deploy(
                RimeDeploymentRequest(
                    mode: .fullCheck,
                    sharedDataURL: fixture.shared,
                    userDataURL: fixture.user,
                    runtimeSmokeSchemaID: "luna_pinyin"
                ))
        }

        try await deploy()
        try await deploy()
        XCTAssertEqual(smokeCount.withLock { $0 }, 2, "a failed smoke must never be skipped")
    }

    private struct Fixture {
        let root: URL
        let shared: URL
        let user: URL
        let build: URL
    }

    /// Minimal tree that satisfies the deploy input gate: the schema source, a
    /// custom YAML listing it, the t2s conversion data and compiled output.
    private func makeGatePassingTree() throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "schema-smoke-\(UUID().uuidString)", isDirectory: true)
        let shared = root.appendingPathComponent("shared", isDirectory: true)
        let user = root.appendingPathComponent("user", isDirectory: true)
        let build = shared.appendingPathComponent("build", isDirectory: true)
        let opencc = shared.appendingPathComponent("opencc", isDirectory: true)
        for dir in [build, user, opencc] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data("schema: luna_pinyin\n".utf8).write(
            to: shared.appendingPathComponent("luna_pinyin.schema.yaml"))
        try Data("patch:\n  schema_list:\n    - schema: luna_pinyin\n".utf8).write(
            to: user.appendingPathComponent("default.custom.yaml"))
        for name in ["t2s.json", "TSCharacters.ocd2", "TSPhrases.ocd2"] {
            try Data("opencc".utf8).write(to: opencc.appendingPathComponent(name))
        }
        try Data("compiled".utf8).write(to: build.appendingPathComponent("luna_pinyin.table.bin"))
        return Fixture(root: root, shared: shared, user: user, build: build)
    }

    private static let passingSchemaSmoke = RimeSchemaRuntimeSmokeProbe.Result(
        selectedRequestedSchema: true,
        compositionPresent: true,
        rawInputMatched: true,
        candidateCount: 3,
        hasHanCandidate: true,
        unexpectedCommit: false
    )
}
