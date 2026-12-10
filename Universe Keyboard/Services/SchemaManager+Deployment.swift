import CryptoKit
import Foundation
import KeyboardCore
import RimeBridge

extension SchemaManager {
    func requestDeploy(leaseOperationID: UUID? = nil) {
        if let owner = schemeDeliveryCommitLeaseOperationID, owner != leaseOperationID {
            enqueueSchemeMutation(.requestDeploy)
            return
        }
        settings.set(false, forKey: "rime_deployed")
        settings.set(true, forKey: "rime_needs_deploy")
        // Every caller represents a new deployment intent. It may receive one
        // automatic attempt even when the previous intent failed.
        settings.set(false, forKey: "rime_deploy_auto_retry_suppressed")
        if activeSchemaIDForDeployment == "rime_ice" {
            // A prior Lua receipt cannot authorize a new fog deployment intent.
            settings.removeObject(forKey: "rime_ice_lua_smoke_passed")
            settings.removeObject(forKey: "rime_ice_lua_smoke_timestamp")
        }
        settings.synchronize()
    }

    var hasLiveRimeDeployment: Bool { activeRimeDeploymentTask != nil }

    var isDeploymentMarkedInProgress: Bool { settings.bool(forKey: "rime_deploying") }

    func markDeploymentInProgress() {
        settings.set(true, forKey: "rime_deploying")
        settings.set(false, forKey: "rime_deployed")
        settings.synchronize()
    }

    func markDeploymentInterrupted() {
        settings.set(false, forKey: "rime_deploying")
        settings.set(true, forKey: "rime_needs_deploy")
        settings.set(false, forKey: "rime_deployed")
        settings.set(true, forKey: "rime_deploy_auto_retry_suppressed")
        settings.synchronize()
    }

    func cancelActiveRimeDeployment() {
        guard activeRimeDeploymentID != nil || activeRimeDeploymentTask != nil else { return }
        activeRimeDeploymentID = nil
        let task = activeRimeDeploymentTask
        activeRimeDeploymentTask = nil
        task?.cancel()
    }

    @discardableResult
    func deployRimeConfig(
        leaseOperationID: UUID? = nil,
        pendingSchemaID: String? = nil,
        publishNineKeyReadiness: Bool = true
    ) async -> Bool {
        if let owner = schemeDeliveryCommitLeaseOperationID, owner != leaseOperationID {
            return await waitForPostCommitDeployment()
        }
        if let activeRimeDeploymentTask {
            return await activeRimeDeploymentTask.value
        }
        let deploymentID = UUID()
        activeRimeDeploymentID = deploymentID
        // 只在真正新建部署任务时申请。租约等待和复用进行中的任务不申请。
        // 取消只清句柄，token 要等到这次 await 返回才结束。到期不改部署结果。
        let suspensionToken = MainAppSuspensionGuard.shared.begin(reason: "rime-deployment")
        let task = Task { @MainActor [weak self] in
            guard let self else { return false }
            return await self.performRimeDeployment(
                deploymentID: deploymentID,
                pendingSchemaID: pendingSchemaID,
                publishNineKeyReadiness: publishNineKeyReadiness
            )
        }
        activeRimeDeploymentTask = task
        let succeeded = await task.value
        if let suspensionToken {
            MainAppSuspensionGuard.shared.end(suspensionToken)
        }
        if activeRimeDeploymentID == deploymentID {
            activeRimeDeploymentID = nil
            activeRimeDeploymentTask = nil
        }
        return succeeded
    }

