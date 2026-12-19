import Foundation
import Testing
@testable import BTMixCore

@Test func pairingRoundTrip() {
    let p = Pairing.generate(name: "书房 Mac & PC")
    #expect(Pairing(url: p.url) == p)
    #expect(Pairing(url: "btmix://pair?id=1&key=short") == nil)
    #expect(Pairing(url: "https://example.com") == nil)
}

@Test func sealedPacketsRejectTampering() {
    let key = Crypto.sessionKey(psk: Data(count: 32), sessionID: 1, receiverNonce: 2, toReceiver: true)
    let h = Header(type: .audio, senderID: 7, sessionID: 1, counter: 9)
    let p = Crypto.seal(h, Data("hi".utf8), key: key)
    #expect(Crypto.open(p, header: Header(p)!, key: key) == Data("hi".utf8))
    for i in [6, 12, 33, p.count - 1] {
        var bad = p
        bad[i] ^= 1
        #expect(Header(bad).flatMap { Crypto.open(bad, header: $0, key: key) } == nil)
    }
}

