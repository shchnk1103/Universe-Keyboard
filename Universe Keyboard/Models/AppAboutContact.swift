import Foundation

/// Contact and identity helpers for the main-App About page (`PD-APP-ABOUT-001`).
enum AppAboutContact: Sendable {
    nonisolated static let emailAddress = "doubleshy0n@gmail.com"
    nonisolated static let xiaohongshuURLString = "https://xhslink.cn/o/7lEn4EM0BtP"
    /// Public TestFlight invite for the 1.0.7 beta line (UI-107-TESTFLIGHT-LINK-001).
    nonisolated static let testFlightURLString = "https://testflight.apple.com/join/t48JR3Q3"
    // 号码来自工信部备案。
    nonisolated static let icpFilingNumber: String? = "浙ICP备2026098735号"
    nonisolated static let icpFilingLookupURLString = "https://beian.miit.gov.cn/"

    /// Total URL construction: a malformed literal yields `nil` and the caller omits the
    /// row instead of trapping (BUG-105-APP-LAUNCH-CRASH-001 P1).
    nonisolated static func parseURL(_ string: String) -> URL? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(string: trimmed)
    }

    nonisolated static var icpFilingLookupURL: URL? {
        parseURL(icpFilingLookupURLString)
    }

    nonisolated static func icpFilingDisplayText(_ number: String?) -> String? {
        guard let text = number?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        return text
    }

    nonisolated static var xiaohongshuURL: URL? {
        parseURL(xiaohongshuURLString)
    }

    nonisolated static var testFlightURL: URL? {
        parseURL(testFlightURLString)
    }

    nonisolated static func feedbackMailSubject(version: String, build: String) -> String {
        "Universe Keyboard 反馈 · \(version) (Build \(build))"
    }

    nonisolated static func feedbackMailtoURL(version: String, build: String) -> URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = emailAddress
        components.queryItems = [
            URLQueryItem(name: "subject", value: feedbackMailSubject(version: version, build: build))
        ]
        return components.url
    }

    nonisolated static func marketingVersion(from bundle: Bundle = .main) -> String {
        bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }

    nonisolated static func buildNumber(from bundle: Bundle = .main) -> String {
        bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
    }
}
