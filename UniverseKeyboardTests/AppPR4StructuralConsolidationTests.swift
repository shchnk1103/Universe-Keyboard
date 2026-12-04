import KeyboardCore
import RimeBridge
import SwiftUI
import XCTest

@testable import Universe_Keyboard

/// PB-015-PR4 structural consolidation acceptance tests (`PB-015-PR4-IMPL-001`, M8).
///
/// Pins the post-consolidation main-App Settings IA:
/// - all 20 Search destinations resolve (19 real pages + `activationHelp` via the
///   guide callback, never navigation);
/// - the root Settings page renders exactly 4 groups (13 Nav rows; the 5 typing-habit
///   toggle cards moved into the「打字习惯」subpage per SETTINGS-POLISH §2);
///   with the relocated entries removed from the root manifest;
/// - the candidate-count / default-simplified trigger chain stays frozen on
///   `savePreferences()` + `triggerDeployment()` with keys `rime_page_size` /
///   `rime_simplification` (design r2 §4);
/// - 「显示与外观」 hosts the relocated keyboard-height / candidate-font entries;
/// - the diagnostics entry lives inside the About page;
/// - every search anchor is forwarded into its page and names a `.id` there;
/// - 「智能纠错」 is a diagnostics row, and the settings help icon is not red (doc-r1).
@MainActor
final class AppPR4StructuralConsolidationTests: XCTestCase {
    // MARK: - 20 Search destination traversal

    func testAllNineteenNavigableSearchDestinationsResolveToTheirRealPages() {
        let tab = makeSearchTab()
        let expectations: [(SettingsSearchItem.Destination, String)] = [
            (.typingHabits, "TypingHabitsSettingsView"),
            (.keyboardLayout, "KeyboardLayoutSettingsView"),
            (.candidateFont, "CandidateAndKeyStyleSettingsView"),
            (.keyboardHeight, "KeyboardHeightSettingsView"),
            (.feedback, "FeedbackSettingsView"),
            (.deleteKey, "DeleteKeySettingsView"),
            (.typoCorrection, "TypoCorrectionBenchmarkView"),
            (.typingIntelligence, "TypingIntelligenceView"),
            (.rimeSchemes, "RimeSettingsView"),
            (.advancedInput, "RimeAdvancedInputSettingsView"),
            (.fuzzyPinyin, "RimeFuzzyPinyinSettingsView"),
            (.rimeSync, "RimeSyncSettingsView"),
            (.userDictionary, "RimeUserDictionarySettingsView"),
            (.appearance, "AppearanceSettingsView"),
            (.notifications, "NotificationSettingsView"),
            (.about, "AboutSettingsView"),
            (.privacy, "PrivacyDataView"),
            (.openSource, "OpenSourceLicensesView"),
            (.localDictionary, "DictionaryBrowserView"),
            (.diagnostics, "DiagnosticsSettingsView"),
        ]
        XCTAssertEqual(expectations.count, 20)
        XCTAssertEqual(SettingsSearchCatalog.all.count, 41)

        for (destination, expectedTypeName) in expectations {
            let leafName = concreteTypeName(tab.destinationView(for: destination))
            XCTAssertEqual(
                leafName,
                expectedTypeName,
                "destination \(destination.rawValue) 的深链目的地应为 \(expectedTypeName)"
            )
        }
    }

    func testActivationHelpDestinationStaysACallbackPathNotANavigationTarget() {
        let tab = makeSearchTab()
        // `.activationHelp` keeps the design r2 §1.2 contract: the search row renders a
        // Button that calls `onOpenActivationGuide`; `destinationView` only keeps an
        // EmptyView placeholder for switch completeness.
        XCTAssertEqual(concreteTypeName(tab.destinationView(for: .activationHelp)), "EmptyView")

        var firedCount = 0
        let observingTab = makeSearchTab { firedCount += 1 }
        let items = SettingsSearchCatalog.all
        XCTAssertEqual(items.count, 41)
        for item in items {
            observingTab.activate(item)
        }
        XCTAssertEqual(firedCount, 1, "20 条搜索结果中只有 activationHelp 允许触发指南回调")
    }

