import CryptoKit
import Foundation
import Network

/// Finds a paired receiver and streams 48 kHz stereo Int16 to it. All state lives on `queue`.
public final class SenderClient: @unchecked Sendable {
    public enum State: Equatable, Sendable {
        case searching
        case notPaired
        case connected(receiver: String, enabled: Bool, bufferMs: Double, lost: Int)
    }

    private struct Session {
        let id: UInt64
        let tx: SymmetricKey
        let rx: SymmetricKey
        var counter: UInt64 = 0
        var lastStatus: UInt64 = 0
    }

    private let pairing: Pairing
    private let queue = DispatchQueue(label: "btmix.sender", qos: .userInteractive)
    private var browser: NWBrowser?
    private var discovered: [NWEndpoint] = []
    private var manual: NWEndpoint?
    private var links: [NWEndpoint: NWConnection] = [:]
    private var hellos: [NWEndpoint: UInt64] = [:]
    private var session: Session?
    private var connection: NWConnection?
    private var lastHeard = Date.distantPast
    private var lastUnknown = Date.distantPast
    private var status: StatusMessage?
    private var timer: DispatchSourceTimer?

    private var pcm = Data()
    private var frame: UInt64 = 0
    private var quietPackets = 0
    private var state: State?
    /// Called on an internal queue.
    public var onState: (@Sendable (State) -> Void)?

    public init(pairing: Pairing) { self.pairing = pairing }

