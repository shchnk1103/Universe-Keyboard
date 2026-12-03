import Foundation

/// Accepts only `universekeyboard://settings` with an empty path and no
/// credentials, port, query, or fragment. Every other URL is ignored.
nonisolated enum UniverseKeyboardSettingsRoute {
    static let scheme = "universekeyboard"
    static let host = "settings"

    static func selectsSettings(for url: URL) -> Bool {
        guard url.scheme?.lowercased() == scheme else { return false }
        guard url.host?.lowercased() == host else { return false }
        guard url.user == nil, url.password == nil else { return false }
        guard url.port == nil else { return false }
        guard url.query == nil, url.fragment == nil else { return false }
        guard url.path.isEmpty else { return false }
        // `URL.port` and `URLComponents.rangeOfPort` are both nil for
        // `universekeyboard://settings:` (an empty port). The raw authority
        // is the check that rejects it.
        return authorityHasNoPort(url.absoluteString)
    }

    /// True when the authority after `://` is exactly a host, with no port
    /// separator. Userinfo is rejected by the caller before this runs.
    private static func authorityHasNoPort(_ absoluteString: String) -> Bool {
        guard let schemeSeparator = absoluteString.range(of: "://") else { return false }
        let remainder = absoluteString[schemeSeparator.upperBound...]
        let authorityEnd =
            remainder.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? remainder.endIndex
        let authority = remainder[..<authorityEnd]
        guard !authority.isEmpty else { return false }
        let hostAndPort =
            authority.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false).last ?? authority
        return !hostAndPort.contains(":")
    }
}

/// Cold-start URLs can arrive before `ContentView` exists. A second delivery of
/// the same pending request does not stack, so the scene and the view can both
/// forward one open without selecting Settings twice.
@MainActor
final class UniverseKeyboardSettingsRouteCenter {
    static let shared = UniverseKeyboardSettingsRouteCenter()

    private(set) var settingsRequestID = 0
    private var consumedRequestID = 0

    func receive(_ url: URL) {
        guard UniverseKeyboardSettingsRoute.selectsSettings(for: url) else { return }
        guard settingsRequestID == consumedRequestID else { return }
        settingsRequestID += 1
    }

    /// Returns whether Settings should be selected, then marks the request consumed.
    func consumeLatestRequest() -> Bool {
        guard settingsRequestID > consumedRequestID else { return false }
        consumedRequestID = settingsRequestID
        return true
    }
}
