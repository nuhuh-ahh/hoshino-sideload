using System.IO;
using System.Net.Http;
using System.Text.Json;

namespace HoshinoSideload;

/// <summary>Fetches AltStore / SideStore JSON sources and downloads IPAs.</summary>
public static class SourceManager
{
    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(30) };
    private static readonly HttpClient DownloadHttp = new() { Timeout = Timeout.InfiniteTimeSpan };

    static SourceManager()
    {
        Http.DefaultRequestHeaders.UserAgent.ParseAdd("HoshinoSideload/1.1");
        DownloadHttp.DefaultRequestHeaders.UserAgent.ParseAdd("HoshinoSideload/1.1");
    }

    public static string NormalizeUrl(string url)
    {
        url = url.Trim();
        if (url.Length == 0) return url;
        if (!url.StartsWith("http://", StringComparison.OrdinalIgnoreCase) && !url.StartsWith("https://", StringComparison.OrdinalIgnoreCase))
            url = "https://" + url;
        return url;
    }

    private static string Str(JsonElement e, string name)
    {
        if (e.ValueKind != JsonValueKind.Object || !e.TryGetProperty(name, out var v)) return "";
        return v.ValueKind == JsonValueKind.String ? v.GetString() ?? "" : "";
    }

    private static long Num(JsonElement e, string name)
    {
        if (e.ValueKind != JsonValueKind.Object || !e.TryGetProperty(name, out var v)) return 0;
        if (v.ValueKind == JsonValueKind.Number && v.TryGetInt64(out var n)) return n;
        if (v.ValueKind == JsonValueKind.String && long.TryParse(v.GetString(), out var s)) return s;
        return 0;
    }

    public static async Task<SourceInfo> FetchAsync(string rawUrl, CancellationToken ct = default)
    {
        var url = NormalizeUrl(rawUrl);
        var info = new SourceInfo { Url = url };
        try
        {
            using var resp = await Http.GetAsync(url, ct).ConfigureAwait(false);
            resp.EnsureSuccessStatusCode();
            var json = await resp.Content.ReadAsStringAsync(ct).ConfigureAwait(false);
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            info.Name = Str(root, "name");
            info.Identifier = Str(root, "identifier");

            if (root.TryGetProperty("apps", out var apps) && apps.ValueKind == JsonValueKind.Array)
            {
                foreach (var a in apps.EnumerateArray())
                {
                    if (a.ValueKind != JsonValueKind.Object) continue;
                    var app = new SourceApp
                    {
                        SourceUrl = url,
                        SourceName = info.Name,
                        Name = Str(a, "name"),
                        BundleId = Str(a, "bundleIdentifier"),
                        Developer = Str(a, "developerName"),
                        Subtitle = Str(a, "subtitle"),
                        IconUrl = Str(a, "iconURL"),
                        Description = Str(a, "localizedDescription"),
                        Color = Str(a, "tintColor"),
                        Version = Str(a, "version"),
                        DownloadUrl = Str(a, "downloadURL"),
                        MinOs = Str(a, "minOSVersion"),
                        Size = Num(a, "size"),
                    };
                    // AltStore source format v2: versions[] newest first; v1: flat fields.
                    if (a.TryGetProperty("versions", out var vers) && vers.ValueKind == JsonValueKind.Array && vers.GetArrayLength() > 0)
                    {
                        var v = vers[0];
                        app.Version = Str(v, "version");
                        app.DownloadUrl = Str(v, "downloadURL");
                        app.MinOs = Str(v, "minOSVersion");
                        app.VersionDate = Str(v, "date");
                        app.Size = Num(v, "size");
                        var desc = Str(v, "localizedDescription");
                        if (!string.IsNullOrEmpty(desc)) app.Description = desc;
                    }
                    if (string.IsNullOrEmpty(app.Name) || string.IsNullOrEmpty(app.BundleId) || string.IsNullOrEmpty(app.DownloadUrl))
                        continue;
                    info.Apps.Add(app);
                }
            }
            if (string.IsNullOrEmpty(info.Name))
            {
                try { info.Name = new Uri(url).Host; } catch { info.Name = url; }
            }
        }
        catch (Exception ex)
        {
            info.Error = ex.Message;
        }
        return info;
    }

    public static async Task DownloadAsync(string url, string destPath, Action<double>? onProgress, CancellationToken ct = default)
    {
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        cts.CancelAfter(TimeSpan.FromMinutes(15));
        using var resp = await DownloadHttp.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, cts.Token).ConfigureAwait(false);
        resp.EnsureSuccessStatusCode();
        var total = resp.Content.Headers.ContentLength ?? -1;
        Directory.CreateDirectory(Path.GetDirectoryName(destPath)!);
        await using (var fs = File.Create(destPath))
        await using (var stream = await resp.Content.ReadAsStreamAsync(cts.Token).ConfigureAwait(false))
        {
            var buffer = new byte[81920];
            long read = 0;
            int n;
            var last = DateTime.MinValue;
            while ((n = await stream.ReadAsync(buffer, cts.Token).ConfigureAwait(false)) > 0)
            {
                await fs.WriteAsync(buffer.AsMemory(0, n), cts.Token).ConfigureAwait(false);
                read += n;
                if ((DateTime.UtcNow - last).TotalMilliseconds > 100)
                {
                    last = DateTime.UtcNow;
                    onProgress?.Invoke(total > 0 ? (double)read / total : 0);
                }
            }
        }
        onProgress?.Invoke(1);
    }
}
