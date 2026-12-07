import XCTest

@testable import Universe_Keyboard

final class SchemeProvenancePresentationTests: XCTestCase {
    func testBuiltinAndDistributionShareTheSameRowTitles() {
        let builtin = SchemeProvenancePresentation.make(
            isDistributionBacked: false,
            installedVersion: nil,
            manifestVersion: "should-not-appear",
            source: Self.sampleSource,
            hasVerifiedReceipt: true
        )
        let distribution = SchemeProvenancePresentation.make(
            isDistributionBacked: true,
            installedVersion: "should-not-appear",
            manifestVersion: nil,
            source: nil,
            hasVerifiedReceipt: false
        )

        XCTAssertEqual(Self.expectedTitles, builtin.rows.map(\.title))
        XCTAssertEqual(Self.expectedTitles, distribution.rows.map(\.title))
        XCTAssertEqual(builtin.footer, SchemeProvenancePresentation.builtinFooter)
        XCTAssertEqual(distribution.footer, SchemeProvenancePresentation.distributionFooter)
    }

    func testBuiltinFillsHonestPlaceholdersAndIgnoresDistributionInputs() {
        let presentation = SchemeProvenancePresentation.make(
            isDistributionBacked: false,
            installedVersion: nil,
            manifestVersion: "2.0",
            source: Self.sampleSource,
            hasVerifiedReceipt: true
        )
        let values = Self.valueMap(presentation)

        XCTAssertEqual(values[SchemeProvenancePresentation.versionTitle], String(localized: "随 App 内置"))
        XCTAssertEqual(values[SchemeProvenancePresentation.sourceTitle], String(localized: "随 App 内置"))
        XCTAssertEqual(values[SchemeProvenancePresentation.urlTitle], String(localized: "不适用"))
        XCTAssertEqual(values[SchemeProvenancePresentation.upstreamTitle], String(localized: "不适用"))
        XCTAssertEqual(values[SchemeProvenancePresentation.archiveSizeTitle], String(localized: "不适用"))
        XCTAssertEqual(values[SchemeProvenancePresentation.archiveSHATitle], String(localized: "不适用"))
        XCTAssertEqual(values[SchemeProvenancePresentation.integrityTitle], String(localized: "不适用"))
        XCTAssertTrue(presentation.rows.allSatisfy { $0.style == .plain })
    }

    func testBuiltinUsesInstalledVersionWhenPresent() {
        let presentation = SchemeProvenancePresentation.make(
            isDistributionBacked: false,
            installedVersion: "0.99",
            manifestVersion: nil,
            source: nil,
            hasVerifiedReceipt: false
        )
        XCTAssertEqual(Self.valueMap(presentation)[SchemeProvenancePresentation.versionTitle], "0.99")
    }

    func testDistributionUnresolvedPlaceholdersDoNotDependOnSchemaID() {
        let presentation = SchemeProvenancePresentation.make(
            isDistributionBacked: true,
            installedVersion: "ignored",
            manifestVersion: nil,
            source: nil,
            hasVerifiedReceipt: false
        )
        let values = Self.valueMap(presentation)

        XCTAssertEqual(values[SchemeProvenancePresentation.versionTitle], String(localized: "未知"))
        XCTAssertEqual(values[SchemeProvenancePresentation.sourceTitle], String(localized: "下载时自动选择"))
        XCTAssertEqual(values[SchemeProvenancePresentation.urlTitle], String(localized: "下载完成后显示"))
        XCTAssertEqual(values[SchemeProvenancePresentation.upstreamTitle], String(localized: "下载完成后显示"))
        XCTAssertEqual(values[SchemeProvenancePresentation.archiveSizeTitle], String(localized: "下载完成后显示"))
        XCTAssertEqual(values[SchemeProvenancePresentation.archiveSHATitle], String(localized: "下载完成后显示"))
        XCTAssertEqual(values[SchemeProvenancePresentation.integrityTitle], String(localized: "下载后验证"))
    }

    func testDistributionVerifiedReceiptUsesSourceFields() {
        let source = Self.sampleSource
        let presentation = SchemeProvenancePresentation.make(
            isDistributionBacked: true,
            installedVersion: "ignored",
            manifestVersion: "2024.12",
            source: source,
            hasVerifiedReceipt: true
        )
        let values = Self.valueMap(presentation)
        let expectedSize = ByteCountFormatter.string(
            fromByteCount: source.expectedByteCount,
            countStyle: .file
        )

        XCTAssertEqual(values[SchemeProvenancePresentation.versionTitle], "2024.12")
        XCTAssertEqual(values[SchemeProvenancePresentation.sourceTitle], "GitHub")
        XCTAssertEqual(values[SchemeProvenancePresentation.urlTitle], source.downloadURL.absoluteString)
        XCTAssertEqual(values[SchemeProvenancePresentation.upstreamTitle], "abc123def")
        XCTAssertEqual(values[SchemeProvenancePresentation.archiveSizeTitle], expectedSize)
        XCTAssertEqual(values[SchemeProvenancePresentation.archiveSHATitle], source.archiveSHA256)
        XCTAssertEqual(values[SchemeProvenancePresentation.integrityTitle], String(localized: "SHA-256 已验证"))
        XCTAssertEqual(presentation.row(SchemeProvenancePresentation.urlTitle)?.style, .monospacedSelectable)
        XCTAssertEqual(presentation.row(SchemeProvenancePresentation.upstreamTitle)?.style, .monospacedSelectable)
        XCTAssertEqual(
            presentation.row(SchemeProvenancePresentation.archiveSHATitle)?.style,
            .monospacedSelectable
        )
    }

    func testFutureCatalogSchemeInheritsDistributionFillWithoutSchemaIDBranch() {
        let presentation = SchemeProvenancePresentation.make(
            isDistributionBacked: true,
            installedVersion: nil,
            manifestVersion: "1.0.0",
            source: nil,
            hasVerifiedReceipt: false
        )
        XCTAssertEqual(presentation.rows.count, 7)
        XCTAssertEqual(
            presentation.row(SchemeProvenancePresentation.versionTitle)?.value,
            "1.0.0"
        )
        XCTAssertEqual(
            presentation.row(SchemeProvenancePresentation.integrityTitle)?.value,
            String(localized: "下载后验证")
        )
    }

    private static let expectedTitles = [
        SchemeProvenancePresentation.versionTitle,
        SchemeProvenancePresentation.sourceTitle,
        SchemeProvenancePresentation.urlTitle,
        SchemeProvenancePresentation.upstreamTitle,
        SchemeProvenancePresentation.archiveSizeTitle,
        SchemeProvenancePresentation.archiveSHATitle,
        SchemeProvenancePresentation.integrityTitle,
    ]

    private static let sampleSource = RimeSchemeSourceVariant(
        id: "github",
        displayName: "GitHub",
        downloadURL: URL(string: "https://example.invalid/scheme.zip")!,
        upstreamRevision: "abc123def",
        expectedByteCount: 2_048_000,
        archiveSHA256: String(repeating: "ab", count: 32),
        allowedRedirectHosts: ["example.invalid"],
        stagedIdentityID: "staged"
    )

    private static func valueMap(_ presentation: SchemeProvenancePresentation) -> [String: String] {
        Dictionary(uniqueKeysWithValues: presentation.rows.map { ($0.title, $0.value) })
    }
}

extension SchemeProvenancePresentation {
    fileprivate func row(_ title: String) -> Row? {
        rows.first { $0.title == title }
    }
}
