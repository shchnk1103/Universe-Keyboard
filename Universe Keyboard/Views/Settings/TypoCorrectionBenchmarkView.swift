import KeyboardCore
import SwiftUI

/// 智能纠错页的标题与保留区块。
///
/// 实验开关审计（Release 可见）与内部实验开关（DEBUG）已迁到诊断页，
/// 本页只保留用户功能上下文，其中 `rimeBoundarySection` 必须留在本页。
enum TypoCorrectionBenchmarkCopy {
    static let navigationTitle = String(localized: "智能纠错")

    /// 留在本页的区块标题。
    static let retainedSectionTitles = [
        String(localized: "当前状态"),
        String(localized: "评分原则"),
        String(localized: "本地评估"),
        String(localized: "当前覆盖"),
        String(localized: "已知边界"),
        String(localized: "与 RIME 权重的关系"),
    ]

    /// 迁到诊断页的区块标题（不在本页出现）。
    static let relocatedSectionTitles = [
        String(localized: "实验开关审计"),
        String(localized: "内部实验开关"),
    ]
}

struct TypoCorrectionBenchmarkView: View {
    private let benchmarkModel = TypoCorrectionBenchmarkModel()

    private let supportedExamples = [
        TypoCorrectionExample(
            input: "nihap", correction: String(localized: "nihao -> 你好"), badge: String(localized: "高置信"), color: .green
        ),
        TypoCorrectionExample(
            input: "bihao", correction: String(localized: "nihao -> 你好"), badge: String(localized: "前排展示"), color: .blue
        ),
        TypoCorrectionExample(
            input: "nigao", correction: String(localized: "nihao -> 你好"), badge: String(localized: "前排展示"), color: .blue
        ),
        TypoCorrectionExample(
            input: "zhonghuo", correction: String(localized: "zhongguo -> 中国"), badge: String(localized: "长拼音覆盖"),
            color: .blue),
        TypoCorrectionExample(
            input: "nihaoo", correction: String(localized: "nihao -> 你好"), badge: String(localized: "保守展示"),
            color: .orange),
    ]

    private let unsupportedExamples = [
        TypoCorrectionExample(
            input: "niho", correction: String(localized: "漏字暂不支持"), badge: String(localized: "不纠错"), color: .secondary),
        TypoCorrectionExample(
            input: "nihoa", correction: String(localized: "转置暂不支持"), badge: String(localized: "不纠错"), color: .secondary),
        TypoCorrectionExample(
            input: "nihso", correction: String(localized: "中间跨类替换风险高"), badge: String(localized: "不纠错"),
            color: .secondary),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                statusSection
                scoringSection
                localEvaluationSection
                benchmarkSection(title: String(localized: "当前覆盖"), examples: supportedExamples)
                benchmarkSection(title: String(localized: "已知边界"), examples: unsupportedExamples)
                rimeBoundarySection
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(TypoCorrectionBenchmarkCopy.navigationTitle)
    }

    private var statusSection: some View {
        InfoSection(title: String(localized: "当前状态"), systemImage: "wand.and.stars") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    CapsuleBadge(text: String(localized: "本地判断"), color: .blue)
                    CapsuleBadge(text: String(localized: "可选候选"), color: .green)
                    CapsuleBadge(text: String(localized: "不自动替换"), color: .orange)
                }

