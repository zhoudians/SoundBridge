using System.Buffers.Binary;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text;

namespace BTMix;

/// One-shot mDNS query for the receiver. Asking from an ordinary port makes responders
/// answer by unicast (RFC 6762, 6.7), so no shared port 5353 or Bonjour install is needed.
public static class Discovery
{
    const string Service = "_btmix._udp.local";

    public static async Task<HashSet<IPEndPoint>> FindAsync(TimeSpan wait, CancellationToken stop)
    {
        var jobs = NetworkInterface.GetAllNetworkInterfaces()
            .Where(n => n.OperationalStatus == OperationalStatus.Up && n.NetworkInterfaceType != NetworkInterfaceType.Loopback)
            .SelectMany(n => n.GetIPProperties().UnicastAddresses)
            .Where(a => a.Address.AddressFamily == AddressFamily.InterNetwork)
            .Select(a => QueryAsync(a.Address, wait, stop));
        return (await Task.WhenAll(jobs)).SelectMany(x => x).ToHashSet();
    }

    static async Task<List<IPEndPoint>> QueryAsync(IPAddress local, TimeSpan wait, CancellationToken stop)
    {
        var found = new List<IPEndPoint>();
        try
        {
            using var s = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
            s.Bind(new IPEndPoint(local, 0));
            s.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastInterface, local.GetAddressBytes());
            await s.SendToAsync(Query(Service, 12), new IPEndPoint(IPAddress.Parse("224.0.0.251"), 5353), stop);
            using var cts = CancellationTokenSource.CreateLinkedTokenSource(stop);
            cts.CancelAfter(wait);
            var buffer = new byte[9000];
            while (true)
            {
                var r = await s.ReceiveFromAsync(buffer, new IPEndPoint(IPAddress.Any, 0), cts.Token);
                var from = ((IPEndPoint)r.RemoteEndPoint).Address;
                // The answer comes from the phone itself, so its source address is the one that works.
                foreach (var port in ServicePorts(buffer.AsSpan(0, r.ReceivedBytes))) found.Add(new(from, port));
            }
        }
        catch (Exception e) when (e is OperationCanceledException or SocketException) { }
        return found;
    }

    static byte[] Query(string name, ushort type)
    {
        var m = new List<byte> { 0, 1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0 };
        foreach (var label in name.Split('.')) { m.Add((byte)label.Length); m.AddRange(Encoding.UTF8.GetBytes(label)); }
        m.AddRange([0, (byte)(type >> 8), (byte)type, 0x80, 1]);
        return [.. m];
    }

    /// Ports of matching SRV records; if only the PTR is present, the default port.
    public static HashSet<int> ServicePorts(ReadOnlySpan<byte> m)
    {
        var ports = new HashSet<int>();
        var matched = false;
        try
        {
            if ((m[2] & 0x80) == 0) return ports;
            var at = 12;
            int U16(ReadOnlySpan<byte> d, int i) => BinaryPrimitives.ReadUInt16BigEndian(d[i..]);
            for (var i = U16(m, 4); i > 0; i--) { Name(m, ref at); at += 4; }
            for (var i = U16(m, 6) + U16(m, 8) + U16(m, 10); i > 0; i--)
            {
                var name = Name(m, ref at);
                int type = U16(m, at), length = U16(m, at + 8);
                at += 10;
                if (name.EndsWith(Service, StringComparison.OrdinalIgnoreCase))
                {
                    if (type == 12) matched = true;
                    if (type == 33) ports.Add(U16(m, at + 4));
                }
                at += length;
            }
        }
        catch (Exception e) when (e is ArgumentOutOfRangeException or IndexOutOfRangeException) { }  // malformed
        if (matched && ports.Count == 0) ports.Add(Wire.Port);
        ports.Remove(0);
        return ports;
    }

    static string Name(ReadOnlySpan<byte> m, ref int at)
    {
        var labels = new List<string>();
        var i = at;
        var jumped = false;
        for (var hops = 0; hops < 128; hops++)
        {
            int n = m[i];
            if (n == 0) { if (!jumped) at = i + 1; return string.Join('.', labels); }
            if ((n & 0xC0) == 0xC0)
            {
                if (!jumped) at = i + 2;
                jumped = true;
                i = (n & 0x3F) << 8 | m[i + 1];
                continue;
            }
            labels.Add(Encoding.UTF8.GetString(m.Slice(i + 1, n)));
            i += n + 1;
        }
        throw new IndexOutOfRangeException();
    }
}