    /// The only body that mutates shared deployment files. All public callers
    /// enter through `deployRimeConfig`, which provides process-local single-flight.
    private func performRimeDeployment(
        deploymentID: UUID,
        pendingSchemaID: String?,
        publishNineKeyReadiness: Bool
    ) async -> Bool {
        guard isActiveRimeDeployment(deploymentID) else { return false }
        let switchIntentGeneration = settings.string(forKey: RimeShuangpinDeploymentIntent.generationKey)
        // Invalidate before any writable resource preparation. A thrown
        // `deploymentDirectories` still leaves both markers unready.
        T9DeploymentSupport.invalidateAllReadiness(settings: settings)

        var stageMilliseconds: [DiagnosticEvent.DeployStage: Int] = [:]
        defer { emitDeployStageTimers(stageMilliseconds) }

        let directories: SchemaDeploymentDirectories
        let prepareStarted = CFAbsoluteTimeGetCurrent()
        do {
            // BUG-105-APP-LAUNCH-CRASH-001: staging and double SHA-256 validation of the
            // ~30 MB built-in closure must never run on `@MainActor` during the launch
            // window — that is the classic 0x8badf00d watchdog signature. The production
            // installer runs this on a detached `.utility` task.
            LaunchBreadcrumbs.record(.rimeInstallBegin)
            directories = try await archiveInstaller.deploymentDirectoriesOffMain(
                pendingSchemaID: pendingSchemaID
            )
            LaunchBreadcrumbs.record(.rimeInstallEnd, fields: "result=ok")
        } catch {
            LaunchBreadcrumbs.record(.rimeInstallEnd, fields: "result=failed")
            // Keep the log content-free while distinguishing preparation from
            // the later librime deployment transaction.
            Logger.shared.error(
                "deployRimeConfig: 内置资源验证或 App Group 准备失败",
                category: .deployment
            )
            if let ms = DiagnosticEvent.firstKeyMilliseconds(
                fromSeconds: CFAbsoluteTimeGetCurrent() - prepareStarted
            ) {
                stageMilliseconds[.prepare] = ms
            }
            return false
        }

        guard isActiveRimeDeployment(deploymentID) else {
            if let ms = DiagnosticEvent.firstKeyMilliseconds(
                fromSeconds: CFAbsoluteTimeGetCurrent() - prepareStarted
            ) {
                stageMilliseconds[.prepare] = ms
            }
            return false
        }
        Logger.shared.info("deployRimeConfig: 开始主 App 端全量部署", category: .deployment)

        // `deploymentDirectories()` commits immutable resources and dynamic
        // overlays inside one recoverable main-App transaction. Do not repeat
        // overlay writes here or split their authorization from the base
        // generation receipt.
        applyAdvancedInputPostProcessing(to: directories.sharedDataURL)
        applyFuzzyPinyinPostProcessing(to: directories.sharedDataURL)

        // Strip T9 force_gc **before** librime compiles build/t9.schema.yaml.
        if FileManager.default.fileExists(
            atPath: directories.sharedDataURL.appendingPathComponent("t9.schema.yaml").path
        ) {
            do {
                _ = try T9DeploymentSupport.ensureCompatibleT9Schema(in: directories.sharedDataURL)
                Logger.shared.info(
                    "deployRimeConfig: T9 compatibility applied before deploy",
                    category: .deployment
                )
            } catch {
                Logger.shared.warning("deployRimeConfig: T9 compatibility before deploy failed", category: .deployment)
            }
        }

        let wanxiangNineKeyInstalled =
            settings.bool(forKey: "wanxiang_installed") || pendingSchemaID == "wanxiang"
        var suppressWanxiangNineKeyMarker = false
        if wanxiangNineKeyInstalled {
            let prepared = WanxiangT9DeploymentSupport.prepare(
                sharedDataURL: directories.sharedDataURL,
                userDataURL: directories.userDataURL
            )
            for step in prepared.steps {
                Logger.shared.info(
                    "deployRimeConfig: \(WanxiangT9DeploymentSupport.logText(step))",
                    category: .deployment
                )
            }
            // Design §B: a failed prepare leaves this scheme unready. The shared deploy still runs.
            if prepared.failed {
                suppressWanxiangNineKeyMarker = true
                Logger.shared.warning(
                    "deployRimeConfig: wanxiang nine-key prepare failed; marker stays unready",
                    category: .deployment
                )
            }
        }

        if let ms = DiagnosticEvent.firstKeyMilliseconds(
            fromSeconds: CFAbsoluteTimeGetCurrent() - prepareStarted
        ) {
            stageMilliseconds[.prepare] = ms
        }

        // P6b: optional prebuilt sidecar at the shared root (P6a layout: sidecar
        // beside `build/`). Runs after the managed overlays so schema-input hashes
        // see the bytes librime will compile. Absent sidecar or any mismatch:
        // nothing extra, the normal full deploy below runs unchanged.
        installOptionalPrebuiltForDeployment(directories: directories)

        guard isActiveRimeDeployment(deploymentID) else { return false }
        settings.set(true, forKey: "rime_deploying")
        settings.set(false, forKey: "rime_deployed")
        settings.synchronize()

        do {
            // Soft measurement caveat: `RimeDeploymentService.deploy` still owns
            // schema/lua smoke inside the same call; those milliseconds land in
            // maintenance_ms until a later packet can split the service.
            let maintenanceStarted = CFAbsoluteTimeGetCurrent()
            let result = try await deploymentService.deploy(
                RimeDeploymentRequest(
                    mode: .fullCheck,
                    sharedDataURL: directories.sharedDataURL,
                    userDataURL: directories.userDataURL,
                    runtimeSmokeSchemaID: activeSchemaIDForDeployment
                )
            )
            if let ms = DiagnosticEvent.firstKeyMilliseconds(
                fromSeconds: CFAbsoluteTimeGetCurrent() - maintenanceStarted
            ) {
                stageMilliseconds[.maintenance] = ms
            }
            guard isActiveRimeDeployment(deploymentID) else { return false }
            Logger.shared.info(
                "deployRimeConfig: deployment service completed "
                    + "succeeded=\(result.succeeded) runtimeSmokeReported=\(result.runtimeSmokePassed != nil)",
                category: .deployment
            )
            if let luaRuntimeSmokePassed = result.luaRuntimeSmokePassed {
                settings.set(luaRuntimeSmokePassed, forKey: "rime_ice_lua_smoke_passed")
                settings.set(Int(Date().timeIntervalSince1970), forKey: "rime_ice_lua_smoke_timestamp")
            }
            if result.succeeded {
                guard
                    let librimeVersion = RimeDeploymentIdentity.normalizedVersion(
                        from: result.librimeVersion
                    )
                else {
                    Logger.shared.error(
                        "deployRimeConfig: missing librime identity; deployment remains pending",
                        category: .deployment
                    )
                    settings.set(false, forKey: "rime_deployed")
                    settings.set(true, forKey: "rime_needs_deploy")
                    settings.set(false, forKey: "rime_deploying")
                    settings.synchronize()
                    return false
                }
                Logger.shared.info(
                    "deployRimeConfig: 部署成功 ✓ librime=\(librimeVersion)",
                    category: .deployment
                )
                let hasNewerSwitchIntent =
                    settings.bool(forKey: RimeShuangpinDeploymentIntent.pendingDeployKey)
                    && settings.string(forKey: RimeShuangpinDeploymentIntent.generationKey) != switchIntentGeneration
                settings.set(!hasNewerSwitchIntent, forKey: "rime_deployed")
                settings.set(hasNewerSwitchIntent, forKey: "rime_needs_deploy")
                settings.set(false, forKey: "rime_deploying")
                settings.set(false, forKey: RimeFuzzyPinyinSettings.pendingDeployKey)
                settings.set(false, forKey: RimeUserDictionarySettings.pendingDeployKey)
                settings.set(false, forKey: RimeAdvancedInputSettings.pendingDeployKey)
                if hasNewerSwitchIntent {
                    Logger.shared.warning(
                        "deployRimeConfig: success retained newer schema-switch deployment intent",
                        category: .deployment
                    )
                } else {
                    settings.set(false, forKey: RimeShuangpinDeploymentIntent.pendingDeployKey)
                    settings.removeObject(forKey: RimeShuangpinDeploymentIntent.generationKey)
                }
                settings.set(
                    currentFuzzyPinyinSettings().deploymentSignature(activeSchemaID: "all"),
                    forKey: RimeFuzzyPinyinSettings.deployedSignatureKey
                )
                settings.set(
                    currentUserDictionarySettings().deploymentSignature(),
                    forKey: RimeUserDictionarySettings.deployedSignatureKey
                )
                settings.set(
                    currentAdvancedInputSettings().deploymentSignature(
                        activeSchemaID: activeSchemaIDForDeployment,
                        supportedFeatures: supportedAdvancedInputFeatures(for: activeSchemaIDForDeployment)
                    ),
                    forKey: RimeAdvancedInputSettings.deployedSignatureKey
                )
                // RIME-PERF-107-SWITCH-SKIP-001 (`P-A`): remember the exact
                // input signature this generation was built from, so a later
                // switch back can skip the full recompile when nothing changed.
                if !hasNewerSwitchIntent {
                    let signatureKey = Self.deployedSignatureKey(
                        for: activeSchemaIDForDeployment)
                    if let signature = currentDeploymentSignature(
                        for: activeSchemaIDForDeployment)
                    {
                        settings.set(signature, forKey: signatureKey)
                    } else {
                        settings.removeObject(forKey: signatureKey)
                    }
                }
                settings.synchronize()

                let smokeStarted = CFAbsoluteTimeGetCurrent()
                if wanxiangNineKeyInstalled {
                    let check = WanxiangT9DeploymentSupport.recheckCompiled(
                        sharedDataURL: directories.sharedDataURL,
                        userDataURL: directories.userDataURL
                    )
                    Logger.shared.info(
                        "deployRimeConfig: \(WanxiangT9DeploymentSupport.logText(check.step))",
                        category: .deployment
                    )
                }
                if lunaPinyinFilesExist(in: directories.sharedDataURL) {
                    let check = LunaT9ProductionDeploymentSupport.recheckCompiled(
                        sharedDataURL: directories.sharedDataURL,
                        userDataURL: directories.userDataURL
                    )
                    Logger.shared.info(
                        "deployRimeConfig: \(LunaT9ProductionDeploymentSupport.logText(check.step))",
                        category: .deployment
                    )
                }
                if let ms = DiagnosticEvent.firstKeyMilliseconds(
                    fromSeconds: CFAbsoluteTimeGetCurrent() - smokeStarted
                ) {
                    stageMilliseconds[.smoke] = ms
                }

                if publishNineKeyReadiness {
                    let publishStarted = CFAbsoluteTimeGetCurrent()
                    _ = publishIndependentNineKeyReadiness(
                        sharedDataURL: directories.sharedDataURL,
                        userDataURL: directories.userDataURL,
                        pendingSchemaID: pendingSchemaID,
                        suppressSchemaIDs: suppressWanxiangNineKeyMarker
                            ? [WanxiangT9DeploymentSupport.schemaID] : []
                    )
                    if let ms = DiagnosticEvent.firstKeyMilliseconds(
                        fromSeconds: CFAbsoluteTimeGetCurrent() - publishStarted
                    ) {
                        stageMilliseconds[.publish] = ms
                    }
                }
                return true
            } else {
                Logger.shared.error("deployRimeConfig: 部署失败，请在主 App 中重试", category: .deployment)
                settings.set(false, forKey: "rime_deployed")
                settings.set(true, forKey: "rime_needs_deploy")
                settings.set(false, forKey: "rime_deploying")
            }
        } catch {
            Logger.shared.error("deployRimeConfig: deployment service failed", category: .deployment)
            settings.set(false, forKey: "rime_deployed")
            settings.set(true, forKey: "rime_needs_deploy")
            settings.set(false, forKey: "rime_deploying")
        }

        settings.synchronize()
        return false
    }

