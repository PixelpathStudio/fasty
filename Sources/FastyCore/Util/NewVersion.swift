import Foundation

/// A newer published version of Fasty (RELEASE_PLAN, decision E). Fasty tells about it and opens
/// its website; it never downloads or installs anything itself.
public struct NewVersion: Sendable, Equatable {
    public var version: String

    /// Fasty's website, where people get it. The page opened is always this one, whatever the answer says.
    public static let page = URL(string: "https://fasty.pixelpathstudio.in/")!
    /// The published version, as `{"version":"1.0.0"}` (scripts/site.sh writes it).
    public static let latest = page.appending(path: "latest.json")

    /// The website's answer. The question carries nothing: no cookies, no version, no name of this
    /// Mac, and an answer that sends it elsewhere is not followed.
    public static func ask() async -> Data? {
        final class Stay: NSObject, URLSessionTaskDelegate {
            func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                            newRequest request: URLRequest) async -> URLRequest? { nil }
        }
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.urlCache = nil
        c.httpAdditionalHeaders = ["User-Agent": "Fasty", "Accept-Language": "en"]
        c.timeoutIntervalForRequest = 15
        let session = URLSession(configuration: c, delegate: Stay(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(from: latest), (response as? HTTPURLResponse)?.statusCode == 200,
              data.count <= 4096 else { return nil }
        return data
    }

    /// The website's answer when it names a version newer than `current`.
    public init?(answer: Data, newerThan current: String) {
        struct Published: Decodable { var version: String }
        guard let v = try? JSONDecoder().decode(Published.self, from: answer).version,
              let new = Self.numbers(v), let old = Self.numbers(current), Self.isNewer(new, than: old) else { return nil }
        version = v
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
