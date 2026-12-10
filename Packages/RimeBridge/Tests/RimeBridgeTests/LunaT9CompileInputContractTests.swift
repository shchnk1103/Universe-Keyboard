import CryptoKit
import Foundation
import KeyboardCore
import RimeBridgeObjC
import XCTest

@testable import RimeBridge

/// Planner contract for luna_pinyin_t9. The L4 compiled-learning-key gap was closed by the
/// explicit third patch-chain entry and is pinned by the compile-input AB test below.
@MainActor
final class LunaT9CompileInputContractTests: XCTestCase {
    private let schemaID = "luna_pinyin_t9"

    func testCompileInputMatrix() throws {
        try runMatrix(checkCompiledLearning: false)
    }

    func testCompiledLearningKeyFollowsTheRequest() throws {
        // Only the compiled learning key. Simplification and algebra stay in the main matrix.
        let builtin = try builtinDirectory()
        let original = try Data(contentsOf: builtin.appendingPathComponent("luna_pinyin.schema.yaml"))
        let derived = try LunaT9SchemaCompatibility.rewrite(original)
        let frozen = String(decoding: derived, as: UTF8.self)
        for enabled in [true, false] {
            let root = try LunaT9EvidenceRoot.directory("compile-runtime").appendingPathComponent(
                "learning-\(enabled)-\(UUID().uuidString)", isDirectory: true)
            try observe(
                root: root, builtin: builtin, source: frozen, sourceName: "proven",
                compileInputProven: true, enabled: enabled, baseAlgebra: [],
                checkCompiledLearning: true, assertNonLearningContract: false
            )
        }
    }

    func testProductionTargetIncludesLunaPinyinT9() throws {
        let root = try LunaT9EvidenceRoot.directory("compile-runtime").appendingPathComponent(
            "planner-target-\(UUID().uuidString)", isDirectory: true)
        try LunaT9EvidenceRoot.createExclusiveDirectory(root)
        defer { try? FileManager.default.removeItem(at: root) }
        let targets = RimeConfigManager.schemaSwitchTargets(
            rimeRoot: root, iceInstalled: false, wanxiangInstalled: false, pendingSchemaID: nil)
        let match = targets.filter { $0.schemaID == schemaID }
        XCTAssertEqual(match.count, 1)
        XCTAssertEqual(match.first?.userDictionarySchemaID, "luna_pinyin")
        XCTAssertEqual(match.first?.wanxiangFamily, false)
        let plan = RimeConfigManager.planSchemaCustomYamlFiles(
            targets: targets,
            simplificationEnabled: false,
            userDictionarySettings: RimeUserDictionarySettings(lunaPinyinEnabled: true, rimeIceEnabled: false)
        )
        XCTAssertTrue(plan.contains { $0.filename == "luna_pinyin_t9.custom.yaml" })
    }

    func testPreviousOutputFailsClosedEvenWhenCompileInputIsProven() throws {
        let source = try frozenSource()
        XCTAssertEqual(source.components(separatedBy: "  spelling_hints: 8\n").count, 2)
        let legacyA1 = try reverseConstructLegacyA1Output(from: source)
        XCTAssertEqual(digest(Data(legacyA1.utf8)), "d8f3327f5dc949ed562deaaa838644e03fa7708957c14b95df025b487d4426c3")
        let old = legacyA1.replacingOccurrences(of: "  spelling_hints: 8\n", with: "")
        XCTAssertEqual(digest(Data(old.utf8)), "b358a26144df2f650f515597f2eb435d02b16293cb9d676bba508dbb8d0f0ca2")
        for (text, allowed) in [(old, false), (legacyA1, false), (source, true)] {
            let target = RimeConfigManager.SchemaSwitchTarget(
                schemaID: schemaID, userDictionarySchemaID: "luna_pinyin", sourceText: text, wanxiangFamily: false)
            let plan = RimeConfigManager.planSchemaCustomYamlFiles(
                targets: [target], simplificationEnabled: true,
                userDictionarySettings: RimeUserDictionarySettings(lunaPinyinEnabled: true, rimeIceEnabled: false),
                fuzzyPinyinSettings: RimeFuzzyPinyinSettings(enabled: true),
                grammarYamlPresent: false, compileInputProven: true)
            let overlay = try XCTUnwrap(plan.first?.content)
            XCTAssertEqual(overlay.contains("switches/"), allowed)
            XCTAssertEqual(overlay.contains("speller/algebra"), allowed)
        }
    }