    /// Main-App-only emission of closed deploy-stage duration fields. Never
    /// blocks deploy control flow; journal drops remain invisible to callers.
    private func emitDeployStageTimers(_ timings: [DiagnosticEvent.DeployStage: Int]) {
        let fields: [DiagnosticEvent.Field] = DiagnosticEvent.DeployStage.allCases.compactMap { stage in
            guard let milliseconds = timings[stage] else { return nil }
            return .duration(stage.durationMetric, milliseconds)
        }
        guard !fields.isEmpty else { return }
        SchemaSwitchDiagnostics.live.runtime.record(
            code: .deployStageTimed,
            level: .info,
            category: .deployment,
            fields: fields
        )
    }

    /// After a shared deploy: per installed family, rewrite check, select+smoke, marker.
    /// Opens the engine only when that family's compiled schema is already on disk.
    /// Returns whether the user route was restored; failure forces 26-key.
    @discardableResult
    func publishIndependentNineKeyReadiness(
        sharedDataURL: URL,
        userDataURL: URL,
        pendingSchemaID: String? = nil,
        schemes: [NineKeyScheme]? = nil,
        suppressSchemaIDs: Set<String> = []
    ) -> Bool {
        let ordered = schemes ?? NineKeySchemeRegistry.entries
        var openedEngine = false
        var publishFailed = false
        let priorReceipt = NineKeyFamilySmokeFingerprint.loadReceipt(sharedDataURL: sharedDataURL)
        for scheme in ordered where nineKeyFamilyInstalled(scheme, pendingSchemaID: pendingSchemaID) {
            if suppressSchemaIDs.contains(scheme.schemaID) { continue }
            // Missing compiled output: leave unready (historical soft skip).
            // Dirty/corrupt compiled output: fail publish and clear any receipt,
            // even when a previous fingerprint would otherwise have matched.
            let compiledPresent = NineKeyFamilySmokeFingerprint.hasCompiledArtifact(
                scheme: scheme,
                sharedDataURL: sharedDataURL,
                userDataURL: userDataURL
            )
            let compiledClean = nineKeyCompiledSchemaIsClean(
                scheme,
                sharedDataURL: sharedDataURL,
                userDataURL: userDataURL
            )
            guard compiledPresent, compiledClean else {
                if compiledPresent && !compiledClean {
                    publishFailed = true
                    NineKeyFamilySmokeFingerprint.clearSchema(
                        scheme.schemaID,
                        sharedDataURL: sharedDataURL
                    )
                }
                continue
            }
            guard
                let generationFingerprint = NineKeyFamilySmokeFingerprint.fingerprint(
                    scheme: scheme,
                    sharedDataURL: sharedDataURL,
                    userDataURL: userDataURL
                )
            else {
                publishFailed = true
                continue
            }
            let upstreamFamily = scheme.familyID == "rime_ice" ? "rime_ice" : scheme.familyID
            if priorReceipt.bySchemaID[scheme.schemaID] == generationFingerprint {
                // Same verified generation: skip family smoke; restore marker from
                // that generation's prior verify (never infer on failure/corruption).
                guard
                    let markerFingerprint = T9DeploymentSupport.resourceFingerprint(
                        schemaID: scheme.schemaID,
                        sharedDataURL: sharedDataURL
                    )
                else {
                    publishFailed = true
                    continue
                }
                T9DeploymentSupport.writeMatchedReadiness(
                    schemaID: scheme.schemaID,
                    fingerprint: markerFingerprint,
                    upstreamVersion: installedVersion(for: upstreamFamily),
                    settings: settings
                )
                continue
            }

            let input = NineKeySchemeRegistry.smokeInput(for: scheme.schemaID) ?? ""
            openedEngine = true
            let smoked =
                NineKeyPublishSmoke.override?(
                    sharedDataURL.path,
                    userDataURL.path,
                    scheme.schemaID,
                    input
                )
                ?? RimeT9SmokeProbe.verify(
                    sharedDataDir: sharedDataURL.path,
                    userDataDir: userDataURL.path,
                    schemaID: scheme.schemaID,
                    input: input
                )
            guard smoked else {
                publishFailed = true
                NineKeyFamilySmokeFingerprint.clearSchema(
                    scheme.schemaID,
                    sharedDataURL: sharedDataURL
                )
                continue
            }
            guard
                let markerFingerprint = T9DeploymentSupport.resourceFingerprint(
                    schemaID: scheme.schemaID,
                    sharedDataURL: sharedDataURL
                )
            else {
                publishFailed = true
                continue
            }
            T9DeploymentSupport.writeMatchedReadiness(
                schemaID: scheme.schemaID,
                fingerprint: markerFingerprint,
                upstreamVersion: installedVersion(for: upstreamFamily),
                settings: settings
            )
            NineKeyFamilySmokeFingerprint.recordVerified(
                schemaID: scheme.schemaID,
                fingerprint: generationFingerprint,
                sharedDataURL: sharedDataURL
            )
        }
        if publishFailed && !openedEngine {
            return false
        }
        guard openedEngine else { return !publishFailed }
        let restored = restoreNineKeyEngineRoute(sharedDataURL: sharedDataURL, userDataURL: userDataURL)
        if !restored {
            T9DeploymentSupport.persistLayout(.twentySixKey, settings: settings)
        }
        return restored && !publishFailed
    }

