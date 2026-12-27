import Foundation

/// A newer published version of Fasty (RELEASE_PLAN, decision E). Fasty tells about it and opens
/// its page; it never downloads or installs anything itself.
public struct NewVersion: Sendable, Equatable {
    public var version: String
    public var page: URL

    /// Where the releases are published.
    public static let repository = "PixelpathStudio/fasty"
    public static var latest: URL { URL(string: "https://api.github.com/repos/\(repository)/releases/latest")! }

    /// The release in GitHub's answer when it is newer than `current`. Drafts and trial versions
    /// are not told about, and a page anywhere but the project's own is not opened.
    public init?(answer: Data, newerThan current: String) {
        struct Release: Decodable { var tag_name: String; var html_url: URL; var draft: Bool?; var prerelease: Bool? }
        guard let r = try? JSONDecoder().decode(Release.self, from: answer), r.draft != true, r.prerelease != true,
              r.html_url.scheme == "https", r.html_url.host == "github.com",
              r.html_url.path.lowercased().hasPrefix("/\(Self.repository.lowercased())/") else { return nil }
        let v = r.tag_name.hasPrefix("v") ? String(r.tag_name.dropFirst()) : r.tag_name
        guard let new = Self.numbers(v), let old = Self.numbers(current), Self.isNewer(new, than: old) else { return nil }
        version = v
        page = r.html_url
    }

    static func numbers(_ v: String) -> [Int]? {
        let parts = v.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        return parts.isEmpty || parts.contains(nil) ? nil : parts.compactMap(\.self)
    }

    static func isNewer(_ a: [Int], than b: [Int]) -> Bool {
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}
