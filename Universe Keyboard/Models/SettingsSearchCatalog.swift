import Foundation

/// Local settings destinations for the Search tab (`PD-APP-SEARCH-001`).
///
/// Pure index — navigation is resolved in `SearchTab` via `destination` id.
nonisolated struct SettingsSearchItem: Identifiable, Equatable, Sendable {
    enum Destination: String, Equatable, Sendable {
        case typingHabits
        case keyboardLayout
        case candidateFont
        case keyboardHeight
        case feedback
        case deleteKey
        case typoCorrection
        case typingIntelligence
        case rimeSchemes
        case advancedInput
        case fuzzyPinyin
        case rimeSync
        case userDictionary
        case appearance
        case notifications
        case about
        case privacy
        case openSource
        case localDictionary
        case diagnostics
        case activationHelp
    }

    let id: String
    let title: String
    let subtitle: String
    let systemImage: String
    let keywords: [String]
    let destination: Destination
    var anchor: String? = nil

    /// Case- and diacritic-insensitive match against title, subtitle, and keywords.
    func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return false }
        let folded = q.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        func hit(_ s: String) -> Bool {
            s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                .contains(folded)
        }
        if hit(title) || hit(subtitle) { return true }
        return keywords.contains { hit($0) }
    }
}

nonisolated enum SettingsSearchCatalog {
    static let all: [SettingsSearchItem] = base + additional

    private static let base: [SettingsSearchItem] = [
        SettingsSearchItem(
            id: "keyboardLayout",
            title: "键盘布局",
            subtitle: "26键 / 9键",
            systemImage: "keyboard",
            keywords: ["布局", "九键", "9键", "26", "t9", "layout"],
            destination: .keyboardLayout
        ),
        SettingsSearchItem(
            id: "candidateFont",
            title: "候选字大小",
            subtitle: "调整键盘候选词的字号",
            systemImage: "textformat.size",
            keywords: ["候选", "候选字", "字号", "字体大小", "大小"],
            destination: .candidateFont
        ),
        SettingsSearchItem(
            id: "keyboardHeight",
            title: "键盘高度",
            subtitle: "在键盘内调节与保存",
            systemImage: "arrow.up.and.down",
            keywords: ["高度", "行高", "调节", "height"],
            destination: .keyboardHeight
        ),
        SettingsSearchItem(
            id: "feedback",
            title: "键盘反馈",
            subtitle: "按键音、触感震动、按键气泡预览",
            systemImage: "waveform",
            keywords: ["震动", "音效", "反馈", "haptic", "声音", "气泡", "按键气泡", "按键气泡预览"],
            destination: .feedback
        ),
        SettingsSearchItem(
            id: "deleteKey",
            title: "删除键",
            subtitle: "垃圾桶、滑动擦除、组字左滑",
            systemImage: "delete.left",
            keywords: ["删除", "垃圾桶", "滑动", "擦除", "回删", "组字", "拼音", "delete"],
            destination: .deleteKey
        ),
        SettingsSearchItem(
            id: "typoCorrection",
            title: "智能纠错",
            subtitle: "本地邻键旁路建议，不自动改写",
            systemImage: "wand.and.stars",
            keywords: ["纠错", "typo", "误触", "智能", "AI"],
            destination: .typoCorrection
        ),
        SettingsSearchItem(
            id: "typingIntelligence",
            title: "输入洞察",
            subtitle: "本机字符计数，不是人工智能",
            systemImage: "chart.xyaxis.line",
            keywords: ["统计", "洞察", "今日", "字符", "趋势", "AI"],
            destination: .typingIntelligence
        ),
        SettingsSearchItem(
            id: "rimeSchemes",
            title: "RIME 方案设置",
            subtitle: "方案列表、部署与输入偏好",
            systemImage: "character.book.closed.zh",
            keywords: ["雾凇", "朙月", "方案", "部署", "rime", "词库", "下载"],
            destination: .rimeSchemes
        ),
        SettingsSearchItem(
            id: "advancedInput",
            title: "高级输入功能",
            subtitle: "日期、计算器、数字转换",
            systemImage: "sparkles",
            keywords: ["日期", "计算器", "高级", "lua"],
            destination: .advancedInput
        ),
        SettingsSearchItem(
            id: "fuzzyPinyin",
            title: "模糊音设置",
            subtitle: "平翘舌、鼻边音",
            systemImage: "waveform.path",
            keywords: ["模糊", "平翘", "zh", "z", "ch", "sh"],
            destination: .fuzzyPinyin
        ),
        SettingsSearchItem(
            id: "rimeSync",
            title: "RIME 云同步",
            subtitle: "WebDAV 同步",
            systemImage: "icloud",
            keywords: ["同步", "云", "webdav", "备份"],
            destination: .rimeSync
        ),
        SettingsSearchItem(
            id: "userDictionary",
            title: "用户词典",
            subtitle: "备份 / 恢复 / 清空学习记录",
            systemImage: "text.book.closed",
            keywords: ["用户词典", "学习", "词典", "备份", "恢复"],
            destination: .userDictionary
        ),
        SettingsSearchItem(
            id: "appearance",
            title: "显示与外观",
            subtitle: "浅色、深色与跟随系统",
            systemImage: "circle.lefthalf.filled",
            keywords: ["深色", "浅色", "外观", "主题", "显示"],
            destination: .appearance
        ),
        SettingsSearchItem(
            id: "notifications",
            title: "通知与提醒",
            subtitle: "操作状态提示",
            systemImage: "bell.badge",
            keywords: ["通知", "提醒", "toast"],
            destination: .notifications
        ),
        SettingsSearchItem(
            id: "about",
            title: "关于",
            subtitle: "版本、联系、隐私与诊断",
            systemImage: "info.circle",
            keywords: ["关于", "版本", "build", "邮箱", "邮件", "小红书", "联系", "反馈"],
            destination: .about
        ),
        SettingsSearchItem(
            id: "privacy",
            title: "隐私与数据",
            subtitle: "本地处理与完全访问说明",
            systemImage: "hand.raised",
            keywords: ["隐私", "完全访问", "数据", "full access"],
            destination: .privacy
        ),
        SettingsSearchItem(
            id: "openSource",
            title: "开源软件与内容",
            subtitle: "许可证、来源与修改说明",
            systemImage: "doc.text",
            keywords: ["开源", "许可证", "license", "GPL"],
            destination: .openSource
        ),
        SettingsSearchItem(
            id: "localDictionary",
            title: "词典文件",
            subtitle: "浏览与搜索词典文件",
            systemImage: "doc.text.magnifyingglass",
            keywords: ["词典文件", "词典浏览器", "词库文件", "词典"],
            destination: .localDictionary
        ),
        SettingsSearchItem(
            id: "diagnostics",
            title: "诊断",
            subtitle: "本机记录、分类与高级排查",
            systemImage: "waveform.path.ecg.text",
            keywords: [
                "诊断", "日志", "卡顿", "debug", "force_gc", "九键", "触摸范围", "hitbox", "性能", "画面", "引擎", "配置", "部署", "通用",
            ],
            destination: .diagnostics
        ),
        SettingsSearchItem(
            id: "activationHelp",
            title: "使用帮助与启用指南",
            subtitle: "重看启用步骤",
            systemImage: "book.pages",
            keywords: ["帮助", "启用", "引导", "完全访问", "添加键盘"],
            destination: .activationHelp
        ),
    ]

    private static let additional: [SettingsSearchItem] = [
        item("clipboardPreview", "显示剪贴板预览", .typingHabits, "habits.clipboard"),
        item("postCommitContinuation", "上屏后联想", .typingHabits, "habits.continuation"),
        item("mixedScriptSpacing", "中英混排自动加空格", .typingHabits, "habits.mixedSpace"),
        item("englishAutospace", "英文候选自动补空格", .typingHabits, "habits.englishSpace"),
        item("pairedSymbols", "成对符号自动匹配", .typingHabits, "habits.paired"),
        item("t9NumberPad", "九宫格数字键盘", .keyboardLayout, "layout.t9Numbers", ["数字键盘", "26 键"]),
        item("shuangpinSublegend", "双拼键帽副标", .keyboardLayout, "layout.shuangpin", ["双拼", "键帽"]),
        item("pageSize", "候选数量", .rimeSchemes, "rime.pageSize", ["候选", "简繁"]),
        item("simplifiedDefault", "默认简体", .rimeSchemes, "rime.simplified", ["简体", "繁体", "简繁"]),
        item("keyboardAppearance", "键盘外观", .keyboardHeight, "appearance.height"),
        item("characterKeyStyle", "字符键样式", .candidateFont, "style.keys"),
        item("characterKeySize", "字符字号", .candidateFont, "style.size"),
        item("characterKeyBold", "加粗", .candidateFont, "style.bold"),
        item("characterKeyCase", "字符键大小写", .candidateFont, "style.case", ["中文 26 键", "中文九宫格", "英文 26 键"]),
        item("notifyAllow", "允许 App 通知", .notifications, "notify.allow", ["RIME 标准同步", "Universe 设置同步"]),
        item("notifyStatus", "操作状态提示", .notifications, "notify.status"),
        item("notifySystemSettings", "前往系统设置", .notifications, "notify.system"),
        item("insightRecord", "记录本地输入统计", .typingIntelligence, "insight.record", ["统计范围"]),
        item("insightClear", "清除全部输入洞察", .typingIntelligence, "insight.clear"),
        item("experimentAudit", "实验开关审计", .diagnostics, "diag.audit"),
        item("releaseEvidence", "发布证据", .diagnostics, "diag.evidence"),
    ]

    private static func item(
        _ id: String, _ title: String, _ destination: SettingsSearchItem.Destination,
        _ anchor: String, _ keywords: [String] = []
    ) -> SettingsSearchItem {
        SettingsSearchItem(
            id: id, title: title, subtitle: "", systemImage: "slider.horizontal.3",
            keywords: keywords, destination: destination, anchor: anchor)
    }

    static func matches(query: String) -> [SettingsSearchItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        return all.filter { $0.matches(q) }
    }
}
