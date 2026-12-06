import Foundation
import KeyboardCore

struct TypoCorrectionBenchmarkModel {
    let summary: TypoCorrectionBenchmarkSummary
    let experimentalSummary: TypoCorrectionBenchmarkSummary

    init(
        evaluator: TypoCorrectionBenchmarkEvaluator = TypoCorrectionBenchmarkEvaluator(),
        experimentalEvaluator: TypoCorrectionBenchmarkEvaluator = TypoCorrectionBenchmarkEvaluator(
            engine: TypoCorrectionEngine(experimentalEdits: [.insertion, .transposition])
        )
    ) {
        summary = evaluator.evaluate()
        experimentalSummary = experimentalEvaluator.evaluate(TypoCorrectionBenchmarkEvaluator.experimentalAuditCases)
    }

    var passRateText: String {
        "\(summary.passedCount)/\(summary.totalCount)"
    }

    var statusText: String {
        if summary.falsePositiveCount == 0, summary.dangerousCorrectionCount == 0 {
            return String(localized: "质量闸门通过")
        }
        return String(localized: "需要复核")
    }

    var experimentalPassRateText: String {
        "\(experimentalSummary.passedCount)/\(experimentalSummary.totalCount)"
    }

    var experimentalStatusText: String {
        experimentalSummary.isReadyForDeviceValidation ? String(localized: "可进入真机验证") : String(localized: "暂不建议真机验证")
    }

    var experimentalGateDetails: [String] {
        [
            String(
                localized:
                    "目标样例 \(experimentalSummary.targetCorrectionPassedCount)/\(experimentalSummary.targetCorrectionCount)"
            ),
            String(
                localized: "正常输入 \(experimentalSummary.normalInputPassedCount)/\(experimentalSummary.normalInputCount)"),
            String(localized: "误纠错 \(experimentalSummary.falsePositiveCount)"),
            String(localized: "危险纠错 \(experimentalSummary.dangerousCorrectionCount)"),
        ]
    }

    var groupedResults: [TypoCorrectionBenchmarkGroup] {
        [
            group(title: String(localized: "当前覆盖"), category: .supported),
            group(title: String(localized: "正常输入"), category: .normalInput),
            group(title: String(localized: "已知边界"), category: .unsupported),
            group(title: String(localized: "危险样例"), category: .dangerous),
        ].filter { !$0.results.isEmpty }
    }

    var experimentalGroupedResults: [TypoCorrectionBenchmarkGroup] {
        [
            experimentalGroup(title: String(localized: "实验目标"), category: .supported),
            experimentalGroup(title: String(localized: "正常输入回归"), category: .normalInput),
            experimentalGroup(title: String(localized: "危险样例"), category: .dangerous),
        ].filter { !$0.results.isEmpty }
    }

    private func group(
        title: String,
        category: TypoCorrectionBenchmarkCategory
    ) -> TypoCorrectionBenchmarkGroup {
        TypoCorrectionBenchmarkGroup(
            title: title,
            results: summary.results.filter { $0.testCase.category == category }
        )
    }

    private func experimentalGroup(
        title: String,
        category: TypoCorrectionBenchmarkCategory
    ) -> TypoCorrectionBenchmarkGroup {
        TypoCorrectionBenchmarkGroup(
            title: title,
            results: experimentalSummary.results.filter { $0.testCase.category == category }
        )
    }
}

struct TypoCorrectionBenchmarkGroup: Identifiable {
    let title: String
    let results: [TypoCorrectionBenchmarkResult]

    var id: String { title }
}

extension TypoCorrectionBenchmarkResult {
    var displayActual: String {
        guard let actualCandidate, let actualCorrectedInput else {
            return String(localized: "未纠错")
        }
        return "\(actualCorrectedInput) -> \(actualCandidate)"
    }

    var displayExpected: String {
        guard let expectedCandidate = testCase.expectedCandidate,
            let expectedCorrectedInput = testCase.expectedCorrectedInput
        else {
            return String(localized: "不应纠错")
        }
        return "\(expectedCorrectedInput) -> \(expectedCandidate)"
    }

    var displayConfidence: String {
        switch assessment?.confidence {
        case .high: return String(localized: "高")
        case .medium: return String(localized: "中")
        case .low: return String(localized: "低")
        case .rejected: return String(localized: "拒绝")
        case nil: return String(localized: "无")
        }
    }

    var displayPromotion: String {
        didPromote ? String(localized: "可提升") : String(localized: "不提升")
    }

    var displayReason: String {
        if let reason = assessment?.reasonSummary {
            return reason.displayText
        }
        if let rejectReason = assessment?.rejectReason {
            return rejectReason.displayText
        }
        return testCase.note
    }
}

private extension TypoCorrectionAssessmentReason {
    var displayText: String {
        switch self {
        case .finalAdjacentSubstitution: return String(localized: "末尾邻键替换")
        case .initialAdjacentSubstitution: return String(localized: "首字母邻键替换")
        case .middleSafeSubstitution: return String(localized: "中间安全邻键替换")
        case .repeatedFinalDeletion: return String(localized: "末尾重复字符删除")
        case .conservativeInsertion: return String(localized: "保守漏字补全")
        case .adjacentTransposition: return String(localized: "相邻字符转置")
        case .contextualMultiEdit: return String(localized: "上下文双误触恢复")
        }
    }
}

private extension TypoCorrectionRejectReason {
    var displayText: String {
        switch self {
        case .inputTooShort: return String(localized: "输入过短")
        case .unsupportedEdit: return String(localized: "暂不支持的 edit")
        case .unsafeReplacement: return String(localized: "替换风险过高")
        case .noCorrectedCandidates: return String(localized: "纠正后无候选")
        case .normalCandidateAlreadyMatches: return String(localized: "普通首候选已匹配")
        case .candidateTextTooLong: return String(localized: "候选过长")
        }
    }
}
