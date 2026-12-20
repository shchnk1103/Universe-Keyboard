import SwiftUI

struct PrivacyDataView: View {
    var body: some View {
        List {
            Section {
                privacyRow(
                    String(localized: "键盘输入不上传"),
                    detail: String(localized: "键盘扩展不向开发者或第三方发送输入内容、候选、上下文或用户词典。你在主 App 开启的标准 RIME 同步另行处理，见下方“网络”说明。"),
                    icon: "keyboard.badge.ellipsis"
                )
                privacyRow(
                    String(localized: "没有广告与跟踪"),
                    detail: String(localized: "不使用广告标识符，不跨 App 跟踪，也不建立用户账户画像。"),
                    icon: "hand.raised"
                )
            } header: {
                Text(String(localized: "核心承诺"))
            }

            Section {
                privacyRow(
                    String(localized: "输入洞察"),
                    detail: String(localized: "默认关闭。开启后只保存不可逆的本地聚合统计，可随时清除。"),
                    icon: "chart.xyaxis.line"
                )
                privacyRow(
                    String(localized: "候选学习"),
                    detail: String(localized: "RIME 用户词典和纠错选择学习保存在设备上的共享容器中。若你在主 App 开启标准 RIME 同步，词典快照可写入你为同步选定的文件夹。"),
                    icon: "character.book.closed"
                )
                privacyRow(
                    String(localized: "上屏后联想"),
                    detail: String(localized: "只在键盘进程内短暂使用本次上屏内容；不读取宿主上下文，也不保存输入历史。"),
                    icon: "text.append"
                )
                privacyRow(
                    String(localized: "诊断日志"),
                    detail: String(localized: "默认关闭，由你手动开启。只在本机记录时间和操作结果的类别与计数，不含输入文字、拼音或候选；只有你主动复制时才会离开 App。"),
                    icon: "waveform.path.ecg.text"
                )
            } header: {
                Text(String(localized: "本地数据"))
            }

            Section {
                Label(String(localized: "完全访问用于共享设置、RIME 资源、本地学习和输入洞察，不用于上传按键。"), systemImage: "lock.shield")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
                Text(
                    String(
                        localized:
                            "「显示剪贴板预览」和完全访问都开启时，键盘出现时会自动读取一次剪贴板文字，用于预览和粘贴；键盘停留期间新复制的内容会自动刷新预览。预览正文加密保存在本机，最多十分钟，粘贴、关闭或超时即删除；不上传，也不进入词库或输入洞察。任一项未开启时不读取，也不显示粘贴条，打字仍可用。"
                    )
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
            } header: {
                Text(String(localized: "完全访问"))
            }

            Section {
                privacyRow(
                    String(localized: "方案下载"),
                    detail: String(
                        localized: "当你请求查询、下载或更新可选输入方案时，主 App 可能连接 GitHub、南京大学开源镜像或 CNB 下载源。键盘输入不会加入这些方案请求。"),
                    icon: "arrow.down.circle"
                )
                privacyRow(
                    String(localized: "可选的 RIME 同步"),
                    detail:
                        String(
                            localized:
                                "Universe 私有设置同步在你选择目的地前保持关闭；设置包离开设备前加密。本机写入的只有设置项，不包括用户词典、输入洞察、日志或输入内容；你其它设备上的本 App 写入的设置项会按字段合并后保留，并一起加密上传。标准 RIME 同步使用你为同步选定的同一个本地或文件提供器文件夹，手动同步前需确认；它调用 RIME 自带的用户数据同步，可能写入用户词典快照和非生成的 YAML/TXT 配置备份，Universe 不对这些文件加密。首次标准同步成功后，自动同步仍需你另行开启；开启后由 iOS 在后台安排执行，不再逐次确认，可能延迟或不执行。"
                        ),
                    icon: "icloud.and.arrow.up"
                )
            } header: {
                Text(String(localized: "网络"))
            }
        }
        .navigationTitle(String(localized: "隐私与数据"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func privacyRow(_ title: String, detail: String, icon: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.body)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}
#Preview {
    NavigationStack {
        PrivacyDataView()
    }
}
