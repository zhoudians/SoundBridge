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

    /// Holds a downloaded update until it has replaced the exe.
    public static string UpdateFolder => Path.Combine(Folder, "update");

    public bool MuteLocal { get; set; } = true;
    public bool StayMuted { get; set; }
    /// Keeps several devices in step, at the pace of the slowest.
    public bool Sync { get; set; } = true;
    public bool CheckUpdates { get; set; } = true;
    public string Host { get; set; } = "";
    /// Shown on the iPhones. Empty uses the computer's name.
    public string Name { get; set; } = "";
    public string DisplayName => string.IsNullOrWhiteSpace(Name) ? Environment.MachineName : Name.Trim();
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
    static string IdentityPath => Path.Combine(Folder, "identity.bin");

    public static Pairing Identity(string name)
    {
        try
        {
            var url = Encoding.UTF8.GetString(ProtectedData.Unprotect(File.ReadAllBytes(IdentityPath), null, DataProtectionScope.CurrentUser));
            if (Pairing.Parse(url) is { } p) return p with { Name = name };
        }
        catch (Exception e) when (e is IOException or CryptographicException) { }
        var made = Pairing.Generate(name);
        SaveIdentity(made);
        return made;
    }

    public static void SaveIdentity(Pairing p)
    {
        Directory.CreateDirectory(Folder);
        File.WriteAllBytes(IdentityPath, ProtectedData.Protect(Encoding.UTF8.GetBytes(p.Url), null, DataProtectionScope.CurrentUser));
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
