using System.Diagnostics;
using System.IO.Compression;
using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace BTMix;

/// A newer regular release of the sender on GitHub. Pre-releases and drafts are never offered.
public sealed partial record Update(string Version, string Tag)
{
    /// GitHub leaves pre-releases and drafts out here, and answers 404 when there is no regular release.
    const string Feed = "https://api.github.com/repos/zhoudians/SoundBridge/releases/latest";
    const string Exe = "SoundBridgeSender.exe";
    /// The exe has no certificate Windows could check, so releases carry a signature made with our own key (ECDSA P-256).
    const string PublicKey = "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEgmh0YMINdBIEGR90eXxfy/iUPO3vbISZ0Z+XVRM0MORh0YlC+G7sFjJQaPbzrNuSDRsfwagDQUlRu7sTvx6TYQ==";

    public string Page => "https://github.com/zhoudians/SoundBridge/releases/tag/" + Tag;
    string Package => $"https://github.com/zhoudians/SoundBridge/releases/download/{Tag}/SoundBridge-Sender-Windows-x64.zip";

    static HttpClient Http(TimeSpan timeout)
    {
        var http = new HttpClient { Timeout = timeout };
        http.DefaultRequestHeaders.UserAgent.ParseAdd("SoundBridge-Sender");  // GitHub refuses requests without one
        return http;
    }

    /// The latest release if it is newer than <paramref name="current"/>, else null. Throws when GitHub can't be reached.
    public static async Task<Update?> Check(Version current, CancellationToken stop)
    {
        using var http = Http(TimeSpan.FromSeconds(30));
        using var r = await http.GetAsync(Feed, stop);
        if (r.StatusCode == HttpStatusCode.NotFound) return null;
        r.EnsureSuccessStatusCode();
        return Newer(current, await r.Content.ReadAsStringAsync(stop));
    }

    public static Update? Newer(Version current, string json)
    {
        using var doc = JsonDocument.Parse(json);
        var r = doc.RootElement;
        if (r.GetProperty("draft").GetBoolean() || r.GetProperty("prerelease").GetBoolean()) return null;
        var tag = r.GetProperty("tag_name").GetString()!;
        // The tag is only digits, dots and perhaps a "v" if it parses, so it is safe in a URL.
        return Parse(tag) is { } v && v > Normal(current) ? new(tag.TrimStart('v'), tag) : null;
    }

    [GeneratedRegex(@"\Av?([0-9]{1,9})(?:\.([0-9]{1,9}))?(?:\.([0-9]{1,9}))?\z")]
    private static partial Regex Plain();

    /// "v0.2" -> 0.2.0; null for anything that is not a plain version.
    static Version? Parse(string tag) => Plain().Match(tag) is { Success: true } m
        ? new(int.Parse(m.Groups[1].Value), Part(m.Groups[2]), Part(m.Groups[3])) : null;
    static int Part(Group g) => g.Success ? int.Parse(g.Value) : 0;
    static Version Normal(Version v) => new(v.Major, v.Minor, Math.Max(0, v.Build));

    /// Downloads the release, checks its signature and starts the new exe, which waits for this process to exit and then
    /// takes the place of <paramref name="target"/>. The caller must quit after this returns.
    public async Task Install(string target, string folder)
    {
        // Fail now, not after quitting, if this folder is read-only (such as Program Files).
        using (File.Create(target + ".new", 1, FileOptions.DeleteOnClose)) { }
        using var http = Http(TimeSpan.FromMinutes(15));
        var signature = await http.GetByteArrayAsync(Package + ".sig");
        var exe = Open(await http.GetByteArrayAsync(Package), signature, Version, PublicKey);
        Directory.CreateDirectory(folder);
        var path = Path.Combine(folder, Exe);
        await File.WriteAllBytesAsync(path, exe);
        Start(path, "--replace", Environment.ProcessId.ToString(), target);
    }

    /// The exe in the package, if the package was signed for exactly this version: an old release must not pass for a new one.
    public static byte[] Open(byte[] zip, byte[] signature, string version, string publicKey)
    {
        using var key = ECDsa.Create();
        key.ImportSubjectPublicKeyInfo(Convert.FromBase64String(publicKey), out _);
        byte[] message = [.. Encoding.ASCII.GetBytes(version + "\n"), .. zip];
        if (!key.VerifyData(message, signature, HashAlgorithmName.SHA256, DSASignatureFormat.Rfc3279DerSequence))
            throw new CryptographicException("The update is not signed by SoundBridge.");
        using var archive = new ZipArchive(new MemoryStream(zip));
        using var entry = (archive.GetEntry(Exe) ?? throw new InvalidDataException()).Open();
        using var exe = new MemoryStream();
        entry.CopyTo(exe);
        return exe.ToArray();
    }

    /// Runs in the new exe, started from its download folder by the old version with "--replace". Whatever happens, the
    /// sender at <paramref name="target"/> is started again, old or new.
    public static void Replace(int oldProcess, string target)
    {
        try { using var p = Process.GetProcessById(oldProcess); p.WaitForExit(30_000); }
        catch (ArgumentException) { }  // already gone
        var staged = target + ".new";
        for (var i = 0; i < 20; i++)
        {
            try
            {
                File.Copy(Environment.ProcessPath!, staged, true);
                File.Move(staged, target, true);  // the old exe stays whole until this moment
                break;
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { Thread.Sleep(500); }  // a virus scanner may hold it
        }
        try { File.Delete(staged); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        Start(target);
    }

    static void Start(string path, params string[] arguments) =>
        Process.Start(new ProcessStartInfo(path, arguments) { UseShellExecute = false, WorkingDirectory = Path.GetDirectoryName(path)! })?.Dispose();
}
