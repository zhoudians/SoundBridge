import AppKit
import BTMixCore
import Foundation
import Observation
import ServiceManagement
import Synchronization

final class PeakMeter: Sendable {
    private let bits = Atomic<UInt32>(0)
    func put(_ v: Float) { if v > Float(bitPattern: bits.load(ordering: .relaxed)) { bits.store(v.bitPattern, ordering: .relaxed) } }
    func take() -> Float { Float(bitPattern: bits.exchange(0, ordering: .relaxed)) }
}

@MainActor @Observable
final class SenderModel {
    private(set) var pairing: Pairing
    private(set) var state = SenderClient.State()
    private(set) var captureError: String?
    private(set) var capturing = false
    private(set) var level: Float = 0

    var sending = true { didSet { updateCapture() } }
    var muteLocal: Bool { didSet { save(muteLocal, "muteLocal"); restartCapture() } }
    var stayMuted: Bool { didSet { save(stayMuted, "stayMuted"); updateCapture() } }
    /// Keeps several devices in step, at the pace of the slowest.
    var sync: Bool { didSet { save(sync, "sync"); client.setSync(sync) } }
    /// A newer version on GitHub, if one was found.
    private(set) var update: Update?
    enum UpdateStep { case available, installing, failed }
    private(set) var updateStep = UpdateStep.available
    var checkUpdates: Bool { didSet { save(checkUpdates, "checkUpdates"); watchForUpdates() } }
    var host: String { didSet { UserDefaults.standard.set(host, forKey: "host") } }
    /// Shown on the iPhones. Empty uses the computer's name.
    var displayName: String {
        didSet {
            UserDefaults.standard.set(displayName, forKey: "displayName")
            pairing.name = Self.name(displayName)
            client.setPairing(pairing)
        }
    }
    static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
    static var computerName: String { Host.current().localizedName ?? "Mac" }
    private static func name(_ n: String) -> String {
        let t = n.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? computerName : t
    }
    /// Devices this Mac does not send to, by receiver ID. New devices are sent to by default.
    private(set) var excluded: Set<String>
    var launchAtLogin: Bool {
        didSet {
            guard launchAtLogin != (SMAppService.mainApp.status == .enabled) else { return }
            do { try launchAtLogin ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() }
            catch { launchAtLogin = SMAppService.mainApp.status == .enabled }
        }
    }

    @ObservationIgnored private let client: SenderClient
    @ObservationIgnored private let capture: SystemAudioCapture
    @ObservationIgnored private let meter = PeakMeter()
    @ObservationIgnored private var updateTask: Task<Void, Never>?

