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
6. 多台设备同步播放（字段都可选，旧版忽略）：ping 带发送端时钟 `t`（微秒），status 原样带回 `t`，并附接收端时钟 `clock` 和
   `need`（缓冲目标 + 输出延迟，毫秒）。发送端从最近 240 次里选误差上限最小的一次（往返时间的一半，加上每秒 50 微秒的时钟漂移）估算时钟差，以 `need` 最大的设备为准定统一延迟
   （新设备先测满 8 次时钟才加入；统一延迟多留 40 毫秒，不够时才增加，减少时每秒最多 1 毫秒），
   再在 ping 里给每台设备 `frame` 和 `at`：帧号 `frame` 应在该设备时钟到 `at` 时被听到。两台以上设备时每 250 毫秒一次；
   ping 里没有这两个字段时，接收端各自播放。
7. ping 和 status 可带 `ver`（发送方自己的 App 版本号，字符串），只用于显示；旧版没有这个字段。

audio 内容：8 字节起始帧号 + 240 帧 48 kHz 立体声 Int16（5 ms）。
