<img src="Mac/Mac/Assets.xcassets/AppIcon.appiconset/icon-128@2x.png" width="112" alt="SoundBridge">

# SoundBridge 发送端（Mac / Windows）

耳机只连 iPhone，Mac 和 Windows 的声音经局域网发到 iPhone，与 iPhone 自身的声音一起播放。
本仓库是电脑端（发送端）；iPhone 端 SoundBridge 请从 App Store 安装。
一台电脑可以同时发给多台 iPhone / iPad，在发送端勾选发给哪几台。

**[下载 Mac / Windows 发送端](https://github.com/zhoudians/SoundBridge/releases/latest)** · [反馈问题](https://github.com/zhoudians/SoundBridge/issues/new/choose)

*SoundBridge Sender streams your Mac or Windows PC's sound to the SoundBridge app on your iPhone or iPad over the local network. [Download](https://github.com/zhoudians/SoundBridge/releases/latest).*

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

## 许可证
本仓库（电脑端与协议）采用 [MIT](LICENSE) 许可证。iPhone / iPad App 不开源，不在本仓库中。