    init() {
        let d = UserDefaults.standard
        d.register(defaults: ["muteLocal": true, "sync": true, "checkUpdates": true])
        muteLocal = d.bool(forKey: "muteLocal")
        stayMuted = d.bool(forKey: "stayMuted")
        sync = d.bool(forKey: "sync")
        checkUpdates = d.bool(forKey: "checkUpdates")
        host = d.string(forKey: "host") ?? ""
        displayName = d.string(forKey: "displayName") ?? ""
        excluded = Set(d.stringArray(forKey: "excluded") ?? [])
        launchAtLogin = SMAppService.mainApp.status == .enabled
        let identity = IdentityStore.loadOrCreate(name: Self.name(d.string(forKey: "displayName") ?? ""))
        pairing = identity
        let client = SenderClient(pairing: identity, version: Self.version), meter = meter
        self.client = client
        capture = SystemAudioCapture { pcm, peak in meter.put(peak); client.send(pcm) }
        client.onState = { [weak self] s in
            Task { @MainActor in self?.state = s; self?.updateCapture() }
        }
        client.setSync(sync)
        client.start(host: host, excluded: excluded)
        capture.onFormatChange = { [weak self] in
            Task { @MainActor in self?.restartCapture() }
        }
        SystemAudioCapture.onDefaultOutputChange { [weak self] in
            Task { @MainActor in self?.restartCapture() }
        }
        watchForUpdates()
        Task { [weak self] in
            while let self {
                let l = self.meter.take()
                if self.level != l { self.level = l }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// Connected to at least one device this Mac sends to.
    var isConnected: Bool { state.receivers.contains(where: \.selected) }

    func setSelected(_ id: String, _ on: Bool) {
        if on { excluded.remove(id) } else { excluded.insert(id) }
        UserDefaults.standard.set(Array(excluded), forKey: "excluded")
        client.setExcluded(excluded)
    }
    /// Checks right away, then daily; after a failure (no internet yet) again in an hour.
    private func watchForUpdates() {
        updateTask?.cancel()
        updateTask = nil
        guard checkUpdates, let current = Self.version else { if updateStep != .installing { update = nil }; return }
        updateTask = Task { [weak self] in
            while !Task.isCancelled {
                var wait = Duration.seconds(24 * 3600)
                do {
                    let found = try await Update.check(current: current)
                    if Task.isCancelled { return }
                    if let self, self.updateStep != .installing, self.update != found { self.update = found; self.updateStep = .available }
                } catch { wait = .seconds(3600) }
                try? await Task.sleep(for: wait)
            }
        }
    }
    /// Downloads the new version, swaps it in and restarts. If that fails, the window offers the download page instead.
    func installUpdate() {
        guard let u = update, let current = Self.version, updateStep == .available else { return }
        updateStep = .installing
        Task {
            do {
                try await UpdateInstaller.install(u, over: Bundle.main.bundleURL, current: current)
                shutdown()
                NSApplication.shared.terminate(nil)
            } catch { updateStep = .failed }
        }
    }
    func applyHost() { client.setHost(host) }

    /// New key, same ID: every device has to scan the new code; scanning updates its existing entry.
    func resetPairing() {
        pairing = pairing.rekeyed()
        IdentityStore.save(pairing)
        client.setPairing(pairing)
    }
    func shutdown() { capture.stop(); client.stop() }

    private func save(_ v: Bool, _ key: String) { UserDefaults.standard.set(v, forKey: key) }

    private func restartCapture() {
        capture.stop()
        capturing = false
        updateCapture()
    }

    /// Capturing is what mutes the Mac, so it runs while connected even if the phone has
    /// switched this source off; otherwise that switch would turn the speakers back on.
    private func updateCapture() {
        let want = sending && (isConnected || (stayMuted && capturing))
        guard want != capturing else { return }
        if want {
            do { try capture.start(muteLocal: muteLocal); capturing = true; captureError = nil }
            catch { captureError = error.localizedDescription }
        } else {
            capture.stop()
            capturing = false
        }
    }
}

enum IdentityStore {
    /// macOS shows the service name when it asks for permission to read the item.
    private static func query(_ service: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "identity"]
    }
    private static let current = query("SoundBridge Sender")
    /// Name used up to 0.2.2.
    private static let old = query("BTMix Sender")

    static func loadOrCreate(name: String) -> Pairing {
        var (status, found) = read(current)
        var moving = false
        if status == errSecItemNotFound {
            (status, found) = read(old)
            moving = found != nil
        }
        let p = found.map { var p = $0; p.name = name; return p } ?? Pairing.generate(name: name)
        if moving {
            if save(p) { SecItemDelete(old as CFDictionary) }
        } else if found == nil, [errSecItemNotFound, errSecUserCanceled, errSecAuthFailed].contains(status) {
            // Nothing stored, or access to the old item was refused. After any other error (such as a locked
            // keychain) keep the new code for this run only, so the stored one is not lost.
            save(p)
        }
        return p
    }

    private static func read(_ query: [CFString: Any]) -> (OSStatus, Pairing?) {
        var q = query
        q[kSecReturnData] = true
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        return (status, (out as? Data).flatMap { try? JSONDecoder().decode(Pairing.self, from: $0) })
    }

    @discardableResult
    static func save(_ p: Pairing) -> Bool {
        guard let data = try? JSONEncoder().encode(p) else { return false }
        let status = SecItemUpdate(current as CFDictionary, [kSecValueData: data] as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        var q = current
        q[kSecValueData] = data
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
}