    func testAppearanceCatalogEntryMatchesRenamedDisplayAppearancePage() throws {
        let item = try catalogItem(id: "appearance")
        XCTAssertEqual(item.destination, .appearance)
        XCTAssertEqual(item.title, "显示与外观")
        XCTAssertEqual(item.subtitle, "浅色、深色与跟随系统")
        XCTAssertFalse(item.keywords.contains("字符键样式"))
        XCTAssertEqual(try catalogItem(id: "characterKeyStyle").destination, .candidateFont)
    }

    // MARK: - Search coverage: 按键气泡 (SETTINGS-POLISH §3)

    func testFeedbackSearchMatchesBubbleQueries() throws {
        let feedback = try catalogItem(id: "feedback")
        XCTAssertEqual(feedback.destination, .feedback)
        for query in ["气泡", "按键气泡", "按键气泡预览"] {
            let results = SettingsSearchCatalog.matches(query: query)
            XCTAssertTrue(
                results.contains { $0.id == "feedback" },
                "搜索「\(query)」应命中键盘反馈条目（按键气泡预览开关在该页）"
            )
        }
    }

    // MARK: - Root page: 4-group layout (M1)

    func testRootLayoutHasExactlyFourGroupsInFrozenOrder() {
        XCTAssertEqual(
            SettingsRootLayout.groupTitles,
            ["打字习惯", "输入方案", "数据与工具", "通用"],
            "根页信息架构定为 4 组（设计 r1 §1.1）"
        )
    }

    func testRootLayoutKeepsThirteenNavigationRowsWithTogglesInSubpage() {
        XCTAssertEqual(SettingsRootLayout.groups.count, 4)
        XCTAssertEqual(
            SettingsRootLayout.groups.flatMap(\.navigationTitles),
            [
                // 打字习惯
                "剪贴板、联想与符号", "键盘布局", "键盘反馈", "删除键", "键盘外观",
                // 输入方案
                "RIME 方案设置",
                // 数据与工具
                "用户词典", "词典文件", "RIME 云同步", "输入洞察",
                // 通用
                "显示与外观", "通知与提醒", "关于",
            ],
            "根页 13 条 Nav 行按 4 组固定顺序排列；打字习惯开关卡并入子页（SETTINGS-POLISH §2）"
        )
        XCTAssertEqual(
            SettingsRootLayout.groups.flatMap(\.toggleCardTitles),
            [],
            "根页不再保留内联开关卡：5 张打字习惯开关卡全部迁入「打字习惯」子页"
        )
        XCTAssertEqual(SettingsRootLayout.groups[0].navigationTitles.count, 5)
        XCTAssertFalse(SettingsRootLayout.groups.flatMap(\.navigationTitles).contains("智能纠错"))
    }

    func testTypingHabitsSubpageDeclaresFiveTogglesWithIcons() {
        let toggles = SettingsRootLayout.typingHabitsPageToggles
        XCTAssertEqual(
            toggles.map(\.title),
            [
                "显示剪贴板预览", "上屏后联想", "中英混排自动加空格",
                "英文候选自动补空格", "成对符号自动匹配",
            ],
            "「打字习惯」子页钉住原根页 5 张开关卡的标题与顺序"
        )
        for toggle in toggles {
            XCTAssertFalse(toggle.systemImage.isEmpty, "开关 \(toggle.title) 必须有 SF Symbol 图标")
        }
        XCTAssertEqual(
            toggles.map(\.anchor),
            [
                "habits.clipboard", "habits.continuation", "habits.mixedSpace",
                "habits.englishSpace", "habits.paired",
            ],
            "子页开关的搜索锚点与顺序一并钉住"
        )
        let mixedSpacing = toggles.first { $0.title == "中英混排自动加空格" }
        XCTAssertNotNil(mixedSpacing, "中英混排自动加空格必须出现在「打字习惯」子页清单中")
        XCTAssertEqual(mixedSpacing?.systemImage, "textformat.space", "中英混排自动加空格使用空格类 SF Symbol 图标")
    }