    func lunaPinyinFilesExist(in sharedDataURL: URL? = nil) -> Bool {
        let directory = sharedDataURL ?? (try? archiveInstaller.runtimeDirectories())?.sharedDataURL
        guard let directory else { return false }
        return FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("luna_pinyin.schema.yaml").path)
    }

    func nineKeyFamilyInstalled(
        _ scheme: NineKeyScheme,
        pendingSchemaID: String? = nil,
        sharedDataURL: URL? = nil
    ) -> Bool {
        switch scheme.familyID {
        case "rime_ice":
            return rimeIceFilesExist()
        case "wanxiang":
            return settings.bool(forKey: "wanxiang_installed") || pendingSchemaID == "wanxiang"
        case "luna_pinyin":
            return lunaPinyinFilesExist(in: sharedDataURL)
        default:
            return false
        }
    }

    func nineKeyCompiledSchemaIsClean(
        _ scheme: NineKeyScheme,
        sharedDataURL: URL,
        userDataURL: URL
    ) -> Bool {
        if scheme.familyID == "wanxiang" {
            return WanxiangT9DeploymentSupport.rewriteCheckPassed(
                sharedDataURL: sharedDataURL,
                userDataURL: userDataURL
            )
        }
        if scheme.familyID == "luna_pinyin" {
            return LunaT9ProductionDeploymentSupport.rewriteCheckPassed(
                sharedDataURL: sharedDataURL,
                userDataURL: userDataURL
            )
        }
        let userBuild = userDataURL.appendingPathComponent("build/\(scheme.schemaFileName)")
        let sharedBuild = sharedDataURL.appendingPathComponent("build/\(scheme.schemaFileName)")
        let loaded = FileManager.default.fileExists(atPath: userBuild.path) ? userBuild : sharedBuild
        guard FileManager.default.fileExists(atPath: loaded.path),
            let text = try? String(contentsOf: loaded, encoding: .utf8)
        else { return false }
        if text.contains("t9_processor") { return false }
        return !T9SchemaForceGCInspector.forceGCTranslatorPresent(inYAML: text)
    }

    func registeredNineKeyRouteInputs(sharedDataURL: URL?) -> (
        readinessBySchema: [String: Bool], installedFamilies: Set<String>
    ) {
        var readinessBySchema: [String: Bool] = [:]
        var installedFamilies = Set<String>()
        for scheme in NineKeySchemeRegistry.entries {
            let fingerprint = sharedDataURL.flatMap {
                T9DeploymentSupport.resourceFingerprint(schemaID: scheme.schemaID, sharedDataURL: $0)
            }
            let marker = T9DeploymentSupport.loadMarker(schemaID: scheme.schemaID, settings: settings)
            readinessBySchema[scheme.schemaID] = NineKeyReadiness.isMatched(
                schemaID: scheme.schemaID,
                marker: marker,
                fingerprint: fingerprint
            )
            if nineKeyFamilyInstalled(scheme, sharedDataURL: sharedDataURL) {
                installedFamilies.insert(scheme.familyID)
            }
        }
        return (readinessBySchema, installedFamilies)
    }

    func registeredRuntimeSelection(sharedDataURL: URL?) -> RimeRuntimeSelection {
        ensureLayoutSchemeBindingsMigrated()
        let inputs = registeredNineKeyRouteInputs(sharedDataURL: sharedDataURL)
        let fingerprint = sharedDataURL.flatMap {
            T9DeploymentSupport.resourceFingerprint(sharedDataURL: $0)
        }
        return RimeRuntimeSelection.resolveRegistered(
            baseSchemaID: settings.string(forKey: "rime_active_schema") ?? activeSchemaID,
            layoutRawValue: settings.string(forKey: KeyboardLayoutSettingsKey.layoutStyle),
            readinessMarker: T9DeploymentSupport.loadMarker(settings: settings),
            onDiskFingerprint: fingerprint,
            schemeBinding26: schemeBinding26(),
            schemeBinding9: schemeBinding9(),
            readinessBySchema: inputs.readinessBySchema,
            installedFamilies: inputs.installedFamilies
        )
    }

    func restoreNineKeyEngineRoute(sharedDataURL: URL, userDataURL: URL) -> Bool {
        let selection = registeredRuntimeSelection(sharedDataURL: sharedDataURL)
        return RimeT9SmokeProbe.selectAndConfirm(
            sharedDataDir: sharedDataURL.path,
            userDataDir: userDataURL.path,
            schemaID: selection.effectiveSchemaID
        )
    }

    private func isActiveRimeDeployment(_ deploymentID: UUID) -> Bool {
        activeRimeDeploymentID == deploymentID && !Task.isCancelled
    }

    private func applyAdvancedInputPostProcessing(to sharedDataURL: URL) {
        let activeSchema = activeSchemaIDForDeployment
        guard activeSchema == "rime_ice" else { return }

        let schemaURL = sharedDataURL.appendingPathComponent("\(activeSchema).schema.yaml")
        let result = RimeAdvancedInputPostProcessor.apply(
            settings: currentAdvancedInputSettings(),
            supportedFeatures: supportedAdvancedInputFeatures(for: activeSchema),
            schemaURL: schemaURL
        )

        switch result.status {
        case .unchanged:
            Logger.shared.info(
                "deployRimeConfig: advanced input unchanged (\(activeSchema))",
                category: .deployment
            )
        case .restoredAllFeatures:
            Logger.shared.info(
                "deployRimeConfig: advanced input restored all features (\(activeSchema))",
                category: .deployment
            )
        case .disabledComponents(let names):
            Logger.shared.info(
                "deployRimeConfig: advanced input disabled components=\(names.joined(separator: "+"))",
                category: .deployment
            )
        case .missingSchema:
            Logger.shared.warning(
                "deployRimeConfig: advanced input skipped, schema file missing: \(activeSchema)",
                category: .deployment
            )
        case .noRestorableSource:
            Logger.shared.warning(
                "deployRimeConfig: advanced input skipped, no restorable source: \(activeSchema)",
                category: .deployment
            )
        }
    }

    private func applyFuzzyPinyinPostProcessing(to sharedDataURL: URL) {
        // Multi-scheme: patch every installed 26-key schema file present in shared,
        // not only `rime_active_schema`. Otherwise toggling fuzzy while 万象 is active
        // leaves 雾凇 without the managed block (and the reverse).
        let fuzzySettings = currentFuzzyPinyinSettings()
        let schemaIDs = fuzzyTargetSchemaIDs(sharedDataURL: sharedDataURL)
        guard !schemaIDs.isEmpty else {
            Logger.shared.warning(
                "deployRimeConfig: fuzzy pinyin skipped, no target schema files",
                category: .deployment
            )
            return
        }

        for schemaID in schemaIDs {
            // The official Luna source is immutable. Its fuzzy rules live in
            // luna_pinyin.custom.yaml, generated before deployment.
            guard schemaID != "luna_pinyin" else { continue }
            let schemaURL = sharedDataURL.appendingPathComponent("\(schemaID).schema.yaml")
            guard let originalYaml = try? String(contentsOf: schemaURL, encoding: .utf8) else {
                Logger.shared.warning(
                    "deployRimeConfig: fuzzy pinyin skipped, schema file missing: \(schemaID)",
                    category: .deployment
                )
                continue
            }

            let result = RimeFuzzyPinyinPostProcessor.apply(settings: fuzzySettings, to: originalYaml)
            guard result.yaml != originalYaml else {
                Logger.shared.info(
                    "deployRimeConfig: fuzzy pinyin unchanged (\(schemaID), status=\(result.status))",
                    category: .deployment
                )
                continue
            }

            do {
                try result.yaml.write(to: schemaURL, atomically: true, encoding: .utf8)
                Logger.shared.info(
                    "deployRimeConfig: fuzzy pinyin \(result.status) for \(schemaID)",
                    category: .deployment
                )
            } catch {
                Logger.shared.warning("deployRimeConfig: fuzzy pinyin write failed", category: .deployment)
            }
        }
    }

    /// Schemas that should receive the managed fuzzy algebra block on deploy.
    func fuzzyTargetSchemaIDs(sharedDataURL: URL) -> [String] {
        var ids = Set<String>()
        ids.insert(activeSchemaIDForDeployment)
        if let binding26 = settings.string(forKey: KeyboardLayoutSettingsKey.schemeBinding26),
            !binding26.isEmpty
        {
            ids.insert(binding26 == "t9" ? "rime_ice" : binding26)
        }
        // Always include installed downloadable letter schemes when their schema file exists.
        for entry in RimeSchemeCatalog.downloadableEntries {
            let id = entry.schemaID
            let url = sharedDataURL.appendingPathComponent("\(id).schema.yaml")
            if FileManager.default.fileExists(atPath: url.path) {
                ids.insert(id)
            }
        }
        let luna = sharedDataURL.appendingPathComponent("luna_pinyin.schema.yaml")
        if FileManager.default.fileExists(atPath: luna.path) {
            ids.insert("luna_pinyin")
        }
        return
            ids
            .map { $0 == "t9" ? "rime_ice" : $0 }
            .filter { schemaID in
                // Fog `t9` is already mapped to `rime_ice`. Other registered nine-key
                // schemas are not full-keyboard post-process targets.
                if let scheme = NineKeySchemeRegistry.scheme(schemaID), scheme.familyID != "rime_ice" {
                    return false
                }
                return RimeRuntimeSelection.isTwentySixKeyCapable(schemaID)
            }
            .sorted()
    }

    private var activeSchemaIDForDeployment: String {
        settings.string(forKey: "rime_active_schema") ?? "luna_pinyin"
    }

    private func currentFuzzyPinyinSettings() -> RimeFuzzyPinyinSettings {
        RimeFuzzyPinyinSettings(
            enabled: settings.object(forKey: RimeFuzzyPinyinSettings.enabledKey) as? Bool ?? false,
            zhZEnabled: settings.object(forKey: RimeFuzzyPinyinSettings.zhZKey) as? Bool ?? true,
            chCEnabled: settings.object(forKey: RimeFuzzyPinyinSettings.chCKey) as? Bool ?? true,
            shSEnabled: settings.object(forKey: RimeFuzzyPinyinSettings.shSKey) as? Bool ?? true,
            nLEnabled: settings.object(forKey: RimeFuzzyPinyinSettings.nLKey) as? Bool ?? true
        )
    }

    private func currentUserDictionarySettings() -> RimeUserDictionarySettings {
        RimeUserDictionarySettings(
            lunaPinyinEnabled: settings.object(
                forKey: RimeUserDictionarySettings.lunaPinyinEnabledKey
            ) as? Bool ?? true,
            rimeIceEnabled: settings.object(
                forKey: RimeUserDictionarySettings.rimeIceEnabledKey
            ) as? Bool ?? true
        )
    }

    private func currentAdvancedInputSettings() -> RimeAdvancedInputSettings {
        let featureValues = Dictionary(
            uniqueKeysWithValues: RimeAdvancedInputFeature.allCases.map { feature in
                (
                    feature,
                    settings.object(forKey: RimeAdvancedInputSettings.enabledKey(for: feature)) as? Bool ?? true
                )
            }
        )

        return RimeAdvancedInputSettings(
            masterEnabled: settings.object(forKey: RimeAdvancedInputSettings.masterEnabledKey) as? Bool ?? true,
            featureEnabled: featureValues
        )
    }

    /// Download and full deploy both pass the runtime user directory into prepare.
    /// A missing runtime directory keeps prepare's sibling fallback and is logged.
    func prepareWanxiangNineKeyDownloadSource(sharedDataURL: URL) throws {
        let source = sharedDataURL.appendingPathComponent(WanxiangT9DeploymentSupport.sourceFileName)
        guard FileManager.default.fileExists(atPath: source.path) else { return }
        let userDataURL = (try? archiveInstaller.runtimeDirectories())?.userDataURL
        if userDataURL == nil {
            Logger.shared.warning(
                "deployRimeConfig: wanxiang nine-key prepare has no runtime user directory",
                category: .deployment
            )
        }
        let prepared = WanxiangT9DeploymentSupport.prepare(
            sharedDataURL: sharedDataURL,
            userDataURL: userDataURL
        )
        for step in prepared.steps {
            Logger.shared.info(
                "deployRimeConfig: \(WanxiangT9DeploymentSupport.logText(step))",
                category: .deployment
            )
        }
        if prepared.failed {
            throw DownloadError.postProcessingFailed(prepared.steps.last?.reason ?? "rewriteFailed")
        }
    }

    private func supportedAdvancedInputFeatures(for schemaID: String) -> Set<RimeAdvancedInputFeature> {
        RimeSchemeCapabilityMatrix.profile(for: schemaID).supportsProductAdvancedInput
            ? Set(RimeAdvancedInputFeature.allCases)
            : []
    }
}

