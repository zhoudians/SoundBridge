using System.Buffers.Binary;
using System.Security.Cryptography;
using System.Text;

namespace BTMix;

public enum PacketType : byte { Hello = 1, Welcome, Audio, Status, Ping, UnknownSender, Bye }

/// Mirrors Core/Sources/BTMixCore/Wire.swift; see PROTOCOL.md.
public readonly record struct Header(PacketType Type, byte Flags, ulong SenderId, ulong SessionId, ulong Counter)
{
    public const int Size = 32;
    public const byte EndOfBurst = 1;

    public void Write(Span<byte> d)
    {
        "BTMX"u8.CopyTo(d);
        d[4] = 1; d[5] = (byte)Type; d[6] = Flags; d[7] = 0;
        BinaryPrimitives.WriteUInt64BigEndian(d[8..], SenderId);
        BinaryPrimitives.WriteUInt64BigEndian(d[16..], SessionId);
        BinaryPrimitives.WriteUInt64BigEndian(d[24..], Counter);
    }

    public static Header? Parse(ReadOnlySpan<byte> d)
    {
        if (d.Length < Size || !d[..4].SequenceEqual("BTMX"u8) || d[4] != 1 || d[5] is < 1 or > 7) return null;
        return new((PacketType)d[5], d[6], BinaryPrimitives.ReadUInt64BigEndian(d[8..]),
            BinaryPrimitives.ReadUInt64BigEndian(d[16..]), BinaryPrimitives.ReadUInt64BigEndian(d[24..]));
    }
}

public static class Wire
{
    public const int Port = 47800;
    public const int FramesPerPacket = 240;
    const int TagSize = 16;

    public static ulong Random64() => BitConverter.ToUInt64(RandomNumberGenerator.GetBytes(8));

    public static AesGcm Key(byte[] psk, string info, params ulong[] salt)
    {
        var s = new byte[salt.Length * 8];
        for (var i = 0; i < salt.Length; i++) BinaryPrimitives.WriteUInt64BigEndian(s.AsSpan(i * 8), salt[i]);
        return new AesGcm(HKDF.DeriveKey(HashAlgorithmName.SHA256, psk, 32, s, Encoding.UTF8.GetBytes(info)), TagSize);
    }

    public static byte[] Seal(Header h, ReadOnlySpan<byte> body, AesGcm key)
    {
        var p = new byte[Header.Size + body.Length + TagSize];
        h.Write(p);
        Span<byte> nonce = stackalloc byte[12];
        BinaryPrimitives.WriteUInt64BigEndian(nonce[4..], h.Counter);
        key.Encrypt(nonce, body, p.AsSpan(Header.Size, body.Length), p.AsSpan(Header.Size + body.Length), p.AsSpan(0, Header.Size));
        return p;
    }

    public static byte[]? Open(ReadOnlySpan<byte> p, Header h, AesGcm key)
    {
        var n = p.Length - Header.Size - TagSize;
        if (n < 0) return null;
        var body = new byte[n];
        Span<byte> nonce = stackalloc byte[12];
        BinaryPrimitives.WriteUInt64BigEndian(nonce[4..], h.Counter);
        try { key.Decrypt(nonce, p.Slice(Header.Size, n), p[(Header.Size + n)..], body, p[..Header.Size]); }
        catch (CryptographicException) { return null; }
        return body;
    }
}

public sealed record Pairing(ulong Id, string Name, byte[] Key)
{
    public static Pairing Generate(string name) => new(Wire.Random64() | 1, name, RandomNumberGenerator.GetBytes(32));

    /// Same sender ID with a new key: devices that scanned the old code stop working,
    /// and scanning the new one updates the existing entry on the device.
    public Pairing Rekeyed() => this with { Key = RandomNumberGenerator.GetBytes(32) };

    public string Url => $"btmix://pair?id={Id:x16}&key={Convert.ToBase64String(Key).TrimEnd('=').Replace('+', '-').Replace('/', '_')}&name={Uri.EscapeDataString(Name)}";

    public static Pairing? Parse(string url)
    {
        if (!url.StartsWith("btmix://pair?")) return null;
        var q = url[13..].Split('&').Select(x => x.Split('=', 2)).Where(x => x.Length == 2)
            .ToDictionary(x => x[0], x => Uri.UnescapeDataString(x[1]));
        try
        {
            var k = q["key"].Replace('-', '+').Replace('_', '/');
            var key = Convert.FromBase64String(k.PadRight((k.Length + 3) / 4 * 4, '='));
            return key.Length == 32 ? new(Convert.ToUInt64(q["id"], 16), q.GetValueOrDefault("name", ""), key) : null;
        }
        catch (Exception e) when (e is FormatException or KeyNotFoundException or OverflowException) { return null; }
    }
}
