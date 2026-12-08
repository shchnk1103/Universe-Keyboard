import CryptoKit
import XCTest

@testable import Universe_Keyboard

/// Structure checks for the third-party licence catalogue.
///
/// The catalogue is the only machine-readable source of what ships with the
/// app, so every descriptor must be complete enough to render without a
/// fallback, and the identifiers must stay globally unique.
@MainActor
final class ThirdPartyLicenseCatalogTests: XCTestCase {
    private var allDescriptors: [ThirdPartyLicenseDescriptor] {
        ThirdPartyLicenseCatalog.downloadableSchemes + ThirdPartyLicenseCatalog.bundledContent
    }

    /// Pre-existing entries that still carry a plain-http URL.
    ///
    /// The catalogue must not be edited by this change (the packet freezes the
    /// existing descriptors), so the legacy value is recorded here instead of
    /// being silently tolerated: any *other* non-https scheme fails the test.
    private let legacyPlainHTTPIdentifiers: Set<String> = ["english-wordlist-scowl"]

    func testIdentifiersAreGloballyUnique() {
        let identifiers = allDescriptors.map(\.id)
        XCTAssertEqual(
            identifiers.count, Set(identifiers).count,
            "ids must be unique across downloadableSchemes and bundledContent")
    }

    func testRimeDoublePinyinIsBundled() throws {
        let descriptor = try XCTUnwrap(
            ThirdPartyLicenseCatalog.bundledContent.first { $0.id == "rime-double-pinyin" },
            "rime-double-pinyin must be a bundled component")
        XCTAssertEqual(descriptor.projectName, "双拼方案模板（rime-double-pinyin）")
        XCTAssertEqual(descriptor.licenseName, "GPL-3.0")
        XCTAssertEqual(
            descriptor.sourceURL?.absoluteString,
            "https://github.com/rime/rime-double-pinyin")
        XCTAssertEqual(
            descriptor.licenseURL?.absoluteString,
            "https://github.com/rime/rime-double-pinyin/blob/master/LICENSE")
    }

    func testEveryDescriptorIsFullyPopulated() {
        for descriptor in allDescriptors {
            XCTAssertFalse(descriptor.id.isEmpty, "id must not be empty")
            XCTAssertFalse(descriptor.projectName.isEmpty, "\(descriptor.id): name")
            XCTAssertFalse(descriptor.licenseName.isEmpty, "\(descriptor.id): license")
            XCTAssertFalse(descriptor.attribution.isEmpty, "\(descriptor.id): attribution")
            XCTAssertFalse(descriptor.usageNote.isEmpty, "\(descriptor.id): usage")
            XCTAssertFalse(descriptor.summaryItems.isEmpty, "\(descriptor.id): summary")
            XCTAssertFalse(descriptor.offlineDocuments.isEmpty, "\(descriptor.id): documents")
            XCTAssertFalse(descriptor.acceptanceRevision.isEmpty, "\(descriptor.id): revision")
            for document in descriptor.offlineDocuments {
                XCTAssertFalse(document.title.isEmpty, "\(descriptor.id): document title")
            }
        }
    }

    func testEveryDescriptorUsesSecureURLs() {
        var plainHTTP: [String] = []
        for descriptor in allDescriptors {
            for url in [descriptor.sourceURL, descriptor.licenseURL] {
                // Disclosure URLs are optional (BUG-105-APP-LAUNCH-CRASH-001 P1); an entry
                // that fails to parse counts as a missing link, not a secure one.
                if url?.scheme != "https" {
                    plainHTTP.append(descriptor.id)
                }
            }
        }
        XCTAssertEqual(
            Set(plainHTTP), legacyPlainHTTPIdentifiers,
            "only the recorded legacy entry may use a non-https scheme")
    }

    func testEveryNoticeDocumentResourceNameIsValid() {
        for descriptor in allDescriptors {
            for document in descriptor.offlineDocuments {
                XCTAssertFalse(
                    document.resourceName.isEmpty,
                    "\(descriptor.id): resource name must not be empty")
                XCTAssertFalse(
                    document.resourceName.hasSuffix(".txt"),
                    "\(descriptor.id): resource names carry no extension")
            }
        }
    }

    func testRimeDoublePinyinShipsBothDocuments() throws {
        let descriptor = try XCTUnwrap(
            ThirdPartyLicenseCatalog.bundledContent.first { $0.id == "rime-double-pinyin" })
        let names = descriptor.offlineDocuments.map(\.resourceName)
        XCTAssertEqual(
            names,
            ["RIME-DOUBLE-PINYIN-GPL-3.0", "RIME-DOUBLE-PINYIN-AUTHORS"])
    }

    // MARK: - Offline notice bytes