/// Q2/U5: per-family compiled + schema/dict fingerprint for nine-key publish smokes.
///
/// Readiness markers still use the existing schema-file fingerprint contract.
/// This receipt only decides whether a family smoke may be skipped; markers are
/// written only after a real verify for the current fingerprint generation, or
/// restored when that same verified generation is still on disk. Corruption
/// never restores a ready marker.
enum NineKeyFamilySmokeFingerprint {
    static let receiptFileName = ".nine-key-smoke-fingerprints.json"
    static let formatVersion = 1

    struct Receipt: Codable, Equatable, Sendable {
        var formatVersion: Int
        var bySchemaID: [String: String]
    }

    static func dictFileNames(for scheme: NineKeyScheme) -> [String] {
        switch scheme.familyID {
        case "rime_ice":
            return ["t9.dict.yaml", "rime_ice.dict.yaml"]
        case "wanxiang":
            return ["wanxiang.dict.yaml", "\(scheme.schemaID).dict.yaml"]
        case "luna_pinyin":
            return ["luna_pinyin.dict.yaml", "\(scheme.schemaID).dict.yaml"]
        default:
            return ["\(scheme.schemaID).dict.yaml"]
        }
    }

    /// P6b: `.reverse.bin` is included when present so a reverse-lookup artifact
    /// change cannot hide behind unchanged table/prism bytes.
    static func compiledArtifactNames(for scheme: NineKeyScheme) -> [String] {
        let id = scheme.schemaID
        return [
            "build/\(id).schema.yaml",
            "build/\(id).table.bin",
            "build/\(id).prism.bin",
            "build/\(id).reverse.bin",
        ]
    }