                Text(String(localized: "智能纠错只在候选栏中追加明确的旁路建议。用户仍然需要手动选择，系统不会自动改写输入。这是本机邻键规则，不是人工智能，也不会联网推断。"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(String(localized: "下方样例是 benchmark 代表项，不是固定白名单。真实覆盖由邻键规则、候选验证和评分共同决定。"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var scoringSection: some View {
        InfoSection(title: String(localized: "评分原则"), systemImage: "checklist") {
            VStack(alignment: .leading, spacing: 8) {
                TypoCorrectionRuleRow(text: String(localized: "优先保证高精度，误纠错比漏纠错更糟。"))
                TypoCorrectionRuleRow(text: String(localized: "纠错必须先通过 RIME 候选验证，不能只靠字符串猜测。"))
                TypoCorrectionRuleRow(text: String(localized: "末尾邻键替换可以更靠前，首字母和中间替换保持前排但不抢首位。"))
                TypoCorrectionRuleRow(text: String(localized: "重复末尾字符删除保持保守，不激进提升。"))
            }
        }
    }

    private var localEvaluationSection: some View {
        InfoSection(title: String(localized: "本地评估"), systemImage: "checkmark.seal") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    CapsuleBadge(text: benchmarkModel.statusText, color: .green)
                    CapsuleBadge(text: String(localized: "通过 \(benchmarkModel.passRateText)"), color: .blue)
                }

                Text(String(localized: "评估只运行内置样例，不读取真实输入、不联网、不上传数据。"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                ForEach(benchmarkModel.groupedResults) { group in
                    TypoCorrectionBenchmarkGroupView(group: group)
                }
            }
        }
    }

    private func benchmarkSection(title: String, examples: [TypoCorrectionExample]) -> some View {
        InfoSection(title: title, systemImage: "tablecells") {
            VStack(spacing: 0) {
                ForEach(examples) { example in
                    TypoCorrectionExampleRow(example: example)
                    if example.id != examples.last?.id {
                        Divider().padding(.leading, 76)
                    }
                }
            }
        }
    }

    private var rimeBoundarySection: some View {
        InfoSection(title: String(localized: "与 RIME 权重的关系"), systemImage: "slider.horizontal.3") {
            VStack(alignment: .leading, spacing: 8) {
                Text(String(localized: "RIME 负责同一个输入码下的候选排序，例如多次选择“你好”后，下一次输入 nihao 时 RIME 会让它更靠前。"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(String(localized: "智能纠错只判断是否需要从另一个纠正后的输入码生成旁路候选，例如 bihao 是否值得额外展示 nihao 的“你好”。"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct TypoCorrectionExample: Identifiable {
    let input: String
    let correction: String
    let badge: String
    let color: Color

    var id: String { input }
}

private struct TypoCorrectionExampleRow: View {
    let example: TypoCorrectionExample

    var body: some View {
        HStack(spacing: 12) {
            Text(example.input)
                .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                .frame(width: 64, alignment: .leading)

            VStack(alignment: .leading, spacing: 3) {
                Text(example.correction)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                CapsuleBadge(text: example.badge, color: example.color)
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 9)
    }
}

private struct TypoCorrectionRuleRow: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.footnote)
                .foregroundStyle(.green)
                .padding(.top, 1)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}

// 智能纠错页与诊断页共用同一渲染（诊断页「实验开关审计」区迁移后仍复用本组件）。
struct TypoCorrectionBenchmarkGroupView: View {
    let group: TypoCorrectionBenchmarkGroup

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(group.title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)

            VStack(spacing: 0) {
                ForEach(group.results) { result in
                    TypoCorrectionBenchmarkResultRow(result: result)
                    if result.id != group.results.last?.id {
                        Divider().padding(.leading, 74)
                    }
                }
            }
            .padding(.vertical, 2)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
        }
    }
}

private struct TypoCorrectionBenchmarkResultRow: View {
    let result: TypoCorrectionBenchmarkResult

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: result.passed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(result.passed ? .green : .orange)
                .padding(.top, 2)

            Text(result.testCase.input)
                .font(.system(.footnote, design: .monospaced).weight(.semibold))
                .frame(width: 58, alignment: .leading)

            VStack(alignment: .leading, spacing: 3) {
                Text(result.displayActual)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.primary)
                Text(
                    String(
                        localized:
                            "预期：\(result.displayExpected) · 置信：\(result.displayConfidence) · \(result.displayPromotion)"
                    )
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                Text(result.displayReason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }
}

#Preview {
    NavigationStack {
        TypoCorrectionBenchmarkView()
    }
}
