import Foundation
import KeyboardCore

private let runtimeDirectoriesAppGroupID = "group.com.DoubleShy0N.Universe-Keyboard"

/// Pure appearance-path re-resolve decision for Extension runtime directories.
/// When the first `viewDidLoad` resolution left the keyboard on the fake engine,
/// a later appearance can re-check App Group availability without writing files.
public enum RimeRuntimeAppearanceReResolve: Sendable {
    public static func shouldReResolve(
        pendingDirectoriesAreNil: Bool,
        hasActivatedVisibleRimeRuntime: Bool
    ) -> Bool {
        pendingDirectoriesAreNil && !hasActivatedVisibleRimeRuntime
    }

    /// Attempts a read-only directory resolve when the keyboard still has no
    /// pending runtime and has never activated the visible RIME engine.
    public static func resolvePendingDirectories(
        pendingDirectoriesAreNil: Bool,
        hasActivatedVisibleRimeRuntime: Bool,
        resolve: () -> (sharedDir: String, userDir: String)?
    ) -> (didAttempt: Bool, directories: (sharedDir: String, userDir: String)?) {
        guard
            shouldReResolve(
                pendingDirectoriesAreNil: pendingDirectoriesAreNil,
                hasActivatedVisibleRimeRuntime: hasActivatedVisibleRimeRuntime
            )
        else {
            return (false, nil)
        }
        return (true, resolve())
    }
}

extension RimeConfigManager {
    /// Resolves existing deployed runtime directories without writing files.
    ///
    /// Input-view presentation can use this method safely because missing
    /// resources are surfaced back to the main app instead of being generated
    /// while the user is waiting to type.
    public static func runtimeDirectories() -> (sharedDir: String, userDir: String)? {
        guard
            let containerURL = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: runtimeDirectoriesAppGroupID
            )
        else { return nil }

        let sharedDir = containerURL.appendingPathComponent("Rime/shared")
        let userDir = containerURL.appendingPathComponent("Rime/user")
        guard
            FileManager.default.fileExists(atPath: sharedDir.path),
            FileManager.default.fileExists(atPath: userDir.path)
        else { return nil }

        // The Extension consumes only a generation that the main App
        // authorized as one resource + overlay identity. This intentionally
        // avoids full-closure hashing on keyboard startup.
        do {
            let kind = try RimeBuiltinResourceInstaller().validateInstalledRuntimeAuthorization(
                rimeRoot: containerURL.appendingPathComponent("Rime", isDirectory: true),
                userDataURL: userDir
            )
            if kind == .priorGeneration {
                Logger.shared.info(
                    "RIME runtime prior-generation receipt accepted for read-only authorization",
                    category: .config
                )
            }
        } catch {
            Logger.shared.error("RIME runtime receipt authorization failed", category: .config)
            return nil
        }

        return (sharedDir.path, userDir.path)
    }
}
