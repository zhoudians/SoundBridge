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
                Toggle("发送声音", isOn: $model.sending).labelsHidden().toggleStyle(.switch)
            }
            ProgressView(value: Double(min(1, sqrt(model.level)))).tint(.green).accessibilityHidden(true)
            if !model.state.receivers.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("发送到").font(.caption).foregroundStyle(.secondary)
                    ForEach(model.state.receivers) { r in
                        Toggle(isOn: .init(get: { r.selected }, set: { model.setSelected(r.id, $0) })) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(r.name)
                                Text(status(r)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                }
            }
            if let e = model.captureError {
                Text(e).font(.caption).foregroundStyle(.red)
            }
            if model.capturing {
                Button("有声音在播放但电平不动？检查录音权限…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!)
                }
                .buttonStyle(.link).font(.caption)
            }
            Divider()
            Toggle("发送时让这台 Mac 静音", isOn: $model.muteLocal)
            Toggle("断开后保持静音", isOn: $model.stayMuted).disabled(!model.muteLocal)
            Toggle("登录时启动", isOn: $model.launchAtLogin)
            LabeledContent("在 iPhone 上显示为") {
                TextField(SenderModel.computerName, text: $model.displayName)
                    .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
            }
            DisclosureGroup("配对 iPhone", isExpanded: $showCode) {
                VStack(spacing: 8) {
                    if let i = Self.code(model.pairing.url) {
                        Image(nsImage: i).interpolation(.none).resizable().frame(width: 200, height: 200)
                    }
                    Text("在 iPhone 的 BTMix 中扫描。此码等同密码，请勿外传。").font(.caption).foregroundStyle(.secondary)
                    Button("复制配对链接") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(model.pairing.url, forType: .string)
                    }
                    Button("重置配对码…", role: .destructive) { confirmReset() }
                        .buttonStyle(.link).font(.caption)
                }
                .frame(maxWidth: .infinity).padding(.top, 6)
            }
            DisclosureGroup("找不到 iPhone？", isExpanded: $showMore) {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("iPhone / iPad 的 IP 地址", text: $model.host).textFieldStyle(.roundedBorder)
                        .onSubmit { model.applyHost() }
                    Text("多台设备用逗号分隔，按回车生效").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.top, 6)
            }
            Divider()
            Button("退出") { model.shutdown(); NSApp.terminate(nil) }
        }
        .padding(14).frame(width: 300)
        .onChange(of: model.state, initial: true) { _, s in if s.receivers.isEmpty, s.unpaired > 0 { showCode = true } }
    }

    /// NSAlert rather than .alert: a menu bar window can close underneath a SwiftUI alert.
    private func confirmReset() {
        let a = NSAlert()
        a.messageText = "重置配对码？"
        a.informativeText = "已配对的 iPhone / iPad 都会断开，要重新扫描新的二维码才能继续接收。配对码泄露时使用。"
        a.alertStyle = .warning
        a.addButton(withTitle: "重置")
        a.addButton(withTitle: "取消")
        a.buttons[0].hasDestructiveAction = true
        NSApp.activate()
        if a.runModal() == .alertFirstButtonReturn { model.resetPairing() }
    }

    private var title: String {
        let s = model.state, n = s.receivers.filter(\.sending).count
        if s.receivers.isEmpty { return s.unpaired > 0 ? "等待配对" : "正在查找 iPhone / iPad" }
        if !model.sending { return "已暂停发送" }
        if n == 0 { return "没有在发送" }
        return n == 1 ? "正在发送到 \(s.receivers.first(where: \.sending)!.name)" : "正在发送到 \(n) 台设备"
    }

    private var detail: String {
        let s = model.state
        if s.receivers.isEmpty {
            return s.unpaired > 0 ? "找到了设备，请用它扫描下面的二维码" : "请在 iPhone 或 iPad 上打开 BTMix，并连接同一局域网"
        }
        var d = s.receivers.allSatisfy(\.selected) ? "勾选要发送的设备" : "未勾选的设备收不到声音"
        if s.unpaired > 0 { d += " · 另有 \(s.unpaired) 台未配对" }
        return d
    }

    private func status(_ r: SenderClient.Receiver) -> String {
        if !r.selected { return "不发送" }
        if !r.enabled { return "对方已关闭此来源" }
        return "缓冲 \(Int(r.bufferMs)) ms · 丢包 \(r.lost)"
    }

    private static func code(_ s: String) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(s.utf8)
        guard let o = f.outputImage?.transformed(by: .init(scaleX: 8, y: 8)),
              let c = CIContext().createCGImage(o, from: o.extent) else { return nil }
        return NSImage(cgImage: c, size: o.extent.size)
    }
}
