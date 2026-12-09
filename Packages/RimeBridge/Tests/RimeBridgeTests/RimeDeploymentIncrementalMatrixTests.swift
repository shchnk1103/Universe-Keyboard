import CryptoKit
import Foundation
import XCTest

@testable import RimeBridge
@testable import RimeBridgeObjC

/// RIME-PERF-107-P5-U1-SPIKE-001: `full_check = NO` vs `YES` experiment
/// matrix across the five intent classes the architecture review named
/// (`schema_list`, `page_size`, `simplification`, `fuzzy`, `user_dict`).
///
/// This is an evidence-producing spike, not a product gate: it asserts both
/// deployments succeed and produce readable candidates, then prints one
/// `MATRIX` row per case (wall-clock ms, compiled-artifact digest, candidate
/// list) so the report can state exactly where, if anywhere, `full_check = NO`
/// diverges. The production default stays `fullCheck: true`.
/// Named to sort last in the suite: the matrix cycles librime's process-wide
/// runtime (`setup`/`initialize`/`finalize`) once per deploy, and XCTest runs
/// classes in name order, so later classes must not inherit a finalized state.
final class ZZRimeDeploymentIncrementalMatrixTests: XCTestCase {

    private var repository: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    /// The ObjC bridge keeps the two-argument entry point at full check: both
    /// entry points must take the same path, so their results are identical.
    func testLegacyEntryPointMatchesExplicitFullCheck() throws {
        let legacyScene = try makeScene()
        let explicitScene = try makeScene()
        defer {
            try? FileManager.default.removeItem(at: legacyScene.root)
            try? FileManager.default.removeItem(at: explicitScene.root)
        }
        let deployer = RimeDeployer()
        let legacy = deployer.deploy(
            withSharedDataDir: legacyScene.shared.path,
            userDataDir: legacyScene.user.path)
        let explicit = deployer.deploy(
            withSharedDataDir: explicitScene.shared.path,
            userDataDir: explicitScene.user.path,
            fullCheck: true)
        XCTAssertEqual(
            legacy, explicit,
            "the legacy two-argument entry point must delegate fullCheck:YES")

        let incremental = deployer.deploy(
            withSharedDataDir: explicitScene.shared.path,
            userDataDir: explicitScene.user.path,
            fullCheck: false)
        print("BRIDGE legacy=\(legacy) explicit_full=\(explicit) explicit_no_full=\(incremental)")
    }

    /// The matrix. Both modes deploy the same intended configuration; the
    /// printed rows are the packet's evidence.
    func testIncrementalVersusFullCheckMatrix() throws {
        let cases: [(name: String, apply: (URL) throws -> Void)] = [
            ("schema_list", applySchemaList),
            ("page_size", applyPageSize),
            ("simplification", applySimplification),
            ("fuzzy", applyFuzzy),
            ("user_dict", applyUserDictionary),
        ]

        // One unpatched baseline deploy proves the per-case patches actually
        // change the compiled closure instead of being ignored.
        let baseline = try makeScene()
        defer { try? FileManager.default.removeItem(at: baseline.root) }
        _ = try deploy(baseline, fullCheck: true)
        let baselineArtifacts = try compiledArtifactDigest(baseline)
        let baselineCandidates = try candidates(baseline)

        for intent in cases {
            let full = try makeScene(intent: intent.apply)
            let incremental = try makeScene(intent: intent.apply)
            defer {
                try? FileManager.default.removeItem(at: full.root)
                try? FileManager.default.removeItem(at: incremental.root)
            }

            let fullMs = try deploy(full, fullCheck: true)
            let incrementalMs = try deploy(incremental, fullCheck: false)

            let fullArtifacts = try compiledArtifactDigest(full)
            let incrementalArtifacts = try compiledArtifactDigest(incremental)
            let fullCandidates = try candidates(full)
            let incrementalCandidates = try candidates(incremental)

            print(
                "MATRIX case=\(intent.name) full_ms=\(fullMs) incremental_ms=\(incrementalMs) "
                    + "artifacts_equal=\(fullArtifacts == incrementalArtifacts) "
                    + "candidates_equal=\(fullCandidates == incrementalCandidates) "
                    + "patch_changed_artifacts=\(fullArtifacts != baselineArtifacts) "
                    + "patch_changed_candidates=\(fullCandidates != baselineCandidates) "
                    + "full_candidates=\(fullCandidates.joined(separator: "|")) "
                    + "incremental_candidates=\(incrementalCandidates.joined(separator: "|"))"
            )

            XCTAssertFalse(fullCandidates.isEmpty, "\(intent.name): full check produced no candidates")
            XCTAssertFalse(
                incrementalCandidates.isEmpty,
                "\(intent.name): full_check=NO produced no candidates")
        }
    }

    // MARK: - Intents

