#if os(macOS)
import Foundation

/// Looks for a newer sender on GitHub. It only reports one; downloading and installing is up to the user.
public struct Update: Equatable, Sendable {
    public let version: String
    public let page: URL

    static let feed = URL(string: "https://api.github.com/repos/zhoudians/SoundBridge/releases?per_page=30")!

    private struct Release: Decodable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
    }

    /// The newest release if it is newer than `current`, else nil. Throws when GitHub can't be reached.
    public static func check(current: String) async throws -> Update? {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(from: feed)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try newer(than: current, in: data)
    }

    /// Pre-releases count only as long as there is no regular release.
    static func newer(than current: String, in json: Data) throws -> Update? {
        let all = try JSONDecoder().decode([Release].self, from: json).filter { !$0.draft }
        let stable = all.filter { !$0.prerelease }
        let found = (stable.isEmpty ? all : stable).compactMap { r in parse(r.tag_name).map { (r.tag_name, $0) } }
        guard let mine = parse(current), let best = found.max(by: { $0.1.lexicographicallyPrecedes($1.1) }),
              mine.lexicographicallyPrecedes(best.1) else { return nil }
        // The tag is only digits, dots and perhaps a "v" here, so it is safe in a URL.
        return Update(version: best.0.hasPrefix("v") ? String(best.0.dropFirst()) : best.0,
                      page: URL(string: "https://github.com/zhoudians/SoundBridge/releases/tag/\(best.0)")!)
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
