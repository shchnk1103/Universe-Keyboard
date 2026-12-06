import KeyboardCore
import SwiftUI

struct CharacterKeyStyleSettingsView: View {
    @State private var size = 17
    @State private var bold = false
    @State private var chinese26 = "upper"
    @State private var chinese9 = "upper"
    @State private var english26 = "followShift"
    private var defaults: UserDefaults? { UserDefaults(suiteName: "group.com.DoubleShy0N.Universe-Keyboard") }

    var body: some View {
        Form {
            Section(String(localized: "预览")) {
                HStack {
                    ForEach(["A", "WXYZ", ","], id: \.self) { label in
                        Text(label).font(.system(size: CGFloat(size), weight: bold ? .bold : .regular))
                            .frame(maxWidth: .infinity, minHeight: 40)
                    }
                }
            }
            Section {
                HStack {
                    Text("\(size)"); if size == 17 { Text("默认").foregroundStyle(.secondary) }
                }
                AppSlider(
                    value: Binding(
                        get: { Double(size) },
                        set: { value in
                            size = Int(value)
                            CharacterKeyStyle.saveSize(size, defaults: defaults)
                        }),
                    in: 13...22,
                    step: 1,
                    accessibilityLabel: String(localized: "字符字号"))
                HStack(spacing: 0) {
                    Text(String(localized: "小"))
                    Spacer()
                    Text(String(localized: "大"))
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                Toggle(
                    String(localized: "加粗"),
                    isOn: Binding(
                        get: { bold },
                        set: {
                            bold = $0; defaults?.set($0, forKey: CharacterKeyStyle.boldKey)
                        }))
                Picker(
                    String(localized: "中文 26 键"),
                    selection: Binding(
                        get: { chinese26 },
                        set: {
                            chinese26 = $0; defaults?.set($0, forKey: CharacterKeyStyle.chinese26Key)
                        })
                ) {
                    Text(String(localized: "大写")).tag("upper"); Text(String(localized: "小写")).tag("lower")
                }
                Picker(
                    String(localized: "中文九宫格"),
                    selection: Binding(
                        get: { chinese9 },
                        set: {
                            chinese9 = $0; defaults?.set($0, forKey: CharacterKeyStyle.chinese9Key)
                        })
                ) {
                    Text(String(localized: "大写")).tag("upper"); Text(String(localized: "小写")).tag("lower")
                }
                Picker(
                    String(localized: "英文 26 键"),
                    selection: Binding(
                        get: { english26 },
                        set: {
                            english26 = $0; defaults?.set($0, forKey: CharacterKeyStyle.english26Key)
                        })
                ) {
                    Text(String(localized: "跟随 Shift")).tag("followShift");
                    Text(String(localized: "固定大写")).tag("upper"); Text(String(localized: "固定小写")).tag("lower")
                }
            } footer: {
                Text(String(localized: "更改在键盘下次出现时生效。未开启完全访问时共享设置可能不可用，键盘使用默认样式。"))
            }
        }
        .navigationTitle(String(localized: "字符键样式"))
        .onAppear {
            let style = CharacterKeyStyle(defaults: defaults)
            size = style.size; bold = style.bold
            chinese26 = style.chinese26.rawValue; chinese9 = style.chinese9.rawValue;
            english26 = style.english26.rawValue
        }
    }
}
