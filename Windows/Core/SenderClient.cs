using System.Buffers.Binary;
using System.Diagnostics;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text.Json;

namespace BTMix;

/// <param name="Id">The device's own ID, or its address if it is too old to report one.</param>
/// <param name="Enabled">The receiver wants this source.</param>
/// <param name="Selected">This computer chose to send to it.</param>
/// <param name="Version">Version of the app on the device; null if it is too old to say.</param>
public sealed record ReceiverInfo(string Id, string Name, bool Enabled, bool Selected, double BufferMs, int Lost, string? Version)
{
    public bool Sending => Enabled && Selected;
}

/// <param name="Receivers">Connected receivers, sorted by name.</param>
/// <param name="Unpaired">Receivers that answered but do not know this computer yet.</param>
public sealed record SenderState(IReadOnlyList<ReceiverInfo> Receivers, int Unpaired)
{
    public static readonly SenderState Empty = new([], 0);
    public bool Equals(SenderState? o) => o is not null && Unpaired == o.Unpaired && Receivers.SequenceEqual(o.Receivers);
    public override int GetHashCode() => HashCode.Combine(Unpaired, Receivers.Count);
    public override string ToString() =>
        $"receivers=[{string.Join(", ", Receivers.Select(r => $"{r.Name} ({r.Id}) enabled={r.Enabled} selected={r.Selected} buffer={r.BufferMs:0}ms lost={r.Lost}"))}] unpaired={Unpaired}";
}

/// Finds every paired receiver and streams 48 kHz stereo Int16 to each one that is selected.
/// Every receiver gets its own session.
public sealed class SenderClient : IDisposable
{
    sealed record Status(string name, bool enabled, double bufferMs, int lost, string? id, long? t, long? clock, double? need, string? ver);
    sealed class Session(ulong id, AesGcm tx, AesGcm rx)
    {
        public readonly ulong Id = id;
        public readonly AesGcm Tx = tx, Rx = rx;
        public ulong Counter, LastStatus;
    }

    /// One address a receiver may be reached at.
    sealed class Link(IPEndPoint peer)
    {
        public readonly IPEndPoint Peer = peer;
        public ulong? Hello;
        public Session? Session;
        public Status? Status;
        public long LastHeard, LastUnknown = long.MinValue / 2;
        public ulong Frame;
        /// Clock comparisons of the last minute, receiver minus sender.
        public readonly Queue<(long RoundTrip, long Offset, long At)> Clocks = new();
        /// The most trustworthy one: half the round trip bounds its error, plus what two clocks may drift apart since (50 ppm).
        public (long RoundTrip, long Offset, long At) BestClock(long now) => Clocks.MinBy(c => c.RoundTrip / 2.0 + (now - c.At) * 5e-5);
        public string Key => Status?.id ?? Peer.ToString();
    }

