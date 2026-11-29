import XCTest

@testable import KeyboardCore

final class RimeShuangpinHostProvenanceTests: XCTestCase {
    func testProvenanceKeysArePerVariantAndStable() {
        XCTAssertEqual(
            RimeShuangpinHostProvenance.key(for: .flypy),
            "rime_shuangpin_host_provenance_flypy"
        )
        XCTAssertEqual(
            RimeShuangpinHostProvenance.key(for: .zrm),
            "rime_shuangpin_host_provenance_zrm"
        )
    }

    func testMissingAndInvalidProvenanceFailClosedToLuna() {
        XCTAssertEqual(
            RimeShuangpinHostProvenance.resolvedHost(
                for: .flypy,
                defaults: [:]
            ).fallbackSchemaID,
            "luna_pinyin"
        )
        XCTAssertEqual(
            RimeShuangpinHostProvenance.resolvedHost(
                for: .zrm,
                defaults: ["rime_shuangpin_host_provenance_zrm": "broken"]
            ).fallbackSchemaID,
            "luna_pinyin"
        )
    }

    func testValidLunaAndIceProvenanceResolveToTheirHosts() {
        XCTAssertEqual(
            RimeShuangpinHostProvenance.resolvedHost(
                for: .flypy,
                defaults: ["rime_shuangpin_host_provenance_flypy": "luna_pinyin"]
            ).fallbackSchemaID,
            "luna_pinyin"
        )
        XCTAssertEqual(
            RimeShuangpinHostProvenance.resolvedHost(
                for: .zrm,
                defaults: ["rime_shuangpin_host_provenance_zrm": "rime_ice"]
            ).fallbackSchemaID,
            "rime_ice"
        )
    }
}