    func testGrammarYamlBlocksLunaT9ResetAndAlgebra() throws {
        let source = try frozenSource()
        let target = RimeConfigManager.SchemaSwitchTarget(
            schemaID: schemaID, userDictionarySchemaID: "luna_pinyin", sourceText: source, wanxiangFamily: false)
        let plan = RimeConfigManager.planSchemaCustomYamlFiles(
            targets: [target],
            simplificationEnabled: true,
            userDictionarySettings: RimeUserDictionarySettings(lunaPinyinEnabled: true, rimeIceEnabled: false),
            fuzzyPinyinSettings: RimeFuzzyPinyinSettings(enabled: true),
            grammarYamlPresent: true,
            compileInputProven: true
        )
        let content = try XCTUnwrap(plan.first?.content)
        XCTAssertFalse(content.contains("switches/"))
        XCTAssertFalse(content.contains("speller/algebra"))
        XCTAssertTrue(content.contains("\"translator/enable_user_dict\": true"))
    }

    private func runMatrix(checkCompiledLearning: Bool) throws {
        var repository = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { repository.deleteLastPathComponent() }
        let builtin = repository.appendingPathComponent("Universe Keyboard/RimeBuiltin", isDirectory: true)
        let original = try Data(contentsOf: builtin.appendingPathComponent("luna_pinyin.schema.yaml"))
        let derived = try LunaT9SchemaCompatibility.rewrite(original)
        XCTAssertEqual(digest(derived), LunaT9SchemaCompatibility.outputSHA256)
        let frozen = try frozenSource()
        let expectedBaseAlgebra = frozen.components(separatedBy: "  algebra:\n")[1]
            .components(separatedBy: "\ntranslator:")[0]
            .split(separator: "\n")
            .map { line in
                String(line.components(separatedBy: "#")[0])
                    .trimmingCharacters(in: .whitespaces).dropFirst(2)
            }.map(String.init)
        XCTAssertEqual(expectedBaseAlgebra.count, 20)
        let inputs = [
            ("proven", frozen),
            // Exactly one UTF-8 byte changes, without making the schema unparseable.
            ("one-byte-change", frozen.replacingOccurrences(of: "version: '0.31'", with: "version: '0.32'")),
            ("extra-patch", frozen + "\npatch:\n  menu/page_size: 7\n"),
            ("unproven", frozen + "\n# unproven source\n"),
        ]
        for (name, source) in inputs {
            XCTAssertEqual(digest(Data(source.utf8)) == LunaT9SchemaCompatibility.outputSHA256, name == "proven")
            for proven in [true, false] {
                for enabled in [true, false] {
                    let scene =
                        "\(name)-\(proven ? "callback" : "sync-false")-\(enabled ? "on" : "off")-\(UUID().uuidString)"
                    let root = try LunaT9EvidenceRoot.directory("compile-runtime").appendingPathComponent(
                        scene, isDirectory: true)
                    do {
                        try observe(
                            root: root, builtin: builtin, source: source, sourceName: name,
                            compileInputProven: proven, enabled: enabled, baseAlgebra: expectedBaseAlgebra,
                            checkCompiledLearning: checkCompiledLearning
                        )
                    } catch {
                        // Keep later matrix entries observable even if one cannot compile/open.
                        try "\(error)\n".write(
                            to: root.appendingPathComponent("error.txt"), atomically: false, encoding: .utf8)
                        XCTFail("\(scene): \(error)")
                    }
                }
            }
        }
    }