    volatile Pairing pairing;
    readonly string? version;
    readonly Socket socket = new(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
    readonly CancellationTokenSource stop = new();
    readonly Lock gate = new();
    readonly Dictionary<IPEndPoint, Link> links = [];
    /// Addresses that turned out to reach a receiver already connected through another one.
    readonly Dictionary<IPEndPoint, string> aliases = [];
    readonly byte[] pending = new byte[Wire.FramesPerPacket * 4];
    HashSet<string> excluded = [];
    SenderState state = SenderState.Empty;
    int filled, quiet;
    bool sync = true;
    /// When the next audio packet is due to be sent, smoothed: capture delivers in lumps.
    double? nextSend;

    /// This computer's monotonic clock in microseconds.
    static long Now() => (long)Stopwatch.GetElapsedTime(0).TotalMicroseconds;

    /// Raised on a worker thread.
    public event Action<SenderState>? StateChanged;
    /// Fixed addresses for networks that block discovery, separated by commas or spaces,
    /// each optionally with a port: "192.168.1.5, 192.168.1.6:47801".
    public volatile string Host = "";

    /// <param name="version">Shown on receivers.</param>
    public SenderClient(Pairing p, string? version = null)
    {
        pairing = p;
        this.version = version;
        socket.Bind(new IPEndPoint(IPAddress.Any, 0));
        if (OperatingSystem.IsWindows())  // otherwise an ICMP "unreachable" breaks later receives
            socket.IOControl(unchecked((int)0x9800000C), [0, 0, 0, 0], null);
    }

    public void Start()
    {
        _ = Task.Run(ReceiveLoop);
        _ = Task.Run(PingLoop);
        _ = Task.Run(ConnectLoop);
        _ = Task.Run(SyncLoop);
    }

    /// Receivers (by <see cref="ReceiverInfo.Id"/>) that should get no audio. They stay connected and listed.
    public void SetExcluded(IEnumerable<string> ids)
    {
        lock (gate) excluded = [.. ids];
        Publish();
    }

    /// Whether several receivers play in step. They then all wait for the slowest one.
    public void SetSync(bool on)
    {
        lock (gate) { sync = on; Ping(links.Values.Where(l => l.Session != null)); }
    }

    /// Changes the name shown on receivers, or the key after <see cref="Pairing.Rekeyed"/>.
    /// A new key ends every session; devices without the new code then report "not paired".
    public void SetPairing(Pairing p)
    {
        lock (gate)
        {
            var rekey = p.Id != pairing.Id || !p.Key.AsSpan().SequenceEqual(pairing.Key);
            if (rekey)
            {
                foreach (var l in links.Values.ToList()) { Send(l, PacketType.Bye, []); Drop(l); }
                aliases.Clear();
            }
            pairing = p;
        }
        Publish();
    }

    async Task PingLoop()
    {
        while (!stop.IsCancellationRequested)
        {
            lock (gate)
            {
                var now = Environment.TickCount64;
                foreach (var l in links.Values.ToList())
                {
                    if (l.Session == null) continue;
                    if (now - l.LastHeard > 4000) Drop(l);  // its address may have changed; resolve again
                }
                Ping(links.Values.Where(l => l.Session != null));
            }
            Publish();
            try { await Task.Delay(1000, stop.Token); } catch (OperationCanceledException) { return; }
        }
    }

    /// Compares clocks more often while there are devices to keep together.
    async Task SyncLoop()
    {
        while (!stop.IsCancellationRequested)
        {
            try { await Task.Delay(250, stop.Token); } catch (OperationCanceledException) { return; }
            lock (gate)
                if (SyncLinks() is { Count: > 1 } to) Ping(to);
        }
    }

    async Task ConnectLoop()
    {
        while (!stop.IsCancellationRequested)
        {
            try
            {
                var targets = await Discovery.FindAsync(TimeSpan.FromSeconds(1), stop.Token);
                foreach (var t in await ManualTargets(stop.Token)) targets.Add(t);
                lock (gate)
                {
                    foreach (var l in links.Values.Where(l => l.Session == null && !targets.Contains(l.Peer)).ToList()) Drop(l);
                    var connected = links.Values.Where(l => l.Session != null && l.Status != null).Select(l => l.Key).ToHashSet();
                    foreach (var t in targets)
                    {
                        if (links.TryGetValue(t, out var l) && l.Session != null) continue;
                        if (aliases.TryGetValue(t, out var k) && connected.Contains(k)) continue;
                        Hello(t);
                    }
                }
                Publish();
                await Task.Delay(300, stop.Token);
            }
            catch (OperationCanceledException) { return; }
            catch (Exception e) when (e is SocketException or NetworkInformationException) { await Task.Delay(1000); }
        }
    }

    async Task<List<IPEndPoint>> ManualTargets(CancellationToken token)
    {
        var found = new List<IPEndPoint>();
        foreach (var item in Host.Split([',', ' ', '，'], StringSplitOptions.RemoveEmptyEntries))
        {
            if (IPEndPoint.TryParse(item, out var ep) && ep.AddressFamily == AddressFamily.InterNetwork)
            {
                found.Add(ep.Port == 0 ? new(ep.Address, Wire.Port) : ep);
                continue;
            }
            var (host, port) = (item, Wire.Port);
            if (item.LastIndexOf(':') is var i and > 0 && int.TryParse(item[(i + 1)..], out var p) && p is > 0 and < 65536)
                (host, port) = (item[..i], p);
            try { found.AddRange((await Dns.GetHostAddressesAsync(host, AddressFamily.InterNetwork, token)).Select(a => new IPEndPoint(a, port))); }
            catch (SocketException) { }
            catch (ArgumentException) { }
        }
        return found;
    }

    /// Call with the gate held.
    List<Link> Targets() => links.Values.Where(l => l.Session != null && l.Status?.enabled == true && !excluded.Contains(l.Key)).ToList();

    /// Receivers to keep in step; empty when off. Those too old to synchronize play on their own.
    List<Link> SyncLinks() => sync ? Targets().Where(l => l.Status?.need != null).ToList() : [];

    /// Also carries the schedule for synchronized playback: every device is told, in its own clock,
    /// when to let the next packet be heard. That moment is set by the device that needs longest.
    /// Call with the gate held.
    void Ping(IEnumerable<Link> to)
    {
        // A device that just joined first plays on its own for about two seconds, until its clock and needs are known well.
        var ready = SyncLinks().Where(l => l.Clocks.Count >= 8).ToList();
        double? due = null;
        var now = Now();
        if (ready.Count > 1 && nextSend is { } n && now - n < 1_000_000)
            due = n + SettledDelay(ready.Max(l => l.Status!.need!.Value * 1000 + l.BestClock(now).RoundTrip / 2.0), now);
        else if (ready.Count < 2) groupDelay = null;
        foreach (var l in to.ToList())
        {
            long? frame = null, at = null;
            if (due is { } d && ready.Contains(l)) (frame, at) = ((long)l.Frame, (long)d + l.BestClock(now).Offset);
            Send(l, PacketType.Ping, JsonSerializer.SerializeToUtf8Bytes(new { name = pairing.Name, t = Now(), frame, at, ver = version }));
        }
    }

    /// The delay (µs) all synchronized devices currently share, and when it was last adjusted; null while fewer than two play.
    (double Value, long At)? groupDelay;

    /// Every change of the shared delay is one all devices must follow, so it starts with some room to spare,
    /// rises only when that is used up, and falls too slowly to hear (1 ms per second).
    double SettledDelay(double needed, long now)
    {
        double roomy = Math.Min(needed + 40_000, 600_000), value = roomy;
        if (groupDelay is { } g && needed <= g.Value)
            value = Math.Max(Math.Min(g.Value, roomy), g.Value - (now - g.At) / 1000.0);
        groupDelay = (value, now);
        return value;
    }

    void Schedule()
    {
        double now = Now(), n = nextSend ?? now;
        n = Math.Abs(now - n) > 100_000 ? now : n + (now - n) * 0.002;
        nextSend = n + Wire.FramesPerPacket / 48000.0 * 1e6;
    }

    byte[] Greeting() => JsonSerializer.SerializeToUtf8Bytes(new { name = pairing.Name });

    void Drop(Link l)
    {
        if (links.TryGetValue(l.Peer, out var cur) && cur == l) links.Remove(l.Peer);
        l.Session?.Tx.Dispose();
        l.Session?.Rx.Dispose();
        l.Session = null;
    }

    /// Call with the gate held.
    void Hello(IPEndPoint to)
    {
        if (!links.TryGetValue(to, out var l)) links[to] = l = new(to);
        var id = Wire.Random64();
        l.Hello = id;
        using var key = Wire.Key(pairing.Key, "btmix1 hello", id);
        Transmit(Wire.Seal(new(PacketType.Hello, 0, pairing.Id, id, Wire.Random64()), Greeting(), key), to);
    }

    async Task ReceiveLoop()
    {
        var buffer = new byte[2048];
        while (!stop.IsCancellationRequested)
        {
            try
            {
                var r = await socket.ReceiveFromAsync(buffer, new IPEndPoint(IPAddress.Any, 0), stop.Token);
                Handle(buffer.AsSpan(0, r.ReceivedBytes));
            }
            catch (Exception e) when (e is OperationCanceledException or ObjectDisposedException) { return; }
            catch (Exception e) when (e is SocketException or JsonException) { }
        }
    }

    void Handle(ReadOnlySpan<byte> p)
    {
        var now = Now();
        if (Header.Parse(p) is not { } h || h.SenderId != pairing.Id) return;
        lock (gate)
        {
            switch (h.Type)
            {
                case PacketType.UnknownSender when Find(l => l.Session == null && l.Hello == h.SessionId) is { } l:
                    l.LastUnknown = Environment.TickCount64;
                    break;
                case PacketType.Welcome when Find(l => l.Session == null && l.Hello == h.SessionId) is { } l:
                    using (var k = Wire.Key(pairing.Key, "btmix1 welcome", h.SessionId))
                    {
                        if (Wire.Open(p, h, k) is not { Length: 8 } b) return;
                        var n = BinaryPrimitives.ReadUInt64BigEndian(b);
                        l.Session = new(h.SessionId, Wire.Key(pairing.Key, "btmix1 s2r", h.SessionId, n),
                            Wire.Key(pairing.Key, "btmix1 r2s", h.SessionId, n));
                    }
                    l.Hello = null;
                    l.LastHeard = Environment.TickCount64;
                    l.LastUnknown = long.MinValue / 2;
                    l.Frame = 0;
                    l.Clocks.Clear();
                    Ping([l]);
                    return;
                case PacketType.Status when Find(l => l.Session is { } s && s.Id == h.SessionId && h.Counter > s.LastStatus) is { } l:
                    if (Wire.Open(p, h, l.Session!.Rx) is not { } body) return;
                    l.Session.LastStatus = h.Counter;
                    l.LastHeard = Environment.TickCount64;
                    l.Status = JsonSerializer.Deserialize<Status>(body);
                    if (l.Status is { t: { } t, clock: { } clock } && now >= t && now - t < 1_000_000)
                    {
                        if (l.Clocks.Count == 240) l.Clocks.Dequeue();
                        l.Clocks.Enqueue((now - t, clock - (t + now) / 2, now));
                    }
                    // A receiver keeps one session per sender, so it just dropped any other link to it.
                    if (l.Status?.id is { } rid)
                    {
                        foreach (var other in links.Values.Where(o => o != l && o.Status?.id == rid).ToList())
                        {
                            aliases[other.Peer] = rid;
                            Drop(other);
                        }
                        aliases.Remove(l.Peer);
                    }
                    break;
                default: return;
            }
        }
        Publish();
    }

    Link? Find(Func<Link, bool> match) => links.Values.FirstOrDefault(match);

    /// Accepts any number of whole 4-byte frames.
    public void SendPcm(ReadOnlySpan<byte> pcm)
    {
        lock (gate)
        {
            var targets = Targets();
            if (targets.Count == 0) { filled = 0; return; }
            while (pcm.Length > 0)
            {
                var n = Math.Min(pcm.Length, pending.Length - filled);
                pcm[..n].CopyTo(pending.AsSpan(filled));
                pcm = pcm[n..];
                filled += n;
                if (filled < pending.Length) return;
                filled = 0;
                Schedule();
                // After a second of digital silence stop transmitting to spare the phones' radios.
                quiet = pending.AsSpan().ContainsAnyExcept((byte)0) ? 0 : quiet + 1;
                foreach (var l in targets)
                {
                    if (quiet <= 200)
                    {
                        var body = new byte[8 + pending.Length];
                        BinaryPrimitives.WriteUInt64BigEndian(body, l.Frame);
                        pending.CopyTo(body, 8);
                        Send(l, PacketType.Audio, body, quiet == 200 ? Header.EndOfBurst : (byte)0);
                    }
                    l.Frame += Wire.FramesPerPacket;
                }
            }
        }
    }

    void Send(Link l, PacketType type, ReadOnlySpan<byte> body, byte flags = 0)
    {
        if (l.Session is { } s) Transmit(Wire.Seal(new(type, flags, pairing.Id, s.Id, ++s.Counter), body, s.Tx), l.Peer);
    }

    void Transmit(byte[] p, IPEndPoint to)
    {
        try { socket.SendTo(p, to); }
        catch (Exception e) when (e is SocketException or ObjectDisposedException) { }  // the timeout handles it
    }

    void Publish()
    {
        SenderState next;
        lock (gate)
        {
            var now = Environment.TickCount64;
            var receivers = links.Values.Where(l => l.Session != null && l.Status != null)
                .GroupBy(l => l.Key).Select(g => g.First())
                .Select(l => new ReceiverInfo(l.Key, l.Status!.name, l.Status.enabled, !excluded.Contains(l.Key), l.Status.bufferMs, l.Status.lost, l.Status.ver))
                .OrderBy(r => r.Name, StringComparer.CurrentCulture).ThenBy(r => r.Id, StringComparer.Ordinal).ToList();
            var unpaired = links.Values.Count(l => l.Session == null && now - l.LastUnknown < 4000);
            next = new(receivers, unpaired);
            if (next == state) return;
            state = next;
        }
        StateChanged?.Invoke(next);
    }

    public void Dispose()
    {
        lock (gate)
        {
            foreach (var l in links.Values.ToList()) { Send(l, PacketType.Bye, []); Drop(l); }
        }
        stop.Cancel();
        socket.Dispose();
    }
}
