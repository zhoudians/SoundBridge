// Runs the Windows sender's network code on any OS: BTMix.Probe <pairing-url> [seconds] [ip]; sends a tone.
using System.Diagnostics;
using BTMix;

if (args.Length < 1 || Pairing.Parse(args[0]) is not { } p) { Console.WriteLine("usage: BTMix.Probe <pairing-url> [seconds] [ip]"); return 2; }
if (p.Url != args[0]) Console.WriteLine($"note: url re-encodes as {p.Url}");
var seconds = args.Length > 1 ? double.Parse(args[1]) : 10;
using var c = new SenderClient(p);
if (args.Length > 2) c.Host = args[2];
c.StateChanged += Console.WriteLine;
c.Start();
var clock = Stopwatch.StartNew();
var block = new byte[480 * 4];
for (var tick = 0L; clock.Elapsed.TotalSeconds < seconds; Thread.Sleep(2))
    for (; tick * 0.01 < clock.Elapsed.TotalSeconds; tick++)
    {
        for (var i = 0; i < 480; i++)
        {
            var v = (short)(Math.Sin((tick * 480 + i) / 48000.0 * 440 * 2 * Math.PI) * 8000);
            BitConverter.TryWriteBytes(block.AsSpan(i * 4), v);
            BitConverter.TryWriteBytes(block.AsSpan(i * 4 + 2), v);
        }
        c.SendPcm(block);
    }
return 0;
