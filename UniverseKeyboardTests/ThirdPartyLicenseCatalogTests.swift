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
            descriptor.sourceURL.absoluteString,
            "https://github.com/rime/rime-double-pinyin")
        XCTAssertEqual(
            descriptor.licenseURL.absoluteString,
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
                if url.scheme != "https" {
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
}
