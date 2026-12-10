import CryptoKit
import KeyboardCore
import UIKit
import XCTest
import os

/// PASTE-BAR-B-CODE-001: the encrypted preview store must keep no plaintext at
/// rest, delete content on paste/dismiss/TTL, and the session must read the
/// pasteboard only after an explicit tap.
nonisolated final class PastePreviewPersistenceTests: XCTestCase {
    /// Fixed in-memory key so the tests never touch the Keychain.
    private struct FixedKeyProvider: PastePreviewKeyProviding {
        private let storage = SymmetricKey(data: Data(repeating: 0x5A, count: 32))
        func key() -> SymmetricKey? { storage }
    }

    private func makeContainer() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("paste-preview-persistence-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testPastePreviewPersistenceWritesNoPlaintext() throws {
        let container = try makeContainer()
        defer { try? FileManager.default.removeItem(at: container) }
        let sample = "SECRET-SAMPLE-文字-42"
        let persistence = PastePreviewPersistence(
            containerURL: container, keyProvider: FixedKeyProvider())

        persistence.persistReady(changeCount: 7, text: sample, now: Date())

        let recordURL =
            container
            .appendingPathComponent("ClipboardPreview", isDirectory: true)
            .appendingPathComponent("preview.v1.json")
        let raw = try Data(contentsOf: recordURL)
        XCTAssertFalse(String(decoding: raw, as: UTF8.self).contains(sample))

        // Metadata must be readable without the key.
        let envelope = try JSONDecoder.pastePreview.decode(PastePreviewEnvelope.self, from: raw)
        XCTAssertEqual(envelope.changeCount, 7)
        XCTAssertEqual(envelope.state, .ready)
        XCTAssertNotNil(envelope.combined)

        // And the same record hydrates back to the text with the key.
        XCTAssertEqual(
            persistence.hydrate(now: Date(), suppressedChangeCount: nil),
            .ready(changeCount: 7, text: sample, savedAt: envelope.savedAt)
        )
    }

    func testPastePreviewPersistenceTTLAndDeleteOnPaste() throws {
        let container = try makeContainer()
        defer { try? FileManager.default.removeItem(at: container) }
        var now = Date(timeIntervalSince1970: 1_000_000)
        let persistence = PastePreviewPersistence(
            containerURL: container, keyProvider: FixedKeyProvider(), now: { now })
        let recordURL =
            container
            .appendingPathComponent("ClipboardPreview", isDirectory: true)
            .appendingPathComponent("preview.v1.json")

        persistence.persistReady(changeCount: 3, text: "已读内容", now: now)
        guard case .ready = persistence.hydrate(now: now, suppressedChangeCount: nil) else {
            return XCTFail("fresh record must hydrate")
        }

        // Paste drops the ciphertext but keeps the state marker.
        persistence.markPasted(changeCount: 3, now: now)
        // BUG-107: tombstones return .none (no displayable content) so the
        // neutral entry appears; suppression is decided at read time.
        XCTAssertEqual(persistence.hydrate(now: now, suppressedChangeCount: nil), .none)
        let afterPaste = try Data(contentsOf: recordURL)
        let pasted = try JSONDecoder.pastePreview.decode(PastePreviewEnvelope.self, from: afterPaste)
        XCTAssertEqual(pasted.state, .pasted)
        XCTAssertNil(pasted.combined)

        // A new ready record expires after the 10-minute TTL.
        persistence.persistReady(changeCount: 4, text: "稍后再看", now: now)
        now = now.addingTimeInterval(PastePreviewPersistence.Constants.ttl + 1)
        XCTAssertEqual(persistence.hydrate(now: now, suppressedChangeCount: nil), .none)
        XCTAssertFalse(FileManager.default.fileExists(atPath: recordURL.path))
    }

    @MainActor
    func testAutoPreviewReadsOnAppearanceWithoutExplicitTapAndIsIdempotent() {
        final class CountingReader: ClipboardPreviewReading {
            private let calls = OSAllocatedUnfairLock<Int>(initialState: 0)
            var readCalls: Int { calls.withLock { $0 } }
            func read() -> ClipboardPreviewResult {
                calls.withLock { $0 += 1 }
                return .text(full: "样本", summary: "样本", isLink: false)
            }
            func changeCount() -> Int? { 11 }
        }
        let reader = CountingReader()
        let session = PasteToolbarSession()
        session.previewReader = reader
        session.isEligible = { true }
        session.probeSwitchEnabled = { true }
        session.probeFullAccess = { true }
        session.suppressStore = PastePreviewSuppressStore(defaults: nil)
        session.previewPersistence = NoopPastePreviewPersistence()
        session.commit = { _ in .inserted }

        // PASTE-BAR-AUTO-PREVIEW-001: appearance automatically reads once without explicit tap.
        session.noteAppearance()
        session.startPreviewIfNeeded()
        let deadline = Date().addingTimeInterval(2)
        while session.preview == .reading || reader.readCalls == 0, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertEqual(reader.readCalls, 1)

        // Calling requestExplicitLoad / startPreviewIfNeeded again for the same changeCount does not re-read.
        session.requestExplicitLoad()
        session.startPreviewIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(reader.readCalls, 1)
    }
}
