import AppKit
import BTMixCore
import CoreImage.CIFilterBuiltins
import SwiftUI

@main
struct SenderApp: App {
    @State private var model = SenderModel()

    var body: some Scene {
        MenuBarExtra {
            SenderView(model: model)
        } label: {
            Image(systemName: model.capturing ? "headphones.circle.fill" : "headphones.circle")
        }
        .menuBarExtraStyle(.window)
    }
}

struct SenderView: View {
    @Bindable var model: SenderModel
    @State private var showCode = false
    @State private var showMore = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Circle().fill(model.isConnected ? .green : .orange).frame(width: 9, height: 9)
                VStack(alignment: .leading) {
                    Text(title).font(.headline)
                    Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Toggle("Send Sound", isOn: $model.sending).labelsHidden().toggleStyle(.switch)
            }
            ProgressView(value: Double(min(1, sqrt(model.level)))).tint(.green).accessibilityHidden(true)
            if let u = model.update {
                switch model.updateStep {
                case .available: Button("Version \(u.version) is available. Update Now") { model.installUpdate() }.buttonStyle(.link)
                case .installing: HStack { ProgressView().controlSize(.small); Text("Updating…").foregroundStyle(.secondary) }
                case .failed: Button("Couldn’t update automatically. Download it…") { NSWorkspace.shared.open(u.page) }.buttonStyle(.link)
                }
            }
            if !model.state.receivers.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Send To").font(.caption).foregroundStyle(.secondary)
                    ForEach(model.state.receivers) { r in
                        Toggle(isOn: .init(get: { r.selected }, set: { model.setSelected(r.id, $0) })) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(r.name)
                                Text(status(r)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                        .toggleStyle(.checkbox)
                        .help(r.version.map { String(localized: "App version \($0)") } ?? "")
                    }
                    if model.state.receivers.count > 1 {
                        Toggle("Play in Sync on All Devices", isOn: $model.sync)
                    }
                    if model.state.receivers.count == 1 {
                        Text("One computer can send to several iPhones and iPads.").font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if let e = model.captureError {
                Text(e).font(.caption).foregroundStyle(.red)
            }
            if model.capturing {
                Button("Sound playing but the meter doesn’t move? Check recording permission…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!)
                }
                .buttonStyle(.link).font(.caption)
            }
            Divider()
            Toggle("Mute This Mac While Sending", isOn: $model.muteLocal)
            Toggle("Stay Muted After Disconnecting", isOn: $model.stayMuted).disabled(!model.muteLocal)
            Toggle("Open at Login", isOn: $model.launchAtLogin)
            Toggle("Check for Updates Automatically", isOn: $model.checkUpdates)
            LabeledContent("Name Shown on Devices") {
                TextField(SenderModel.computerName, text: $model.displayName)
                    .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
            }
            DisclosureGroup("Pair iPhone / iPad", isExpanded: $showCode) {
                VStack(spacing: 8) {
                    if let i = Self.code(model.pairing.url) {
                        Image(nsImage: i).interpolation(.none).resizable().frame(width: 200, height: 200)
                    }
                    Text("Scan with SoundBridge on your iPhone or iPad. Only let people you trust scan it: they can hear this computer.").font(.caption).foregroundStyle(.secondary)
                    Button("Copy Pairing Link") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(model.pairing.url, forType: .string)
                    }
                    Button("Reset Pairing Code…", role: .destructive) { confirmReset() }
                        .buttonStyle(.link).font(.caption)
                }
                .frame(maxWidth: .infinity).padding(.top, 6)
            }
            DisclosureGroup("Can’t Find Your Device?", isExpanded: $showMore) {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("iPhone / iPad IP address", text: $model.host).textFieldStyle(.roundedBorder)
                        .onSubmit { model.applyHost() }
                    Text("Separate several devices with commas; press Return to apply.").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.top, 6)
            }
            Divider()
            HStack {
                Button("Quit") { model.shutdown(); NSApp.terminate(nil) }
                Spacer()
                Text(verbatim: SenderModel.version ?? "").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(14).frame(width: 300)
        .onChange(of: model.state, initial: true) { _, s in if s.receivers.isEmpty, s.unpaired > 0 { showCode = true } }
    }

    /// NSAlert rather than .alert: a menu bar window can close underneath a SwiftUI alert.
    private func confirmReset() {
        let a = NSAlert()
        a.messageText = String(localized: "Reset Pairing Code?")
        a.informativeText = String(localized: "All paired iPhones and iPads will be disconnected and must scan the new QR code to receive again. Use this if the code has leaked.")
        a.alertStyle = .warning
        a.addButton(withTitle: String(localized: "Reset"))
        a.addButton(withTitle: String(localized: "Cancel"))
        a.buttons[0].hasDestructiveAction = true
        NSApp.activate()
        if a.runModal() == .alertFirstButtonReturn { model.resetPairing() }
    }

    private var title: String {
        let s = model.state, n = s.receivers.filter(\.sending).count
        if s.receivers.isEmpty { return s.unpaired > 0 ? String(localized: "Waiting to Pair") : String(localized: "Looking for iPhone / iPad") }
        if !model.sending { return String(localized: "Sending Paused") }
        if n == 0 { return String(localized: "Not Sending") }
        return n == 1 ? String(localized: "Sending to \(s.receivers.first(where: \.sending)!.name)") : String(localized: "Sending to \(n) devices")
    }

    private var detail: String {
        let s = model.state
        if s.receivers.isEmpty {
            return s.unpaired > 0 ? String(localized: "Device found. Scan the QR code below with it.") : String(localized: "Open SoundBridge on your iPhone or iPad and join the same network.")
        }
        var d = s.receivers.allSatisfy(\.selected) ? String(localized: "Check the devices to send to") : String(localized: "Unchecked devices get no sound")
        if s.unpaired > 0 { d += " · " + String(localized: "\(s.unpaired) more not paired") }
        return d
    }

    private func status(_ r: SenderClient.Receiver) -> String {
        if !r.selected { return String(localized: "Not sending") }
        if !r.enabled { return String(localized: "Turned off on the device") }
        return String(localized: "Buffer \(Int(r.bufferMs)) ms · Lost \(r.lost)")
    }

    private static func code(_ s: String) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(s.utf8)
        guard let o = f.outputImage?.transformed(by: .init(scaleX: 8, y: 8)),
              let c = CIContext().createCGImage(o, from: o.extent) else { return nil }
        return NSImage(cgImage: c, size: o.extent.size)
    }
}