    private func observe(
        root: URL, builtin: URL, source: String, sourceName: String,
        compileInputProven: Bool, enabled: Bool, baseAlgebra: [String],
        checkCompiledLearning: Bool,
        assertNonLearningContract: Bool = true
    ) throws {
        let fm = FileManager.default
        let shared = root.appendingPathComponent("shared", isDirectory: true)
        let user = root.appendingPathComponent("user", isDirectory: true)
        try LunaT9EvidenceRoot.createExclusiveDirectory(root)
        try fm.copyItem(at: builtin, to: shared)
        try fm.createDirectory(at: user, withIntermediateDirectories: true)
        try source.write(
            to: shared.appendingPathComponent("\(schemaID).schema.yaml"), atomically: false, encoding: .utf8)
        let defaultURL = shared.appendingPathComponent("default.yaml")
        let defaults = try String(contentsOf: defaultURL, encoding: .utf8)
        let listStart = try XCTUnwrap(defaults.range(of: "schema_list:\n"))
        let listEnd = try XCTUnwrap(defaults.range(of: "\nswitcher:"))
        let privateDefaults = defaults.replacingCharacters(
            in: listStart.lowerBound..<listEnd.lowerBound,
            with: "schema_list:\n  - schema: \(schemaID)\n"
        )
        try privateDefaults.write(to: defaultURL, atomically: false, encoding: .utf8)
        let fuzzy = RimeFuzzyPinyinSettings(enabled: enabled)
        let target = RimeConfigManager.SchemaSwitchTarget(
            schemaID: schemaID, userDictionarySchemaID: "luna_pinyin", sourceText: source, wanxiangFamily: false
        )
        let plan = RimeConfigManager.planSchemaCustomYamlFiles(
            targets: [target], simplificationEnabled: enabled,
            userDictionarySettings: RimeUserDictionarySettings(lunaPinyinEnabled: enabled, rimeIceEnabled: !enabled),
            fuzzyPinyinSettings: fuzzy, compileInputProven: compileInputProven
        )
        XCTAssertEqual(plan.count, 1)
        let overlay = try XCTUnwrap(plan.first)
        try overlay.content.write(to: user.appendingPathComponent(overlay.filename), atomically: false, encoding: .utf8)
        try overlay.content.write(to: root.appendingPathComponent("overlay.txt"), atomically: false, encoding: .utf8)
        print("COMPILE_INPUT_SCENE \(root.path) sourceSHA256=\(digest(Data(source.utf8))) flag=\(compileInputProven)")
        print("OVERLAY_BEGIN\n\(overlay.content)OVERLAY_END")

        let manager = RimeSessionManager()
        XCTAssertTrue(manager.setup(withSharedDataDir: shared.path, userDataDir: user.path))
        XCTAssertTrue(manager.initializeEngine())
        defer { manager.finalize() }
        let api = try XCTUnwrap(rime_get_api())
        let start = try XCTUnwrap(api.pointee.start_maintenance)
        let join = try XCTUnwrap(api.pointee.join_maintenance_thread)
        // Avoid RimeDeployer: it writes a real App Group preference.
        XCTAssertNotEqual(start(1), 0)
        join()
        let compiledURL = user.appendingPathComponent("build/\(schemaID).schema.yaml")
        let compiled = try String(contentsOf: compiledURL, encoding: .utf8)
        XCTAssertFalse(compiled.isEmpty)
        XCTAssertTrue(manager.createSession())
        XCTAssertTrue(manager.selectSchema(schemaID))
        XCTAssertEqual(manager.currentSchemaID(), schemaID)
        let session = UInt(manager.currentSessionIdentifier())
        let getOption = try XCTUnwrap(api.pointee.get_option)
        let actualSimplified = getOption(session, "zh_hans") != 0
        let actualTraditional = getOption(session, "zh_hant") != 0
        var config = RimeConfig()
        let open = try XCTUnwrap(api.pointee.schema_open)
        let close = try XCTUnwrap(api.pointee.config_close)
        XCTAssertNotEqual(open(schemaID, &config), 0)
        defer { _ = close(&config) }
        let getBool = try XCTUnwrap(api.pointee.config_get_bool)
        let getString = try XCTUnwrap(api.pointee.config_get_cstring)
        var learning: Int32 = -1
        _ = getBool(&config, "translator/enable_user_dict", &learning)
        var algebra: [String] = []
        for index in 0..<64 {
            guard let value = getString(&config, "speller/algebra/@\(index)") else { break }
            algebra.append(String(cString: value))
        }
        // Observe actual output before touching session options: the reset must take effect itself.
        _ = manager.replaceInput("6442662")
        let automatic = manager.candidates(from: 0, limit: 100)
        manager.clearComposition()
        let setOption = try XCTUnwrap(api.pointee.set_option)
        setOption(session, "zh_hant", 1)
        setOption(session, "zh_hans", 0)
        _ = manager.replaceInput("6442662")
        let traditional = manager.candidates(from: 0, limit: 100)
        manager.clearComposition()
        setOption(session, "zh_hans", 1)
        _ = manager.replaceInput("6442662")
        let simplified = manager.candidates(from: 0, limit: 100)
        let automaticTexts = texts(automatic)
        let traditionalTexts = texts(traditional)
        let simplifiedTexts = texts(simplified)
        let observation: [String: Any] = [
            "scene": root.path, "input": sourceName, "sourceSHA256": digest(Data(source.utf8)),
            "sourceProofMatches": digest(Data(source.utf8)) == LunaT9SchemaCompatibility.outputSHA256,
            "compileInputProven": compileInputProven, "simplificationRequested": enabled,
            "learningRequested": enabled, "fuzzyRequested": enabled, "overlay": overlay.content,
            "compiledPath": compiledURL.path, "algebra": algebra, "learning": learning,
            "sessionID": session, "schemaID": manager.currentSchemaID(), "librimeVersion": manager.librimeVersion(),
            "initialZhHans": actualSimplified, "initialZhHant": actualTraditional,
            "automaticCandidates": automaticTexts, "traditionalCandidates": traditionalTexts,
            "simplifiedCandidates": simplifiedTexts,
        ]
        let json = try JSONSerialization.data(withJSONObject: observation, options: [.prettyPrinted, .sortedKeys])
        try json.write(to: root.appendingPathComponent("observation.json"))
        print("OBSERVATION \(String(decoding: json, as: UTF8.self))")
        if checkCompiledLearning {
            XCTAssertNotEqual(getBool(&config, "translator/enable_user_dict", &learning), 0)
            XCTAssertEqual(learning != 0, enabled, "compiled learning setting")
        }
        guard assertNonLearningContract else { return }
        XCTAssertTrue(
            overlay.content.contains("\"translator/enable_user_dict\": \(enabled ? "true" : "false")"),
            "planner still writes the learning key")
        XCTAssertTrue(traditionalTexts.contains("你好嗎"), "real traditional candidate")
        XCTAssertTrue(simplifiedTexts.contains("你好吗"), "real OpenCC simplified candidate")
        // The compile-input gate is closed unless the frozen hash and the proven flag both hold.
        let positive = sourceName == "proven" && compileInputProven
        if !positive {
            XCTAssertFalse(overlay.content.contains("switches/"), "unproven inputs must fail closed")
            XCTAssertFalse(overlay.content.contains("speller/algebra"), "unproven inputs must not replace algebra")
            XCTAssertEqual(algebra, baseAlgebra, "unproven compile input keeps the source algebra")
        }
        if positive {
            XCTAssertTrue(overlay.content.contains("switches/"), "resolver reset must be in the overlay")
            if enabled {
                XCTAssertTrue(overlay.content.contains("speller/algebra"))
            } else {
                XCTAssertFalse(overlay.content.contains("speller/algebra"))
            }
            XCTAssertEqual(actualSimplified, enabled, "session reset must follow requested simplification")
            XCTAssertTrue(automaticTexts.contains(enabled ? "你好吗" : "你好嗎"), "unmodified session output")
            XCTAssertTrue(manager.destroySession())
            XCTAssertTrue(manager.createSession())
            XCTAssertTrue(manager.selectSchema(schemaID))
            XCTAssertEqual(manager.currentSchemaID(), schemaID)
            let recreatedSession = UInt(manager.currentSessionIdentifier())
            XCTAssertEqual(getOption(recreatedSession, "zh_hans") != 0, enabled, "recreated session reset")
            _ = manager.replaceInput("6442662")
            XCTAssertTrue(
                texts(manager.candidates(from: 0, limit: 100)).contains(enabled ? "你好吗" : "你好嗎"),
                "recreated session output follows the deployed preference"
            )
            var expected = Array(baseAlgebra.dropLast(8))
            expected.append(contentsOf: fuzzy.algebraRules)
            expected.append(contentsOf: Array(baseAlgebra.suffix(8)))
            XCTAssertEqual(
                algebra, expected, "letter rules, fuzzy letters, then eight terminal digit derives")
        }
    }

