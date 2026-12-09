import XCTest

@testable import Universe_Keyboard

final class AppAboutContactTests: XCTestCase {
    func testICPFilingDisplayText() {
        XCTAssertNil(AppAboutContact.icpFilingDisplayText(nil))
        XCTAssertNil(AppAboutContact.icpFilingDisplayText("  "))
        XCTAssertEqual(
            AppAboutContact.icpFilingDisplayText(" 浙ICP备2026000000号-1A "),
            "浙ICP备2026000000号-1A"
        )
    }

    func testICPFilingLookupURL() {
        // BUG-105-APP-LAUNCH-CRASH-001 P1: total parsing — the URL is optional, not force unwrapped.
        XCTAssertEqual(AppAboutContact.icpFilingLookupURL?.host, "beian.miit.gov.cn")
        XCTAssertEqual(AppAboutContact.icpFilingLookupURL?.scheme, "https")
    }

    func testParseURLIsTotal() {
        XCTAssertNil(AppAboutContact.parseURL(""))
        XCTAssertNil(AppAboutContact.parseURL("   "))
        XCTAssertEqual(
            AppAboutContact.parseURL("  https://beian.miit.gov.cn/ \n")?.host,
            "beian.miit.gov.cn"
        )
    }

    func testICPFilingNumberIsDisplayed() {
        XCTAssertEqual(
            AppAboutContact.icpFilingDisplayText(AppAboutContact.icpFilingNumber),
            "浙ICP备2026098735号"
        )
    }

    func testFeedbackMailSubjectIncludesVersionAndBuild() {
        XCTAssertEqual(
            AppAboutContact.feedbackMailSubject(version: "1.0", build: "55"),
            "Universe Keyboard 反馈 · 1.0 (Build 55)"
        )
    }

    func testFeedbackMailtoUsesLockedAddressAndPrefillsSubject() {
        let url = AppAboutContact.feedbackMailtoURL(version: "1.0", build: "55")
        XCTAssertEqual(url?.scheme, "mailto")
        XCTAssertEqual(url?.path, AppAboutContact.emailAddress)
        XCTAssertEqual(AppAboutContact.emailAddress, "doubleshy0n@gmail.com")
        let subject = URLComponents(url: url!, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == "subject" })?
            .value
        XCTAssertEqual(subject, "Universe Keyboard 反馈 · 1.0 (Build 55)")
    }

    func testXiaohongshuURLMatchesTheLockedShortLink() {
        XCTAssertEqual(
            AppAboutContact.xiaohongshuURL?.absoluteString,
            "https://xhslink.cn/o/7lEn4EM0BtP"
        )
    }

    func testTestFlightURLMatchesThePublicInvite() {
        XCTAssertEqual(
            AppAboutContact.testFlightURL?.absoluteString,
            "https://testflight.apple.com/join/t48JR3Q3"
        )
    }
}
