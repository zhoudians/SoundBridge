// Headless test tool: act as a computer and send a 440 Hz tone.
//   btmix-probe tone <pairing-url> [seconds] [ip]
import BTMixCore
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let args = CommandLine.arguments
guard args.count >= 3, args[1] == "tone", let pairing = Pairing(url: args[2]) else {
    print("usage: btmix-probe tone <pairing-url> [seconds] [ip]")
    exit(2)
}
let seconds = args.count > 3 ? Double(args[3]) ?? 10 : 10
let start = Date()
var ticks = 0

let tx = SenderClient(pairing: pairing)
tx.onState = { print($0) }
tx.start(host: args.count > 4 ? args[4] : nil)
while -start.timeIntervalSinceNow < seconds {
    while Double(ticks) * 0.01 < -start.timeIntervalSinceNow {
        var d = Data()
        for i in 0..<480 {
            let v = Int16(sin(Double(ticks * 480 + i) / 48000 * 440 * 2 * .pi) * 8000)
            for _ in 0..<2 { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        }
        tx.send(d)
        ticks += 1
    }
    usleep(2000)
}
tx.stop()
usleep(200_000)