    /// 4c: real-engine bidirectional check that the learning switch drives `userdb` writes.
    /// enabled=true: selecting a non-first candidate must persist it in the user dictionary and
    /// move it up after the session is rebuilt; enabled=false: nothing may change.
    func testUserdbBidirectionalFollowsLearningSwitch() throws {
        let builtin = try builtinDirectory()
        let sequence = "6442662"
        for enabled in [true, false] {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("luna-t9-4c-\(UUID().uuidString)", isDirectory: true)
            try LunaT9EvidenceRoot.createExclusiveDirectory(root)
            defer { try? FileManager.default.removeItem(at: root) }
            let shared = root.appendingPathComponent("shared", isDirectory: true)
            let user = root.appendingPathComponent("user", isDirectory: true)
            try FileManager.default.copyItem(at: builtin, to: shared)
            try FileManager.default.createDirectory(at: user, withIntermediateDirectories: true)
            let source = try frozenSource()
            try source.write(
                to: shared.appendingPathComponent("\(schemaID).schema.yaml"), atomically: false, encoding: .utf8)
            let defaultURL = shared.appendingPathComponent("default.yaml")
            let defaults = try String(contentsOf: defaultURL, encoding: .utf8)
            let listStart = try XCTUnwrap(defaults.range(of: "schema_list:\n"))
            let listEnd = try XCTUnwrap(defaults.range(of: "\nswitcher:"))
            try defaults.replacingCharacters(
                in: listStart.lowerBound..<listEnd.lowerBound,
                with: "schema_list:\n  - schema: \(schemaID)\n"
            ).write(to: defaultURL, atomically: false, encoding: .utf8)
            let target = RimeConfigManager.SchemaSwitchTarget(
                schemaID: schemaID, userDictionarySchemaID: "luna_pinyin", sourceText: source, wanxiangFamily: false)
            let plan = RimeConfigManager.planSchemaCustomYamlFiles(
                targets: [target], simplificationEnabled: enabled,
                userDictionarySettings: RimeUserDictionarySettings(
                    lunaPinyinEnabled: enabled, rimeIceEnabled: !enabled),
                fuzzyPinyinSettings: RimeFuzzyPinyinSettings(enabled: enabled), compileInputProven: true)
            let overlay = try XCTUnwrap(plan.first, "overlay for enabled=\(enabled)")
            try overlay.content.write(
                to: user.appendingPathComponent(overlay.filename), atomically: false, encoding: .utf8)

            let beforeState = userdbState(user)
            func openSessionAndRank() throws -> (texts: [String], chosen: String) {
                let manager = RimeSessionManager()
                XCTAssertTrue(manager.setup(withSharedDataDir: shared.path, userDataDir: user.path))
                XCTAssertTrue(manager.initializeEngine())
                defer { manager.finalize() }
                let api = try XCTUnwrap(rime_get_api())
                let start = try XCTUnwrap(api.pointee.start_maintenance)
                let join = try XCTUnwrap(api.pointee.join_maintenance_thread)
                XCTAssertNotEqual(start(1), 0)
                join()
                XCTAssertTrue(manager.createSession())
                XCTAssertTrue(manager.selectSchema(schemaID))
                _ = manager.replaceInput(sequence)
                let candidates = texts(manager.candidates(from: 0, limit: 20))
                XCTAssertGreaterThanOrEqual(candidates.count, 2, "candidates for \(sequence)")
                let chosen = candidates[1]
                // Selecting the non-first candidate may commit outright (single segment) or keep
                // composition open; both must end in the chosen text being committed.
                let selected = manager.selectCandidate(atGlobalIndex: 1)
                let committed = manager.commitComposition()
                let commitText =
                    (selected[RimeKeyCommit] as? String ?? "")
                    + (committed[RimeKeyCommit] as? String ?? "")
                XCTAssertFalse(commitText.isEmpty, "selection must produce a commit")
                XCTAssertTrue(commitText.hasPrefix(chosen), "committed \(commitText) must contain \(chosen)")
                return (candidates, chosen)
            }

            let first = try openSessionAndRank()
            let afterState = userdbState(user)
            let second = try openSessionAndRank()

            if enabled {
                XCTAssertTrue(
                    beforeState != afterState || afterState.isEmpty == false,
                    "learning enabled: userdb must appear or change \(beforeState) -> \(afterState)")
                XCTAssertTrue(beforeState != afterState, "learning enabled: userdb digest must change")
                let oldIndex = first.texts.firstIndex(of: first.chosen)
                let newIndex = second.texts.firstIndex(of: first.chosen)
                let old = try XCTUnwrap(oldIndex, "chosen candidate vanished: \(first.chosen)")
                let new = try XCTUnwrap(newIndex, "learned candidate missing after rebuild: \(first.chosen)")
                XCTAssertLessThan(new, old, "learned candidate must move up: \(first.chosen)")
            } else {
                XCTAssertEqual(beforeState, afterState, "learning disabled: userdb must stay identical")
                XCTAssertEqual(first.texts, second.texts, "learning disabled: ordering must not change")
            }
        }
    }

