import CryptoKit
import Foundation
import Network

/// Finds every paired receiver on the network and streams 48 kHz stereo Int16 to each one
/// that is selected. Every receiver gets its own session. All state lives on `queue`.
public final class SenderClient: @unchecked Sendable {
    public struct Receiver: Identifiable, Equatable, Sendable {
        /// The device's own ID, or its address if it is too old to report one.
        public var id: String
        public var name: String
        /// The receiver wants this source (its switch for this computer is on).
        public var enabled: Bool
        /// This computer chose to send to it.
        public var selected: Bool
        public var bufferMs: Double
        public var lost: Int
        /// Version of the app on the device; nil if it is too old to say.
        public var version: String?
        public var sending: Bool { enabled && selected }
    }

    public struct State: Equatable, Sendable {
        /// Connected receivers, sorted by name.
        public var receivers: [Receiver] = []
        /// Receivers that answered but do not know this computer yet.
        public var unpaired = 0
        public init() {}
    }

    private struct Session {
        let id: UInt64
        let tx: SymmetricKey
        let rx: SymmetricKey
        var counter: UInt64 = 0
        var lastStatus: UInt64 = 0
    }

    /// One address a receiver may be reached at.
    private final class Link {
        let endpoint: NWEndpoint
        let connection: NWConnection
        var hello: UInt64?
        var session: Session?
        var status: StatusMessage?
        var lastHeard = Date.distantPast
        var lastUnknown = Date.distantPast
        var frame: UInt64 = 0
        /// Clock comparisons of the last minute, receiver minus sender.
        var clocks: [(roundTrip: Int64, offset: Int64, at: Int64)] = []
        /// The most trustworthy one: half the round trip bounds its error, plus what two clocks may drift apart since (50 ppm).
        func bestClock(_ now: Int64) -> (roundTrip: Int64, offset: Int64, at: Int64)? {
            clocks.min { Double($0.roundTrip) / 2 + Double(now - $0.at) * 5e-5 < Double($1.roundTrip) / 2 + Double(now - $1.at) * 5e-5 }
        }
        init(_ e: NWEndpoint, _ c: NWConnection) { endpoint = e; connection = c }
        var key: String { status?.id ?? "\(endpoint)" }
    }

    private var pairing: Pairing
    private let version: String?
    private let queue = DispatchQueue(label: "btmix.sender", qos: .userInteractive)
    private var browser: NWBrowser?
    private var discovered: [NWEndpoint] = []
    private var manual: [NWEndpoint] = []
    private var links: [NWEndpoint: Link] = [:]
    /// Addresses that turned out to reach a receiver already connected through another one.
    private var aliases: [NWEndpoint: String] = [:]
    private var excluded: Set<String> = []
    private var timer: DispatchSourceTimer?
    private var fastTimer: DispatchSourceTimer?
    private var sync = true
    /// When the next audio packet is due to be sent, smoothed: capture delivers in lumps.
    private var nextSend: Double?

    /// The delay (µs) all synchronized devices currently share, and when it was last adjusted; nil while fewer than two play.
    private var groupDelay: (value: Double, at: Int64)?

    private var pcm = Data()
    private var quietPackets = 0
    private var state: State?
    /// Called on an internal queue.
    public var onState: (@Sendable (State) -> Void)?

    /// `version` is shown on receivers.
    public init(pairing: Pairing, version: String? = nil) {
        self.pairing = pairing
        self.version = version
    }

