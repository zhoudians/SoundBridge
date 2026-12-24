using System.Text.Json;
using System.Text.RegularExpressions;

namespace BTMix;

/// Looks for a newer sender on GitHub. It only reports one; downloading and installing is up to the user.
public sealed partial record Update(string Version, string Page)
{
    const string Feed = "https://api.github.com/repos/zhoudians/SoundBridge/releases?per_page=30";

    /// The newest release if it is newer than <paramref name="current"/>, else null. Throws when GitHub can't be reached.
    public static async Task<Update?> Check(Version current, CancellationToken stop)
    {
        using var http = new HttpClient { Timeout = TimeSpan.FromSeconds(30) };
        http.DefaultRequestHeaders.UserAgent.ParseAdd("SoundBridge-Sender");  // GitHub refuses requests without one
        return Newer(current, await http.GetStringAsync(Feed, stop));
    }

    /// Pre-releases count only as long as there is no regular release.
    public static Update? Newer(Version current, string json)
    {
        using var doc = JsonDocument.Parse(json);
        var all = doc.RootElement.EnumerateArray().Where(r => !r.GetProperty("draft").GetBoolean()).ToList();
        var stable = all.Where(r => !r.GetProperty("prerelease").GetBoolean()).ToList();
        var best = (stable.Count > 0 ? stable : all).Select(r => r.GetProperty("tag_name").GetString()!)
            .Select(tag => (Tag: tag, Version: Parse(tag))).Where(r => r.Version != null).OrderByDescending(r => r.Version).FirstOrDefault();
        if (best.Version == null || best.Version <= Normal(current)) return null;
        // The tag is only digits, dots and perhaps a "v" here, so it is safe in a URL.
        return new(best.Tag.TrimStart('v'), "https://github.com/zhoudians/SoundBridge/releases/tag/" + best.Tag);
    }

    [GeneratedRegex(@"\Av?([0-9]{1,9})(?:\.([0-9]{1,9}))?(?:\.([0-9]{1,9}))?\z")]
    private static partial Regex Plain();

    /// "v0.2" -> 0.2.0; null for anything that is not a plain version.
    static Version? Parse(string tag) => Plain().Match(tag) is { Success: true } m
        ? new(int.Parse(m.Groups[1].Value), Part(m.Groups[2]), Part(m.Groups[3])) : null;
    static int Part(Group g) => g.Success ? int.Parse(g.Value) : 0;
    static Version Normal(Version v) => new(v.Major, v.Minor, Math.Max(0, v.Build));
}