    private func userdbState(_ user: URL) -> [String: String] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: user, includingPropertiesForKeys: nil) else { return [:] }
        var state: [String: String] = [:]
        for entry in entries where entry.lastPathComponent.contains("userdb") {
            if (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                if let files = try? fm.contentsOfDirectory(at: entry, includingPropertiesForKeys: nil) {
                    for file in files {
                        if let data = try? Data(contentsOf: file) {
                            state["\(entry.lastPathComponent)/\(file.lastPathComponent)"] = digest(data)
                        }
                    }
                }
            } else if let data = try? Data(contentsOf: entry) {
                state[entry.lastPathComponent] = digest(data)
            }
        }
        return state
    }

    func testPatchConsumptionABAttributesL4OnlyWhenBMatches() throws {
        let builtin = try builtinDirectory()
        let original = try Data(contentsOf: builtin.appendingPathComponent("luna_pinyin.schema.yaml"))
        let derived = try LunaT9SchemaCompatibility.rewrite(original)
        let bSource = String(decoding: derived, as: UTF8.self)
        let third = "\n  - luna_pinyin_t9.custom:/patch?"
        XCTAssertEqual(bSource.components(separatedBy: third).count, 2)
        let aSource = bSource.replacingOccurrences(of: third, with: "")
        XCTAssertNotEqual(aSource, bSource)
        let target = RimeConfigManager.SchemaSwitchTarget(
            schemaID: schemaID, userDictionarySchemaID: "luna_pinyin", sourceText: bSource, wanxiangFamily: false)
        let plan = RimeConfigManager.planSchemaCustomYamlFiles(
            targets: [target], simplificationEnabled: true,
            userDictionarySettings: RimeUserDictionarySettings(lunaPinyinEnabled: true, rimeIceEnabled: false),
            fuzzyPinyinSettings: RimeFuzzyPinyinSettings(enabled: true), compileInputProven: true)
        let overlay = try XCTUnwrap(plan.first?.content)
        let a = try compileCopy(builtin: builtin, schema: aSource, overlay: overlay, name: "ab-a")
        let b = try compileCopy(builtin: builtin, schema: bSource, overlay: overlay, name: "ab-b")
        let record = """
            overlaySHA256=\(digest(Data(overlay.utf8)))
            A evidence=\(a.evidence) algebra=\(a.algebra) learning=\(String(describing: a.learning)) hans=\(a.hans) auto=\(a.automatic)
            B evidence=\(b.evidence) algebra=\(b.algebra) learning=\(String(describing: b.learning)) hans=\(b.hans) auto=\(b.automatic)
            """
        try Data(record.utf8).write(
            to: LunaT9EvidenceRoot.directory("compile-runtime").appendingPathComponent("ab-record.txt"),
            options: .withoutOverwriting)
        XCTAssertEqual(a.overlaySHA, b.overlaySHA)
        let baseAlgebra = try frozenSource().components(separatedBy: "  algebra:\n")[1]
            .components(separatedBy: "\ntranslator:")[0]
            .split(separator: "\n")
            .map { String($0.components(separatedBy: "#")[0]).trimmingCharacters(in: .whitespaces).dropFirst(2) }
            .map(String.init)
        let expected =
            Array(baseAlgebra.dropLast(8)) + RimeFuzzyPinyinSettings(enabled: true).algebraRules
            + Array(baseAlgebra.suffix(8))
        XCTAssertEqual(a.algebra, baseAlgebra)
        XCTAssertEqual(b.algebra, expected)
        // A is the two-item schema. Consumption failure is the L4 signature.
        XCTAssertFalse(a.algebra.contains { $0.contains("derive/^zh/z/") })
        XCTAssertEqual(a.hans, false)
        XCTAssertEqual(a.learning, nil)
        XCTAssertTrue(b.algebra.contains { $0 == "derive/^zh/z/" })
        XCTAssertEqual(b.hans, true)
        XCTAssertEqual(b.learning, true)
        XCTAssertTrue(b.automatic.contains("你好吗"))
    }

    private struct CompiledProbe {
        var algebra: [String]
        var learning: Bool?
        var hans: Bool
        var automatic: [String]
        var overlaySHA: String
        var evidence: String
    }

    private func compileCopy(builtin: URL, schema: String, overlay: String, name: String) throws -> CompiledProbe {
        let root = try LunaT9EvidenceRoot.directory("compile-runtime").appendingPathComponent(
            "\(name)-\(UUID().uuidString)", isDirectory: true)
        let shared = root.appendingPathComponent("shared", isDirectory: true)
        let user = root.appendingPathComponent("user", isDirectory: true)
        try LunaT9EvidenceRoot.createExclusiveDirectory(root)
        try FileManager.default.copyItem(at: builtin, to: shared)
        try FileManager.default.createDirectory(at: user, withIntermediateDirectories: true)
        try schema.write(
            to: shared.appendingPathComponent("\(schemaID).schema.yaml"), atomically: false, encoding: .utf8)
        let defaultURL = shared.appendingPathComponent("default.yaml")
        var defaults = try String(contentsOf: defaultURL, encoding: .utf8)
        let listStart = try XCTUnwrap(defaults.range(of: "schema_list:\n"))
        let listEnd = try XCTUnwrap(defaults.range(of: "\nswitcher:"))
        defaults.replaceSubrange(
            listStart.lowerBound..<listEnd.lowerBound, with: "schema_list:\n  - schema: \(schemaID)\n")
        try defaults.write(to: defaultURL, atomically: false, encoding: .utf8)
        try overlay.write(
            to: user.appendingPathComponent("luna_pinyin_t9.custom.yaml"), atomically: false, encoding: .utf8)
        let manager = RimeSessionManager()
        XCTAssertTrue(manager.setup(withSharedDataDir: shared.path, userDataDir: user.path))
        XCTAssertTrue(manager.initializeEngine())
        defer { manager.finalize() }
        let api = try XCTUnwrap(rime_get_api())
        let start = try XCTUnwrap(api.pointee.start_maintenance)
        let join = try XCTUnwrap(api.pointee.join_maintenance_thread)
        XCTAssertNotEqual(start(1), 0)
        join()
        XCTAssertTrue(manager.createSession())
        XCTAssertTrue(manager.selectSchema(schemaID))
        let session = UInt(manager.currentSessionIdentifier())
        let getOption = try XCTUnwrap(api.pointee.get_option)
        var config = RimeConfig()
        let open = try XCTUnwrap(api.pointee.schema_open)
        let close = try XCTUnwrap(api.pointee.config_close)
        XCTAssertNotEqual(open(schemaID, &config), 0)
        defer { _ = close(&config) }
        let getBool = try XCTUnwrap(api.pointee.config_get_bool)
        let getString = try XCTUnwrap(api.pointee.config_get_cstring)
        var learning: Int32 = -1
        let learningPresent = getBool(&config, "translator/enable_user_dict", &learning) != 0
        var algebra: [String] = []
        for index in 0..<64 {
            guard let value = getString(&config, "speller/algebra/@\(index)") else { break }
            algebra.append(String(cString: value))
        }
        XCTAssertNotEqual(session, 0)
        let findSession = try XCTUnwrap(api.pointee.find_session)
        XCTAssertNotEqual(findSession(session), 0)
        let fromIndex = try XCTUnwrap(api.pointee.candidate_list_from_index)
        let endIterator = try XCTUnwrap(api.pointee.candidate_list_end)
        let inputOutput = manager.replaceInput("6442662")
        XCTAssertFalse(texts(inputOutput).isEmpty, "input must establish candidates")
        var automatic: [String] = []
        var pages: [String] = []
        var index: Int32 = 0
        var exhausted = false
        for _ in 0..<128 {
            var iterator = RimeCandidateListIterator()
            guard fromIndex(session, &iterator, index) != 0 else {
                throw NSError(domain: "LunaCandidateIterator", code: 1)
            }
            endIterator(&iterator)
            let window = manager.candidates(from: index, limit: 32)
            let page = texts(window)
            let next = try XCTUnwrap((window["nextIndex"] as? NSNumber)?.int32Value)
            let more = try XCTUnwrap((window["hasMoreCandidates"] as? NSNumber)?.boolValue)
            pages.append("start=\(index) count=\(page.count) next=\(next) hasMore=\(more)")
            automatic.append(contentsOf: page)
            if !more { exhausted = true; break }
            guard !page.isEmpty, next > index else { throw NSError(domain: "LunaCandidateIterator", code: 2) }
            index = next
        }
        guard exhausted else { throw NSError(domain: "LunaCandidateIterator", code: 3) }
        let sourceURL = shared.appendingPathComponent("\(schemaID).schema.yaml")
        let overlayURL = user.appendingPathComponent("luna_pinyin_t9.custom.yaml")
        let compiledURL = user.appendingPathComponent("build/\(schemaID).schema.yaml")
        let evidence =
            "root=\(root.path) session=\(session) input=6442662 source=\(sourceURL.path) sourceSHA=\(digest(try Data(contentsOf: sourceURL))) overlay=\(overlayURL.path) overlaySHA=\(digest(try Data(contentsOf: overlayURL))) compiled=\(compiledURL.path) compiledSHA=\(digest(try Data(contentsOf: compiledURL))) pages=\(pages) exhausted=\(exhausted)"
        return CompiledProbe(
            algebra: algebra,
            learning: learningPresent ? (learning != 0) : nil,
            hans: getOption(session, "zh_hans") != 0,
            automatic: automatic,
            overlaySHA: digest(Data(overlay.utf8)), evidence: evidence)
    }

    private func builtinDirectory() throws -> URL {
        var repository = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { repository.deleteLastPathComponent() }
        return repository.appendingPathComponent("Universe Keyboard/RimeBuiltin", isDirectory: true)
    }

    private func reverseConstructLegacyA1Output(from source: String) throws -> String {
        let alphaNew = "  alphabet: \"zyxwvutsrqponmlkjihgfedcba23456789\"\n"
        let alphaOld = "  alphabet: \"23456789\"\n"
        let derives =
            [
                "      - derive/[abc]/2/",
                "      - derive/[def]/3/",
                "      - derive/[hgi]/4/",
                "      - derive/[jkl]/5/",
                "      - derive/[omn]/6/",
                "      - derive/[pqrs]/7/",
                "      - derive/[tuv]/8/",
                "      - derive/[wxyz]/9/",
            ].joined(separator: "\n") + "\n"
        let xlit = "      - xlit/abcdefghijklmnopqrstuvwxyz/22233344455566677778889999/\n"
        XCTAssertEqual(source.components(separatedBy: alphaNew).count, 2)
        XCTAssertEqual(source.components(separatedBy: derives).count, 2)
        return source.replacingOccurrences(of: alphaNew, with: alphaOld)
            .replacingOccurrences(of: derives, with: xlit)
    }

    func testControlledAlgebraRejectsMalformedTerminals() throws {
        let source = try frozenSource()
        let fuzzy = RimeFuzzyPinyinSettings(enabled: true)
        let target = RimeConfigManager.SchemaSwitchTarget(
            schemaID: schemaID, userDictionarySchemaID: "luna_pinyin", sourceText: source, wanxiangFamily: false)
        let good = RimeConfigManager.planSchemaCustomYamlFiles(
            targets: [target], simplificationEnabled: true,
            userDictionarySettings: RimeUserDictionarySettings(lunaPinyinEnabled: true, rimeIceEnabled: false),
            fuzzyPinyinSettings: fuzzy, grammarYamlPresent: false, compileInputProven: true)
        let goodOverlay = try XCTUnwrap(good.first?.content)
        XCTAssertTrue(goodOverlay.contains("speller/algebra"))
        let algebraBody = goodOverlay.components(separatedBy: "\"speller/algebra\":\n")[1]
        let fuzzySample = fuzzy.algebraRules[0]
        let firstTerminal = "derive/[abc]/2/"
        let fuzzyPos = try XCTUnwrap(algebraBody.range(of: fuzzySample))
        let termPos = try XCTUnwrap(algebraBody.range(of: firstTerminal))
        XCTAssertLessThan(fuzzyPos.lowerBound, termPos.lowerBound)

        func plan(for text: String) throws -> String {
            let switched = RimeConfigManager.SchemaSwitchTarget(
                schemaID: schemaID, userDictionarySchemaID: "luna_pinyin", sourceText: text, wanxiangFamily: false)
            let planned = RimeConfigManager.planSchemaCustomYamlFiles(
                targets: [switched], simplificationEnabled: true,
                userDictionarySettings: RimeUserDictionarySettings(lunaPinyinEnabled: true, rimeIceEnabled: false),
                fuzzyPinyinSettings: fuzzy, grammarYamlPresent: false, compileInputProven: true)
            return try XCTUnwrap(planned.first?.content)
        }

        let fewer = source.replacingOccurrences(of: "      - derive/[wxyz]/9/\n", with: "")
        XCTAssertFalse(try plan(for: fewer).contains("speller/algebra"))

        let shuffled = source.replacingOccurrences(
            of: "      - derive/[tuv]/8/\n      - derive/[wxyz]/9/\n",
            with: "      - derive/[wxyz]/9/\n      - derive/[tuv]/8/\n")
        XCTAssertFalse(try plan(for: shuffled).contains("speller/algebra"))

        let legacy = try reverseConstructLegacyA1Output(from: source)
        XCTAssertFalse(try plan(for: legacy).contains("speller/algebra"))

        let duplicated = source.replacingOccurrences(
            of: "      - derive/[abc]/2/\n",
            with: "      - " + fuzzySample + "\n")
        XCTAssertFalse(try plan(for: duplicated).contains("speller/algebra"))
    }

    private func frozenSource() throws -> String {

        var repository = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { repository.deleteLastPathComponent() }
        let original = try Data(
            contentsOf: repository.appendingPathComponent("Universe Keyboard/RimeBuiltin/luna_pinyin.schema.yaml"))
        let derived = try LunaT9SchemaCompatibility.rewrite(original)
        XCTAssertEqual(digest(derived), LunaT9SchemaCompatibility.outputSHA256)
        return String(decoding: derived, as: UTF8.self)
    }

    private func texts(_ output: [AnyHashable: Any]) -> [String] {
        let candidates = output[RimeKeyCandidates] as? [[String: Any]] ?? []
        return candidates.compactMap { $0[RimeKeyCandidateText] as? String }
    }

    private func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
