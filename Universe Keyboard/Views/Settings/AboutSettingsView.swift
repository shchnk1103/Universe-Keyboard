import SwiftUI

#if DEBUG || T9_AUTO_ANCHOR_DEVICE_PREFLIGHT
    import KeyboardCore
#endif

/// PB-015 PR-4（M6）：诊断入口收进关于页的文案锚点（测试与文档共用）。
enum AboutSettingsCopy {
    static let diagnosticsSectionHeader = String(localized: "诊断")
    static let diagnosticsEntryTitle = String(localized: "诊断")
}

/// Main-App identity and contact hub (`PD-APP-ABOUT-001`).
struct AboutSettingsView: View {
    @Bindable var notificationSettings: AppNotificationSettingsModel
    @Environment(\.openURL) private var openURL

    private var marketingVersion: String { AppAboutContact.marketingVersion() }
    private var buildNumber: String { AppAboutContact.buildNumber() }

    var body: some View {
        List {
            Section {
                LabeledContent(String(localized: "版本"), value: marketingVersion)
                LabeledContent("Build", value: buildNumber)
                #if DEBUG || T9_AUTO_ANCHOR_DEVICE_PREFLIGHT
                    // BUG-107 诊断包独特 footer stamp，用于确认真机上跑的就是这个构建。
                    LabeledContent("诊断标记", value: B107CandidateTrace.stamp)
                #endif
            } header: {
                Text("Universe Keyboard")
            } footer: {
                Text(String(localized: "长按版本或 Build 可复制，方便在反馈里说明当前安装。"))
            }

            Section {
                Button {
                    if let url = AppAboutContact.feedbackMailtoURL(
                        version: marketingVersion,
                        build: buildNumber
                    ) {
                        openURL(url)
                    }
                } label: {
                    Label(String(localized: "邮件"), systemImage: "envelope")
                }
                .contentShape(Rectangle())

                if let xiaohongshuURL = AppAboutContact.xiaohongshuURL {
                    Button {
                        openURL(xiaohongshuURL)
                    } label: {
                        Label(String(localized: "小红书"), systemImage: "link")
                    }
                    .contentShape(Rectangle())
                }
            } header: {
                Text(String(localized: "联系我们"))
            } footer: {
                Text(String(localized: "请不要在邮件或社区里发送输入内容或完整诊断日志。"))
            }

            Section {
                if let testFlightURL = AppAboutContact.testFlightURL {
                    Button {
                        openURL(testFlightURL)
                    } label: {
                        Label(String(localized: "加入 TestFlight 测试版"), systemImage: "paperplane")
                    }
                    .contentShape(Rectangle())
                }
            } header: {
                Text(String(localized: "测试版"))
            } footer: {
                Text(String(localized: "测试版通过 TestFlight 分发，安装前需要先加入。"))
            }

            Section {
                NavigationLink {
                    PrivacyDataView()
                } label: {
                    Label(String(localized: "隐私与数据"), systemImage: "hand.raised")
                }

                NavigationLink {
                    OpenSourceLicensesView()
                } label: {
                    Label(String(localized: "开源软件与内容"), systemImage: "doc.text")
                }
            }

            // PB-015 PR-4（M6）：诊断入口从根设置页独立组迁入关于页尾部。
            Section {
                NavigationLink {
                    DiagnosticsSettingsView(notificationSettings: notificationSettings)
                } label: {
                    Label(
                        AboutSettingsCopy.diagnosticsEntryTitle,
                        systemImage: "waveform.path.ecg.text"
                    )
                }
            } header: {
                Text(AboutSettingsCopy.diagnosticsSectionHeader)
            } footer: {
                Text(String(localized: "本机记录、分类与高级排查。排查问题时再打开即可。"))
            }

            if let filingNumber = AppAboutContact.icpFilingDisplayText(AppAboutContact.icpFilingNumber),
                let filingLookupURL = AppAboutContact.icpFilingLookupURL
            {
                Section {
                    Button {
                        openURL(filingLookupURL)
                    } label: {
                        LabeledContent(String(localized: "ICP 备案号"), value: filingNumber)
                    }
                    .contentShape(Rectangle())
                }
            }
        }
        .textSelection(.enabled)
        .navigationTitle(String(localized: "关于"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
