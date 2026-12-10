import CryptoKit
import Foundation
import KeyboardCore
import RimeBridgeObjC

public enum RimeDeploymentMode: Sendable {
    case fullCheck
    case runtimeRecovery
    #if DEBUG
        /// Isolated test-fixture compilation; never represents product deployment success.
        case testFixtureMaintenanceOnly
    #endif
}

public struct RimeDeploymentRequest: Sendable {
    public let mode: RimeDeploymentMode
    public let sharedDataURL: URL
    public let userDataURL: URL
    public let runtimeSmokeSchemaID: String?

    public init(
        mode: RimeDeploymentMode,
        sharedDataURL: URL,
        userDataURL: URL,
        runtimeSmokeSchemaID: String? = nil
    ) {
        self.mode = mode
        self.sharedDataURL = sharedDataURL
        self.userDataURL = userDataURL
        self.runtimeSmokeSchemaID = runtimeSmokeSchemaID
    }
}

public enum RimeDeploymentIdentity {
    /// Converts the bridge's version observation into a usable deployment identity.
    ///
    /// The Objective-C bridge uses human-readable sentinel strings when librime
    /// is unavailable. They are diagnostic observations, not binary identities,
    /// so every caller must treat them as unavailable.
    public static func normalizedVersion(from rawVersion: String?) -> String? {
        guard let rawVersion else { return nil }

        let version = rawVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !version.isEmpty else { return nil }

        switch version.lowercased() {
        case "(no api)", "(unknown)":
            return nil
        default:
            return version
        }
    }
}

public struct RimeDeploymentResult: Sendable {
    public let succeeded: Bool
    public let diagnosticMessage: String
    /// Exact librime binary identity observed by the Main-App deployer.
    /// `nil` remains possible for injected services, so callers must fail closed.
    public let librimeVersion: String?
    /// Generic active-schema smoke. `nil` means the caller did not request one.
    public let runtimeSmokePassed: Bool?
    /// Fog-specific Lua capability smoke, kept separate from basic typing readiness.
    public let luaRuntimeSmokePassed: Bool?

    public init(
        succeeded: Bool,
        diagnosticMessage: String,
        librimeVersion: String? = nil,
        runtimeSmokePassed: Bool? = nil,
        luaRuntimeSmokePassed: Bool? = nil
    ) {
        self.succeeded = succeeded
        self.diagnosticMessage = diagnosticMessage
        self.librimeVersion = librimeVersion
        self.runtimeSmokePassed = runtimeSmokePassed
        self.luaRuntimeSmokePassed = luaRuntimeSmokePassed
    }
}

public protocol RimeDeploymentServicing: Sendable {
    func deploy(_ request: RimeDeploymentRequest) async throws -> RimeDeploymentResult
}

/// Q2/U5: fingerprint gate for the Ice-family Lua smoke.
///
/// Hashes `rime.lua` plus every file under `lua/` (sorted paths). Never uses
/// wall-clock time. A matching on-disk receipt authorizes skipping the Lua
/// probe; the active-schema runtime smoke always still runs.
enum RimePostDeploySmokeFingerprint {
    static let luaReceiptFileName = ".rime-lua-smoke-fingerprint.json"
    /// RIME-PERF-107-SWITCH-SKIP-001: schema runtime smoke gating receipt.
    static let schemaReceiptFileName = ".rime-schema-smoke-fingerprint.json"
    static let formatVersion = 1

    struct SchemaSmokeReceipt: Codable, Equatable, Sendable {
        var formatVersion: Int
        var schemaID: String
        var fingerprint: String
        var passed: Bool
    }

    /// Run the schema runtime smoke only when its compiled-artifact fingerprint
    /// changed or the last recorded attempt did not pass. Fail-closed: a
    /// missing/unreadable fingerprint runs the smoke.
    static func shouldRunSchemaSmoke(
        schemaID: String,
        sharedDataURL: URL
    ) -> (run: Bool, fingerprint: String?) {
        let normalized = RimeSchemeCapabilityMatrix.normalizeSchemaID(schemaID)
        let fingerprint = RimeDeploymentSignature.artifactFingerprint(
            schemaID: normalized, roots: [sharedDataURL])
        guard let fingerprint else { return (true, nil) }
        let url = sharedDataURL.appendingPathComponent(schemaReceiptFileName)
        guard let data = try? Data(contentsOf: url),
            let receipt = try? JSONDecoder().decode(SchemaSmokeReceipt.self, from: data),
            receipt.formatVersion == formatVersion,
            receipt.schemaID == normalized,
            receipt.fingerprint == fingerprint,
            receipt.passed
        else { return (true, fingerprint) }
        return (false, fingerprint)
    }