    public func start(host: String? = nil, discover: Bool = true, excluded: Set<String> = []) {
        queue.async {
            self.excluded = excluded
            self.setManual(host)
            if discover { self.browse() }
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now(), repeating: 1)
            t.setEventHandler { [weak self = self] in self?.tick() }
            t.resume()
            self.timer = t
            // Compare clocks more often while there are devices to keep together.
            let f = DispatchSource.makeTimerSource(queue: self.queue)
            f.schedule(deadline: .now() + 0.25, repeating: 0.25)
            f.setEventHandler { [weak self = self] in
                guard let self else { return }
                let links = self.syncLinks
                if links.count > 1 { self.ping(links) }
            }
            f.resume()
            self.fastTimer = f
        }
    }

    /// Fixed addresses for networks that block discovery, separated by commas or spaces,
    /// each optionally with a port ("192.168.1.5, 192.168.1.6:47801", "[fe80::1]:47800"). Nil or empty clears them.
    public func setHost(_ host: String?) {
        queue.async { self.setManual(host); self.tick() }
    }

    /// Receivers (by `Receiver.id`) that should get no audio. They stay connected and listed.
    public func setExcluded(_ ids: Set<String>) {
        queue.async { self.excluded = ids; self.publish() }
    }

    /// Whether several receivers play in step. They then all wait for the slowest one.
    public func setSync(_ on: Bool) {
        queue.async { self.sync = on; self.ping(self.links.values.filter { $0.session != nil }) }
    }

    /// Changes the name shown on receivers, or the key after `Pairing.rekeyed()`.
    /// A new key ends every session; devices without the new code then report "not paired".
    public func setPairing(_ p: Pairing) {
        queue.async {
            guard p.id != self.pairing.id || p.key != self.pairing.key else { self.pairing = p; return }
            for l in self.links.values where l.session != nil { self.send(.bye, Data(), on: l) }
            self.links.values.forEach { l in self.queue.asyncAfter(deadline: .now() + 0.1) { l.connection.cancel() } }
            self.links = [:]
            self.aliases = [:]
            self.pairing = p
            self.tick()
        }
    }

    public func stop() {
        queue.sync {
            for l in links.values where l.session != nil { send(.bye, Data(), on: l) }
            timer?.cancel()
            timer = nil
            fastTimer?.cancel()
            fastTimer = nil
            browser?.cancel()
            links.values.forEach { l in queue.asyncAfter(deadline: .now() + 0.1) { l.connection.cancel() } }
            links = [:]
        }
    }

    public func send(_ data: Data) {
        queue.async { self.packetize(data) }
    }

    private func setManual(_ hosts: String?) {
        manual = (hosts ?? "").split(whereSeparator: { $0 == "," || $0 == " " || $0 == "，" }).compactMap { item in
            var h = String(item), port = Wire.defaultPort
            if let i = h.lastIndex(of: ":"), let p = UInt16(h[h.index(after: i)...]),
               h.hasPrefix("[") || h.firstIndex(of: ":") == i {  // not a bare IPv6 address
                port = p
                h = String(h[..<i])
            }
            h = h.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            guard !h.isEmpty, let p = NWEndpoint.Port(rawValue: port) else { return nil }
            return .hostPort(host: .init(h), port: p)
        }
    }

    private func browse() {
        let b = NWBrowser(for: .bonjour(type: Wire.serviceType, domain: nil), using: .udp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            // One device can show up once per network interface; talk to it once.
            self.discovered = Array(Set(results.map { r -> NWEndpoint in
                if case .service(let n, let t, let d, _) = r.endpoint { return .service(name: n, type: t, domain: d, interface: nil) }
                return r.endpoint
            }))
            self.tick()
        }
        b.stateUpdateHandler = { [weak self] s in
            guard case .failed = s, let self else { return }
            self.queue.asyncAfter(deadline: .now() + 2) { if self.timer != nil { self.browse() } }
        }
        browser = b
        b.start(queue: queue)
    }

    private var connectedKeys: Set<String> {
        Set(links.values.compactMap { $0.session != nil && $0.status != nil ? $0.key : nil })
    }

    private func tick() {
        guard timer != nil else { return }
        let targets = Set(discovered + manual)
        for l in Array(links.values) {
            if l.session != nil, l.lastHeard.timeIntervalSinceNow < -4 {
                drop(l)  // its address may have changed; resolve again
            } else if l.session == nil, !targets.contains(l.endpoint) {
                drop(l)
            }
        }
        ping(links.values.filter { $0.session != nil })
        let connected = connectedKeys
        for e in targets where links[e]?.session == nil {
            if let k = aliases[e], connected.contains(k) { continue }
            sayHello(e)
        }
        publish()
    }

    private func drop(_ l: Link) {
        l.connection.cancel()
        if links[l.endpoint] === l { links[l.endpoint] = nil }
    }

    private func sayHello(_ e: NWEndpoint) {
        let link = links[e] ?? {
            let p = NWParameters.udp
            p.serviceClass = .interactiveVoice
            let c = NWConnection(to: e, using: p)
            let l = Link(e, c)
            links[e] = l
            c.stateUpdateHandler = { [weak self, weak l] s in
                guard case .failed = s, let self, let l else { return }
                self.drop(l)
                self.publish()
            }
            c.start(queue: queue)
            receive(l)
            return l
        }()
        let id = UInt64.random(in: .min ... .max)
        link.hello = id
        let h = Header(type: .hello, senderID: pairing.id, sessionID: id, counter: .random(in: .min ... .max))
        let key = Crypto.handshakeKey(psk: pairing.key, sessionID: id, toReceiver: true)
        link.connection.send(content: Crypto.seal(h, try! JSONEncoder().encode(PingMessage(name: pairing.name)), key: key),
                             completion: .idempotent)
    }

    private func receive(_ l: Link) {
        l.connection.receiveMessage { [weak self, weak l] data, _, _, error in
            guard let self, let l else { return }
            if let data { self.handle(data, l) }
            if error == nil { self.receive(l) } else { self.drop(l) }
        }
    }

    private func handle(_ data: Data, _ l: Link) {
        let now = Wire.now()
        guard links[l.endpoint] === l, let h = Header(data), h.senderID == pairing.id else { return }
        switch h.type {
        case .unknownSender where l.session == nil && l.hello == h.sessionID:
            l.lastUnknown = Date()
            publish()
        case .welcome where l.session == nil && l.hello == h.sessionID:
            let key = Crypto.handshakeKey(psk: pairing.key, sessionID: h.sessionID, toReceiver: false)
            guard let body = Crypto.open(data, header: h, key: key), body.count == 8 else { return }
            let n = body.readBE(at: 0)
            l.session = Session(id: h.sessionID,
                                tx: Crypto.sessionKey(psk: pairing.key, sessionID: h.sessionID, receiverNonce: n, toReceiver: true),
                                rx: Crypto.sessionKey(psk: pairing.key, sessionID: h.sessionID, receiverNonce: n, toReceiver: false))
            l.lastHeard = Date()
            l.lastUnknown = .distantPast
            l.frame = 0
            l.clocks = []
            ping([l])
        case .status:
            guard let s = l.session, s.id == h.sessionID, h.counter > s.lastStatus,
                  let body = Crypto.open(data, header: h, key: s.rx),
                  let m = try? JSONDecoder().decode(StatusMessage.self, from: body) else { return }
            l.session!.lastStatus = h.counter
            l.lastHeard = Date()
            l.status = m
            if let t = m.t, let c = m.clock, now >= t, now - t < 1_000_000 {
                l.clocks = l.clocks.suffix(239) + [(now - t, c - (t + now) / 2, now)]
            }
            // A receiver keeps one session per sender, so it just dropped any other link to it.
            if let rid = m.id {
                for other in links.values where other !== l && other.status?.id == rid {
                    aliases[other.endpoint] = rid
                    drop(other)
                }
                aliases[l.endpoint] = nil
            }
            publish()
        default: break
        }
    }

    private var targets: [Link] {
        links.values.filter { $0.session != nil && $0.status?.enabled == true && !excluded.contains($0.key) }
    }

    /// Receivers to keep in step; empty when off. Those too old to synchronize play on their own.
    private var syncLinks: [Link] { sync ? targets.filter { $0.status?.need != nil } : [] }

    /// Also carries the schedule for synchronized playback: every device is told, in its own clock,
    /// when to let the next packet be heard. That moment is set by the device that needs longest.
    private func ping(_ to: [Link]) {
        let now = Wire.now()
        // A device that just joined first plays on its own for about two seconds, until its clock and needs are known well.
        let ready = syncLinks.filter { $0.clocks.count >= 8 }
        var due: Double?
        if ready.count > 1, let n = nextSend, Double(now) - n < 1_000_000 {
            let delay = ready.map { $0.status!.need! * 1000 + Double($0.bestClock(now)!.roundTrip) / 2 }.max()!
            due = n + settledDelay(delay, now)
        } else if ready.count < 2 { groupDelay = nil }
        for l in to {
            var m = PingMessage(name: pairing.name, t: Wire.now())
            m.ver = version
            if let due, ready.contains(where: { $0 === l }) {
                m.frame = Int64(l.frame)
                m.at = Int64(due) + l.bestClock(now)!.offset
            }
            send(.ping, try! JSONEncoder().encode(m), on: l)
        }
    }

    /// Every change of the shared delay is one all devices must follow, so it starts with some room to spare,
    /// rises only when that is used up, and falls too slowly to hear (1 ms per second).
    private func settledDelay(_ needed: Double, _ now: Int64) -> Double {
        let roomy = min(needed + 40_000, 600_000)
        guard let g = groupDelay else { groupDelay = (roomy, now); return roomy }
        let value = needed > g.value ? roomy : max(min(g.value, roomy), g.value - Double(now - g.at) / 1000)
        groupDelay = (value, now)
        return value
    }

    private func schedule() {
        let now = Double(Wire.now())
        var n = nextSend ?? now
        n = abs(now - n) > 100_000 ? now : n + (now - n) * 0.002
        nextSend = n + Double(Wire.framesPerPacket) / Wire.sampleRate * 1e6
    }

    private func packetize(_ data: Data) {
        let targets = targets
        guard !targets.isEmpty else { pcm.removeAll(); return }
        pcm.append(data)
        let size = Wire.framesPerPacket * 4
        while pcm.count >= size {
            let chunk = pcm.prefix(size)
            schedule()
            // After a second of digital silence stop transmitting to spare the phones' radios.
            quietPackets = chunk.allSatisfy { $0 == 0 } ? quietPackets + 1 : 0
            for l in targets {
                if quietPackets <= 200 {
                    var body = Data(capacity: size + 8)
                    body.appendBE(l.frame)
                    body.append(chunk)
                    send(.audio, body, flags: quietPackets == 200 ? Header.flagEndOfBurst : 0, on: l)
                }
                l.frame += UInt64(Wire.framesPerPacket)
            }
            pcm = Data(pcm.dropFirst(size))
        }
    }

    private func send(_ type: PacketType, _ body: Data, flags: UInt8 = 0, on l: Link) {
        guard l.session != nil else { return }
        l.session!.counter += 1
        let s = l.session!
        let h = Header(type: type, flags: flags, senderID: pairing.id, sessionID: s.id, counter: s.counter)
        l.connection.send(content: Crypto.seal(h, body, key: s.tx), completion: .idempotent)
    }

    private func publish() {
        var new = State()
        var seen = Set<String>()
        for l in links.values {
            if l.session != nil, let m = l.status, seen.insert(l.key).inserted {
                new.receivers.append(Receiver(id: l.key, name: m.name, enabled: m.enabled, selected: !excluded.contains(l.key),
                                              bufferMs: m.bufferMs, lost: m.lost, version: m.ver))
            } else if l.session == nil, l.lastUnknown.timeIntervalSinceNow > -3 {
                new.unpaired += 1
            }
        }
        new.receivers.sort { ($0.name, $0.id) < ($1.name, $1.id) }
        if new != state { state = new; onState?(new) }
    }
}
