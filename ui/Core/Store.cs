using System.IO;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace HoshinoSideload;

public sealed class AppSettings
{
    public string AnisetteServer { get; set; } = "ani3.stikstore.app";
    public string CustomAnisette { get; set; } = "";
    public bool UseCustomAnisette { get; set; }
    public bool AutoRefresh { get; set; } = true;
    public string Email { get; set; } = "";
    public string SelectedDeviceUdid { get; set; } = "";
    public string SelectedTeamId { get; set; } = "";
    public bool RunInBackground { get; set; } = true;
    public bool AutoStart { get; set; }
    public bool AutoPlacePairing { get; set; } = true;
    public string BridgeToken { get; set; } = "";
    public int BridgePort { get; set; } = 8765;
    public List<string> SourceUrls { get; set; } = new() { "https://apps.sidestore.io/" };

    [JsonIgnore] public string ActiveAnisetteUrl => UseCustomAnisette && !string.IsNullOrWhiteSpace(CustomAnisette) ? CustomAnisette.Trim() : AnisetteServer;
}

public sealed class LibraryAppData
{
    public string BundleId { get; set; } = "";
    public string OriginalBundleId { get; set; } = "";
    public string Name { get; set; } = "";
    public string Version { get; set; } = "";
    public string IpaPath { get; set; } = "";
    public string IconBase64 { get; set; } = "";
    public string Color { get; set; } = "";
    public string ProfileName { get; set; } = "";
    public DateTime? InstalledAt { get; set; }
    public DateTime? ExpiresAt { get; set; }
    public bool Deactivated { get; set; }
}

public sealed class LibraryFile
{
    public List<LibraryAppData> Apps { get; set; } = new();
}

public static class Store
{
    private static readonly JsonSerializerOptions Opts = new()
    {
        WriteIndented = true,
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        PropertyNameCaseInsensitive = true,
    };

    private static string SettingsPath => Path.Combine(App.DataDir, "settings.json");
    private static string LibraryPath => Path.Combine(App.DataDir, "library.json");

    public static AppSettings LoadSettings()
    {
        try
        {
            if (File.Exists(SettingsPath))
                return JsonSerializer.Deserialize<AppSettings>(File.ReadAllText(SettingsPath), Opts) ?? new AppSettings();
        }
        catch
        {
            // fall through to defaults
        }
        return new AppSettings();
    }

    public static void SaveSettings(AppSettings s)
    {
        try { File.WriteAllText(SettingsPath, JsonSerializer.Serialize(s, Opts)); } catch { }
    }

    public static List<LibraryAppData> LoadLibrary()
    {
        try
        {
            if (File.Exists(LibraryPath))
                return JsonSerializer.Deserialize<LibraryFile>(File.ReadAllText(LibraryPath), Opts)?.Apps ?? new();
        }
        catch
        {
            // ignore corrupt library
        }
        return new();
    }

    public static void SaveLibrary(IEnumerable<LibraryApp> apps)
    {
        try
        {
            var file = new LibraryFile
            {
                Apps = apps.Select(a => new LibraryAppData
                {
                    BundleId = a.BundleId,
                    OriginalBundleId = a.OriginalBundleId,
                    Name = a.Name,
                    Version = a.Version,
                    IpaPath = a.IpaPath,
                    IconBase64 = a.IconBase64,
                    Color = a.Color,
                    ProfileName = a.ProfileName,
                    InstalledAt = a.InstalledAt,
                    ExpiresAt = a.ExpiresAt,
                    Deactivated = a.Deactivated,
                }).ToList(),
            };
            File.WriteAllText(LibraryPath, JsonSerializer.Serialize(file, Opts));
        }
        catch
        {
            // saving must never crash the UI
        }
    }
}
