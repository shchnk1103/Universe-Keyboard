import Foundation
import KeyboardCore
import RimeBridge

/// Main-App bridge for the RimeBridge schema-switch anchor sink (REL-105-D3A).
/// Owns the App-side v1 journal runtime and installs it as the sink handler so
/// the anchors RimeBridge emits at the D3 observation points (materialize,
/// deployment trigger, skipped trigger) land on the journal instead of being
/// silently dropped. Diagnostics availability never participates in schema
/// switching: an uninstalled sink only means fewer journal events.
nonisolated final class SchemaSwitchDiagnostics: Sendable {
    static let live = SchemaSwitchDiagnostics()

    let runtime: DiagnosticsJournalRuntime

    init(
        runtime: DiagnosticsJournalRuntime? = nil,
        lifecycle: DiagnosticsProcessLifecycle = DiagnosticsAppLifecycle.shared
    ) {
        self.runtime =
            runtime
            ?? DiagnosticsJournalRuntime(
                origin: .mainApp,
                isMainAppWriter: true,
                rootURL: {
                    FileManager.default
                        .containerURL(
                            forSecurityApplicationGroupIdentifier: SchemaManager.appGroupID
                        )?
                        .appendingPathComponent("Diagnostics/v1", isDirectory: true)
                },
                isCategoryEnabled: Logger.isLiveCategoryEnabled,
                writerVersion: .pairedBuild
            )
        lifecycle.register(self.runtime)
    }

    /// Installs the shared live bridge onto the RimeBridge sink. Idempotent:
    /// each call replaces the handler, so repeated `RimeSettingsStore` inits
    /// are harmless. The closure captures the runtime directly — never the
    /// `live` singleton from inside its own initializer — so no static
    /// self-reference recursion is possible.
    static func installSharedSink() {
        RimeSchemaSwitchAnchorSink.shared.install { [runtime = live.runtime] payload, level in
            runtime.recordSchemaSwitch(payload, level: level, category: .config)
        }
    }
}
