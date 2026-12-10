import CryptoKit
import Foundation
import Security

/// PASTE-BAR-B-CODE-001 (design K1): encrypted, single-record persistence for
/// the clipboard preview.
///
/// The envelope keeps only non-content metadata in clear (changeCount, state,
/// timestamp, algorithm). The preview text itself is sealed with ChaChaPoly and
/// stored as one base64 `combined` box. The 32-byte key lives in the Keychain
/// under a service shared by the App and the Keyboard Extension via
/// `keychain-access-groups`.
///
/// Content at rest exists only between a successful read and the next paste,
/// dismiss or TTL expiry — those transitions keep the record but drop the
/// ciphertext.
nonisolated struct PastePreviewEnvelope: Codable, Equatable {
    enum State: String, Codable {
        case ready
        case dismissed
        case pasted
    }

    var v: Int
    var changeCount: Int
    var state: State
    var savedAt: Date
    var alg: String
    /// ChaChaPoly combined box (nonce + ciphertext + tag), present only while
    /// `state == .ready`.
    var combined: Data?

    static let currentVersion = 1
    static let algorithm = "chacha20-poly1305"
}

/// Result of a hydrate attempt. Only `.ready` carries text.
nonisolated enum HydratedPastePreview: Equatable {
    case none
    case suppressed
    case ready(changeCount: Int, text: String, savedAt: Date)
}

/// Injected so the session can stay unit-testable without a container or key.
nonisolated protocol PastePreviewPersisting: AnyObject {
    func hydrate(now: Date, suppressedChangeCount: Int?) -> HydratedPastePreview
    func persistReady(changeCount: Int, text: String, now: Date)
    func markPasted(changeCount: Int, now: Date)
    func markDismissed(changeCount: Int, now: Date)
    func clearExpired(now: Date)
}

/// Default no-op so tests and hosts without a container behave exactly like
/// the pre-persistence session.
nonisolated final class NoopPastePreviewPersistence: PastePreviewPersisting {
    func hydrate(now: Date, suppressedChangeCount: Int?) -> HydratedPastePreview { .none }
    func persistReady(changeCount: Int, text: String, now: Date) {}
    func markPasted(changeCount: Int, now: Date) {}
    func markDismissed(changeCount: Int, now: Date) {}
    func clearExpired(now: Date) {}
}

/// Supplies the ChaChaPoly key. Production reads/creates it in the Keychain;
/// tests inject a fixed in-memory key.
nonisolated protocol PastePreviewKeyProviding {
    func key() -> SymmetricKey?
}

/// K1 key provider: 32 random bytes in `kSecClassGenericPassword`.
nonisolated struct KeychainPastePreviewKeyProvider: PastePreviewKeyProviding {
    static let service = "com.DoubleShy0N.Universe-Keyboard.preview"
    static let account = "preview-key-v1"
    /// Entitlement identifier shared by App and Extension. Both targets list
    /// exactly this one `keychain-access-groups` entry, so it becomes the
    /// process default group — no `kSecAttrAccessGroup` (which would need the
    /// runtime Team ID prefix) is required.
    static let sharedGroupIdentifier = "com.DoubleShy0N.Universe-Keyboard"

    func key() -> SymmetricKey? {
        if let existing = read() { return existing }
        return create()
    }

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account,
        ]
    }

    private func read() -> SymmetricKey? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
            let data = result as? Data, data.count == 32
        else { return nil }
        return SymmetricKey(data: data)
    }

    private func create() -> SymmetricKey? {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            return nil
        }
        let data = Data(bytes)
        var query = baseQuery()
        // After first unlock is enough: the keyboard only runs while the device
        // is in use; this device only keeps iCloud/backup copies out of play.
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        query[kSecValueData as String] = data
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess || status == errSecDuplicateItem else { return nil }
        return SymmetricKey(data: data)
    }
}

