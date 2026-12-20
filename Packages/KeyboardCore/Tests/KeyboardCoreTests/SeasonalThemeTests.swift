import Foundation
import XCTest

@testable import KeyboardCore

/// XMAS-SKIN-IMPL-177：节日窗口、三态求值与调色板的纯逻辑测试。
final class SeasonalThemeTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = SeasonalTheme.windowTimeZone
        return calendar
    }

    /// 按北京时间构造时刻；设备时区不参与。
    private func beijing(
        _ year: Int, _ month: Int, _ day: Int,
        _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0
    ) -> Date {
        calendar.date(
            from: DateComponents(
                year: year, month: month, day: day,
                hour: hour, minute: minute, second: second))!
    }

    // MARK: - 窗口边界

    func testWindowBoundariesForUnsetChoice() {
        XCTAssertFalse(SeasonalTheme.isEnabled(stored: .unset, at: beijing(2026, 12, 19, 23, 59, 59)))
        XCTAssertTrue(SeasonalTheme.isEnabled(stored: .unset, at: beijing(2026, 12, 20, 0, 0, 0)))
        XCTAssertTrue(SeasonalTheme.isEnabled(stored: .unset, at: beijing(2026, 12, 26, 23, 59, 59)))
        XCTAssertFalse(SeasonalTheme.isEnabled(stored: .unset, at: beijing(2026, 12, 27, 0, 0, 0)))
    }

    func testManualChoiceBeatsTheWindow() {
        XCTAssertFalse(SeasonalTheme.isEnabled(stored: .off, at: beijing(2026, 12, 22, 12, 0, 0)))
        XCTAssertTrue(SeasonalTheme.isEnabled(stored: .on, at: beijing(2026, 7, 4, 12, 0, 0)))
    }

    func testWindowIsYearIndependent() {
        XCTAssertTrue(SeasonalTheme.isEnabled(stored: .unset, at: beijing(2027, 12, 20, 0, 0, 0)))
        XCTAssertTrue(SeasonalTheme.isEnabled(stored: .unset, at: beijing(2027, 12, 26, 23, 59, 59)))
        XCTAssertFalse(SeasonalTheme.isEnabled(stored: .unset, at: beijing(2027, 12, 27, 0, 0, 0)))
    }

    func testWindowAlwaysUsesBeijingTime() {
        // 2026-12-20 00:00 北京时间 = 2026-12-19 16:00 UTC。默认判定为「开」；
        // 若真按设备时区（UTC）算就会落到 12-19，正是本测试要排除的行为。
        let instant = beijing(2026, 12, 20, 0, 0, 0)
        XCTAssertTrue(SeasonalTheme.isInWindow(instant))
        XCTAssertFalse(SeasonalTheme.isInWindow(instant, timeZone: TimeZone(identifier: "UTC")!))
        // 窗口最后一秒跨到 UTC 已是 12-26 15:59:59，仍在窗口内。
        let last = beijing(2026, 12, 26, 23, 59, 59)
        XCTAssertTrue(SeasonalTheme.isInWindow(last))
        XCTAssertTrue(SeasonalTheme.isInWindow(last, timeZone: TimeZone(identifier: "UTC")!))
    }

    // MARK: - 存储值解码（类型严格）

    func testChoiceDecodingIsStrict() {
        XCTAssertEqual(SeasonalTheme.choice(from: Optional<SettingsSnapshot>.none), .unset)
        XCTAssertEqual(SeasonalTheme.choice(from: true), .on)
        XCTAssertEqual(SeasonalTheme.choice(from: false), .off)
        // 非布尔一律「没有用户选择」，不是「关」。
        XCTAssertEqual(SeasonalTheme.choice(from: NSNumber(value: 1)), .unset)
        XCTAssertEqual(SeasonalTheme.choice(from: NSNumber(value: 0)), .unset)
        XCTAssertEqual(SeasonalTheme.choice(from: "true"), .unset)
        XCTAssertEqual(SeasonalTheme.choice(from: ["x"]), .unset)
    }

    func testSnapshotReadsTheSharedKey() {
        let defaults = UserDefaults(suiteName: "xmas.skin.tests.\(UUID().uuidString)")!
        defaults.set(true, forKey: SeasonalTheme.storageKey)
        let on = SettingsSnapshot(defaults: defaults)
        XCTAssertTrue(SeasonalTheme.isEnabled(defaults: on, at: beijing(2026, 7, 4, 12)))

        defaults.removeObject(forKey: SeasonalTheme.storageKey)
        let unset = SettingsSnapshot(defaults: nil)
        XCTAssertTrue(unset.isEmpty)
        XCTAssertEqual(SeasonalTheme.choice(from: unset), .unset)
    }

    // MARK: - 调色板、预算与混合

    func testPaletteMatchesTheApprovedHexValues() {
        XCTAssertEqual(SeasonalTheme.Accent.red.rgb(for: .light), SeasonalTheme.lightRed)
        XCTAssertEqual(SeasonalTheme.Accent.red.rgb(for: .dark), SeasonalTheme.darkRed)
        XCTAssertEqual(SeasonalTheme.Accent.green.rgb(for: .light), SeasonalTheme.lightGreen)
        XCTAssertEqual(SeasonalTheme.Accent.green.rgb(for: .dark), SeasonalTheme.darkGreen)
        XCTAssertEqual(SeasonalTheme.lightRed, SeasonalTheme.RGB8(red: 196, green: 59, blue: 46))
        XCTAssertEqual(SeasonalTheme.darkRed, SeasonalTheme.RGB8(red: 255, green: 107, blue: 94))
        XCTAssertEqual(SeasonalTheme.lightGreen, SeasonalTheme.RGB8(red: 30, green: 110, blue: 75))
        XCTAssertEqual(SeasonalTheme.darkGreen, SeasonalTheme.RGB8(red: 76, green: 195, blue: 138))
    }

    func testTintBudgetsAreTheApprovedCeilings() {
        XCTAssertEqual(SeasonalTheme.Budget.keyboardSurface, 0.06, accuracy: 0.0001)
        XCTAssertEqual(SeasonalTheme.Budget.pressedHighlight, 0.06, accuracy: 0.0001)
        XCTAssertEqual(SeasonalTheme.Budget.nineKeyReturnPlate, 0.12, accuracy: 0.0001)
        XCTAssertEqual(SeasonalTheme.Budget.appDecoration, 0.12, accuracy: 0.0001)
        XCTAssertLessThanOrEqual(SeasonalTheme.Budget.keyboardSurface, 0.06)
        XCTAssertLessThanOrEqual(SeasonalTheme.Budget.pressedHighlight, 0.06)
        XCTAssertLessThanOrEqual(SeasonalTheme.Budget.nineKeyReturnPlate, 0.12)
    }

    func testBlendKeepsTheBaseAtZeroAndCapsTheAccent() {
        let base = SeasonalTheme.RGB8(red: 209, green: 209, blue: 214)
        let accent = SeasonalTheme.lightRed
        XCTAssertEqual(SeasonalTheme.blend(base: base, accent: accent, fraction: 0), base)
        XCTAssertEqual(SeasonalTheme.blend(base: base, accent: accent, fraction: 1), accent)
        // 0.06 是纯混合，夹在两端之间且不越界。
        let six = SeasonalTheme.blend(base: base, accent: accent, fraction: 0.06)
        XCTAssertNotEqual(six, base)
        XCTAssertNotEqual(six, accent)
        for value in [six.red, six.green, six.blue] {
            XCTAssertTrue((0...255).contains(value))
        }
        // 超出范围会被夹住，不会越界。
        XCTAssertEqual(SeasonalTheme.blend(base: base, accent: accent, fraction: -1), base)
        XCTAssertEqual(SeasonalTheme.blend(base: base, accent: accent, fraction: 2), accent)
    }
}