    func testRelocatedEntriesNoLongerAppearOnRootPage() {
        let navTitles = Set(SettingsRootLayout.groups.flatMap(\.navigationTitles))
        let cardTitles = Set(SettingsRootLayout.groups.flatMap(\.toggleCardTitles))

        XCTAssertFalse(navTitles.contains("诊断"), "诊断入口迁入关于页（M6）")
        XCTAssertFalse(navTitles.contains("高级输入功能"), "高级输入功能并入 RIME 方案设置页（M4）")
        XCTAssertFalse(navTitles.contains("模糊音设置"), "模糊音并入 RIME 方案设置页（M5）")
        XCTAssertFalse(navTitles.contains("外观"), "外观并入「显示与外观」页（M2）")
        XCTAssertFalse(cardTitles.contains("候选数量"), "候选数量滑杆迁入 RIME 方案设置页（M3）")
        XCTAssertFalse(cardTitles.contains("默认简体"), "默认简体开关迁入 RIME 方案设置页（M3）")
        for title in ["显示剪贴板预览", "上屏后联想", "中英混排自动加空格", "英文候选自动补空格", "成对符号自动匹配"] {
            XCTAssertFalse(cardTitles.contains(title), "「\(title)」开关卡迁入打字习惯子页（SETTINGS-POLISH §2）")
        }
    }

    func testRelocatedSettingsAreSignpostedInGroupFooters() {
        XCTAssertTrue(
            SettingsRootLayout.groups[1].footer.contains("高级输入"),
            "输入方案组页脚应指引高级输入功能并入方案设置页"
        )
        XCTAssertTrue(SettingsRootLayout.groups[1].footer.contains("模糊音"))
        XCTAssertTrue(
            SettingsRootLayout.groups[3].footer.contains("诊断"),
            "通用组页脚应指引诊断入口在关于页"
        )
    }

    // MARK: - 「显示与外观」page (M2)

    func testDisplayAppearancePageDeclaresRelocatedEntries() {
        XCTAssertEqual(DisplayAppearanceCopy.navigationTitle, "显示与外观")
        XCTAssertEqual(
            DisplayAppearanceCopy.relocatedEntryTitles,
            [],
            "Keyboard controls now live on the keyboard appearance page."
        )
    }

    // MARK: - Diagnostics entry inside About (M6)

    func testAboutPageDeclaresDiagnosticsEntry() {
        XCTAssertEqual(AboutSettingsCopy.diagnosticsEntryTitle, "诊断")
        XCTAssertEqual(AboutSettingsCopy.diagnosticsSectionHeader, "诊断")
    }

    // MARK: - Trigger-chain invariants (M3, design r2 §4 frozen)

    func testCandidatePreferenceCommitWritesBothFrozenKeys() {
        let persistence = PR4SpySettingsPersistence()
        let store = makePR4Store(persistence: persistence)

        store.pageSize = 13
        store.simplified = false

        commitRimeCandidatePreference(store)

        XCTAssertEqual(
            persistence.values["rime_page_size"] as? Int, 13,
            "键 rime_page_size 不得改名（冻结）"
        )
        XCTAssertEqual(
            persistence.values["rime_simplification"] as? Bool, false,
            "键 rime_simplification 不得改名（冻结）"
        )
    }

