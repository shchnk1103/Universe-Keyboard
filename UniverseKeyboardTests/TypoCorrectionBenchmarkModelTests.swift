import XCTest

@testable import Universe_Keyboard

@MainActor
final class TypoCorrectionBenchmarkModelTests: XCTestCase {
    func testModelSummarizesLocalBenchmarkResults() {
        let model = TypoCorrectionBenchmarkModel()

        XCTAssertEqual(model.statusText, String(localized: "质量闸门通过"))
        XCTAssertEqual(model.passRateText, "\(model.summary.totalCount)/\(model.summary.totalCount)")
        XCTAssertEqual(model.summary.falsePositiveCount, 0)
        XCTAssertEqual(model.summary.dangerousCorrectionCount, 0)
    }

    func testModelGroupsBenchmarkResultsForDisplay() {
        let model = TypoCorrectionBenchmarkModel()

        XCTAssertEqual(
            model.groupedResults.map(\.title),
            [
                String(localized: "当前覆盖"), String(localized: "正常输入"),
                String(localized: "已知边界"), String(localized: "危险样例"),
            ]
        )
        XCTAssertTrue(model.groupedResults.allSatisfy { !$0.results.isEmpty })
    }

    func testModelSummarizesExperimentalAuditReadiness() {
        let model = TypoCorrectionBenchmarkModel()

        XCTAssertEqual(model.experimentalStatusText, String(localized: "可进入真机验证"))
        XCTAssertEqual(
            model.experimentalPassRateText,
            "\(model.experimentalSummary.totalCount)/\(model.experimentalSummary.totalCount)"
        )
        XCTAssertEqual(model.experimentalSummary.falsePositiveCount, 0)
        XCTAssertEqual(model.experimentalSummary.dangerousCorrectionCount, 0)
        XCTAssertEqual(
            model.experimentalGroupedResults.map(\.title),
            [
                String(localized: "实验目标"), String(localized: "正常输入回归"),
                String(localized: "危险样例"),
            ]
        )
    }

    func testResultDisplayTextUsesExpectedAndActualValues() {
        let model = TypoCorrectionBenchmarkModel()
        let zhonghuo = model.summary.results.first { $0.testCase.input == "zhonghuo" }

        XCTAssertEqual(zhonghuo?.displayActual, "zhongguo -> 中国")
        XCTAssertEqual(zhonghuo?.displayExpected, "zhongguo -> 中国")
        XCTAssertEqual(zhonghuo?.displayConfidence, String(localized: "高"))
        XCTAssertEqual(zhonghuo?.displayPromotion, String(localized: "不提升"))
        XCTAssertEqual(zhonghuo?.displayReason, String(localized: "中间安全邻键替换"))
    }
}
