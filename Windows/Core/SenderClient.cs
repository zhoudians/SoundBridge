using System.Buffers.Binary;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text.Json;

namespace BTMix;

public enum Link { Searching, NotPaired, Connected }
public sealed record SenderState(Link Link, string Receiver = "", bool Enabled = false, double BufferMs = 0, int Lost = 0);

/// Finds a paired receiver and streams 48 kHz stereo Int16 to it.
public sealed class SenderClient : IDisposable
{
    sealed record Status(string name, bool enabled, double bufferMs, int lost);
    sealed class Session(ulong id, AesGcm tx, AesGcm rx, IPEndPoint peer)
    {
        public readonly ulong Id = id;
        public readonly AesGcm Tx = tx, Rx = rx;
        public readonly IPEndPoint Peer = peer;
        public ulong Counter, LastStatus;
    }

    readonly Pairing pairing;
    readonly Socket socket = new(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
    readonly CancellationTokenSource stop = new();
    readonly Lock gate = new();
    readonly Dictionary<ulong, long> hellos = [];
    readonly byte[] pending = new byte[Wire.FramesPerPacket * 4];
    Session? session;
    Status? status;
    SenderState state = new(Link.Searching);
    long lastHeard, lastUnknown = long.MinValue / 2;
    ulong frame;
    int filled, quiet;

    /// Raised on a worker thread.
    public event Action<SenderState>? StateChanged;
    /// Optional fixed address for networks that block discovery.
    public volatile string Host = "";

    public SenderClient(Pairing p)
    {
        pairing = p;
        socket.Bind(new IPEndPoint(IPAddress.Any, 0));
        if (OperatingSystem.IsWindows())  // otherwise an ICMP "unreachable" breaks later receives
            socket.IOControl(unchecked((int)0x9800000C), [0, 0, 0, 0], null);
    }

    public void Start()
    {
        _ = Task.Run(ReceiveLoop);
        _ = Task.Run(ConnectLoop);
    }

    async Task ConnectLoop()
    {
        while (!stop.IsCancellationRequested)
        {
            try
            {
                bool connected;
                lock (gate)
                {
                    if (session != null && Environment.TickCount64 - lastHeard > 4000) { session = null; status = null; }
                    connected = session != null;
                    if (connected) Send(PacketType.Ping, JsonSerializer.SerializeToUtf8Bytes(new { name = pairing.Name }));
                }
                Publish();
                if (connected) { await Task.Delay(1000, stop.Token); continue; }

                var targets = await Discovery.FindAsync(TimeSpan.FromSeconds(1), stop.Token);
                if (Host.Trim() is { Length: > 0 } h)
                    try { foreach (var a in await Dns.GetHostAddressesAsync(h, AddressFamily.InterNetwork, stop.Token)) targets.Add(new(a, Wire.Port)); }
                    catch (SocketException) { }
                foreach (var t in targets) Hello(t);
                await Task.Delay(300, stop.Token);
            }
            catch (OperationCanceledException) { return; }
            catch (Exception e) when (e is SocketException or NetworkInformationException) { await Task.Delay(1000); }
        }
    }

    void Hello(IPEndPoint to)
    {
        var id = Wire.Random64();
        lock (gate)
        {
            var now = Environment.TickCount64;
            foreach (var old in hellos.Where(x => now - x.Value > 5000).Select(x => x.Key).ToList()) hellos.Remove(old);
            hellos[id] = now;
        }
        using var key = Wire.Key(pairing.Key, "btmix1 hello", id);
        Transmit(Wire.Seal(new(PacketType.Hello, 0, pairing.Id, id, Wire.Random64()),
            JsonSerializer.SerializeToUtf8Bytes(new { name = pairing.Name }), key), to);
    }

    async Task ReceiveLoop()
    {
        var buffer = new byte[2048];
        while (!stop.IsCancellationRequested)
        {
            try
            {
                var r = await socket.ReceiveFromAsync(buffer, new IPEndPoint(IPAddress.Any, 0), stop.Token);
                Handle(buffer.AsSpan(0, r.ReceivedBytes), (IPEndPoint)r.RemoteEndPoint);
            }
            catch (Exception e) when (e is OperationCanceledException or ObjectDisposedException) { return; }
            catch (Exception e) when (e is SocketException or JsonException) { }
        }
    }

    void Handle(ReadOnlySpan<byte> p, IPEndPoint from)
    {
        if (Header.Parse(p) is not { } h || h.SenderId != pairing.Id) return;
        lock (gate)
        {
            switch (h.Type)
            {
                case PacketType.UnknownSender when session == null && hellos.ContainsKey(h.SessionId):
                    lastUnknown = Environment.TickCount64;
                    break;
                case PacketType.Welcome when session == null && hellos.ContainsKey(h.SessionId):
                    using (var k = Wire.Key(pairing.Key, "btmix1 welcome", h.SessionId))
                    {
                        if (Wire.Open(p, h, k) is not { Length: 8 } b) return;
                        var n = BinaryPrimitives.ReadUInt64BigEndian(b);
                        session = new(h.SessionId, Wire.Key(pairing.Key, "btmix1 s2r", h.SessionId, n),
                            Wire.Key(pairing.Key, "btmix1 r2s", h.SessionId, n), from);
                    }
                    hellos.Clear();
                    lastHeard = Environment.TickCount64;
                    frame = 0; filled = 0; quiet = 0;
                    Send(PacketType.Ping, JsonSerializer.SerializeToUtf8Bytes(new { name = pairing.Name }));
                    return;
                case PacketType.Status when session is { } s && s.Id == h.SessionId && h.Counter > s.LastStatus:
                    if (Wire.Open(p, h, s.Rx) is not { } body) return;
                    s.LastStatus = h.Counter;
                    lastHeard = Environment.TickCount64;
                    status = JsonSerializer.Deserialize<Status>(body);
                    break;
                default: return;
            }
        }
        Publish();
    }

    /// Accepts any number of whole 4-byte frames.
    public void SendPcm(ReadOnlySpan<byte> pcm)
    {
        lock (gate)
        {
            if (session == null || status?.enabled != true) { filled = 0; return; }
            while (pcm.Length > 0)
            {
                var n = Math.Min(pcm.Length, pending.Length - filled);
                pcm[..n].CopyTo(pending.AsSpan(filled));
                pcm = pcm[n..];
                filled += n;
                if (filled < pending.Length) return;
                filled = 0;
                // After a second of digital silence stop transmitting to spare the phone's radio.
                quiet = pending.AsSpan().ContainsAnyExcept((byte)0) ? 0 : quiet + 1;
                if (quiet <= 200)
                {
                    var body = new byte[8 + pending.Length];
                    BinaryPrimitives.WriteUInt64BigEndian(body, frame);
                    pending.CopyTo(body, 8);
                    Send(PacketType.Audio, body, quiet == 200 ? Header.EndOfBurst : (byte)0);
                }
                frame += Wire.FramesPerPacket;
            }
        }
    }

    void Send(PacketType type, ReadOnlySpan<byte> body, byte flags = 0)
    {
        if (session is { } s) Transmit(Wire.Seal(new(type, flags, pairing.Id, s.Id, ++s.Counter), body, s.Tx), s.Peer);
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
            next = session != null && status is { } s ? new(Link.Connected, s.name, s.enabled, s.bufferMs, s.lost)
                : new(Environment.TickCount64 - lastUnknown < 4000 ? Link.NotPaired : Link.Searching);
            if (next == state) return;
            state = next;
        }
        StateChanged?.Invoke(next);
    }

    public void Dispose()
    {
        lock (gate) { Send(PacketType.Bye, []); session = null; }
        stop.Cancel();
        socket.Dispose();
    }
}
