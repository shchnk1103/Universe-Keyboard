import UIKit
import XCTest

@testable import Universe_Keyboard

final class AppSwitchChromeTests: XCTestCase {
    @MainActor
    func testOnTintFollowsLabelInBothAppearances() {
        XCTAssertEqual(AppSwitchChrome.onTintColor(isDark: false), UIColor.label)
        XCTAssertEqual(AppSwitchChrome.onTintColor(isDark: true), UIColor.label)
    }

    func testLightModeThumbStaysWhiteWhetherOnOrOff() {
        XCTAssertEqual(AppSwitchChrome.thumbTintColor(isOn: true, isDark: false), .white)
        XCTAssertEqual(AppSwitchChrome.thumbTintColor(isOn: false, isDark: false), .white)
    }

    func testDarkModeOnThumbIsBlack() {
        XCTAssertEqual(AppSwitchChrome.thumbTintColor(isOn: true, isDark: true), .black)
    }

    func testDarkModeOffThumbStaysWhite() {
        XCTAssertEqual(AppSwitchChrome.thumbTintColor(isOn: false, isDark: true), .white)
    }
}
