# BTMix 协议 v1

UDP，默认端口 47800，Bonjour 服务 `_btmix._udp`（由 iPhone 发布）。整数为大端，PCM 为小端。
实现：`Core/Sources/BTMixCore/Wire.swift` 与 `Windows/Core/Wire.cs`，两边必须同步修改。

包 = 32 字节包头（明文，作为 AAD）+ AES-256-GCM 密文 + 16 字节 tag

| 偏移 | 内容 |
|---|---|
| 0 | `BTMX` |
| 4 | 版本 = 1 |
| 5 | 类型：1 hello, 2 welcome, 3 audio, 4 status, 5 ping, 6 unknownSender, 7 bye |
| 6 | 标志：bit0 = 之后暂停发送（静音） |
| 7 | 保留 |
| 8 | 发送端 ID |
| 16 | 会话 ID（发送端每次 hello 随机生成） |
| 24 | 计数器；GCM nonce = 4 个零字节 + 计数器 |

## 密钥
二维码：`btmix://pair?id=<16 位 hex>&key=<base64url，32 字节>&name=<名称>`。
各密钥由 HKDF-SHA256(key, salt, info) 得出：

| 用途 | salt | info |
|---|---|---|
| hello / welcome（计数器随机） | 会话 ID | `btmix1 hello` / `btmix1 welcome` |
| 发送端→接收端 / 反向（计数器从 1 递增） | 会话 ID + 接收端随机数 | `btmix1 s2r` / `btmix1 r2s` |

## 流程
1. 发送端发 hello；接收端回 welcome，内容是 8 字节随机数。未配对时回 unknownSender（无加密，只作提示）。
2. 接收端收到用新密钥加密的有效包后才切换会话，因此重放旧 hello 无效。
3. 发送端每秒 ping，接收端回 status（JSON：name, enabled, bufferMs, lost, id）。4 秒无 status 则重新握手。
   `id` 是接收端安装时随机生成的设备 ID（可选，旧接收端没有），发送端用它区分设备、记住用户选择。
4. `enabled` 为 false 时发送端停发音频，只保留 ping。
5. 一个发送端可同时连多个接收端，每个接收端一个独立会话（各自握手、计数器和帧号）。接收端对同一发送端只保留一个会话；
   发送端经两个地址连到同一 `id` 时，保留最新收到 status 的那个，另一个地址在该设备在线期间不再握手。

audio 内容：8 字节起始帧号 + 240 帧 48 kHz 立体声 Int16（5 ms）。
