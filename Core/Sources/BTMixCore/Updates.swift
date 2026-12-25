#if os(macOS)
import Foundation

/// A newer regular release of the sender on GitHub. Pre-releases and drafts are never offered.
public struct Update: Equatable, Sendable {
    public let version: String
    let tag: String
    public var page: URL { URL(string: "https://github.com/zhoudians/SoundBridge/releases/tag/\(tag)")! }
    var image: URL { URL(string: "https://github.com/zhoudians/SoundBridge/releases/download/\(tag)/SoundBridge-Sender-macOS.dmg")! }

    /// GitHub leaves pre-releases and drafts out here, and answers 404 when there is no regular release.
    static let feed = URL(string: "https://api.github.com/repos/zhoudians/SoundBridge/releases/latest")!

    private struct Release: Decodable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
    }

    /// The latest release if it is newer than `current`, else nil. Throws when GitHub can't be reached.
    public static func check(current: String) async throws -> Update? {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(from: feed)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return try newer(than: current, in: data)
        case 404: return nil
        default: throw URLError(.badServerResponse)
        }
    }

    static func newer(than current: String, in json: Data) throws -> Update? {
        let r = try JSONDecoder().decode(Release.self, from: json)
        guard !r.draft, !r.prerelease, isNewer(r.tag_name, than: current) else { return nil }
        // The tag is only digits, dots and perhaps a "v" here, so it is safe in a URL.
        return Update(version: r.tag_name.hasPrefix("v") ? String(r.tag_name.dropFirst()) : r.tag_name, tag: r.tag_name)
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        guard let a = parse(a), let b = parse(b) else { return false }
        return b.lexicographicallyPrecedes(a)
    }

    /// "v0.2" -> [0, 2, 0]; nil for anything that is not a plain version.
    private static func parse(_ s: String) -> [Int]? {
        let parts = (s.hasPrefix("v") ? s.dropFirst() : s[...]).split(separator: ".", omittingEmptySubsequences: false)
        let n = parts.compactMap { p in p.allSatisfy { ("0"..."9").contains($0) } ? Int(p) : nil }
        guard n.count == parts.count, (1...3).contains(n.count) else { return nil }
        return n + Array(repeating: 0, count: 3 - n.count)
    }
}
#endif
