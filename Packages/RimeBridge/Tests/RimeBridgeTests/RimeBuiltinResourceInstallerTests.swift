import CryptoKit
import Foundation
import KeyboardCore
import XCTest

@testable import RimeBridge

final class RimeBuiltinResourceInstallerTests: XCTestCase {
    func testValidClosureInstallsEveryRequiredFileAndKeepsThirdPartyFiles() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let rimeRoot = fixture.root.appendingPathComponent("runtime", isDirectory: true)
        let shared = rimeRoot.appendingPathComponent("shared", isDirectory: true)
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        let thirdParty = shared.appendingPathComponent("rime_ice.schema.yaml")
        try Data("third-party".utf8).write(to: thirdParty)

        let result = try RimeBuiltinResourceInstaller().install(
            sourceRoot: fixture.source,
            rimeRoot: rimeRoot
        )

        XCTAssertEqual(result.fileCount, RimeBuiltinResourceInstaller.requiredRelativePaths.count)
        XCTAssertEqual(try Data(contentsOf: thirdParty), Data("third-party".utf8))
        for path in RimeBuiltinResourceInstaller.requiredRelativePaths {
            XCTAssertTrue(FileManager.default.fileExists(atPath: shared.appendingPathComponent(path).path))
        }
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: rimeRoot.appendingPathComponent("builtin-resource-receipt.json").path
            )
        )
    }

    func testRedeployFailsClosedWhenSharedDefaultYamlNoLongerMatchesReceipt() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let rimeRoot = fixture.root.appendingPathComponent("runtime", isDirectory: true)
        _ = try RimeBuiltinResourceInstaller().install(sourceRoot: fixture.source, rimeRoot: rimeRoot)

        let defaultURL = rimeRoot.appendingPathComponent("shared/default.yaml")
        let official = try Data(contentsOf: defaultURL)
        let overwritten = Data(repeating: 0x61, count: official.count + 13_249)
        try overwritten.write(to: defaultURL)

        XCTAssertThrowsError(
            try RimeBuiltinResourceInstaller().install(sourceRoot: fixture.source, rimeRoot: rimeRoot)
        ) { error in
            XCTAssertEqual(
                error as? RimeBuiltinResourceInstaller.InstallationError,
                .byteCountMismatch
            )
        }
        // Validation runs before the installer's mutation list exists, so the
        // foreign default.yaml is not rolled back.
        XCTAssertEqual(try Data(contentsOf: defaultURL), overwritten)
    }

    func testUnreadableReceiptObjectFailsBeforeUnknownRuntimeMutation() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let rimeRoot = fixture.root.appendingPathComponent("runtime", isDirectory: true)
        _ = try RimeBuiltinResourceInstaller().install(sourceRoot: fixture.source, rimeRoot: rimeRoot)

        let defaultURL = rimeRoot.appendingPathComponent("shared/default.yaml")
        let unknownBytes = Data("unknown-user-or-third-party-bytes".utf8)
        try unknownBytes.write(to: defaultURL)
        let receiptURL = rimeRoot.appendingPathComponent(
            RimeBuiltinResourceInstaller.resourceReceiptFileName
        )
        try FileManager.default.removeItem(at: receiptURL)
        try FileManager.default.createDirectory(at: receiptURL, withIntermediateDirectories: false)

        XCTAssertThrowsError(
            try RimeBuiltinResourceInstaller().install(sourceRoot: fixture.source, rimeRoot: rimeRoot)
        ) { error in
            XCTAssertEqual(
                error as? RimeBuiltinResourceInstaller.InstallationError,
                .fileOperationFailed
            )
        }

        XCTAssertEqual(try Data(contentsOf: defaultURL), unknownBytes)
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: receiptURL.path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
    }

    func testKnownIceDefaultYamlPollutionIsRestoredFromOfficialSource() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let rimeRoot = fixture.root.appendingPathComponent("runtime", isDirectory: true)
        _ = try RimeBuiltinResourceInstaller().install(sourceRoot: fixture.source, rimeRoot: rimeRoot)

        let defaultURL = rimeRoot.appendingPathComponent("shared/default.yaml")
        let official = try Data(contentsOf: defaultURL)
        let polluted = Data(repeating: 0x61, count: 14_842)
        try polluted.write(to: defaultURL)
        let pollutedSHA = sha256ForTest(of: polluted)

        _ = try RimeBuiltinResourceInstaller(
            knownPreludePollutionSHA256: [pollutedSHA]
        ).install(sourceRoot: fixture.source, rimeRoot: rimeRoot)

        XCTAssertEqual(try Data(contentsOf: defaultURL), official)
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: rimeRoot.appendingPathComponent(".prelude-pollution-backup").path
            )
        )
    }

    func testUnknownDefaultYamlPollutionStaysFailClosed() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let rimeRoot = fixture.root.appendingPathComponent("runtime", isDirectory: true)
        _ = try RimeBuiltinResourceInstaller().install(sourceRoot: fixture.source, rimeRoot: rimeRoot)

        let defaultURL = rimeRoot.appendingPathComponent("shared/default.yaml")
        let polluted = Data(repeating: 0x62, count: 14_842)
        try polluted.write(to: defaultURL)

        XCTAssertThrowsError(
            try RimeBuiltinResourceInstaller().install(
                sourceRoot: fixture.source,
                rimeRoot: rimeRoot
            )
        ) { error in
            XCTAssertEqual(
                error as? RimeBuiltinResourceInstaller.InstallationError,
                .byteCountMismatch
            )
        }
        XCTAssertEqual(try Data(contentsOf: defaultURL), polluted)
    }

    func testKnownPollutionRecoveryRollsBackWhenLaterInstallationFails() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let rimeRoot = fixture.root.appendingPathComponent("runtime", isDirectory: true)
        _ = try RimeBuiltinResourceInstaller().install(sourceRoot: fixture.source, rimeRoot: rimeRoot)

        let defaultURL = rimeRoot.appendingPathComponent("shared/default.yaml")
        let polluted = Data(repeating: 0x63, count: 14_842)
        try polluted.write(to: defaultURL)
        let pollutedSHA = sha256ForTest(of: polluted)
        let failurePath = try XCTUnwrap(
            RimeBuiltinResourceInstaller.requiredRelativePaths.sorted().first { $0 != "default.yaml" }
        )

        XCTAssertThrowsError(
            try RimeBuiltinResourceInstaller(
                testFailureBeforeInstallingPath: failurePath,
                knownPreludePollutionSHA256: [pollutedSHA]
            ).install(sourceRoot: fixture.source, rimeRoot: rimeRoot)
        ) { error in
            XCTAssertEqual(
                error as? RimeBuiltinResourceInstaller.InstallationError,
                .fileOperationFailed
            )
        }

        XCTAssertEqual(try Data(contentsOf: defaultURL), polluted)
        let leftovers = try FileManager.default.contentsOfDirectory(
            atPath: rimeRoot.path
        ).filter { $0.hasPrefix(".builtin-backup-") }
        XCTAssertTrue(leftovers.isEmpty)
    }

    func testRedeployRestoresDefaultYamlWhenNoPriorReceiptExists() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let rimeRoot = fixture.root.appendingPathComponent("runtime", isDirectory: true)
        _ = try RimeBuiltinResourceInstaller().install(sourceRoot: fixture.source, rimeRoot: rimeRoot)

        let receiptURL = rimeRoot.appendingPathComponent(
            RimeBuiltinResourceInstaller.resourceReceiptFileName
        )
        let defaultURL = rimeRoot.appendingPathComponent("shared/default.yaml")
        let official = try Data(contentsOf: defaultURL)
        try FileManager.default.removeItem(at: receiptURL)
        try Data(repeating: 0x61, count: 14_842).write(to: defaultURL)

        _ = try RimeBuiltinResourceInstaller().install(sourceRoot: fixture.source, rimeRoot: rimeRoot)
        XCTAssertEqual(try Data(contentsOf: defaultURL), official)
    }

    func testCorruptedBundledResourceFailsBeforeLastGoodRuntimeChanges() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let corruptedPath = fixture.source.appendingPathComponent("essay.txt")
        try Data("corrupted".utf8).write(to: corruptedPath)

        let rimeRoot = fixture.root.appendingPathComponent("runtime", isDirectory: true)
        let destination = rimeRoot.appendingPathComponent("shared/essay.txt")
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let lastGood = Data("last-good".utf8)
        try lastGood.write(to: destination)

        XCTAssertThrowsError(
            try RimeBuiltinResourceInstaller().install(sourceRoot: fixture.source, rimeRoot: rimeRoot)
        ) { error in
            XCTAssertEqual(
                error as? RimeBuiltinResourceInstaller.InstallationError,
                .byteCountMismatch
            )
        }
        XCTAssertEqual(try Data(contentsOf: destination), lastGood)
    }

    func testSameLengthCorruptionIsRejectedByChecksum() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let url = fixture.source.appendingPathComponent("essay.txt")
        let original = try Data(contentsOf: url)
        try Data(repeating: 0x78, count: original.count).write(to: url)

        XCTAssertThrowsError(
            try RimeBuiltinResourceInstaller().validateResourceTree(at: fixture.source)
        ) { error in
            XCTAssertEqual(
                error as? RimeBuiltinResourceInstaller.InstallationError,
                .checksumMismatch
            )
        }
    }

    func testManifestCannotOmitARequiredRuntimeResource() throws {
        let fixture = try Self.makeFixture(omitting: "stroke.reverse.bin")
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        XCTAssertThrowsError(
            try RimeBuiltinResourceInstaller().validateResourceTree(at: fixture.source)
        ) { error in
            XCTAssertEqual(
                error as? RimeBuiltinResourceInstaller.InstallationError,
                .resourceSetMismatch
            )
        }
    }

    func testUnmanifestedResourceIsRejected() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try Data("unexpected".utf8).write(
            to: fixture.source.appendingPathComponent("unexpected.yaml")
        )

        XCTAssertThrowsError(
            try RimeBuiltinResourceInstaller().validateResourceTree(at: fixture.source)
        ) { error in
            XCTAssertEqual(
                error as? RimeBuiltinResourceInstaller.InstallationError,
                .resourceSetMismatch
            )
        }
    }

    func testHiddenUnmanifestedResourceIsRejected() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try Data("unexpected".utf8).write(
            to: fixture.source.appendingPathComponent(".unexpected.yaml")
        )

        XCTAssertThrowsError(
            try RimeBuiltinResourceInstaller().validateResourceTree(at: fixture.source)
        ) { error in
            XCTAssertEqual(
                error as? RimeBuiltinResourceInstaller.InstallationError,
                .resourceSetMismatch
            )
        }
    }

    func testMissingProvenanceIsRejected() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let manifestURL = fixture.source.appendingPathComponent(
            RimeBuiltinResourceInstaller.manifestFileName
        )
        var manifest = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any]
        )
        manifest["sourcePins"] = [:]
        try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys]).write(
            to: manifestURL
        )

        XCTAssertThrowsError(
            try RimeBuiltinResourceInstaller().validateResourceTree(at: fixture.source)
        ) { error in
            XCTAssertEqual(
                error as? RimeBuiltinResourceInstaller.InstallationError,
                .manifestInvalid
            )
        }
    }

    func testMissingSourceInputReceiptIsRejected() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let manifestURL = fixture.source.appendingPathComponent(
            RimeBuiltinResourceInstaller.manifestFileName
        )
        var manifest = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any]
        )
        manifest["sourceInputs"] = [:]
        try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys]).write(
            to: manifestURL
        )

        XCTAssertThrowsError(
            try RimeBuiltinResourceInstaller().validateResourceTree(at: fixture.source)
        ) { error in
            XCTAssertEqual(
                error as? RimeBuiltinResourceInstaller.InstallationError,
                .manifestInvalid
            )
        }
    }

    func testPackagedSourceHashMustMatchInputReceipt() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let manifestURL = fixture.source.appendingPathComponent(
            RimeBuiltinResourceInstaller.manifestFileName
        )
        var manifest = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any]
        )
        var sourceInputs = try XCTUnwrap(manifest["sourceInputs"] as? [String: Any])
        var essay = try XCTUnwrap(sourceInputs["essay"] as? [String: Any])
        var files = try XCTUnwrap(essay["files"] as? [[String: Any]])
        files[0]["sha256"] = String(repeating: "f", count: 64)
        essay["files"] = files
        sourceInputs["essay"] = essay
        manifest["sourceInputs"] = sourceInputs
        try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys]).write(
            to: manifestURL
        )

        XCTAssertThrowsError(
            try RimeBuiltinResourceInstaller().validateResourceTree(at: fixture.source)
        ) { error in
            XCTAssertEqual(
                error as? RimeBuiltinResourceInstaller.InstallationError,
                .manifestInvalid
            )
        }
    }

    func testIncompleteToolchainReceiptIsRejected() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let manifestURL = fixture.source.appendingPathComponent(
            RimeBuiltinResourceInstaller.manifestFileName
        )
        var manifest = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any]
        )
        manifest["toolchain"] = [:]
        try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys]).write(
            to: manifestURL
        )

        XCTAssertThrowsError(
            try RimeBuiltinResourceInstaller().validateResourceTree(at: fixture.source)
        ) { error in
            XCTAssertEqual(
                error as? RimeBuiltinResourceInstaller.InstallationError,
                .manifestInvalid
            )
        }
    }

    func testEmptyGeneratorCommandArgumentsAreRejected() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let manifestURL = fixture.source.appendingPathComponent(
            RimeBuiltinResourceInstaller.manifestFileName
        )
        var manifest = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any]
        )
        var generators = try XCTUnwrap(manifest["generators"] as? [String: Any])
        var rime = try XCTUnwrap(generators["rimeDeployer"] as? [String: Any])
        rime["commandArguments"] = []
        generators["rimeDeployer"] = rime
        manifest["generators"] = generators
        try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys]).write(
            to: manifestURL
        )

        XCTAssertThrowsError(
            try RimeBuiltinResourceInstaller().validateResourceTree(at: fixture.source)
        ) { error in
            XCTAssertEqual(
                error as? RimeBuiltinResourceInstaller.InstallationError,
                .manifestInvalid
            )
        }
    }

    func testGeneratorCommandTemplateTamperingIsRejected() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let manifestURL = fixture.source.appendingPathComponent(
            RimeBuiltinResourceInstaller.manifestFileName
        )
        var manifest = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any]
        )
        var generators = try XCTUnwrap(manifest["generators"] as? [String: Any])
        var openCC = try XCTUnwrap(generators["opencc"] as? [String: Any])
        var commands = try XCTUnwrap(openCC["commandArguments"] as? [[String]])
        commands[0][2] = "/mutable/source/OpenCC"
        openCC["commandArguments"] = commands
        generators["opencc"] = openCC
        manifest["generators"] = generators
        try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys]).write(
            to: manifestURL
        )

        XCTAssertThrowsError(
            try RimeBuiltinResourceInstaller().validateResourceTree(at: fixture.source)
        ) { error in
            XCTAssertEqual(
                error as? RimeBuiltinResourceInstaller.InstallationError,
                .manifestInvalid
            )
        }
    }

    func testReproducibilityDigestScopeMustNamePayloadBoundary() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let manifestURL = fixture.source.appendingPathComponent(
            RimeBuiltinResourceInstaller.manifestFileName
        )
        var manifest = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any]
        )
        var reproducibility = try XCTUnwrap(manifest["reproducibility"] as? [String: Any])
        reproducibility["digestScope"] = "whole-receipt"
        manifest["reproducibility"] = reproducibility
        try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys]).write(
            to: manifestURL
        )

        XCTAssertThrowsError(
            try RimeBuiltinResourceInstaller().validateResourceTree(at: fixture.source)
        ) { error in
            XCTAssertEqual(
                error as? RimeBuiltinResourceInstaller.InstallationError,
                .manifestInvalid
            )
        }
    }

    func testInstalledResourceTamperInvalidatesReceipt() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let rimeRoot = fixture.root.appendingPathComponent("runtime", isDirectory: true)
        let installer = RimeBuiltinResourceInstaller()
        _ = try installer.install(sourceRoot: fixture.source, rimeRoot: rimeRoot)
        let essayURL = rimeRoot.appendingPathComponent("shared/essay.txt")
        let original = try Data(contentsOf: essayURL)
        try Data(repeating: 0x78, count: original.count).write(to: essayURL)

        XCTAssertThrowsError(try installer.validateInstalledResources(rimeRoot: rimeRoot)) {
            error in
            XCTAssertEqual(
                error as? RimeBuiltinResourceInstaller.InstallationError,
                .checksumMismatch
            )
        }
    }

    func testCorruptPriorReceiptFailsBeforeRuntimeMutation() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let rimeRoot = fixture.root.appendingPathComponent("runtime", isDirectory: true)
        let sharedRoot = rimeRoot.appendingPathComponent("shared", isDirectory: true)
        let essayURL = sharedRoot.appendingPathComponent("essay.txt")
        try FileManager.default.createDirectory(
            at: essayURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let lastGood = Data("last-good".utf8)
        try lastGood.write(to: essayURL)
        try Data("corrupt-receipt".utf8).write(
            to: rimeRoot.appendingPathComponent("builtin-resource-receipt.json")
        )

        XCTAssertThrowsError(
            try RimeBuiltinResourceInstaller().install(
                sourceRoot: fixture.source,
                rimeRoot: rimeRoot
            )
        ) { error in
            XCTAssertEqual(
                error as? RimeBuiltinResourceInstaller.InstallationError,
                .manifestInvalid
            )
        }
        XCTAssertEqual(try Data(contentsOf: essayURL), lastGood)
    }

    func testOverlayReceiptBindsRequiredRuntimeFiles() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let rimeRoot = fixture.root.appendingPathComponent("runtime", isDirectory: true)
        let userRoot = rimeRoot.appendingPathComponent("user", isDirectory: true)
        try FileManager.default.createDirectory(at: userRoot, withIntermediateDirectories: true)
        let installer = RimeBuiltinResourceInstaller()
        _ = try installer.install(sourceRoot: fixture.source, rimeRoot: rimeRoot)
        for path in RimeBuiltinResourceInstaller.requiredOverlayPaths {
            try Data("overlay:\(path)".utf8).write(to: userRoot.appendingPathComponent(path))
        }

        XCTAssertThrowsError(
            try installer.validateInstalledRuntime(rimeRoot: rimeRoot, userDataURL: userRoot)
        )
        try installer.recordOverlayReceipt(rimeRoot: rimeRoot, userDataURL: userRoot)
        XCTAssertNoThrow(
            try installer.validateInstalledRuntime(rimeRoot: rimeRoot, userDataURL: userRoot)
        )
        XCTAssertNoThrow(
            try installer.validateInstalledRuntimeAuthorization(
                rimeRoot: rimeRoot,
                userDataURL: userRoot
            )
        )
        try Data("changed".utf8).write(
            to: userRoot.appendingPathComponent("luna_pinyin.custom.yaml")
        )
        XCTAssertThrowsError(
            try installer.validateInstalledRuntime(rimeRoot: rimeRoot, userDataURL: userRoot)
        )
        XCTAssertThrowsError(
            try installer.validateInstalledRuntimeAuthorization(
                rimeRoot: rimeRoot,
                userDataURL: userRoot
            )
        )
    }

    func testEveryFileSwitchFailureRestoresLastGoodRuntime() throws {
        for failurePath in RimeBuiltinResourceInstaller.requiredRelativePaths.sorted() {
            let fixture = try Self.makeFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let rimeRoot = fixture.root.appendingPathComponent("runtime", isDirectory: true)
            let sharedRoot = rimeRoot.appendingPathComponent("shared", isDirectory: true)
            try FileManager.default.createDirectory(at: sharedRoot, withIntermediateDirectories: true)
            var lastGood: [String: Data] = [:]
            for path in RimeBuiltinResourceInstaller.requiredRelativePaths {
                let data = Data("last-good:\(path)".utf8)
                let url = sharedRoot.appendingPathComponent(path)
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try data.write(to: url)
                lastGood[path] = data
            }

            XCTAssertThrowsError(
                try RimeBuiltinResourceInstaller(
                    testFailureBeforeInstallingPath: failurePath
                ).install(sourceRoot: fixture.source, rimeRoot: rimeRoot),
                "failurePath=\(failurePath)"
            )
            for path in RimeBuiltinResourceInstaller.requiredRelativePaths {
                XCTAssertEqual(
                    try Data(contentsOf: sharedRoot.appendingPathComponent(path)),
                    lastGood[path],
                    "failurePath=\(failurePath), restoredPath=\(path)"
                )
            }
            XCTAssertFalse(
                FileManager.default.fileExists(
                    atPath: rimeRoot.appendingPathComponent("builtin-resource-receipt.json").path
                ),
                "failurePath=\(failurePath)"
            )
        }
    }

    func testFlattenedMainAppBundleIsReconstructedBeforeValidation() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let bundleRoot = fixture.root.appendingPathComponent("Fixture.bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: bundleRoot, withIntermediateDirectories: true)
        try """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        <key>CFBundleIdentifier</key><string>com.example.RimeBuiltinFixture</string>
        <key>CFBundlePackageType</key><string>BNDL</string>
        </dict></plist>
        """.write(
            to: bundleRoot.appendingPathComponent("Info.plist"),
            atomically: true,
            encoding: .utf8
        )
        try FileManager.default.copyItem(
            at: fixture.source.appendingPathComponent(RimeBuiltinResourceInstaller.manifestFileName),
            to: bundleRoot.appendingPathComponent(RimeBuiltinResourceInstaller.manifestFileName)
        )
        for path in RimeBuiltinResourceInstaller.requiredRelativePaths {
            try FileManager.default.copyItem(
                at: fixture.source.appendingPathComponent(path),
                to: bundleRoot.appendingPathComponent((path as NSString).lastPathComponent)
            )
        }
        let bundle = try XCTUnwrap(Bundle(url: bundleRoot))

        let reconstructed = try RimeConfigManager.stageBundledResourceClosure(from: bundle)
        defer { try? FileManager.default.removeItem(at: reconstructed) }

        XCTAssertNoThrow(
            try RimeBuiltinResourceInstaller().validateResourceTree(at: reconstructed)
        )
    }

    func testFlattenedBundleRejectsUnmanifestedRimeResource() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let bundleRoot = fixture.root.appendingPathComponent("Extra.bundle", isDirectory: true)
        try Self.makeFlattenedBundle(from: fixture.source, at: bundleRoot)
        try Data("unexpected".utf8).write(to: bundleRoot.appendingPathComponent("unexpected.yaml"))
        let bundle = try XCTUnwrap(Bundle(url: bundleRoot))

        XCTAssertThrowsError(try RimeConfigManager.stageBundledResourceClosure(from: bundle)) {
            error in
            XCTAssertEqual(
                error as? RimeBuiltinResourceInstaller.InstallationError,
                .resourceSetMismatch
            )
        }
    }

    func testFlattenedBundleRejectsUnmanifestedLowercaseTextResource() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let bundleRoot = fixture.root.appendingPathComponent("TextExtra.bundle", isDirectory: true)
        try Self.makeFlattenedBundle(from: fixture.source, at: bundleRoot)
        try Data("unexpected".utf8).write(to: bundleRoot.appendingPathComponent("unexpected.txt"))
        let bundle = try XCTUnwrap(Bundle(url: bundleRoot))

        XCTAssertThrowsError(try RimeConfigManager.stageBundledResourceClosure(from: bundle)) {
            error in
            XCTAssertEqual(
                error as? RimeBuiltinResourceInstaller.InstallationError,
                .resourceSetMismatch
            )
        }
    }

    func testFlattenedBundleRejectsNestedRimeResource() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let bundleRoot = fixture.root.appendingPathComponent("NestedExtra.bundle", isDirectory: true)
        try Self.makeFlattenedBundle(from: fixture.source, at: bundleRoot)
        let nested = bundleRoot.appendingPathComponent("Unexpected", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("unexpected".utf8).write(to: nested.appendingPathComponent("nested.yaml"))
        let bundle = try XCTUnwrap(Bundle(url: bundleRoot))

        XCTAssertThrowsError(try RimeConfigManager.stageBundledResourceClosure(from: bundle)) {
            error in
            XCTAssertEqual(
                error as? RimeBuiltinResourceInstaller.InstallationError,
                .resourceSetMismatch
            )
        }
    }

    func testPriorClosedSetReceiptSoftMigratesToPredictGeneration() throws {
        let newFixture = try Self.makeFixture(
            generationID: "fixture-predict-v1",
            contentPrefix: "new"
        )
        defer { try? FileManager.default.removeItem(at: newFixture.root) }
        let rimeRoot = newFixture.root.appendingPathComponent("Rime", isDirectory: true)
        let sharedRoot = rimeRoot.appendingPathComponent("shared", isDirectory: true)
        try FileManager.default.createDirectory(at: sharedRoot, withIntermediateDirectories: true)

        let prePredictPaths = RimeBuiltinResourceInstaller.requiredRelativePaths
            .subtracting(["predict.db"])
        XCTAssertEqual(prePredictPaths.count, 26)

        var entries: [[String: Any]] = []
        var entryHashes: [String: String] = [:]
        for path in prePredictPaths.sorted() {
            let data = Data("old:\(path)".utf8)
            let url = sharedRoot.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: url)
            let sha256 = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            entryHashes[path] = sha256
            entries.append([
                "path": path,
                "byteCount": data.count,
                "sha256": sha256,
                "role": Self.expectedRole(for: path),
            ])
        }
        func input(_ path: String, entryPath: String? = nil) -> [String: Any] {
            [
                "path": path,
                "sha256": entryHashes[entryPath ?? path] ?? String(repeating: "c", count: 64),
            ]
        }
        let oldManifest: [String: Any] = [
            "formatVersion": 3,
            "generationID": "luna-official-2026-08-31-v3",
            "sourcePins": [
                "essay": String(repeating: "1", count: 40),
                "lunaPinyin": String(repeating: "2", count: 40),
                "opencc": String(repeating: "3", count: 40),
                "prelude": String(repeating: "4", count: 40),
                "stroke": String(repeating: "5", count: 40),
            ],
            "sourceInputs": [
                "essay": [
                    "repository": "https://github.com/rime/rime-essay.git",
                    "revision": String(repeating: "1", count: 40),
                    "files": [input("essay.txt")],
                ],
                "lunaPinyin": [
                    "repository": "https://github.com/rime/rime-luna-pinyin.git",
                    "revision": String(repeating: "2", count: 40),
                    "files": [
                        input("luna_pinyin.dict.yaml"),
                        input("luna_pinyin.schema.yaml"),
                        input("pinyin.yaml"),
                    ],
                ],
                "opencc": [
                    "repository": "https://github.com/BYVoid/OpenCC.git",
                    "revision": String(repeating: "3", count: 40),
                    "files": [
                        input("data/config/s2t.json", entryPath: "opencc/s2t.json"),
                        input("data/config/t2hk.json", entryPath: "opencc/t2hk.json"),
                        input("data/config/t2s.json", entryPath: "opencc/t2s.json"),
                        input("data/config/t2tw.json", entryPath: "opencc/t2tw.json"),
                        input("data/dictionary/HKVariants.txt"),
                        input("data/dictionary/STCharacters.txt"),
                        input("data/dictionary/STPhrases.txt"),
                        input("data/dictionary/TSCharacters.txt"),
                        input("data/dictionary/TSPhrases.txt"),
                        input("data/dictionary/TWVariants.txt"),
                    ],
                ],
                "prelude": [
                    "repository": "https://github.com/rime/rime-prelude.git",
                    "revision": String(repeating: "4", count: 40),
                    "files": [
                        input("default.yaml"), input("key_bindings.yaml"),
                        input("punctuation.yaml"), input("symbols.yaml"),
                    ],
                ],
                "stroke": [
                    "repository": "https://github.com/rime/rime-stroke.git",
                    "revision": String(repeating: "5", count: 40),
                    "files": [input("stroke.dict.yaml"), input("stroke.schema.yaml")],
                ],
            ],
            "generators": [
                "rimeDeployer": [
                    "version": "fixture",
                    "sha256": String(repeating: "a", count: 64),
                    "sourceRepository": "https://github.com/rime/librime.git",
                    "commandArguments": ["rime-a", "rime-b"].flatMap { run in
                        ["luna_pinyin.schema.yaml", "stroke.schema.yaml"].map { schema in
                            [
                                "fixture-rime-deployer", "--compile",
                                "<work-root>/\(run)/shared/\(schema)",
                                "<work-root>/\(run)/user", "<work-root>/\(run)/shared",
                                "<work-root>/\(run)/staging",
                            ]
                        }
                    },
                ],
                "opencc": [
                    "version": "fixture",
                    "sourceRepository": "https://github.com/BYVoid/OpenCC.git",
                    "sourceRevision": String(repeating: "3", count: 40),
                    "commandArguments": [
                        [
                            "fixture-cmake", "-S", "<pinned-source-root>/OpenCC", "-B",
                            "<work-root>/opencc-a", "-DCMAKE_BUILD_TYPE=Release",
                            "-DBUILD_DOCUMENTATION=OFF", "-DENABLE_GTEST=OFF",
                        ]
                    ],
                ],
            ],
            "toolchain": Dictionary(
                uniqueKeysWithValues: [
                    "bash", "cmake", "cxxCompiler", "generationScript", "openccPython", "python3",
                ].map { key in
                    (
                        key,
                        [
                            "path": "fixture-\(key)",
                            "version": "fixture",
                            "sha256": String(repeating: "d", count: 64),
                        ]
                    )
                }
            ),
            "reproducibility": [
                "hostOSVersion": "fixture-os",
                "hostOSBuild": "fixture-build",
                "hostArchitecture": "fixture-architecture",
                "command":
                    "scripts/generate_builtin_rime_resources.sh <pinned-source-root> <output-root>",
                "digestScope": "payload-tree-excluding-manifest",
                "cleanOutputSHA256A": String(repeating: "b", count: 64),
                "cleanOutputSHA256B": String(repeating: "b", count: 64),
            ],
            "overlayPolicy": [
                "identifier": "universe-luna-overlay-v1",
                "requiredFiles": ["default.custom.yaml", "luna_pinyin.custom.yaml"],
            ],
            "entries": entries,
        ]
        let oldManifestData = try JSONSerialization.data(
            withJSONObject: oldManifest,
            options: [.sortedKeys]
        )
        let oldManifestSHA = SHA256.hash(data: oldManifestData)
            .map { String(format: "%02x", $0) }.joined()
        let receipt: [String: Any] = [
            "formatVersion": 1,
            "manifestSHA256": oldManifestSHA,
            "manifest": oldManifest,
        ]
        let receiptData = try JSONSerialization.data(
            withJSONObject: receipt,
            options: [.sortedKeys]
        )
        try receiptData.write(
            to: rimeRoot.appendingPathComponent(
                RimeBuiltinResourceInstaller.resourceReceiptFileName
            )
        )

        // Precondition: current installer rejects the seeded prior closed set.
        XCTAssertThrowsError(
            try RimeBuiltinResourceInstaller().validateInstalledResources(rimeRoot: rimeRoot)
        ) { error in
            let installationError = error as? RimeBuiltinResourceInstaller.InstallationError
            XCTAssertTrue(
                installationError == .manifestInvalid
                    || installationError == .resourceSetMismatch,
                "unexpected prior validation error: \(String(describing: error))"
            )
        }

        let result = try RimeBuiltinResourceInstaller().install(
            sourceRoot: newFixture.source,
            rimeRoot: rimeRoot
        )
        XCTAssertEqual(result.generationID, "fixture-predict-v1")
        XCTAssertEqual(result.fileCount, RimeBuiltinResourceInstaller.requiredRelativePaths.count)

        let installed = try RimeBuiltinResourceInstaller().validateInstalledResources(
            rimeRoot: rimeRoot
        )
        XCTAssertTrue(installed.manifest.entries.contains(where: { $0.path == "predict.db" }))
        XCTAssertEqual(
            Set(installed.manifest.entries.map(\.path)),
            RimeBuiltinResourceInstaller.requiredRelativePaths
        )
        XCTAssertEqual(
            try Data(contentsOf: sharedRoot.appendingPathComponent("predict.db")),
            try Data(contentsOf: newFixture.source.appendingPathComponent("predict.db"))
        )
    }

    func testSoftMigrateKeepsTamperedCurrentBytesFailClosed() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let rimeRoot = fixture.root.appendingPathComponent("Rime", isDirectory: true)
        _ = try RimeBuiltinResourceInstaller().install(
            sourceRoot: fixture.source,
            rimeRoot: rimeRoot
        )
        let destination = rimeRoot.appendingPathComponent("shared/essay.txt")
        let lastGood = try Data(contentsOf: destination)
        let lengthMismatch = Data("corrupt-essay".utf8)
        try lengthMismatch.write(to: destination)

        XCTAssertThrowsError(
            try RimeBuiltinResourceInstaller().install(
                sourceRoot: fixture.source,
                rimeRoot: rimeRoot
            )
        ) { error in
            XCTAssertEqual(
                error as? RimeBuiltinResourceInstaller.InstallationError,
                .byteCountMismatch
            )
        }
        // Ownership validation fails closed before mutation; tampered bytes remain.
        XCTAssertEqual(try Data(contentsOf: destination), lengthMismatch)

        let checksumMismatch = Data(repeating: 0x42, count: lastGood.count)
        try checksumMismatch.write(to: destination)
        XCTAssertThrowsError(
            try RimeBuiltinResourceInstaller().install(
                sourceRoot: fixture.source,
                rimeRoot: rimeRoot
            )
        ) { error in
            XCTAssertEqual(
                error as? RimeBuiltinResourceInstaller.InstallationError,
                .checksumMismatch
            )
        }
        XCTAssertEqual(try Data(contentsOf: destination), checksumMismatch)
    }

    func testStageBundledResourceClosureIncludesPredictDatabase() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let bundleRoot = fixture.root.appendingPathComponent(
            "PredictFixture.bundle",
            isDirectory: true
        )
        try Self.makeFlattenedBundle(from: fixture.source, at: bundleRoot)
        let bundle = try XCTUnwrap(Bundle(url: bundleRoot))

        let reconstructed = try RimeConfigManager.stageBundledResourceClosure(from: bundle)
        defer { try? FileManager.default.removeItem(at: reconstructed) }

        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: reconstructed.appendingPathComponent("predict.db").path
            )
        )
        XCTAssertEqual(
            try Data(contentsOf: reconstructed.appendingPathComponent("predict.db")),
            try Data(contentsOf: fixture.source.appendingPathComponent("predict.db"))
        )
        XCTAssertNoThrow(
            try RimeBuiltinResourceInstaller().validateResourceTree(at: reconstructed)
        )
    }

    func testOverlayWriteFailureRestoresPreviousFilesAndReceipt() throws {
        enum InjectedFailure: Error { case beforeSecondReplacement }

        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let rimeRoot = fixture.root.appendingPathComponent("Rime", isDirectory: true)
        _ = try RimeBuiltinResourceInstaller().install(
            sourceRoot: fixture.source,
            rimeRoot: rimeRoot
        )
        let userDir = rimeRoot.appendingPathComponent("user", isDirectory: true)
        try FileManager.default.createDirectory(at: userDir, withIntermediateDirectories: true)
        let previous = [
            RimeConfigManager.CustomYamlArtifact(
                filename: "default.custom.yaml",
                content: "patch:\n  schema_list:\n    - schema: luna_pinyin\n"
            ),
            RimeConfigManager.CustomYamlArtifact(
                filename: "luna_pinyin.custom.yaml",
                content: "patch:\n  translator/enable_user_dict: false\n"
            ),
        ]
        for artifact in previous {
            try artifact.content.write(
                to: userDir.appendingPathComponent(artifact.filename),
                atomically: true,
                encoding: .utf8
            )
        }
        try RimeBuiltinResourceInstaller().recordOverlayReceipt(
            rimeRoot: rimeRoot,
            userDataURL: userDir
        )
        let receiptURL = rimeRoot.appendingPathComponent(
            RimeBuiltinResourceInstaller.overlayReceiptFileName
        )
        let previousReceipt = try Data(contentsOf: receiptURL)
        let replacements = previous.map {
            RimeConfigManager.CustomYamlArtifact(
                filename: $0.filename,
                content: $0.content + "# replacement\n"
            )
        }

        XCTAssertThrowsError(
            try RimeConfigManager.replaceCustomYamlArtifacts(
                replacements,
                rimeRoot: rimeRoot,
                beforeReplacing: { filename in
                    if filename == "luna_pinyin.custom.yaml" {
                        throw InjectedFailure.beforeSecondReplacement
                    }
                }
            )
        ) { error in
            XCTAssertTrue(error is InjectedFailure)
        }
        for artifact in previous {
            XCTAssertEqual(
                try String(
                    contentsOf: userDir.appendingPathComponent(artifact.filename),
                    encoding: .utf8
                ),
                artifact.content
            )
        }
        XCTAssertEqual(try Data(contentsOf: receiptURL), previousReceipt)
        XCTAssertNoThrow(
            try RimeBuiltinResourceInstaller().validateInstalledRuntime(
                rimeRoot: rimeRoot,
                userDataURL: userDir
            )
        )
    }

    func testOverlayFailureAfterKnownPollutionRecoveryRestoresEntirePriorState() throws {
        enum InjectedFailure: Error { case beforeSecondReplacement }

        let previousFixture = try Self.makeFixture(generationID: "fixture-v1", contentPrefix: "old")
        defer { try? FileManager.default.removeItem(at: previousFixture.root) }
        let rimeRoot = previousFixture.root.appendingPathComponent("Rime", isDirectory: true)
        let userDir = rimeRoot.appendingPathComponent("user", isDirectory: true)
        let baselineInstaller = RimeBuiltinResourceInstaller()
        _ = try baselineInstaller.install(sourceRoot: previousFixture.source, rimeRoot: rimeRoot)
        try FileManager.default.createDirectory(at: userDir, withIntermediateDirectories: true)
        let previousOverlays = [
            RimeConfigManager.CustomYamlArtifact(
                filename: "default.custom.yaml",
                content: "patch:\n  schema_list:\n    - schema: luna_pinyin\n"
            ),
            RimeConfigManager.CustomYamlArtifact(
                filename: "luna_pinyin.custom.yaml",
                content: "patch:\n  translator/enable_user_dict: false\n"
            ),
        ]
        for artifact in previousOverlays {
            try artifact.content.write(
                to: userDir.appendingPathComponent(artifact.filename),
                atomically: true,
                encoding: .utf8
            )
        }
        try baselineInstaller.recordOverlayReceipt(rimeRoot: rimeRoot, userDataURL: userDir)
        let resourceReceiptURL = rimeRoot.appendingPathComponent(
            RimeBuiltinResourceInstaller.resourceReceiptFileName
        )
        let overlayReceiptURL = rimeRoot.appendingPathComponent(
            RimeBuiltinResourceInstaller.overlayReceiptFileName
        )
        let previousResourceReceipt = try Data(contentsOf: resourceReceiptURL)
        let previousOverlayReceipt = try Data(contentsOf: overlayReceiptURL)
        let defaultURL = rimeRoot.appendingPathComponent("shared/default.yaml")
        let polluted = Data(repeating: 0x65, count: 14_842)
        try polluted.write(to: defaultURL)
        let installer = RimeBuiltinResourceInstaller(
            knownPreludePollutionSHA256: [sha256ForTest(of: polluted)]
        )

        XCTAssertThrowsError(
            try installer.install(
                sourceRoot: previousFixture.source,
                rimeRoot: rimeRoot,
                afterInstallingResources: {
                    try RimeConfigManager.replaceCustomYamlArtifacts(
                        previousOverlays.map {
                            RimeConfigManager.CustomYamlArtifact(
                                filename: $0.filename,
                                content: $0.content + "# replacement\n"
                            )
                        },
                        rimeRoot: rimeRoot,
                        beforeReplacing: { filename in
                            if filename == "luna_pinyin.custom.yaml" {
                                throw InjectedFailure.beforeSecondReplacement
                            }
                        }
                    )
                }
            )
        ) { error in
            XCTAssertEqual(
                error as? RimeBuiltinResourceInstaller.InstallationError,
                .fileOperationFailed
            )
        }

        XCTAssertEqual(try Data(contentsOf: resourceReceiptURL), previousResourceReceipt)
        XCTAssertEqual(try Data(contentsOf: overlayReceiptURL), previousOverlayReceipt)
        for path in RimeBuiltinResourceInstaller.requiredRelativePaths {
            let expected =
                path == "default.yaml"
                ? polluted
                : try Data(contentsOf: previousFixture.source.appendingPathComponent(path))
            XCTAssertEqual(
                try Data(contentsOf: rimeRoot.appendingPathComponent("shared/").appendingPathComponent(path)),
                expected,
                "restoredPath=\(path)"
            )
        }
        for artifact in previousOverlays {
            XCTAssertEqual(
                try String(
                    contentsOf: userDir.appendingPathComponent(artifact.filename),
                    encoding: .utf8
                ),
                artifact.content
            )
        }
        XCTAssertThrowsError(
            try installer.validateInstalledRuntime(rimeRoot: rimeRoot, userDataURL: userDir)
        ) { error in
            XCTAssertEqual(
                error as? RimeBuiltinResourceInstaller.InstallationError,
                .byteCountMismatch
            )
        }
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: rimeRoot.path)
            .filter { $0.hasPrefix(".builtin-backup-") }
        XCTAssertTrue(leftovers.isEmpty)
    }

    func testMissingSimplificationPreferenceSyncWritesSimplifiedLunaResetAndReceipt() throws {
        let runtime = try Self.makeInstalledRuntimeFixture()
        defer { try? FileManager.default.removeItem(at: runtime.root) }
        let suiteName = "uk.rime.custom-yaml-missing-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        XCTAssertNil(defaults.object(forKey: "rime_simplification"))

        XCTAssertTrue(
            RimeConfigManager.syncCustomYamlFiles(
                defaults: defaults,
                rimeRoot: runtime.rimeRoot
            )
        )
        let lunaBody = try String(
            contentsOf: runtime.userDir.appendingPathComponent("luna_pinyin.custom.yaml"),
            encoding: .utf8
        )
        XCTAssertTrue(lunaBody.contains("enable_user_dict"))
        XCTAssertFalse(lunaBody.contains("switches/"))
        XCTAssertNoThrow(
            try RimeBuiltinResourceInstaller().validateInstalledRuntime(
                rimeRoot: runtime.rimeRoot,
                userDataURL: runtime.userDir
            )
        )
    }

    func testExplicitTraditionalPreferenceSyncWritesTraditionalLunaResetAndReceipt() throws {
        let runtime = try Self.makeInstalledRuntimeFixture()
        defer { try? FileManager.default.removeItem(at: runtime.root) }
        let suiteName = "uk.rime.custom-yaml-traditional-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(false, forKey: "rime_simplification")

        XCTAssertTrue(
            RimeConfigManager.syncCustomYamlFiles(
                defaults: defaults,
                rimeRoot: runtime.rimeRoot
            )
        )
        let lunaBody = try String(
            contentsOf: runtime.userDir.appendingPathComponent("luna_pinyin.custom.yaml"),
            encoding: .utf8
        )
        XCTAssertTrue(lunaBody.contains("enable_user_dict"))
        XCTAssertFalse(lunaBody.contains("switches/"))
        XCTAssertNoThrow(
            try RimeBuiltinResourceInstaller().validateInstalledRuntime(
                rimeRoot: runtime.rimeRoot,
                userDataURL: runtime.userDir
            )
        )
    }

    // MARK: - RIME-PERF-107-P2-NOOP-001: hash-gated unchanged-generation skip

    /// Matching generation + compatible derived T9 + matching overlay receipt:
    /// the second install moves nothing and leaves the live bytes untouched.
    func testMatchingGenerationSkipsInstallationAndPerformsZeroMoves() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let rimeRoot = fixture.root.appendingPathComponent("runtime", isDirectory: true)
        let installer = RimeBuiltinResourceInstaller()
        let first = try installer.install(sourceRoot: fixture.source, rimeRoot: rimeRoot)
        try installMatchingAuxiliaryState(
            installer: installer, source: fixture.source, rimeRoot: rimeRoot)

        let shared = rimeRoot.appendingPathComponent("shared", isDirectory: true)
        let before = try installedFileIdentities(under: shared)
        let receiptURL = rimeRoot.appendingPathComponent(
            RimeBuiltinResourceInstaller.resourceReceiptFileName)
        let receiptBefore = try Data(contentsOf: receiptURL)

        // A no-op callback keeps the overlay receipt in place, exactly like a
        // production caller whose overlays are already synced.
        let second = try installer.install(
            sourceRoot: fixture.source,
            rimeRoot: rimeRoot,
            afterInstallingResources: {}
        )

        XCTAssertEqual(second, first, "the skip must report the staged generation")
        let after = try installedFileIdentities(under: shared)
        XCTAssertEqual(after, before, "every live file must keep its identity and bytes")
        XCTAssertEqual(try Data(contentsOf: receiptURL), receiptBefore)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: rimeRoot.path)
                .filter { $0.hasPrefix(".builtin-staging-") || $0.hasPrefix(".builtin-backup-") },
            [],
            "a skip must not leave staging or backup directories behind")
    }

    /// Overlay bytes no longer match the overlay receipt: full install runs.
    func testOverlayByteDriftForcesFullInstall() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let rimeRoot = fixture.root.appendingPathComponent("runtime", isDirectory: true)
        let installer = RimeBuiltinResourceInstaller()
        _ = try installer.install(sourceRoot: fixture.source, rimeRoot: rimeRoot)
        try installMatchingAuxiliaryState(
            installer: installer, source: fixture.source, rimeRoot: rimeRoot)

        let overlay = rimeRoot.appendingPathComponent("user/default.custom.yaml")
        let original = try Data(contentsOf: overlay)
        try Data(repeating: 0x7A, count: original.count).write(to: overlay)

        let shared = rimeRoot.appendingPathComponent("shared", isDirectory: true)
        let before = try installedFileIdentities(under: shared)
        _ = try installer.install(
            sourceRoot: fixture.source, rimeRoot: rimeRoot, afterInstallingResources: {})
        XCTAssertNotEqual(
            try installedFileIdentities(under: shared), before,
            "overlay drift must fall through to the full install path")
    }

    /// A decodable receipt whose own manifest hash no longer matches its
    /// embedded manifest is tampered: full install, live generation repaired.
    func testTamperedReceiptRunsFullInstallInsteadOfSkip() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let rimeRoot = fixture.root.appendingPathComponent("runtime", isDirectory: true)
        let installer = RimeBuiltinResourceInstaller()
        _ = try installer.install(sourceRoot: fixture.source, rimeRoot: rimeRoot)
        try installMatchingAuxiliaryState(
            installer: installer, source: fixture.source, rimeRoot: rimeRoot)

        let receiptURL = rimeRoot.appendingPathComponent(
            RimeBuiltinResourceInstaller.resourceReceiptFileName)
        var json = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(contentsOf: receiptURL))
                as? [String: Any])
        json["manifestSHA256"] = String(repeating: "d", count: 64)
        try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
            .write(to: receiptURL)

        let shared = rimeRoot.appendingPathComponent("shared", isDirectory: true)
        let before = try installedFileIdentities(under: shared)
        let result = try installer.install(
            sourceRoot: fixture.source, rimeRoot: rimeRoot, afterInstallingResources: {})
        XCTAssertEqual(result.generationID, "fixture-v1")
        XCTAssertNotEqual(
            try installedFileIdentities(under: shared), before,
            "a tampered receipt must not authorize a skip")
        // The repaired receipt is self-consistent again.
        XCTAssertNoThrow(try installer.validateInstalledResources(rimeRoot: rimeRoot))
    }

    /// A truncated receipt is unknown ownership: throw, and touch nothing.
    func testTruncatedReceiptThrowsBeforeAnyRuntimeMutation() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let rimeRoot = fixture.root.appendingPathComponent("runtime", isDirectory: true)
        let installer = RimeBuiltinResourceInstaller()
        _ = try installer.install(sourceRoot: fixture.source, rimeRoot: rimeRoot)
        let receiptURL = rimeRoot.appendingPathComponent(
            RimeBuiltinResourceInstaller.resourceReceiptFileName)
        let full = try Data(contentsOf: receiptURL)
        try full.prefix(full.count / 2).write(to: receiptURL)

        let shared = rimeRoot.appendingPathComponent("shared", isDirectory: true)
        let before = try installedFileIdentities(under: shared)
        XCTAssertThrowsError(
            try installer.install(sourceRoot: fixture.source, rimeRoot: rimeRoot)
        ) { error in
            XCTAssertEqual(
                error as? RimeBuiltinResourceInstaller.InstallationError,
                .manifestInvalid)
        }
        XCTAssertEqual(
            try installedFileIdentities(under: shared), before,
            "a truncated receipt must not mutate the live runtime")
    }

    /// Installs the real derived T9 schema, the two overlays and their receipt
    /// so the unchanged-generation gate can pass.
    private func installMatchingAuxiliaryState(
        installer: RimeBuiltinResourceInstaller,
        source: URL,
        rimeRoot: URL
    ) throws {
        let userRoot = rimeRoot.appendingPathComponent("user", isDirectory: true)
        try FileManager.default.createDirectory(at: userRoot, withIntermediateDirectories: true)
        for path in RimeBuiltinResourceInstaller.requiredOverlayPaths {
            try Data("overlay:\(path)".utf8).write(to: userRoot.appendingPathComponent(path))
        }
        try installer.recordOverlayReceipt(rimeRoot: rimeRoot, userDataURL: userRoot)

        var repository = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { repository.deleteLastPathComponent() }
        let bundledSchema = try Data(
            contentsOf: repository.appendingPathComponent(
                "Universe Keyboard/RimeBuiltin/luna_pinyin.schema.yaml"))
        let derived = try LunaT9SchemaCompatibility.rewrite(bundledSchema)
        try derived.write(
            to: rimeRoot.appendingPathComponent(LunaT9DeploymentSupport.derivedPath))
    }

    /// Identity (inode) plus size for every manifest-owned file. Moves change
    /// inodes; a skip changes nothing.
    private func installedFileIdentities(under shared: URL) throws -> [String: String] {
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey]
        var identities: [String: String] = [:]
        let enumerator = FileManager.default.enumerator(
            at: shared, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles])
        while let url = enumerator?.nextObject() as? URL {
            let values = try url.resourceValues(forKeys: Set(keys + [.isRegularFileKey]))
            guard values.isRegularFile == true else { continue }
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let inode = (attributes[.systemFileNumber] as? NSNumber)?.stringValue ?? "?"
            let relative = url.path.replacingOccurrences(of: shared.path + "/", with: "")
            identities[relative] = "\(inode):\(values.fileSize ?? -1)"
        }
        return identities
    }

    static func makeFixture(
        omitting omittedSuffix: String? = nil,
        generationID: String = "fixture-v1",
        contentPrefix: String = "fixture"
    ) throws -> (root: URL, source: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "rime-builtin-installer-tests-\(UUID().uuidString)",
            isDirectory: true
        )
        let source = root.appendingPathComponent("RimeBuiltin", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)

        var entries: [[String: Any]] = []
        var entryHashes: [String: String] = [:]
        for path in RimeBuiltinResourceInstaller.requiredRelativePaths.sorted() {
            guard omittedSuffix == nil || !path.hasSuffix(omittedSuffix!) else { continue }
            let data = Data("\(contentPrefix):\(path)".utf8)
            let url = source.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: url)
            let sha256 = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            entryHashes[path] = sha256
            entries.append([
                "path": path,
                "byteCount": data.count,
                "sha256": sha256,
                "role": expectedRole(for: path),
            ])
        }
        func input(_ path: String, entryPath: String? = nil) -> [String: Any] {
            [
                "path": path,
                "sha256": entryHashes[entryPath ?? path] ?? String(repeating: "c", count: 64),
            ]
        }
        let manifest: [String: Any] = [
            "formatVersion": 3,
            "generationID": generationID,
            "sourcePins": [
                "essay": String(repeating: "1", count: 40),
                "lunaPinyin": String(repeating: "2", count: 40),
                "opencc": String(repeating: "3", count: 40),
                "prelude": String(repeating: "4", count: 40),
                "stroke": String(repeating: "5", count: 40),
                "predict": String(repeating: "6", count: 40),
            ],
            "sourceInputs": [
                "essay": [
                    "repository": "https://github.com/rime/rime-essay.git",
                    "revision": String(repeating: "1", count: 40),
                    "files": [input("essay.txt")],
                ],
                "lunaPinyin": [
                    "repository": "https://github.com/rime/rime-luna-pinyin.git",
                    "revision": String(repeating: "2", count: 40),
                    "files": [
                        input("luna_pinyin.dict.yaml"),
                        input("luna_pinyin.schema.yaml"),
                        input("pinyin.yaml"),
                    ],
                ],
                "opencc": [
                    "repository": "https://github.com/BYVoid/OpenCC.git",
                    "revision": String(repeating: "3", count: 40),
                    "files": [
                        input("data/config/s2t.json", entryPath: "opencc/s2t.json"),
                        input("data/config/t2hk.json", entryPath: "opencc/t2hk.json"),
                        input("data/config/t2s.json", entryPath: "opencc/t2s.json"),
                        input("data/config/t2tw.json", entryPath: "opencc/t2tw.json"),
                        input("data/dictionary/HKVariants.txt"),
                        input("data/dictionary/STCharacters.txt"),
                        input("data/dictionary/STPhrases.txt"),
                        input("data/dictionary/TSCharacters.txt"),
                        input("data/dictionary/TSPhrases.txt"),
                        input("data/dictionary/TWVariants.txt"),
                    ],
                ],
                "prelude": [
                    "repository": "https://github.com/rime/rime-prelude.git",
                    "revision": String(repeating: "4", count: 40),
                    "files": [
                        input("default.yaml"), input("key_bindings.yaml"),
                        input("punctuation.yaml"), input("symbols.yaml"),
                    ],
                ],
                "stroke": [
                    "repository": "https://github.com/rime/rime-stroke.git",
                    "revision": String(repeating: "5", count: 40),
                    "files": [input("stroke.dict.yaml"), input("stroke.schema.yaml")],
                ],
                "predict": [
                    "repository": "https://github.com/rime/librime-predict.git",
                    "revision": String(repeating: "6", count: 40),
                    "files": [
                        input("LICENSE"), input("src/predict_db.cc"),
                        input("src/predict_db.h"), input("tools/build_predict.cc"),
                    ],
                ],
            ],
            "generators": [
                "predictBuilder": [
                    "version": "fixture",
                    "sha256": String(repeating: "e", count: 64),
                    "sourceRepository": "https://github.com/rime/librime-predict.git",
                    "sourceRevision": String(repeating: "6", count: 40),
                    "commandArguments": [
                        ["fixture-predict-builder", "<work-root>/predict-a/predict.db"],
                        ["fixture-predict-builder", "<work-root>/predict-b/predict.db"],
                    ],
                ],
                "rimeDeployer": [
                    "version": "fixture",
                    "sha256": String(repeating: "a", count: 64),
                    "sourceRepository": "https://github.com/rime/librime.git",
                    "commandArguments": ["rime-a", "rime-b"].flatMap { run in
                        ["luna_pinyin.schema.yaml", "stroke.schema.yaml"].map { schema in
                            [
                                "fixture-rime-deployer", "--compile",
                                "<work-root>/\(run)/shared/\(schema)",
                                "<work-root>/\(run)/user", "<work-root>/\(run)/shared",
                                "<work-root>/\(run)/staging",
                            ]
                        }
                    },
                ],
                "opencc": [
                    "version": "fixture",
                    "sourceRepository": "https://github.com/BYVoid/OpenCC.git",
                    "sourceRevision": String(repeating: "3", count: 40),
                    "commandArguments": ["opencc-a", "opencc-b"].flatMap { run in
                        [
                            [
                                "fixture-cmake", "-S", "<pinned-source-root>/OpenCC", "-B",
                                "<work-root>/\(run)", "-DCMAKE_BUILD_TYPE=Release",
                                "-DBUILD_DOCUMENTATION=OFF", "-DENABLE_GTEST=OFF",
                            ],
                            [
                                "fixture-cmake", "--build", "<work-root>/\(run)", "--target",
                                "Dictionaries", "-j", "8",
                            ],
                        ]
                    },
                ],
            ],
            "toolchain": Dictionary(
                uniqueKeysWithValues: [
                    "bash", "cmake", "cxxCompiler", "generationScript", "openccPython",
                    "predictBuilder", "python3",
                ].map { key in
                    (
                        key,
                        [
                            "path": "fixture-\(key)",
                            "version": "fixture",
                            "sha256": String(repeating: "d", count: 64),
                        ]
                    )
                }
            ),
            "reproducibility": [
                "hostOSVersion": "fixture-os",
                "hostOSBuild": "fixture-build",
                "hostArchitecture": "fixture-architecture",
                "command":
                    "scripts/generate_builtin_rime_resources.sh <pinned-source-root> <output-root>",
                "digestScope": "payload-tree-excluding-manifest",
                "cleanOutputSHA256A": String(repeating: "b", count: 64),
                "cleanOutputSHA256B": String(repeating: "b", count: 64),
            ],
            "overlayPolicy": [
                "identifier": "universe-luna-overlay-v1",
                "requiredFiles": ["default.custom.yaml", "luna_pinyin.custom.yaml"],
            ],
            "entries": entries,
        ]
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
            .write(to: source.appendingPathComponent(RimeBuiltinResourceInstaller.manifestFileName))
        return (root, source)
    }

    private func sha256ForTest(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// internal static：供同 target 内其他测试（如 ShuangpinSchemaRegistrationTests）共用。
    static func makeInstalledRuntimeFixture() throws -> (
        root: URL, rimeRoot: URL, userDir: URL
    ) {
        let fixture = try Self.makeFixture()
        let rimeRoot = fixture.root.appendingPathComponent("Rime", isDirectory: true)
        _ = try RimeBuiltinResourceInstaller().install(
            sourceRoot: fixture.source,
            rimeRoot: rimeRoot
        )
        return (
            root: fixture.root,
            rimeRoot: rimeRoot,
            userDir: rimeRoot.appendingPathComponent("user", isDirectory: true)
        )
    }

    static func expectedRole(for path: String) -> String {
        if path.hasSuffix(".bin") { return "generated-rime" }
        if path.hasSuffix(".ocd2") { return "generated-opencc" }
        if path == "predict.db" { return "generated-predict" }
        if path.hasSuffix(".json") { return "opencc-config" }
        if path == "essay.txt" { return "preset-vocabulary" }
        return "source"
    }

    static func makeFlattenedBundle(from source: URL, at bundleRoot: URL) throws {
        try FileManager.default.createDirectory(at: bundleRoot, withIntermediateDirectories: true)
        try """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        <key>CFBundleIdentifier</key><string>com.example.RimeBuiltinExtraFixture</string>
        <key>CFBundlePackageType</key><string>BNDL</string>
        </dict></plist>
        """.write(
            to: bundleRoot.appendingPathComponent("Info.plist"),
            atomically: true,
            encoding: .utf8
        )
        try FileManager.default.copyItem(
            at: source.appendingPathComponent(RimeBuiltinResourceInstaller.manifestFileName),
            to: bundleRoot.appendingPathComponent(RimeBuiltinResourceInstaller.manifestFileName)
        )
        for path in RimeBuiltinResourceInstaller.requiredRelativePaths {
            try FileManager.default.copyItem(
                at: source.appendingPathComponent(path),
                to: bundleRoot.appendingPathComponent((path as NSString).lastPathComponent)
            )
        }
    }
}
