using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Microsoft.Win32;

namespace BTMix.Sender;

sealed class Settings
{
    static readonly string Folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "BTMix");
    static string File_ => Path.Combine(Folder, "settings.json");
    const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";

    public bool MuteLocal { get; set; } = true;
    public bool StayMuted { get; set; }
    public string Host { get; set; } = "";
    /// iPhones / iPads (by receiver ID) this PC does not send to. New devices are sent to by default.
    public List<string> Excluded { get; set; } = [];

    public static Settings Load()
    {
        try { return JsonSerializer.Deserialize<Settings>(File.ReadAllText(File_)) ?? new(); }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { return new(); }
    }

    public void Save()
    {
        Directory.CreateDirectory(Folder);
        File.WriteAllText(File_, JsonSerializer.Serialize(this));
    }

    /// The pairing key is encrypted for the current Windows user.
    public static Pairing Identity()
    {
        var path = Path.Combine(Folder, "identity.bin");
        try
        {
            var url = Encoding.UTF8.GetString(ProtectedData.Unprotect(File.ReadAllBytes(path), null, DataProtectionScope.CurrentUser));
            if (Pairing.Parse(url) is { } p) return p with { Name = Environment.MachineName };
        }
        catch (Exception e) when (e is IOException or CryptographicException) { }
        var made = Pairing.Generate(Environment.MachineName);
        Directory.CreateDirectory(Folder);
        File.WriteAllBytes(path, ProtectedData.Protect(Encoding.UTF8.GetBytes(made.Url), null, DataProtectionScope.CurrentUser));
        return made;
    }

    public static bool LaunchAtLogin
    {
        get { using var k = Registry.CurrentUser.OpenSubKey(RunKey); return k?.GetValue("BTMix") != null; }
        set
        {
            using var k = Registry.CurrentUser.CreateSubKey(RunKey);
            if (value) k.SetValue("BTMix", $"\"{Environment.ProcessPath}\" --tray"); else k.DeleteValue("BTMix", false);
        }
    }
}
