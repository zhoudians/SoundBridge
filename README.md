# BTMix 发送端（Mac / Windows）

耳机只连 iPhone，Mac 和 Windows 的声音经局域网发到 iPhone，与 iPhone 自身的声音一起播放。
本仓库是电脑端（发送端）；iPhone 端 BTMix 请从 App Store 安装。
一台电脑可以同时发给多台 iPhone / iPad，在发送端勾选发给哪几台。

| 目录 | 内容 |
|---|---|
| `Core/` | Swift 包 `BTMixCore`：协议（`Wire.swift`）与发送端网络代码；含测试和 `btmix-probe` |
| `Mac/` | Xcode 工程 `BTMix Sender`（macOS 15+） |
| `Windows/` | C# 发送端（Windows 10/11 x64） |
| `Icon/` | 图标绘制脚本，改完运行 `swift Icon/make-icon.swift` |
| `PROTOCOL.md` | 协议说明 |

## 构建
- Mac：打开 `Mac/BTMix Sender.xcodeproj` 运行。
- Windows（可在 Mac 上编译）：`dotnet publish Windows/Sender -c Release -o build/windows`
- 测试：`cd Core && swift test`

## 无界面联调
`swift run btmix-probe tone <配对链接> 30 [IP]` 模拟电脑发送 440 Hz 测试音。
`dotnet run --project Windows/Probe -- <配对链接> 30 [IP]` 用 Windows 端网络代码发送测试音。
IP 可写多个，用逗号分隔，可带端口：`"192.168.1.5, 192.168.1.6:47801"`。

## 已知限制
- 只传声音，不传麦克风。
- 连接断开时电脑默认恢复外放；可在发送端开启"断开后保持静音"。