/// K1 persistence: envelope at `<container>/Library/ClipboardPreview/preview.v1.json`.
nonisolated final class PastePreviewPersistence: PastePreviewPersisting {
    enum Constants {
        static let ttl: TimeInterval = 600
        static let directoryName = "ClipboardPreview"
        static let fileName = "preview.v1.json"
        static let associatedData = Data("universe-paste-preview/v1".utf8)
    }

    private let directoryURL: URL?
    private let keyProvider: PastePreviewKeyProviding
    private let now: () -> Date

    init(
        containerURL: URL?,
        keyProvider: PastePreviewKeyProviding = KeychainPastePreviewKeyProvider(),
        now: @escaping () -> Date = Date.init
    ) {
        self.directoryURL = containerURL?.appendingPathComponent(
            Constants.directoryName, isDirectory: true)
        self.keyProvider = keyProvider
        self.now = now
    }

    // MARK: - Paths

    private var recordURL: URL? {
        directoryURL?.appendingPathComponent(Constants.fileName, isDirectory: false)
    }

    private func ensureDirectory() -> URL? {
        guard let directoryURL else { return nil }
        if !FileManager.default.fileExists(atPath: directoryURL.path) {
            try? FileManager.default.createDirectory(
                at: directoryURL, withIntermediateDirectories: true)
        }
        return directoryURL
    }

    // MARK: - Envelope I/O

    private func loadEnvelope() -> PastePreviewEnvelope? {
        guard let recordURL, let data = try? Data(contentsOf: recordURL) else { return nil }
        return try? JSONDecoder.pastePreview.decode(PastePreviewEnvelope.self, from: data)
    }

    private func save(_ envelope: PastePreviewEnvelope) {
        guard let directory = ensureDirectory(), let recordURL else { return }
        guard let data = try? JSONEncoder.pastePreview.encode(envelope) else { return }
        // Atomic write with file protection; both are best-effort but the
        // protection level is the load-bearing half of the at-rest guarantee.
        try? data.write(to: recordURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: recordURL.path)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableURL = recordURL
        try? mutableURL.setResourceValues(values)
        _ = directory  // directory exists; nothing else to configure
    }

    private func deleteRecord() {
        guard let recordURL else { return }
        try? FileManager.default.removeItem(at: recordURL)
    }

    /// Drops the ciphertext while keeping the non-content state marker.
    private func dropCiphertext(changeCount: Int, state: PastePreviewEnvelope.State) {
        save(
            PastePreviewEnvelope(
                v: PastePreviewEnvelope.currentVersion,
                changeCount: changeCount,
                state: state,
                savedAt: now(),
                alg: PastePreviewEnvelope.algorithm,
                combined: nil
            ))
    }

    // MARK: - PastePreviewPersisting

    func hydrate(now: Date, suppressedChangeCount: Int?) -> HydratedPastePreview {
        guard let envelope = loadEnvelope() else { return .none }
        // BUG-107: a dismissed/pasted tombstone has no displayable content.
        // Return .none so the neutral entry appears; the explicit-tap read
        // path will compare the fresh changeCount against the suppress store
        // and decide whether to show or suppress.
        if envelope.state != .ready { return .none }
        guard now.timeIntervalSince(envelope.savedAt) <= Constants.ttl else {
            deleteRecord()
            return .none
        }
        if let suppressedChangeCount, suppressedChangeCount == envelope.changeCount {
            return .suppressed
        }
        guard let combined = envelope.combined,
            let key = keyProvider.key(),
            let box = try? ChaChaPoly.SealedBox(combined: combined),
            let opened = try? ChaChaPoly.open(box, using: key, authenticating: Constants.associatedData),
            let text = String(data: opened, encoding: .utf8), !text.isEmpty
        else {
            // Key or payload is unusable (e.g. provisioning miss): drop the
            // record rather than leaving undecryptable bytes around.
            deleteRecord()
            return .none
        }
        return .ready(changeCount: envelope.changeCount, text: text, savedAt: envelope.savedAt)
    }

    func persistReady(changeCount: Int, text: String, now: Date) {
        guard !text.isEmpty, let key = keyProvider.key(),
            let sealed = try? ChaChaPoly.seal(
                Data(text.utf8), using: key, authenticating: Constants.associatedData)
        else {
            // No key ⇒ no ciphertext. Keeping an empty `ready` record would be
            // misleading, so clear instead.
            deleteRecord()
            return
        }
        save(
            PastePreviewEnvelope(
                v: PastePreviewEnvelope.currentVersion,
                changeCount: changeCount,
                state: .ready,
                savedAt: now,
                alg: PastePreviewEnvelope.algorithm,
                combined: sealed.combined
            ))
    }

    func markPasted(changeCount: Int, now: Date) {
        dropCiphertext(changeCount: changeCount, state: .pasted)
    }

    func markDismissed(changeCount: Int, now: Date) {
        dropCiphertext(changeCount: changeCount, state: .dismissed)
    }

    func clearExpired(now: Date) {
        guard let envelope = loadEnvelope() else { return }
        if envelope.state == .ready,
            now.timeIntervalSince(envelope.savedAt) > Constants.ttl
        {
            deleteRecord()
        }
    }
}

extension JSONEncoder {
    nonisolated static var pastePreview: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

extension JSONDecoder {
    nonisolated static var pastePreview: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