    private func noticeURL(_ resourceName: String) throws -> URL {
        try XCTUnwrap(
            Bundle.main.url(
                forResource: resourceName,
                withExtension: "txt",
                subdirectory: "ThirdPartyLicenses"
            )
                ?? Bundle.main.url(forResource: resourceName, withExtension: "txt"),
            "Missing bundled notice: \(resourceName).txt")
    }

    private func noticeText(_ resourceName: String) throws -> String {
        try String(contentsOf: try noticeURL(resourceName), encoding: .utf8)
    }

    func testEveryNoticeDocumentResolvesToNonEmptyBundledText() throws {
        for descriptor in allDescriptors {
            for document in descriptor.offlineDocuments {
                XCTAssertFalse(
                    try noticeText(document.resourceName)
                        .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    "Bundled notice must be non-empty UTF-8: \(document.resourceName).txt")
            }
        }
    }

    // MARK: - English wordlist upstreams (english_wordlist_v2)

    func testSCOWLIsCreditedAsTheBandSource() throws {
        let descriptor = try XCTUnwrap(
            ThirdPartyLicenseCatalog.bundledContent.first { $0.id == "english-wordlist-scowl" },
            "bundledContent must credit SCOWL as an English wordlist upstream source")
        XCTAssertEqual(descriptor.licenseName, "MIT-class")
        XCTAssertTrue(descriptor.projectName.contains("SCOWL"))
        XCTAssertTrue(descriptor.usageNote.contains("2020.12.07"))
        XCTAssertTrue(descriptor.usageNote.contains("english_wordlist_v2"))
        XCTAssertEqual(
            descriptor.offlineDocuments.map(\.resourceName),
            ["SCOWL-2020.12.07-MIT-CLASS"])
        XCTAssertTrue(
            try noticeText("SCOWL-2020.12.07-MIT-CLASS")
                .contains("Permission to use, copy, modify, distribute and sell these word"))
    }

    func testFrequencyWordsIsCreditedAsTheRankingSource() throws {
        let descriptor = try XCTUnwrap(
            ThirdPartyLicenseCatalog.bundledContent.first {
                $0.id == "english-wordlist-frequencywords"
            },
            "bundledContent must credit FrequencyWords as the English wordlist ranking source")
        XCTAssertEqual(descriptor.licenseName, "MIT")
        XCTAssertTrue(descriptor.projectName.contains("FrequencyWords"))
        XCTAssertTrue(descriptor.usageNote.contains("en_50k.txt"))
        XCTAssertTrue(descriptor.usageNote.contains("english_wordlist_v2"))
        XCTAssertEqual(
            descriptor.sourceURL?.absoluteString,
            "https://github.com/hermitdave/FrequencyWords")
        XCTAssertTrue(
            descriptor.licenseURL?.absoluteString.contains(
                "525f9b560de45753a5ea01069454e72e9aa541c6") ?? false,
            "the licence URL must pin the upstream commit")
        XCTAssertEqual(
            descriptor.offlineDocuments.map(\.resourceName),
            ["FREQUENCYWORDS-MIT"])
    }

    func testFrequencyWordsNoticeIsTheVerbatimMITText() throws {
        let text = try noticeText("FREQUENCYWORDS-MIT")

        XCTAssertEqual(
            try SHA256.hash(data: Data(contentsOf: try noticeURL("FREQUENCYWORDS-MIT")))
                .map { String(format: "%02x", $0) }.joined(),
            "e08d916cc953f85f7dfa0df530f6d7931f14ce804d053602662d8649b5fac829",
            "FREQUENCYWORDS-MIT.txt must stay byte-identical to the upstream LICENSE")
        XCTAssertTrue(text.hasPrefix("MIT License\n\nCopyright (c) 2016 Hermit Dave\n"))
        XCTAssertTrue(
            text.contains(
                "The above copyright notice and this permission notice shall be included in all\n"
                    + "copies or substantial portions of the Software."))
        XCTAssertTrue(
            text.contains(
                "IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,"))
        XCTAssertTrue(text.hasSuffix("SOFTWARE.\n"))
    }

    func testMobyIsCreditedAsTheTierBSource() throws {
        let descriptor = try XCTUnwrap(
            ThirdPartyLicenseCatalog.bundledContent.first { $0.id == "english-wordlist-moby" },
            "bundledContent must credit Moby Words II as an English wordlist upstream source")
        XCTAssertEqual(descriptor.licenseName, "Public Domain")
        XCTAssertTrue(descriptor.projectName.contains("Moby"))
        XCTAssertTrue(descriptor.usageNote.contains("english_wordlist_v2"))
        XCTAssertEqual(
            descriptor.offlineDocuments.map(\.resourceName),
            ["MOBY-WORDS-II-PUBLIC-DOMAIN"])
    }
}
