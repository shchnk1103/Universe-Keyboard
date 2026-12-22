import KeyboardCore
import UIKit
import XCTest

@testable import Universe_Keyboard

final class AppSwitchChromeTests: XCTestCase {
    @MainActor
    func testOnTintFollowsLabelInBothAppearances() {
        if AppSeasonalState.shared.isActive {
            let light = SeasonalTheme.pine
            let dark = SeasonalTheme.starGold
            XCTAssertEqual(
                AppSwitchChrome.onTintColor(isDark: false),
                UIColor(red: light.redUnit, green: light.greenUnit, blue: light.blueUnit, alpha: 1))
            XCTAssertEqual(
                AppSwitchChrome.onTintColor(isDark: true),
                UIColor(red: dark.redUnit, green: dark.greenUnit, blue: dark.blueUnit, alpha: 1))
        } else {
            XCTAssertEqual(AppSwitchChrome.onTintColor(isDark: false), UIColor.label)
            XCTAssertEqual(AppSwitchChrome.onTintColor(isDark: true), UIColor.label)
        }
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