    public func start(host: String? = nil, discover: Bool = true) {
        queue.async {
            self.setManual(host)
            if discover { self.browse() }
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now(), repeating: 1)
            t.setEventHandler { [weak self = self] in self?.tick() }
            t.resume()
            self.timer = t
        }
    }

    /// Fixed address for networks that block discovery. Nil or empty clears it.
    public func setHost(_ host: String?) {
        queue.async { self.setManual(host); self.tick() }
    }

    public func stop() {
        queue.sync {
            if session != nil { send(.bye, Data()) }
            timer?.cancel()
            browser?.cancel()
            links.values.forEach { l in queue.asyncAfter(deadline: .now() + 0.1) { l.cancel() } }
            links = [:]
            session = nil
        }
    }

    public func send(_ data: Data) {
        queue.async { self.packetize(data) }
    }

    private func setManual(_ host: String?) {
        let h = host?.trimmingCharacters(in: .whitespaces) ?? ""
        manual = h.isEmpty ? nil : .hostPort(host: .init(h), port: .init(rawValue: Wire.defaultPort)!)
    }

    private func browse() {
        let b = NWBrowser(for: .bonjour(type: Wire.serviceType, domain: nil), using: .udp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            self.discovered = results.map(\.endpoint)
            if self.session == nil { self.tick() }
        }
        b.stateUpdateHandler = { [weak self] s in
            guard case .failed = s, let self else { return }
            self.queue.asyncAfter(deadline: .now() + 2) { if self.timer != nil { self.browse() } }
        }
        browser = b
        b.start(queue: queue)
    }

    private func tick() {
        if session != nil, lastHeard.timeIntervalSinceNow < -4 { dropSession() }
        if session != nil {
            send(.ping, try! JSONEncoder().encode(PingMessage(name: pairing.name)))
        } else {
            let targets = Set(discovered + [manual].compactMap { $0 })
            for (e, l) in links where !targets.contains(e) { l.cancel(); links[e] = nil }
            targets.forEach(sayHello)
        }
        publish()
    }

    private func dropSession() {
        session = nil
        status = nil
        connection = nil
        links.values.forEach { $0.cancel() }  // addresses may have changed; resolve again
        links = [:]
    }

    private func sayHello(_ e: NWEndpoint) {
        let link = links[e] ?? {
            let p = NWParameters.udp
            p.serviceClass = .interactiveVoice
            let c = NWConnection(to: e, using: p)
            links[e] = c
            c.stateUpdateHandler = { [weak self, weak c] s in
                guard case .failed = s, let self, let c else { return }
                c.cancel()
                if self.links[e] === c { self.links[e] = nil }
                if self.connection === c { self.dropSession() }
            }
            c.start(queue: queue)
            receive(c, e)
            return c
        }()
        let id = UInt64.random(in: .min ... .max)
        hellos[e] = id
        let h = Header(type: .hello, senderID: pairing.id, sessionID: id, counter: .random(in: .min ... .max))
        let key = Crypto.handshakeKey(psk: pairing.key, sessionID: id, toReceiver: true)
        link.send(content: Crypto.seal(h, try! JSONEncoder().encode(PingMessage(name: pairing.name)), key: key),
                  completion: .idempotent)
    }

    private func receive(_ c: NWConnection, _ e: NWEndpoint) {
        c.receiveMessage { [weak self, weak c] data, _, _, error in
            guard let self, let c else { return }
            if let data { self.handle(data, c, e) }
            if error == nil { self.receive(c, e) } else { c.cancel(); if self.links[e] === c { self.links[e] = nil } }
        }
    }

    private func handle(_ data: Data, _ c: NWConnection, _ e: NWEndpoint) {
        guard let h = Header(data), h.senderID == pairing.id else { return }
        switch h.type {
        case .unknownSender where session == nil && hellos[e] == h.sessionID:
            lastUnknown = Date()
            publish()
        case .welcome where session == nil && hellos[e] == h.sessionID:
            let key = Crypto.handshakeKey(psk: pairing.key, sessionID: h.sessionID, toReceiver: false)
            guard let body = Crypto.open(data, header: h, key: key), body.count == 8 else { return }
            let n = body.readBE(at: 0)
            session = Session(id: h.sessionID,
                              tx: Crypto.sessionKey(psk: pairing.key, sessionID: h.sessionID, receiverNonce: n, toReceiver: true),
                              rx: Crypto.sessionKey(psk: pairing.key, sessionID: h.sessionID, receiverNonce: n, toReceiver: false))
            connection = c
            lastHeard = Date()
            frame = 0
            quietPackets = 0
            pcm.removeAll()
            tick()
        case .status:
            guard let s = session, s.id == h.sessionID, h.counter > s.lastStatus,
                  let body = Crypto.open(data, header: h, key: s.rx),
                  let m = try? JSONDecoder().decode(StatusMessage.self, from: body) else { return }
            session!.lastStatus = h.counter
            lastHeard = Date()
            status = m
            publish()
        default: break
        }
    }

    private func packetize(_ data: Data) {
        guard session != nil, status?.enabled == true else { pcm.removeAll(); return }
        pcm.append(data)
        let size = Wire.framesPerPacket * 4
        while pcm.count >= size {
            let chunk = pcm.prefix(size)
            // After a second of digital silence stop transmitting to spare the phone's radio.
            quietPackets = chunk.allSatisfy { $0 == 0 } ? quietPackets + 1 : 0
            if quietPackets <= 200 {
                var body = Data(capacity: size + 8)
                body.appendBE(frame)
                body.append(chunk)
                send(.audio, body, flags: quietPackets == 200 ? Header.flagEndOfBurst : 0)
            }
            frame += UInt64(Wire.framesPerPacket)
            pcm = Data(pcm.dropFirst(size))
        }
    }

    private func send(_ type: PacketType, _ body: Data, flags: UInt8 = 0) {
        guard session != nil, let c = connection else { return }
        session!.counter += 1
        let s = session!
        let h = Header(type: type, flags: flags, senderID: pairing.id, sessionID: s.id, counter: s.counter)
        c.send(content: Crypto.seal(h, body, key: s.tx), completion: .idempotent)
    }

    private func publish() {
        let new: State
        if session != nil, let m = status {
            new = .connected(receiver: m.name, enabled: m.enabled, bufferMs: m.bufferMs, lost: m.lost)
        } else {
            new = lastUnknown.timeIntervalSinceNow > -3 ? .notPaired : .searching
        }
        if new != state { state = new; onState?(new) }
    }
}
