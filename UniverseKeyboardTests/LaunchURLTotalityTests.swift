import Foundation
import XCTest

@testable import Universe_Keyboard

/// URL totality cover for BUG-105-APP-LAUNCH-CRASH-001 P1.
///
/// Force-unwrapped `URL(string:)!` literals trap the moment the catalog is first built,
/// which on a cold launch means "the app opens and closes". Every disclosure URL must parse
/// totally: a malformed literal yields `nil` and the view omits the row.
@MainActor
final class LaunchURLTotalityTests: XCTestCase {
    func testAppAboutContactURLsParse() {
        XCTAssertNotNil(AppAboutContact.icpFilingLookupURL)
        XCTAssertNotNil(AppAboutContact.xiaohongshuURL)
        XCTAssertEqual(AppAboutContact.icpFilingLookupURL?.host, "beian.miit.gov.cn")
        XCTAssertEqual(AppAboutContact.xiaohongshuURL?.host, "xhslink.cn")
    }

    func testAppAboutContactParsingIsTotalForMalformedInput() {
        XCTAssertNil(AppAboutContact.parseURL(""))
        XCTAssertNil(AppAboutContact.parseURL("\n\t "))
        // Totality means "no trap". Foundation either percent-encodes or rejects a hostile
        // literal; both outcomes are acceptable, a crash is not.
        for hostile in [
            "https://example.com/\u{0}",
            "://",
            "https://example.com/%ZZ",
            " https://example.com/a b ",
        ] {
            _ = AppAboutContact.parseURL(hostile)
        }
        XCTAssertEqual(
            AppAboutContact.parseURL("https://example.com/a%20b")?.absoluteString,
            "https://example.com/a%20b"
        )
    }

    func testEveryDisclosureURLEitherParsesOrIsAbsent() {
        let descriptors =
            ThirdPartyLicenseCatalog.downloadableSchemes + ThirdPartyLicenseCatalog.bundledContent
        XCTAssertFalse(descriptors.isEmpty, "the catalog must expose its disclosures")

        for descriptor in descriptors {
            for (label, url) in [("source", descriptor.sourceURL), ("license", descriptor.licenseURL)] {
                guard let url else {
                    XCTFail("\(descriptor.id): \(label) URL must be a parseable literal")
                    continue
                }
                XCTAssertFalse(url.absoluteString.isEmpty, "\(descriptor.id): \(label) must not be empty")
                XCTAssertNotNil(url.scheme, "\(descriptor.id): \(label) needs a scheme")
            }
        }
    }

    func testCatalogParsingHelperRejectsEmptyLiteralsAndNeverTraps() {
        XCTAssertNil(ThirdPartyLicenseCatalog.parseURL(""))
        XCTAssertNil(ThirdPartyLicenseCatalog.parseURL("   "))
        // Hostile literals must degrade, not trap; Foundation may percent-encode them.
        for hostile in ["https://example.com/\u{0}", "://", "https://example.com/%ZZ"] {
            _ = ThirdPartyLicenseCatalog.parseURL(hostile)
        }
        XCTAssertEqual(
            ThirdPartyLicenseCatalog.parseURL(" https://github.com/rime/rime-ice ")
                .map(\.absoluteString),
            "https://github.com/rime/rime-ice"
        )
    }

    func testDisclosureDescriptorSurvivesRoundTripWithMissingURLs() throws {
        // Codable is synthesised for the optional URLs; a record without them must still
        // decode so an older stored receipt cannot crash the About page.
        let encoded = try JSONEncoder().encode(
            ThirdPartyLicenseDescriptor(
                id: "test",
                projectName: "test",
                licenseName: "MIT",
                attribution: "attribution",
                usageNote: "usage",
                modificationNotice: nil,
                sourceURL: nil,
                licenseURL: nil,
                summaryItems: ["summary"],
                offlineDocuments: [ThirdPartyNoticeDocument(title: "title", resourceName: "RES")],
                acceptanceRevision: "revision"
            )
        )
        let decoded = try JSONDecoder().decode(ThirdPartyLicenseDescriptor.self, from: encoded)
        XCTAssertNil(decoded.sourceURL)
        XCTAssertNil(decoded.licenseURL)
        XCTAssertEqual(decoded.id, "test")
    }
}