    /// P6b binding labels. They are not file paths, so they cannot collide with
    /// a hashed artifact; a vendor or plan change invalidates the receipt.
    static let vendorPinLabel = "vendor-pin"
    static let planRevisionLabel = "plan-revision"
    static let builtinPlanRevision = "builtin"

    static func planRevision(for scheme: NineKeyScheme) -> String {
        RimeSchemeCatalog.entry(for: scheme.familyID)?.installationPlan?.revision
            ?? builtinPlanRevision
    }

    /// Prefer user/build over shared/build when both exist (librime load order).
    static func resolvedCompiledURL(
        relativePath: String,
        sharedDataURL: URL,
        userDataURL: URL,
        fileManager: FileManager = .default
    ) -> URL? {
        let userURL = userDataURL.appendingPathComponent(relativePath)
        if fileManager.fileExists(atPath: userURL.path) { return userURL }
        let sharedURL = sharedDataURL.appendingPathComponent(relativePath)
        if fileManager.fileExists(atPath: sharedURL.path) { return sharedURL }
        return nil
    }

    static func fingerprint(
        scheme: NineKeyScheme,
        sharedDataURL: URL,
        userDataURL: URL,
        fileManager: FileManager = .default
    ) -> String? {
        var parts: [(String, Data)] = []
        let schemaURL = sharedDataURL.appendingPathComponent(scheme.schemaFileName)
        guard let schemaData = try? Data(contentsOf: schemaURL) else { return nil }
        parts.append((scheme.schemaFileName, schemaData))

        for name in dictFileNames(for: scheme) {
            let url = sharedDataURL.appendingPathComponent(name)
            if let data = try? Data(contentsOf: url) {
                parts.append((name, data))
            }
        }

        var sawCompiled = false
        for relative in compiledArtifactNames(for: scheme) {
            guard
                let url = resolvedCompiledURL(
                    relativePath: relative,
                    sharedDataURL: sharedDataURL,
                    userDataURL: userDataURL,
                    fileManager: fileManager
                ), let data = try? Data(contentsOf: url)
            else { continue }
            parts.append((relative, data))
            sawCompiled = true
        }
        // Compiled outputs are required in the fingerprint so a corrupt bin cannot
        // hide behind an unchanged schema/dict hash.
        guard sawCompiled else { return nil }

        parts.append((vendorPinLabel, Data(RimePrebuiltToolchain.vendorPin.utf8)))
        parts.append((planRevisionLabel, Data(planRevision(for: scheme).utf8)))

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

    static func loadReceipt(sharedDataURL: URL) -> Receipt {
        let url = sharedDataURL.appendingPathComponent(receiptFileName)
        guard let data = try? Data(contentsOf: url),
            let receipt = try? JSONDecoder().decode(Receipt.self, from: data),
            receipt.formatVersion == formatVersion
        else {
            return Receipt(formatVersion: formatVersion, bySchemaID: [:])
        }
        return receipt
    }

    static func saveReceipt(_ receipt: Receipt, sharedDataURL: URL) {
        var trimmed = receipt
        trimmed.formatVersion = formatVersion
        guard let data = try? JSONEncoder().encode(trimmed) else { return }
        try? data.write(
            to: sharedDataURL.appendingPathComponent(receiptFileName),
            options: .atomic
        )
    }

    static func hasCompiledArtifact(
        scheme: NineKeyScheme,
        sharedDataURL: URL,
        userDataURL: URL,
        fileManager: FileManager = .default
    ) -> Bool {
        compiledArtifactNames(for: scheme).contains { relative in
            resolvedCompiledURL(
                relativePath: relative,
                sharedDataURL: sharedDataURL,
                userDataURL: userDataURL,
                fileManager: fileManager
            ) != nil
        }
    }

    static func clearSchema(_ schemaID: String, sharedDataURL: URL) {
        var receipt = loadReceipt(sharedDataURL: sharedDataURL)
        receipt.bySchemaID.removeValue(forKey: schemaID)
        saveReceipt(receipt, sharedDataURL: sharedDataURL)
    }

    static func recordVerified(schemaID: String, fingerprint: String, sharedDataURL: URL) {
        guard !fingerprint.isEmpty else { return }
        var receipt = loadReceipt(sharedDataURL: sharedDataURL)
        receipt.bySchemaID[schemaID] = fingerprint
        saveReceipt(receipt, sharedDataURL: sharedDataURL)
    }
}

/// Nil in production. Tests substitute nine-key smoke without opening librime.
@MainActor
enum NineKeyPublishSmoke {
    static var override: ((String, String, String, String) -> Bool)?
}