    private func applySchemaList(_ user: URL) throws {
        try write(
            """
            patch:
              schema_list:
                - schema: stroke
                - schema: luna_pinyin
            """,
            to: user.appendingPathComponent("default.custom.yaml"))
    }

    private func applyPageSize(_ user: URL) throws {
        try write(
            """
            patch:
              "menu/page_size": 7
            """,
            to: user.appendingPathComponent("default.custom.yaml"))
    }

    private func applySimplification(_ user: URL) throws {
        try write(
            """
            patch:
              switches:
                - name: simplification
                  reset: 1
            """,
            to: user.appendingPathComponent("luna_pinyin.custom.yaml"))
    }

    private func applyFuzzy(_ user: URL) throws {
        try write(
            """
            patch:
              speller/algebra:
                - derive/zh/z/
                - derive/ch/c/
                - derive/sh/s/
            """,
            to: user.appendingPathComponent("luna_pinyin.custom.yaml"))
    }

    private func applyUserDictionary(_ user: URL) throws {
        try write(
            """
            patch:
              translator/enable_user_dict: false
            """,
            to: user.appendingPathComponent("luna_pinyin.custom.yaml"))
    }

    // MARK: - Harness

    private struct Scene {
        let root: URL
        let shared: URL
        let user: URL
    }

    private func makeScene(intent: (URL) throws -> Void = { _ in }) throws -> Scene {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "rime-p5-u1-matrix-\(UUID().uuidString)", isDirectory: true)
        let shared = root.appendingPathComponent("shared", isDirectory: true)
        let user = root.appendingPathComponent("user", isDirectory: true)
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: user, withIntermediateDirectories: true)
        let builtin = repository.appendingPathComponent("Universe Keyboard/RimeBuiltin")
        for name in RimeBuiltinResourceInstaller.requiredRelativePaths {
            let source = builtin.appendingPathComponent(name)
            let destination = shared.appendingPathComponent(name)
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: source, to: destination)
        }
        try intent(user)
        return Scene(root: root, shared: shared, user: user)
    }

    /// Raw librime maintenance path (the same one the production deployer
    /// drives): setup/initialize through RimeSessionManager, then
    /// `start_maintenance(fullCheck)` + join, timed.
    private func deploy(_ scene: Scene, fullCheck: Bool) throws -> Int {
        let manager = RimeSessionManager()
        guard
            manager.setup(
                withSharedDataDir: scene.shared.path, userDataDir: scene.user.path),
            manager.initializeEngine()
        else {
            XCTFail("engine setup failed (fullCheck=\(fullCheck))")
            return 0
        }
        defer { manager.finalize() }
        let api = try XCTUnwrap(rime_get_api())
        let start = try XCTUnwrap(api.pointee.start_maintenance)
        let join = try XCTUnwrap(api.pointee.join_maintenance_thread)
        let began = Date()
        XCTAssertNotEqual(
            start(fullCheck ? 1 : 0), 0,
            "start_maintenance refused (fullCheck=\(fullCheck))")
        join()
        return Int(Date().timeIntervalSince(began) * 1_000)
    }

    /// One digest over every compiled artifact in `shared/build` and
    /// `user/build`, sorted by path.
    private func compiledArtifactDigest(_ scene: Scene) throws -> String {
        var parts: [String] = []
        for root in [scene.shared, scene.user] {
            let build = root.appendingPathComponent("build", isDirectory: true)
            guard FileManager.default.fileExists(atPath: build.path) else { continue }
            let entries = try FileManager.default.contentsOfDirectory(
                at: build, includingPropertiesForKeys: [.isRegularFileKey])
            for url in entries
            where (try? url.resourceValues(forKeys: [.isRegularFileKey]))?
                .isRegularFile == true
            {
                let data = try Data(contentsOf: url)
                let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                parts.append("\(root.lastPathComponent)/build/\(url.lastPathComponent):\(digest)")
            }
        }
        parts.sort()
        return parts.joined(separator: ";")
    }

    /// Candidate text for a fixed probe set under `luna_pinyin`.
    private func candidates(_ scene: Scene) throws -> [String] {
        let manager = RimeSessionManager()
        guard manager.setup(withSharedDataDir: scene.shared.path, userDataDir: scene.user.path),
            manager.initializeEngine()
        else { return [] }
        defer { manager.finalize() }
        guard manager.createSession(), manager.selectSchema("luna_pinyin") else { return [] }

        var texts: [String] = []
        for input in ["zhongguo", "zongguo", "nihao"] {
            _ = manager.replaceInput(input)
            let page = manager.candidates(from: 0, limit: 8)
            guard let items = page[RimeKeyCandidates] as? [[String: Any]] else { continue }
            texts.append(
                items.compactMap { $0["text"] as? String }.joined(separator: ","))
        }
        return texts
    }

    private func write(_ content: String, to url: URL) throws {
        try content.write(to: url, atomically: true, encoding: .utf8)
    }
}
