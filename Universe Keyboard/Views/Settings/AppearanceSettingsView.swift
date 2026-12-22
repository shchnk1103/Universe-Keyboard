import KeyboardCore
import SwiftUI

/// PB-015 PR-4（M2）：原「外观」页升级为「显示与外观」页。
///
/// `relocatedEntryTitles` 逐项钉住从 `KeyboardLayoutSettingsView` 迁入的 Entry
/// （顺序即页面渲染顺序），与 `AppPR4StructuralConsolidationTests` 共同回归。
/// 独立 View（`KeyboardHeightSettingsView` / `CandidateFontSettingsView`）保留，
/// Search 深链 `keyboardHeight` / `candidateFont` 仍直达独立页。
enum DisplayAppearanceCopy {
    static let navigationTitle = String(localized: "显示与外观")
    static let characterKeyStyleEntryTitle = String(localized: "字符键样式")
    static let relocatedEntryTitles: [String] = []
}

struct AppearanceSettingsView: View {
    @AppStorage(AppAppearance.storageKey, store: AppAppearance.storage)
    private var appearanceRawValue = AppAppearance.system.rawValue

    /// 开关展示的是**生效值**（用户选择优先于节日窗口），不是存储原值：
    /// 没有用户选择且在窗口内时显示为开，但存储仍为空，窗口规则从不写存储。
    @Environment(\.colorScheme) private var colorScheme
    private var seasonal: AppSeasonalState { .shared }

    /// 开关直接绑全局状态：拨动后写存储并立刻重算，整个 App 同帧生效。
    private var seasonalThemeBinding: Binding<Bool> {
        Binding(
            get: { seasonal.isThemeSwitchOn },
            set: { seasonal.setThemeEnabled($0) })
    }

    /// 说明当前到底有没有生效：窗口外打开了也不会生效，避免用户以为坏了。
    private var seasonalStatusText: String {
        if seasonal.isPreviewForced {
            return String(localized: "调试预览已强制开启，当前生效。")
        }
        if seasonal.isActive {
            return String(localized: "当前生效（节日窗口 12/22–12/28，北京时间）。")
        }
        if seasonal.isThemeSwitchOn {
            return String(localized: "当前不在节日窗口内（12/22–12/28），暂不生效。")
        }
        return String(localized: "已关闭，节日色彩不会出现。")
    }

    private var appearance: AppAppearance {
        AppAppearance(rawValue: appearanceRawValue) ?? .system
    }

    var body: some View {
        Form {
            Section {
                ForEach(AppAppearance.allCases) { option in
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            appearanceRawValue = option.rawValue
                        }
                    } label: {
                        HStack(spacing: 12) {
                            AppIconTile(systemImage: option.symbolName)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(option.title)
                                    .foregroundStyle(.primary)
                                Text(option.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            if option == appearance {
                                Image(systemName: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text(String(localized: "应用显示模式"))
            } footer: {
                Text(String(localized: "仅调整 Universe Keyboard 主 App 的显示模式；键盘会自动匹配当前输入环境的浅色或深色外观。"))
            }

            Section {
                HStack(spacing: 16) {
                    ThemeSample(title: String(localized: "浅色"), background: .white, foreground: .black)
                    ThemeSample(title: String(localized: "深色"), background: .black, foreground: .white)
                }
                .padding(.vertical, 6)
            } header: {
                Text(String(localized: "强调色"))
            } footer: {
                Text(String(localized: "按钮与选中状态采用随外观切换的黑白高对比样式。"))
            }

            Section {
                Toggle(isOn: seasonalThemeBinding) {
                    Text(String(localized: "节日主题"))
                        .foregroundStyle(.primary)
                }
            } header: {
                Text(String(localized: "节日外观"))
            } footer: {
                Text(
                    String(localized: "节日窗口：12 月 22 日 – 12 月 28 日（北京时间）。\n")
                        + seasonalStatusText
                )
            }

            #if DEBUG
                Section {
                    Toggle(
                        isOn: Binding(
                            get: { seasonal.isPreviewForced },
                            set: { seasonal.setPreviewForced($0) })
                    ) {
                        Text(String(localized: "强制预览（仅调试）")).foregroundStyle(.primary)
                    }
                } footer: {
                    Text(String(localized: "调试构建专用：窗口外也强制显示节日外观，用于对照概念稿。正式包不含此项。"))
                }
            #endif
        }
        .onAppear { seasonal.refresh() }
        .navigationTitle(DisplayAppearanceCopy.navigationTitle)
        .tint(seasonal.isActive ? AppSeasonalToken.controlTint(scheme: colorScheme) : .primary)
    }
}

private struct ThemeSample: View {
    let title: String
    let background: Color
    let foreground: Color

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(foreground)
                .frame(width: 12, height: 12)
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(foreground)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 40)
        .background(background)
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                .stroke(Color.primary.opacity(0.12), lineWidth: 1)
        }
    }
}

#Preview {
    NavigationStack {
        AppearanceSettingsView()
    }
}