    func testCandidatePreferenceCommitStillTriggersDeployment() async throws {
        let persistence = PR4SpySettingsPersistence()
        let deploymentService = PR4SpyDeploymentService()
        let store = makePR4Store(persistence: persistence, deploymentService: deploymentService)

        store.pageSize = 11
        commitRimeCandidatePreference(store)

        // The frozen chain fires the deployment on an unstructured task; poll briefly.
        for _ in 0..<200 {
            if await deploymentService.deployCallCount > 0 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        let deployCallCount = await deploymentService.deployCallCount
        XCTAssertEqual(
            deployCallCount, 1,
            "迁移后候选偏好变更仍必须走 triggerDeployment()（设计 r2 §4 冻结不变量）"
        )
    }

    func testDefaultSimplifiedToggleChangeStillTriggersDeployment() async throws {
        let persistence = PR4SpySettingsPersistence()
        let deploymentService = PR4SpyDeploymentService()
        let store = makePR4Store(persistence: persistence, deploymentService: deploymentService)

        store.simplified.toggle()
        commitRimeCandidatePreference(store)

        for _ in 0..<200 {
            if await deploymentService.deployCallCount > 0 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        let deployCallCount = await deploymentService.deployCallCount
        XCTAssertEqual(deployCallCount, 1, "简繁偏好变更必须触发部署重建")
        XCTAssertEqual(persistence.values["rime_simplification"] as? Bool, false)
    }

    // MARK: - RIME settings page hosts merged sections (M3/M4/M5)

    func testRimeSettingsPageDeclaresMergedPreferenceSection() {
        XCTAssertEqual(RimeSettingsPageCopy.preferenceSectionHeader, "输入偏好")
    }

    // MARK: - Search anchors reach their pages (code-r2 required change 1)

    /// Every catalog anchor reaches its destination page through `SearchTab`.
    ///
    /// The anchor used to dead-end at the five pages that built their view without it,
    /// so a search hit opened the page at the top instead of the control. Reading the
    /// constructed view's `anchor` keeps this pinned at the forwarding layer.
    func testSearchAnchorsAreForwardedIntoTheirDestinationPages() {
        let tab = makeSearchTab()
        let cases: [(SettingsSearchItem.Destination, String)] = [
            (.typingHabits, "habits.clipboard"),
            (.keyboardLayout, "layout.t9Numbers"),
            (.keyboardLayout, "layout.shuangpin"),
            (.candidateFont, "style.keys"),
            (.keyboardHeight, "appearance.height"),
            (.rimeSchemes, "rime.pageSize"),
            (.rimeSchemes, "rime.simplified"),
            (.notifications, "notify.allow"),
            (.notifications, "notify.status"),
            (.notifications, "notify.system"),
            (.typingIntelligence, "insight.record"),
            (.typingIntelligence, "insight.clear"),
            (.diagnostics, "diag.audit"),
            (.diagnostics, "diag.evidence"),
        ]
        for (destination, anchor) in cases {
            XCTAssertEqual(
                forwardedAnchor(tab.destinationView(for: destination, anchor: anchor)),
                anchor,
                "\(destination.rawValue) 页必须接收搜索锚点 \(anchor)"
            )
        }
        // Pages without anchors keep ignoring the parameter instead of failing to build.
        XCTAssertNil(forwardedAnchor(tab.destinationView(for: .feedback)))
    }

    /// doc-r3: height anchors open the height subpage; key-style anchors open the style
    /// subpage on the key-style segment and scroll to that control. A missing font anchor
    /// preselects candidate size.
    func testAppearanceAnchorsOpenTheDedicatedPageAndSegment() {
        let tab = makeSearchTab()
        let height = tab.destinationView(for: .keyboardHeight, anchor: "appearance.height")
        XCTAssertEqual(concreteTypeName(height), "KeyboardHeightSettingsView")
        XCTAssertEqual(forwardedAnchor(height), "appearance.height")

        let bareHeight = tab.destinationView(for: .keyboardHeight)
        XCTAssertEqual(concreteTypeName(bareHeight), "KeyboardHeightSettingsView")

        let missing = tab.destinationView(for: .candidateFont)
        XCTAssertEqual(concreteTypeName(missing), "CandidateAndKeyStyleSettingsView")
        XCTAssertEqual(intProperty(missing, "initialSegment"), KeyboardStyleSettingsSegment.candidateSize.rawValue)
        XCTAssertNil(stringProperty(missing, "scrollAnchor"))

        for anchor in ["style.keys", "style.size", "style.bold", "style.case"] {
            let page = tab.destinationView(for: .candidateFont, anchor: anchor)
            XCTAssertEqual(concreteTypeName(page), "CandidateAndKeyStyleSettingsView", anchor)
            XCTAssertEqual(intProperty(page, "initialSegment"), KeyboardStyleSettingsSegment.keyStyle.rawValue, anchor)
            XCTAssertEqual(stringProperty(page, "scrollAnchor"), anchor, anchor)
        }
        XCTAssertEqual(SettingsSearchCatalog.all.count, 41)
    }

    /// Every anchor declared in the catalog names a scroll target in its page.
    ///
    /// `wiring` is the anchor → page declaration table the views actually carry; the
    /// set comparison fails when a catalog entry grows an anchor that no page consumes,
    /// which is exactly how the eleven dead anchors survived the first round.
    func testEveryCatalogAnchorNamesAScrollTargetInItsDestinationPage() throws {
        typealias Wiring = (file: String, declaration: String)
        let habitsPage = "Universe Keyboard/Views/Settings/SettingsTab.swift"
        let layoutPage = "Universe Keyboard/Views/Settings/KeyboardLayoutSettingsView.swift"
        let rimePage = "Universe Keyboard/Views/Settings/RimeSettingsView.swift"
        let heightPage = "Universe Keyboard/Views/Settings/KeyboardHeightSettingsView.swift"
        let stylePage = "Universe Keyboard/Views/Settings/CandidateAndKeyStyleSettingsView.swift"
        let notificationPage = "Universe Keyboard/Views/Settings/NotificationSettingsView.swift"
        let insightPage = "Universe Keyboard/Views/Settings/TypingIntelligenceView.swift"
        let diagnosticsPage = "Universe Keyboard/Views/Settings/DiagnosticsSettingsView.swift"
        let wiring: [String: Wiring] = [
            // 打字习惯子页 — anchors ride on the toggle manifest.
            "habits.clipboard": (habitsPage, #"anchor: "habits.clipboard""#),
            "habits.continuation": (habitsPage, #"anchor: "habits.continuation""#),
            "habits.mixedSpace": (habitsPage, #"anchor: "habits.mixedSpace""#),
            "habits.englishSpace": (habitsPage, #"anchor: "habits.englishSpace""#),
            "habits.paired": (habitsPage, #"anchor: "habits.paired""#),
            // 键盘布局
            "layout.t9Numbers": (layoutPage, #".id("layout.t9Numbers")"#),
            "layout.shuangpin": (layoutPage, #".id("layout.shuangpin")"#),
            // RIME 方案设置
            "rime.pageSize": (rimePage, #".id("rime.pageSize")"#),
            "rime.simplified": (rimePage, #".id("rime.simplified")"#),
            // 键盘外观 — height lives on its subpage; each key-style control has its own anchor.
            "appearance.height": (heightPage, #".id("appearance.height")"#),
            "style.keys": (stylePage, #".id("style.keys")"#),
            "style.size": (stylePage, #".id("style.size")"#),
            "style.bold": (stylePage, #".id("style.bold")"#),
            "style.case": (stylePage, #".id("style.case")"#),
            // 通知与提醒
            "notify.allow": (notificationPage, #".id("notify.allow")"#),
            "notify.status": (notificationPage, #".id("notify.status")"#),
            "notify.system": (notificationPage, #".id("notify.system")"#),
            // 输入洞察
            "insight.record": (insightPage, #".id("insight.record")"#),
            "insight.clear": (insightPage, #".id("insight.clear")"#),
            // 诊断
            "diag.audit": (diagnosticsPage, #".id("diag.audit")"#),
            "diag.evidence": (diagnosticsPage, #".id("diag.evidence")"#),
        ]
        let declared = Set(SettingsSearchCatalog.all.compactMap(\.anchor))
        XCTAssertEqual(declared.count, 21, "目录声明的锚点数量")
        XCTAssertEqual(
            declared, Set(wiring.keys),
            "新增搜索锚点必须同时在本表登记其目的地页面的滚动目标，否则深链会静默失效"
        )

        var cache: [String: String] = [:]
        for anchor in declared.sorted() {
            let target = try XCTUnwrap(wiring[anchor])
            let source: String
            if let cached = cache[target.file] {
                source = cached
            } else {
                source = try sourceFile(target.file)
                cache[target.file] = source
            }
            XCTAssertTrue(
                source.contains(target.declaration),
                "\(target.file) 缺少 \(anchor) 的滚动目标声明 \(target.declaration)"
            )
        }
    }

    // MARK: - doc-r1 regressions on the diagnostics page (code-r2 required change 2)

    /// 「智能纠错」 moved into the diagnostics page as a row (design r1 decision 2).
    ///
    /// The earlier tests only pinned its absence from the root page, which passes just
    /// as well when the row is missing everywhere; this pins the destination too.
    func testBenchmarkRowSitsInTheDiagnosticsPageNotTheRoot() throws {
        XCTAssertEqual(DiagnosticsSettingsCopy.benchmarkRowTitle, "智能纠错")
        XCTAssertEqual(
            DiagnosticsSettingsCopy.reviewRowTitles,
            ["查看记录", "智能纠错", "发布证据"],
            "「查看与管理」区块的行清单必须包含智能纠错行"
        )
        XCTAssertFalse(
            SettingsRootLayout.groups.flatMap(\.navigationTitles)
                .contains(DiagnosticsSettingsCopy.benchmarkRowTitle),
            "「智能纠错」不得再作为根页 Nav 行"
        )

        let source = try sourceFile("Universe Keyboard/Views/Settings/DiagnosticsSettingsView.swift")
        XCTAssertTrue(
            source.contains("TypoCorrectionBenchmarkView()"),
            "诊断页必须仍有一行进入智能纠错页"
        )
        XCTAssertEqual(
            source.components(separatedBy: "DiagnosticsSettingsCopy.benchmarkRowTitle").count - 1, 1,
            "该行必须以清单常量渲染，标题与测试共用同一个来源"
        )
    }

    /// The settings help icon is neutral; red is reserved for errors.
    func testHelpSymbolLineUsesSecondaryAndNeverRed() throws {
        let source = try sourceFile("Universe Keyboard/Views/Settings/SettingsTab.swift")
        let symbolStatement = statementBlock(in: source, containing: "questionmark.circle")
        XCTAssertFalse(symbolStatement.isEmpty, "设置根页必须仍有右上角问号帮助图标")
        let statement = symbolStatement.joined(separator: "\n")
        XCTAssertFalse(
            statement.contains("Color.red"),
            "帮助图标不得使用 Color.red（设计 r1 UI 修复 d）"
        )
        XCTAssertTrue(
            statement.contains(".foregroundStyle(.secondary)"),
            "帮助图标必须使用中性 secondary"
        )
    }

    // MARK: - Helpers

    private func sourceFile(_ relativePath: String) throws -> String {
        let repoRoot =
            URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // UniverseKeyboardTests/
            .deletingLastPathComponent()  // 仓库根
        return try String(
            contentsOf: repoRoot.appendingPathComponent(relativePath),
            encoding: .utf8
        )
    }

    /// The statement starting at the first line containing `needle`, including the
    /// modifier lines chained onto it (lines that start with `.`).
    private func statementBlock(in source: String, containing needle: String) -> [String] {
        let lines = source.components(separatedBy: .newlines)
        guard let start = lines.firstIndex(where: { $0.contains(needle) }) else { return [] }
        var block = [lines[start]]
        var index = start + 1
        while index < lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix(".") else { break }
            block.append(lines[index])
            index += 1
        }
        return block
    }

    /// The `anchor` a destination page was constructed with; nil when the page
    /// declares no such parameter (or the anchor is unset).
    private func forwardedAnchor(_ view: some View) -> String? {
        for child in Mirror(reflecting: destinationLeaf(view)).children where child.label == "anchor" {
            return child.value as? String
        }
        return nil
    }

    /// Unwraps the `_ConditionalContent` chain produced by the `@ViewBuilder` switch in
    /// `SearchTab.destinationView(for:)` down to the concrete leaf view value.
    /// Newer SwiftUI wraps each branch payload in an internal `Storage` container,
    /// which is unwrapped the same way as the conditional nodes.
    private func destinationLeaf(_ view: some View) -> Any {
        var current: Any = view
        for _ in 0..<64 {
            let typeName = String(describing: type(of: current))
            guard typeName.hasPrefix("_ConditionalContent") || typeName == "Storage" else {
                return current
            }
            guard let child = Mirror(reflecting: current).children.first else { return current }
            current = child.value
        }
        return current
    }

    private func concreteTypeName(_ view: some View) -> String {
        String(describing: type(of: destinationLeaf(view)))
    }

    private func intProperty(_ view: some View, _ label: String) -> Int? {
        for child in Mirror(reflecting: destinationLeaf(view)).children where child.label == label {
            return child.value as? Int
        }
        return nil
    }

    private func stringProperty(_ view: some View, _ label: String) -> String? {
        for child in Mirror(reflecting: destinationLeaf(view)).children where child.label == label {
            if let value = child.value as? String { return value }
            let optional = Mirror(reflecting: child.value)
            if optional.displayStyle == .optional {
                return optional.children.first?.value as? String
            }
        }
        return nil
    }

    private func catalogItem(id: String) throws -> SettingsSearchItem {
        let entries = SettingsSearchCatalog.all.filter { $0.id == id }
        XCTAssertEqual(entries.count, 1, "目录中应恰好存在一个 \(id) 条目")
        return try XCTUnwrap(entries.first)
    }

    private func makePR4Store(
        persistence: PR4SpySettingsPersistence,
        deploymentService: PR4SpyDeploymentService = PR4SpyDeploymentService()
    ) -> RimeSettingsStore {
        RimeSettingsStore(
            schemaManager: SchemaManager(
                settings: persistence,
                // The trigger-chain invariants only pin the store-level chain
                // `savePreferences()` → `triggerDeployment()` → deployment
                // service. Resource staging must not depend on the test host's
                // App Group entitlement (hosted CI runs the test host unsigned
                // with CODE_SIGNING_ALLOWED=NO, so the real container is
                // unavailable and `prepareDirectories` would throw before the
                // spy deployment service is ever reached).
                archiveInstaller: PR4SpyArchiveInstaller(),
                deploymentService: deploymentService
            ),
            persistence: persistence
        )
    }

    private func makeNotificationSettings() -> AppNotificationSettingsModel {
        let defaults =
            UserDefaults(suiteName: "AppPR4StructuralConsolidationTests.\(UUID().uuidString)")
            ?? .standard
        return AppNotificationSettingsModel(
            defaults: defaults,
            diagnosticsDefaults: defaults,
            client: NoopNotificationClient()
        )
    }

    private func makeSearchTab(
        initialQuery: String = "",
        onOpenActivationGuide: (() -> Void)? = nil
    ) -> SearchTab {
        let rimeStore = RimeSettingsStore()
        let defaults =
            UserDefaults(suiteName: "AppPR4StructuralConsolidationTests.\(UUID().uuidString)")
            ?? .standard
        return SearchTab(
            rimeStore: rimeStore,
            syncModel: RimeSyncViewModel(rimeStore: rimeStore, defaults: defaults),
            notificationSettings: makeNotificationSettings(),
            onOpenActivationGuide: onOpenActivationGuide,
            initialQuery: initialQuery
        )
    }
}

@MainActor
private final class PR4SpySettingsPersistence: SharedSettingsStoring, RimeSettingsPersisting {
    private(set) var values: [String: Any] = [:]
    private var storage: [String: Any] = [:]

    func string(forKey key: String) -> String? { storage[key] as? String }
    func integer(forKey key: String) -> Int { storage[key] as? Int ?? 0 }
    func bool(forKey key: String) -> Bool { storage[key] as? Bool ?? false }
    func hasValue(forKey key: String) -> Bool { storage[key] != nil }
    func object(forKey key: String) -> Any? { storage[key] }
    func set(_ value: Any?, forKey key: String) {
        storage[key] = value
        if let value { values[key] = value }
    }
    func removeObject(forKey key: String) { storage.removeValue(forKey: key) }
    func synchronize() {}
}

/// Deployment resource stub mirroring `StoreArchiveInstaller` in
/// `RimeSettingsStoreTests`: keeps the frozen trigger chain independent of the
/// test host's App Group entitlement and bundled-resource staging, so the
/// deployment service spy is reached deterministically on any runner.
@MainActor
private final class PR4SpyArchiveInstaller: SchemaArchiveInstalling {
    private let root: URL

    init() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "pr4-trigger-chain-\(UUID().uuidString)",
            isDirectory: true
        )
    }

    private func deploymentDirectoriesRoot() throws -> SchemaDeploymentDirectories {
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("shared", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("user", isDirectory: true),
            withIntermediateDirectories: true
        )
        return SchemaDeploymentDirectories(
            sharedDataURL: root.appendingPathComponent("shared", isDirectory: true),
            userDataURL: root.appendingPathComponent("user", isDirectory: true)
        )
    }

    func cachedArchiveURL(for distribution: RimeSchemeDistribution) -> URL {
        URL(fileURLWithPath: "/tmp/\(distribution.cachedArchiveFileName)")
    }
    func prepareExtractionDirectory(for distribution: RimeSchemeDistribution) throws -> URL {
        URL(fileURLWithPath: "/tmp/\(distribution.extractionDirectoryName)")
    }
    func removeTemporaryItem(at url: URL) {}
    func containsInstalledSchema(plan: RimeSchemeInstallationPlan) -> Bool { false }
    func checkDiskSpace(needed: Int64) throws {}
    func installSchemaFiles(from extractDir: URL, plan: RimeSchemeInstallationPlan, luaAvailable: Bool) throws {}

    func createUpgradeCheckpoint(plan: RimeSchemeInstallationPlan, luaAvailable: Bool) throws
        -> SchemaUpgradeCheckpoint?
    {
        nil
    }
    func restoreUpgradeCheckpoint(_ checkpoint: SchemaUpgradeCheckpoint) throws {}
    func commitUpgradeCheckpoint(_ checkpoint: SchemaUpgradeCheckpoint) {}
    func stageSchemaUninstall(plan: RimeSchemeInstallationPlan) throws -> SchemaUninstallStaging {
        SchemaUninstallStaging(rootURL: root.appendingPathComponent("uninstall-staging"), movedRelativePaths: [])
    }
    func commitSchemaUninstall(_ staging: SchemaUninstallStaging, plan: RimeSchemeInstallationPlan) {}
    func rollbackSchemaUninstall(_ staging: SchemaUninstallStaging) throws {}
    func clearBuildCache(plan: RimeSchemeInstallationPlan) {}
    func sharedDataDirectoryURL() -> URL? {
        root.appendingPathComponent("shared", isDirectory: true)
    }
    func runtimeDirectories() throws -> SchemaDeploymentDirectories {
        SchemaDeploymentDirectories(
            sharedDataURL: root.appendingPathComponent("shared", isDirectory: true),
            userDataURL: root.appendingPathComponent("user", isDirectory: true)
        )
    }
    func deploymentDirectories(pendingSchemaID: String?) throws -> SchemaDeploymentDirectories {
        try deploymentDirectoriesRoot()
    }
}

private actor PR4SpyDeploymentService: RimeDeploymentServicing {
    private(set) var deployCallCount = 0

    func deploy(_ request: RimeDeploymentRequest) async throws -> RimeDeploymentResult {
        deployCallCount += 1
        return RimeDeploymentResult(
            succeeded: false,
            diagnosticMessage: "PR4 spy deployment"
        )
    }
}

@MainActor
private final class NoopNotificationClient: AppNotificationClient {
    func authorizationStatus() async -> AppNotificationAuthorizationStatus { .authorized }
    func requestAuthorization() async throws -> Bool { true }
    func schedule(_ request: AppLocalNotificationRequest) async throws {}
    func cancelPendingNotification(identifier: String) async {}
}
