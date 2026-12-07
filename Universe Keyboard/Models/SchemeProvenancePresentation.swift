import Foundation

/// Shared 版本与下载来源 rows for every catalog scheme.
///
/// Fill rules come from catalog distribution presence, not `schemaID`.
/// Builtin / no-distribution schemes keep the same seven titles with honest
/// empty copy so a future third-party catalog entry inherits this UI.
nonisolated struct SchemeProvenancePresentation: Equatable, Sendable {
    nonisolated struct Row: Equatable, Identifiable, Sendable {
        nonisolated enum Style: Equatable, Sendable {
            case plain
            case monospacedSelectable
        }

        let title: String
        let value: String
        let style: Style

        var id: String { title }
    }

    static let navigationTitle = String(localized: "版本与下载来源")
    static let distributionFooter =
        String(localized: "App 仅在你开始下载后轻量选择来源，并在解压和部署前校验固定版本与内容。")
    static let builtinFooter = String(localized: "此方案随 App 内置，无需下载来源。")

    static let versionTitle = String(localized: "版本")
    static let sourceTitle = String(localized: "下载来源")
    static let urlTitle = String(localized: "下载地址")
    static let upstreamTitle = String(localized: "上游版本")
    static let archiveSizeTitle = String(localized: "归档大小")
    static let archiveSHATitle = String(localized: "归档 SHA-256")
    static let integrityTitle = String(localized: "完整性")

    let footer: String
    let rows: [Row]

    static func make(
        isDistributionBacked: Bool,
        installedVersion: String?,
        manifestVersion: String?,
        source: RimeSchemeSourceVariant?,
        hasVerifiedReceipt: Bool
    ) -> SchemeProvenancePresentation {
        if isDistributionBacked {
            return distribution(
                manifestVersion: manifestVersion,
                source: source,
                hasVerifiedReceipt: hasVerifiedReceipt
            )
        }
        return builtin(installedVersion: installedVersion)
    }

    private static func builtin(installedVersion: String?) -> SchemeProvenancePresentation {
        SchemeProvenancePresentation(
            footer: builtinFooter,
            rows: [
                Row(
                    title: versionTitle, value: nonempty(installedVersion) ?? String(localized: "随 App 内置"),
                    style: .plain),
                Row(title: sourceTitle, value: String(localized: "随 App 内置"), style: .plain),
                Row(title: urlTitle, value: String(localized: "不适用"), style: .plain),
                Row(title: upstreamTitle, value: String(localized: "不适用"), style: .plain),
                Row(title: archiveSizeTitle, value: String(localized: "不适用"), style: .plain),
                Row(title: archiveSHATitle, value: String(localized: "不适用"), style: .plain),
                Row(title: integrityTitle, value: String(localized: "不适用"), style: .plain),
            ]
        )
    }

    private static func distribution(
        manifestVersion: String?,
        source: RimeSchemeSourceVariant?,
        hasVerifiedReceipt: Bool
    ) -> SchemeProvenancePresentation {
        let archiveSize = source.map {
            ByteCountFormatter.string(fromByteCount: $0.expectedByteCount, countStyle: .file)
        }
        return SchemeProvenancePresentation(
            footer: distributionFooter,
            rows: [
                Row(title: versionTitle, value: nonempty(manifestVersion) ?? String(localized: "未知"), style: .plain),
                Row(
                    title: sourceTitle,
                    value: nonempty(source?.displayName) ?? String(localized: "下载时自动选择"),
                    style: .plain
                ),
                Row(
                    title: urlTitle,
                    value: source?.downloadURL.absoluteString ?? String(localized: "下载完成后显示"),
                    style: source == nil ? .plain : .monospacedSelectable
                ),
                Row(
                    title: upstreamTitle,
                    value: nonempty(source?.upstreamRevision) ?? String(localized: "下载完成后显示"),
                    style: source == nil ? .plain : .monospacedSelectable
                ),
                Row(title: archiveSizeTitle, value: archiveSize ?? String(localized: "下载完成后显示"), style: .plain),
                Row(
                    title: archiveSHATitle,
                    value: nonempty(source?.archiveSHA256) ?? String(localized: "下载完成后显示"),
                    style: source == nil ? .plain : .monospacedSelectable
                ),
                Row(
                    title: integrityTitle,
                    value: hasVerifiedReceipt ? String(localized: "SHA-256 已验证") : String(localized: "下载后验证"),
                    style: .plain
                ),
            ]
        )
    }

    private static func nonempty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}
