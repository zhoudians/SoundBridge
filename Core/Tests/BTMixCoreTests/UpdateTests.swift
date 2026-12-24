#if os(macOS)
import Foundation
import Testing
@testable import BTMixCore

private func feed(_ r: (String, draft: Bool, pre: Bool)...) -> Data {
    try! JSONSerialization.data(withJSONObject: r.map { ["tag_name": $0.0, "draft": $0.draft, "prerelease": $0.pre] })
}

@Test func newestReleaseIsOffered() throws {
    let pre = feed(("v0.9", false, true), ("v0.10.0", false, true), ("v1.0", true, false), ("nightly", false, true))
    #expect(try Update.newer(than: "0.2.0", in: pre)?.version == "0.10.0")
    #expect(try Update.newer(than: "0.2.0", in: pre)?.page.absoluteString == "https://github.com/zhoudians/SoundBridge/releases/tag/v0.10.0")
    #expect(try Update.newer(than: "0.10", in: pre) == nil)
    #expect(try Update.newer(than: "0.11.0", in: pre) == nil)
}

@Test func preReleasesGiveWayToRegularOnes() throws {
    let mixed = feed(("v1.1.0", false, true), ("v1.0.0", false, false))
    #expect(try Update.newer(than: "0.2.0", in: mixed)?.version == "1.0.0")
    #expect(try Update.newer(than: "1.0.0", in: mixed) == nil)
    #expect(try Update.newer(than: "1.0.0", in: feed()) == nil)
}
#endif
