import CryptoKit
import Foundation

/// Wire format, see PROTOCOL.md. The C# sender mirrors this file; the iOS receiver imports it.
public enum Wire {
    public static let serviceType = "_btmix._udp"
    public static let defaultPort: UInt16 = 47800
    public static let sampleRate = 48000.0
    public static let framesPerPacket = 240  // 5 ms
    public static let headerSize = 32
    public static let version: UInt8 = 1
    static let magic: [UInt8] = Array("BTMX".utf8)
    /// This device's monotonic clock in microseconds. Clocks of different devices share no zero point.
    public static func now() -> Int64 { Int64(DispatchTime.now().uptimeNanoseconds / 1000) }
}

public enum PacketType: UInt8 {
    case hello = 1, welcome, audio, status, ping, unknownSender, bye
}

public struct Header {
    public var type: PacketType
    public var flags: UInt8 = 0
    public var senderID: UInt64
    public var sessionID: UInt64
    public var counter: UInt64

    /// Set on the last audio packet before the sender goes quiet.
    public static let flagEndOfBurst: UInt8 = 1

    public init(type: PacketType, flags: UInt8 = 0, senderID: UInt64, sessionID: UInt64, counter: UInt64) {
        self.type = type
        self.flags = flags
        self.senderID = senderID
        self.sessionID = sessionID
        self.counter = counter
    }

    public func encoded() -> Data {
        var d = Data(Wire.magic)
        d.append(contentsOf: [Wire.version, type.rawValue, flags, 0])
        d.appendBE(senderID)
        d.appendBE(sessionID)
        d.appendBE(counter)
        return d
    }

    public init?(_ data: Data) {
        guard data.count >= Wire.headerSize else { return nil }
        let b = data.startIndex
        guard data[b..<b + 4].elementsEqual(Wire.magic), data[b + 4] == Wire.version,
              let type = PacketType(rawValue: data[b + 5]) else { return nil }
        self.type = type
        flags = data[b + 6]
        senderID = data.readBE(at: 8)
        sessionID = data.readBE(at: 16)
        counter = data.readBE(at: 24)
    }
}

extension Data {
    public mutating func appendBE(_ v: UInt64) {
        Swift.withUnsafeBytes(of: v.bigEndian) { append(contentsOf: $0) }
    }

    public func readBE(at offset: Int) -> UInt64 {
        var v: UInt64 = 0
        for i in 0..<8 { v = v << 8 | UInt64(self[startIndex + offset + i]) }
        return v
    }
}

public enum Crypto {
    public static func bytes(_ v: UInt64...) -> Data {
        var d = Data()
        v.forEach { d.appendBE($0) }
        return d
    }

    static func derive(_ psk: Data, salt: Data, info: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: psk), salt: salt,
                               info: Data(info.utf8), outputByteCount: 32)
    }

    public static func handshakeKey(psk: Data, sessionID: UInt64, toReceiver: Bool) -> SymmetricKey {
        derive(psk, salt: bytes(sessionID), info: toReceiver ? "btmix1 hello" : "btmix1 welcome")
    }

    public static func sessionKey(psk: Data, sessionID: UInt64, receiverNonce: UInt64, toReceiver: Bool) -> SymmetricKey {
        derive(psk, salt: bytes(sessionID, receiverNonce), info: toReceiver ? "btmix1 s2r" : "btmix1 r2s")
    }

    static func nonce(_ counter: UInt64) -> AES.GCM.Nonce {
        try! AES.GCM.Nonce(data: Data(count: 4) + bytes(counter))
    }

    public static func seal(_ header: Header, _ payload: Data, key: SymmetricKey) -> Data {
        let h = header.encoded()
        let box = try! AES.GCM.seal(payload, using: key, nonce: nonce(header.counter), authenticating: h)
        return h + box.ciphertext + box.tag
    }

    public static func open(_ packet: Data, header: Header, key: SymmetricKey) -> Data? {
        guard packet.count >= Wire.headerSize + 16 else { return nil }
        let h = packet.prefix(Wire.headerSize)
        let body = packet.dropFirst(Wire.headerSize)
        guard let box = try? AES.GCM.SealedBox(nonce: nonce(header.counter),
                                               ciphertext: body.dropLast(16), tag: body.suffix(16))
        else { return nil }
        return try? AES.GCM.open(box, using: key, authenticating: h)
    }
}

/// Contents of the QR code shown by a sender.
public struct Pairing: Codable, Equatable, Sendable {
    public var id: UInt64
    public var name: String
    public var key: Data

    public init(id: UInt64, name: String, key: Data) {
        self.id = id
        self.name = name
        self.key = key
    }

    public static func generate(name: String) -> Pairing {
        Pairing(id: .random(in: 1 ... .max), name: name,
                key: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
    }

    /// Same sender ID with a new key: devices that scanned the old code stop working,
    /// and scanning the new one updates the existing entry on the device.
    public func rekeyed() -> Pairing {
        Pairing(id: id, name: name, key: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
    }

    public var url: String {
        var c = URLComponents()
        c.scheme = "btmix"
        c.host = "pair"
        let k = key.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        c.queryItems = [.init(name: "id", value: String(format: "%016llx", id)),
                        .init(name: "key", value: k), .init(name: "name", value: name)]
        return c.string!
    }

    public init?(url: String) {
        guard let c = URLComponents(string: url.trimmingCharacters(in: .whitespacesAndNewlines)),
              c.scheme == "btmix", c.host == "pair" else { return nil }
        func q(_ n: String) -> String? { c.queryItems?.first { $0.name == n }?.value }
        guard let id = q("id").flatMap({ UInt64($0, radix: 16) }), var k = q("key") else { return nil }
        k = k.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while k.count % 4 != 0 { k += "=" }
        guard let key = Data(base64Encoded: k), key.count == 32 else { return nil }
        self.init(id: id, name: q("name") ?? "未命名设备", key: key)
    }
}

/// Sender -> receiver, once per second. Also the HELLO payload.
public struct PingMessage: Codable {
    public var name: String
    /// Sender's clock when this was sent; the receiver echoes it.
    public var t: Int64?
    /// Synchronized playback: `frame` is to be heard when the receiver's clock reads `at`. Absent when not synchronizing.
    public var frame: Int64?
    public var at: Int64?
    /// Version of the sender app, for display only. Optional: older senders leave it out.
    public var ver: String?
    public init(name: String, t: Int64? = nil) { self.name = name; self.t = t }
}

/// Receiver -> sender, in reply to each ping and whenever `enabled` changes.
public struct StatusMessage: Codable {
    public var name: String
    public var enabled: Bool
    public var bufferMs: Double
    public var lost: Int
    /// Stable random ID of the receiving device, so a sender can tell devices apart and remember choices.
    /// Optional: older receivers leave it out.
    public var id: String?
    /// The ping's `t`, and the receiver's own clock at that moment.
    public var t: Int64?
    public var clock: Int64?
    /// How long after a packet arrives this device can have it heard, in ms: its buffer plus its output latency.
    public var need: Double?
    /// Version of the receiver app, for display only.
    public var ver: String?

    public init(name: String, enabled: Bool, bufferMs: Double, lost: Int, id: String? = nil) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.bufferMs = bufferMs
        self.lost = lost
    }
}