    static func writeSchemaSmokeReceipt(
        sharedDataURL: URL,
        schemaID: String,
        fingerprint: String?,
        passed: Bool
    ) {
        let url = sharedDataURL.appendingPathComponent(schemaReceiptFileName)
        // A failed or unfingerprintable attempt must never authorize a skip.
        guard passed, let fingerprint else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        let receipt = SchemaSmokeReceipt(
            formatVersion: formatVersion,
            schemaID: RimeSchemeCapabilityMatrix.normalizeSchemaID(schemaID),
            fingerprint: fingerprint,
            passed: true
        )
        guard let data = try? JSONEncoder().encode(receipt) else { return }
        try? data.write(to: url, options: .atomic)
    }

    struct LuaReceipt: Codable, Equatable, Sendable {
        var formatVersion: Int
        var fingerprint: String
        var passed: Bool
    }

    static func isIceFamily(schemaID: String) -> Bool {
        RimeSchemeCapabilityMatrix.normalizeSchemaID(schemaID) == "rime_ice"
    }

    /// Stable SHA-256 over lua assets under shared data. `nil` when nothing is readable.
    static func luaAssetsFingerprint(sharedDataURL: URL, fileManager: FileManager = .default) -> String? {
        var parts: [(String, Data)] = []
        let rootLua = sharedDataURL.appendingPathComponent("rime.lua")
        if let data = try? Data(contentsOf: rootLua) {
            parts.append(("rime.lua", data))
        }
        let luaRoot = sharedDataURL.appendingPathComponent("lua", isDirectory: true)
        if let enumerator = fileManager.enumerator(
            at: luaRoot,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let fileURL as URL in enumerator {
                var isDirectory: ObjCBool = false
                guard fileManager.fileExists(atPath: fileURL.path, isDirectory: &isDirectory),
                    !isDirectory.boolValue,
                    let data = try? Data(contentsOf: fileURL)
                else { continue }
                let relative = fileURL.path.replacingOccurrences(of: sharedDataURL.path + "/", with: "")
                parts.append((relative, data))
            }
        }
        guard !parts.isEmpty else { return nil }
        parts.sort { $0.0 < $1.0 }
        var hasher = SHA256()
        for (path, data) in parts {
            hasher.update(data: Data(path.utf8))
            hasher.update(data: Data([0]))
            hasher.update(data: data)
            hasher.update(data: Data([0]))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func loadLuaReceipt(sharedDataURL: URL) -> LuaReceipt? {
        let url = sharedDataURL.appendingPathComponent(luaReceiptFileName)
        guard let data = try? Data(contentsOf: url),
            let receipt = try? JSONDecoder().decode(LuaReceipt.self, from: data),
            receipt.formatVersion == formatVersion,
            receipt.passed,
            !receipt.fingerprint.isEmpty
        else { return nil }
        return receipt
    }

    static func writeLuaReceipt(sharedDataURL: URL, fingerprint: String, passed: Bool) {
        guard passed, !fingerprint.isEmpty else {
            let url = sharedDataURL.appendingPathComponent(luaReceiptFileName)
            try? FileManager.default.removeItem(at: url)
            return
        }
        let receipt = LuaReceipt(formatVersion: formatVersion, fingerprint: fingerprint, passed: true)
        guard let data = try? JSONEncoder().encode(receipt) else { return }
        try? data.write(
            to: sharedDataURL.appendingPathComponent(luaReceiptFileName),
            options: .atomic
        )
    }

    /// Run Lua smoke only for Ice-family when assets changed (or no prior pass).
    static func shouldRunLuaSmoke(schemaID: String, sharedDataURL: URL) -> (
        run: Bool, fingerprint: String?
    ) {
        guard isIceFamily(schemaID: schemaID) else { return (false, nil) }
        let fingerprint = luaAssetsFingerprint(sharedDataURL: sharedDataURL)
        guard let fingerprint else { return (true, nil) }
        if let receipt = loadLuaReceipt(sharedDataURL: sharedDataURL),
            receipt.fingerprint == fingerprint
        {
            return (false, fingerprint)
        }
        return (true, fingerprint)
    }
}

/// Serializes full RIME deployments away from the keyboard input session.
///
/// The main app is the only caller of `.fullCheck`; the keyboard continues to
/// use its lightweight session recovery path during input.
public actor RimeDeploymentService: RimeDeploymentServicing {
    struct MaintenanceResult: Sendable {
        let succeeded: Bool
        let librimeVersion: String?
    }

    typealias DeployOperation = @Sendable (String, String) -> MaintenanceResult
    typealias SchemaSmokeOperation = @Sendable (String, String, String) -> RimeSchemaRuntimeSmokeProbe.Result
    typealias LuaSmokeOperation = @Sendable (String, String, String) -> RimeLuaRuntimeSmokeProbe.Result

    private let deployOperation: DeployOperation
    private let schemaSmokeOperation: SchemaSmokeOperation
    private let luaSmokeOperation: LuaSmokeOperation

    /// RIME-PERF-107-P5-U1-SPIKE-001: `fullCheck` is explicit but stays true
    /// here. The incremental flag is evaluated by the P5 experiment matrix and
    /// is not enabled for production until Architecture reviews the results.
    public init(fullCheck: Bool = true) {
        let fullCheckValue = fullCheck
        deployOperation = { sharedDataDir, userDataDir in
            let deployer = RimeDeployer()
            let version = RimeDeploymentIdentity.normalizedVersion(
                from: deployer.librimeVersion()
            )
            let succeeded = deployer.deploy(
                withSharedDataDir: sharedDataDir,
                userDataDir: userDataDir,
                fullCheck: fullCheckValue
            )
            return MaintenanceResult(succeeded: succeeded, librimeVersion: version)
        }
        schemaSmokeOperation = { sharedDataDir, userDataDir, schemaID in
            RimeSchemaRuntimeSmokeProbe.run(
                sharedDataDir: sharedDataDir,
                userDataDir: userDataDir,
                schemaID: schemaID
            )
        }
        luaSmokeOperation = { sharedDataDir, userDataDir, schemaID in
            RimeLuaRuntimeSmokeProbe.run(
                sharedDataDir: sharedDataDir,
                userDataDir: userDataDir,
                schemaID: schemaID
            )
        }
    }

    init(
        deployOperation: @escaping DeployOperation,
        schemaSmokeOperation: @escaping SchemaSmokeOperation,
        luaSmokeOperation: @escaping LuaSmokeOperation
    ) {
        self.deployOperation = deployOperation
        self.schemaSmokeOperation = schemaSmokeOperation
        self.luaSmokeOperation = luaSmokeOperation
    }

    public func deploy(_ request: RimeDeploymentRequest) async throws -> RimeDeploymentResult {
        switch request.mode {
        case .fullCheck:
            break
        case .runtimeRecovery:
            return RimeDeploymentResult(
                succeeded: false,
                diagnosticMessage: "Runtime recovery is owned by the keyboard session engine."
            )
        #if DEBUG
            case .testFixtureMaintenanceOnly:
                let result = deployOperation(
                    request.sharedDataURL.path, request.userDataURL.path)
                let librimeVersion = RimeDeploymentIdentity.normalizedVersion(
                    from: result.librimeVersion
                )
                return RimeDeploymentResult(
                    succeeded: result.succeeded,
                    diagnosticMessage: "librime \(librimeVersion ?? "unavailable"), isolated test fixture",
                    librimeVersion: librimeVersion
                )
        #endif
        }

        guard let schemaID = request.runtimeSmokeSchemaID else {
            return RimeDeploymentResult(
                succeeded: false,
                diagnosticMessage: "Active schema deployment input is incomplete."
            )
        }
        // S1-4 (PB-LOG-D3-BLINDSPOT-IMPL-001): exactly one gate-reason line per
        // deploy attempt (0 on healthy inputs), before the fail-closed return.
        if let gateReason = RimeSchemaDeploymentInputValidator.deploymentGateFailure(
            sharedDataURL: request.sharedDataURL,
            userDataURL: request.userDataURL,
            schemaID: schemaID
        ) {
            Logger.shared.warning(
                "SCHEMA deploy_gate reason=\(gateReason.diagnosticText)",
                category: .deployment
            )
            return RimeDeploymentResult(
                succeeded: false,
                diagnosticMessage: "Active schema deployment input is incomplete."
            )
        }
        let luaRegisteredBeforeDeploy = RimeBridgeCapabilities.luaModuleRegistered
        Logger.shared.info(
            "deployRimeConfig: lua runtime before deploy registered=\(luaRegisteredBeforeDeploy) "
                + "componentCount=\(RimeBridgeCapabilities.luaComponentRegistrySummary.count)",
            category: .deployment
        )
        let maintenanceResult = deployOperation(
            request.sharedDataURL.path,
            request.userDataURL.path
        )
        let deploymentSucceeded = maintenanceResult.succeeded
        let librimeVersion = RimeDeploymentIdentity.normalizedVersion(
            from: maintenanceResult.librimeVersion
        )
        let luaRegisteredAfterDeploy = RimeBridgeCapabilities.luaModuleRegistered
        Logger.shared.info(
            "deployRimeConfig: lua runtime after deploy registered=\(luaRegisteredAfterDeploy) "
                + "componentCount=\(RimeBridgeCapabilities.luaComponentRegistrySummary.count)",
            category: .deployment
        )
        var runtimeSmokePassed: Bool?
        if deploymentSucceeded, let schemaID = request.runtimeSmokeSchemaID {
            let schemaGate = RimePostDeploySmokeFingerprint.shouldRunSchemaSmoke(
                schemaID: schemaID,
                sharedDataURL: request.sharedDataURL
            )
            if !schemaGate.run {
                // Same compiled artifacts and a recorded pass: skip the probe.
                runtimeSmokePassed = true
                Logger.shared.info(
                    "deployRimeConfig: schema smoke skipped fingerprint-match schema=\(schemaID)",
                    category: .deployment
                )
            } else {
                let smokeResult = schemaSmokeOperation(
                    request.sharedDataURL.path,
                    request.userDataURL.path,
                    schemaID
                )
                runtimeSmokePassed = smokeResult.passed
                RimePostDeploySmokeFingerprint.writeSchemaSmokeReceipt(
                    sharedDataURL: request.sharedDataURL,
                    schemaID: schemaID,
                    fingerprint: schemaGate.fingerprint,
                    passed: smokeResult.passed
                )
                Logger.shared.info(
                    "deployRimeConfig: schema smoke completed passed=\(smokeResult.passed) "
                        + "selected=\(smokeResult.selectedRequestedSchema) "
                        + "compositionPresent=\(smokeResult.compositionPresent) "
                        + "rawInputMatched=\(smokeResult.rawInputMatched) "
                        + "candidateCount=\(smokeResult.candidateCount) "
                        + "hasHanCandidate=\(smokeResult.hasHanCandidate) "
                        + "unexpectedCommit=\(smokeResult.unexpectedCommit) "
                        + "builtinQualityReported=\(smokeResult.builtinQualityPassed != nil) "
                        + "builtinQualityPassed=\(smokeResult.builtinQualityPassed == true)",
                    category: .deployment
                )
            }
        }
        var luaRuntimeSmokePassed: Bool?
        if deploymentSucceeded, runtimeSmokePassed == true, let schemaID = request.runtimeSmokeSchemaID {
            let luaGate = RimePostDeploySmokeFingerprint.shouldRunLuaSmoke(
                schemaID: schemaID,
                sharedDataURL: request.sharedDataURL
            )
            if luaGate.run {
                let smokeSchemaID = RimeSchemeCapabilityMatrix.normalizeSchemaID(schemaID)
                let smokeResult = luaSmokeOperation(
                    request.sharedDataURL.path,
                    request.userDataURL.path,
                    smokeSchemaID
                )
                luaRuntimeSmokePassed = smokeResult.passed
                if let fingerprint = luaGate.fingerprint {
                    RimePostDeploySmokeFingerprint.writeLuaReceipt(
                        sharedDataURL: request.sharedDataURL,
                        fingerprint: fingerprint,
                        passed: smokeResult.passed
                    )
                }
                Logger.shared.info(
                    "deployRimeConfig: lua smoke completed passed=\(smokeResult.passed) "
                        + "registered=\(smokeResult.luaModuleRegistered) "
                        + "caseCount=\(smokeResult.caseResults.count) "
                        + "dynamicCaseCount=\(smokeResult.caseResults.filter(\.dynamicCandidateFound).count)",
                    category: .deployment
                )
            } else if RimePostDeploySmokeFingerprint.isIceFamily(schemaID: schemaID) {
                // Unchanged Ice-family lua assets: skip probe; prior receipt still authorizes.
                luaRuntimeSmokePassed = true
                Logger.shared.info(
                    "deployRimeConfig: lua smoke skipped fingerprint_unchanged",
                    category: .deployment
                )
            }
        }
        let succeeded = deploymentSucceeded && librimeVersion != nil && runtimeSmokePassed == true
        return RimeDeploymentResult(
            succeeded: succeeded,
            diagnosticMessage: "librime \(librimeVersion ?? "unavailable"), "
                + "luaRuntimeRegistered=\(luaRegisteredAfterDeploy)",
            librimeVersion: librimeVersion,
            runtimeSmokePassed: runtimeSmokePassed,
            luaRuntimeSmokePassed: luaRuntimeSmokePassed
        )
    }
}
