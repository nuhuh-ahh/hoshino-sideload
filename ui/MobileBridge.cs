using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using System.Windows;
using System.Windows.Threading;

namespace HoshinoSideload;

/// <summary>
/// Tiny HTTP/1.1 server that lets Hoshino Mobile (on the iPhone, same Wi-Fi) drive this app:
/// state snapshot, long-poll events (2FA / max certs / progress / log), login, install, refresh,
/// sources, pairing and settings. Auth: X-Hoshino-Token header or ?token= query.
/// </summary>
public partial class MainWindow
{
    private sealed class BridgeHttpRequest
    {
        public string Method { get; set; } = "GET";
        public string Path { get; set; } = "/";
        public Dictionary<string, string> Query { get; set; } = new();
        public Dictionary<string, string> Headers { get; set; } = new(StringComparer.OrdinalIgnoreCase);
        public string Body { get; set; } = "";
    }

    private TcpListener? _bridgeListener;
    private CancellationTokenSource? _bridgeCts;
    private readonly object _bridgeEventLock = new();
    private readonly List<BridgeEvent> _bridgeEvents = new();
    private long _bridgeSeq;
    private string _bridgeToken = "";
    private int _bridgePort = 8765;
    private string _bridgeUrl = "";
    private bool _bridgeRunning;
    private string _lastBridgeProgressPhase = "";
    private double _lastBridgeProgressValue = -1;

    private static string GenerateBridgeToken()
    {
        const string chars = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
        var rnd = new Random();
        return new string(Enumerable.Range(0, 8).Select(_ => chars[rnd.Next(chars.Length)]).ToArray());
    }

    public static string LanIp()
    {
        // Prefer the real Wi-Fi/LAN address; Tailscale (100.64.0.0/10) is only a fallback.
        string? best = null;
        var bestScore = int.MinValue;
        try
        {
            foreach (var ni in System.Net.NetworkInformation.NetworkInterface.GetAllNetworkInterfaces())
            {
                if (ni.OperationalStatus != System.Net.NetworkInformation.OperationalStatus.Up) continue;
                if (ni.NetworkInterfaceType == System.Net.NetworkInformation.NetworkInterfaceType.Loopback) continue;
                var desc = (ni.Name + " " + ni.Description).ToLowerInvariant();
                var isTailscale = desc.Contains("tailscale");
                foreach (var ua in ni.GetIPProperties().UnicastAddresses)
                {
                    if (ua.Address.AddressFamily != AddressFamily.InterNetwork) continue;
                    var ip = ua.Address.ToString();
                    if (ip.StartsWith("169.254.")) continue;
                    int score;
                    if (ip.StartsWith("192.168.")) score = 100;
                    else if (ip.StartsWith("10.")) score = 90;
                    else if (Is172Private(ip)) score = 80;
                    else if (isTailscale || ip.StartsWith("100.")) score = 10;
                    else score = 30;
                    if (score > bestScore)
                    {
                        bestScore = score;
                        best = ip;
                    }
                }
            }
        }
        catch { }
        return best ?? "127.0.0.1";
    }

    private static bool Is172Private(string ip)
    {
        var parts = ip.Split('.');
        return parts.Length == 4 && parts[0] == "172" && int.TryParse(parts[1], out var second) && second >= 16 && second <= 31;
    }

    private void StartBridge()
    {
        if (_bridgeRunning) return;
        try
        {
            _bridgeCts = new CancellationTokenSource();
            _bridgeListener = new TcpListener(IPAddress.Any, _bridgePort);
            _bridgeListener.Start();
            _bridgeRunning = true;
            var ip = LanIp();
            _bridgeUrl = $"http://{ip}:{_bridgePort}";
            var listener = _bridgeListener;
            var token = _bridgeCts.Token;
            _ = Task.Run(() => BridgeAcceptLoopAsync(listener, token));
            AddLog("info", "ui", $"HTTP bridge cho Hoshino Mobile: {_bridgeUrl} (mã {_bridgeToken})");
        }
        catch (Exception ex)
        {
            AddLog("warn", "ui", $"Không mở được HTTP bridge cổng {_bridgePort}: {ex.Message}");
            _bridgeUrl = "";
        }
        UpdateBridgeInfo();
    }

    private void StopBridge()
    {
        try { _bridgeCts?.Cancel(); } catch { }
        try { _bridgeListener?.Stop(); } catch { }
        _bridgeListener = null;
        _bridgeRunning = false;
    }

    private void UpdateBridgeInfo()
    {
        if (BridgeInfoText == null) return;
        BridgeInfoText.Text = string.IsNullOrEmpty(_bridgeUrl)
            ? $"Chưa chạy (cổng {_bridgePort}). Bấm \"Khởi động lại\" để thử mở lại — nếu iPhone không kết nối được, hãy cho phép ứng dụng qua Windows Firewall."
            : $"{_bridgeUrl}  ·  mã: {_bridgeToken}  ·  Hoshino Mobile sẽ tự đọc cấu hình này khi được gửi từ mục Pairing file. Điện thoại và máy tính cần cùng mạng Wi-Fi.";
    }

    private void CopyBridge_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            Clipboard.SetText($"Hoshino Sideload\nĐịa chỉ: {_bridgeUrl}\nMã kết nối: {_bridgeToken}");
            Toast("Đã sao chép địa chỉ + mã kết nối.", "info");
        }
        catch (Exception ex)
        {
            Toast("Không sao chép được: " + ex.Message, "error");
        }
    }

    private async void RefreshBridge_Click(object sender, RoutedEventArgs e)
    {
        StopBridge();
        await Task.Delay(300);
        StartBridge();
        Toast(string.IsNullOrEmpty(_bridgeUrl) ? "Không mở được máy chủ bridge." : "Đã khởi động lại máy chủ bridge.", string.IsNullOrEmpty(_bridgeUrl) ? "error" : "success");
    }

    private async Task BridgeAcceptLoopAsync(TcpListener listener, CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            TcpClient client;
            try { client = await listener.AcceptTcpClientAsync(ct); }
            catch { break; }
            _ = Task.Run(() => HandleBridgeClientAsync(client, ct), ct);
        }
    }

    private async Task HandleBridgeClientAsync(TcpClient client, CancellationToken ct)
    {
        try
        {
            using (client)
            using (var stream = client.GetStream())
            {
                client.ReceiveTimeout = 15000;
                client.SendTimeout = 30000;
                var req = await BridgeReadRequestAsync(stream, ct);
                if (req == null) return;
                int status;
                string body;
                var contentType = "application/json; charset=utf-8";
                try
                {
                    (status, body, contentType) = await BridgeRouteAsync(req);
                }
                catch (Exception ex)
                {
                    status = 500;
                    body = BridgeJson(new Dictionary<string, object?> { ["error"] = ex.Message });
                }
                await BridgeWriteResponseAsync(stream, status, body, contentType, ct);
            }
        }
        catch
        {
            // client disconnected or timed out
        }
    }

    private static async Task<BridgeHttpRequest?> BridgeReadRequestAsync(NetworkStream stream, CancellationToken ct)
    {
        var buffer = new MemoryStream();
        var tmp = new byte[4096];
        int headerEnd = -1;
        while (headerEnd < 0)
        {
            int n = await stream.ReadAsync(tmp, ct);
            if (n <= 0) return null;
            buffer.Write(tmp, 0, n);
            headerEnd = FindHeaderEnd(buffer.GetBuffer(), (int)buffer.Length);
            if (buffer.Length > 64 * 1024) return null;
        }
        var all = buffer.ToArray();
        var headerText = Encoding.UTF8.GetString(all, 0, headerEnd);
        var lines = headerText.Split("\r\n");
        if (lines.Length == 0) return null;
        var parts = lines[0].Split(' ');
        if (parts.Length < 2) return null;
        var req = new BridgeHttpRequest { Method = parts[0].ToUpperInvariant() };
        var rawPath = parts[1];
        var qIdx = rawPath.IndexOf('?');
        if (qIdx >= 0)
        {
            req.Path = Uri.UnescapeDataString(rawPath[..qIdx]);
            foreach (var kv in rawPath[(qIdx + 1)..].Split('&', StringSplitOptions.RemoveEmptyEntries))
            {
                var eq = kv.IndexOf('=');
                if (eq < 0) req.Query[Uri.UnescapeDataString(kv)] = "";
                else req.Query[Uri.UnescapeDataString(kv[..eq])] = Uri.UnescapeDataString(kv[(eq + 1)..].Replace('+', ' '));
            }
        }
        else
        {
            req.Path = Uri.UnescapeDataString(rawPath);
        }
        for (int i = 1; i < lines.Length; i++)
        {
            var c = lines[i].IndexOf(':');
            if (c > 0) req.Headers[lines[i][..c].Trim()] = lines[i][(c + 1)..].Trim();
        }
        var contentLength = req.Headers.TryGetValue("Content-Length", out var cl) && int.TryParse(cl, out var len) ? len : 0;
        var bodyStart = headerEnd + 4;
        var bodyBytes = new MemoryStream();
        if (all.Length > bodyStart) bodyBytes.Write(all, bodyStart, all.Length - bodyStart);
        while (bodyBytes.Length < contentLength)
        {
            int n = await stream.ReadAsync(tmp, ct);
            if (n <= 0) break;
            bodyBytes.Write(tmp, 0, n);
        }
        var bodyArr = bodyBytes.ToArray();
        req.Body = contentLength > 0 ? Encoding.UTF8.GetString(bodyArr, 0, Math.Min(contentLength, bodyArr.Length)) : "";
        return req;
    }

    private static int FindHeaderEnd(byte[] data, int length)
    {
        for (int i = 0; i + 3 < length; i++)
            if (data[i] == 13 && data[i + 1] == 10 && data[i + 2] == 13 && data[i + 3] == 10) return i;
        return -1;
    }

    private static async Task BridgeWriteResponseAsync(NetworkStream stream, int status, string body, string contentType, CancellationToken ct)
    {
        var reason = status switch
        {
            200 => "OK",
            204 => "No Content",
            400 => "Bad Request",
            401 => "Unauthorized",
            404 => "Not Found",
            405 => "Method Not Allowed",
            409 => "Conflict",
            500 => "Internal Server Error",
            _ => "OK",
        };
        var bodyBytes = Encoding.UTF8.GetBytes(body ?? "");
        var head = $"HTTP/1.1 {status} {reason}\r\nContent-Type: {contentType}\r\nContent-Length: {bodyBytes.Length}\r\nAccess-Control-Allow-Origin: *\r\nAccess-Control-Allow-Headers: *\r\nAccess-Control-Allow-Methods: GET, POST, OPTIONS\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n";
        var headBytes = Encoding.ASCII.GetBytes(head);
        await stream.WriteAsync(headBytes, ct);
        if (bodyBytes.Length > 0) await stream.WriteAsync(bodyBytes, ct);
        await stream.FlushAsync(ct);
    }

    private static readonly JsonSerializerOptions BridgeJsonOpts = new()
    {
        Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
    };

    private static string BridgeJson(object? value) => JsonSerializer.Serialize(value, BridgeJsonOpts);

    private void ApplyBridgeSettings(JsonElement body)
    {
        if (body.ValueKind != JsonValueKind.Object) return;
        if (body.TryGetProperty("autoRefresh", out var ar)) _settings.AutoRefresh = ar.ValueKind == JsonValueKind.True;
        if (body.TryGetProperty("autoPlacePairing", out var ap)) _settings.AutoPlacePairing = ap.ValueKind == JsonValueKind.True;
        if (body.TryGetProperty("anisetteServer", out var srv) && srv.ValueKind == JsonValueKind.String)
        {
            var server = srv.GetString() ?? "";
            if (!string.IsNullOrEmpty(server))
            {
                var opt = _anisetteOptions.FirstOrDefault(o => string.Equals(o.Url, server, StringComparison.OrdinalIgnoreCase) || string.Equals("https://" + o.Url, server, StringComparison.OrdinalIgnoreCase));
                _settings.UseCustomAnisette = opt == null || opt.IsCustom;
                if (opt != null && !opt.IsCustom) _settings.AnisetteServer = opt.Url;
                else _settings.CustomAnisette = server;
            }
        }
        Store.SaveSettings(_settings);
        _suppressAutoRefreshEvent = true;
        AutoRefreshSwitch.IsChecked = _settings.AutoRefresh;
        AutoRefreshSwitch2.IsChecked = _settings.AutoRefresh;
        _suppressAutoRefreshEvent = false;
        _suppressAutoPlaceEvent = true;
        AutoPlaceSwitch.IsChecked = _settings.AutoPlacePairing;
        _suppressAutoPlaceEvent = false;
        PushBridgeEvent("state_changed", new() { ["reason"] = "settings" });
    }

    // ============================================================ events

    private void PushBridgeEvent(string type, Dictionary<string, object?> data)
    {
        lock (_bridgeEventLock)
        {
            _bridgeEvents.Add(new BridgeEvent { Seq = ++_bridgeSeq, Type = type, Data = data });
            if (_bridgeEvents.Count > 400) _bridgeEvents.RemoveRange(0, _bridgeEvents.Count - 300);
            Monitor.PulseAll(_bridgeEventLock);
        }
    }

    private void PushBridgeProgress(string phase, double value)
    {
        if (phase == _lastBridgeProgressPhase && Math.Abs(value - _lastBridgeProgressValue) < 0.03) return;
        _lastBridgeProgressPhase = phase;
        _lastBridgeProgressValue = value;
        PushBridgeEvent("progress", new() { ["op"] = "install", ["phase"] = phase, ["value"] = value });
    }

    private string BridgeWaitEvents(long since, int timeoutSeconds)
    {
        var deadline = DateTime.UtcNow.AddSeconds(timeoutSeconds);
        lock (_bridgeEventLock)
        {
            List<BridgeEvent> items;
            while (true)
            {
                items = _bridgeEvents.Where(e => e.Seq > since).ToList();
                if (items.Count > 0) break;
                var left = (int)Math.Max(0, (deadline - DateTime.UtcNow).TotalMilliseconds);
                if (left <= 0) break;
                Monitor.Wait(_bridgeEventLock, left);
            }
            var events = items.Select(e =>
            {
                var d = new Dictionary<string, object?>(e.Data) { ["seq"] = e.Seq, ["type"] = e.Type };
                return d;
            }).ToList();
            return BridgeJson(new Dictionary<string, object?> { ["events"] = events, ["next"] = _bridgeSeq });
        }
    }

    // ============================================================ state snapshot (UI thread)

    private Dictionary<string, object?> BridgeBuildState()
    {
        var dev = _selectedDevice;
        var acc = _account;
        var apps = Library.Select(a => new Dictionary<string, object?>
        {
            ["bundleId"] = a.BundleId,
            ["originalBundleId"] = a.OriginalBundleId,
            ["name"] = a.Name,
            ["version"] = a.Version,
            ["ipaPath"] = a.IpaPath,
            ["color"] = a.Color,
            ["iconBase64"] = a.IconBase64,
            ["profileName"] = a.ProfileName,
            ["installedAt"] = a.InstalledAt?.ToUniversalTime().ToString("o"),
            ["expiresAt"] = a.ExpiresAt?.ToUniversalTime().ToString("o"),
            ["isInstalledOnDevice"] = a.IsInstalledOnDevice,
            ["deactivated"] = a.Deactivated,
            ["hasBackup"] = HasBackup(a),
            ["isBusy"] = a.IsBusy,
            ["progress"] = a.Progress,
            ["busyText"] = a.BusyText,
        }).ToList();
        var sources = Sources.Select(s => new Dictionary<string, object?>
        {
            ["url"] = s.Url,
            ["name"] = s.Name,
            ["appCount"] = s.Apps.Count,
            ["error"] = s.Error,
        }).ToList();
        var sourceApps = _allSourceApps.Select(a => new Dictionary<string, object?>
        {
            ["sourceUrl"] = a.SourceUrl,
            ["sourceName"] = a.SourceName,
            ["name"] = a.Name,
            ["bundleId"] = a.BundleId,
            ["developer"] = a.Developer,
            ["version"] = a.Version,
            ["size"] = a.Size,
            ["minOs"] = a.MinOs,
            ["iconUrl"] = a.IconUrl,
            ["color"] = a.Color,
            ["description"] = a.Description,
            ["downloadUrl"] = a.DownloadUrl,
        }).ToList();
        var pairingApps = PairingApps.Select(pa => new Dictionary<string, object?>
        {
            ["name"] = pa.Name,
            ["bundleId"] = pa.BundleId,
            ["placed"] = pa.Placed,
            ["isMobile"] = pa.IsMobile,
        }).ToList();
        return new Dictionary<string, object?>
        {
            ["device"] = dev == null ? null : new Dictionary<string, object?>
            {
                ["udid"] = dev.Udid,
                ["name"] = dev.Name,
                ["model"] = dev.ModelName,
                ["productType"] = dev.ProductType,
                ["ios"] = dev.ProductVersion,
                ["battery"] = dev.Battery,
                ["trusted"] = dev.Trusted,
                ["connection"] = dev.ConnectionType,
            },
            ["account"] = acc == null || !acc.LoggedIn
                ? new Dictionary<string, object?> { ["loggedIn"] = false }
                : new Dictionary<string, object?>
                {
                    ["loggedIn"] = true,
                    ["email"] = acc.Email,
                    ["firstName"] = acc.FirstName,
                    ["lastName"] = acc.LastName,
                    ["teamId"] = acc.TeamId,
                    ["teamName"] = acc.TeamName,
                    ["anisetteUrl"] = acc.AnisetteUrl,
                    ["teams"] = acc.Teams.Select(t => new Dictionary<string, object?> { ["teamId"] = t.TeamId, ["name"] = t.Name, ["type"] = t.Type }).ToList(),
                },
            ["apps"] = apps,
            ["sources"] = sources,
            ["sourceApps"] = sourceApps,
            ["pairingApps"] = pairingApps,
            ["settings"] = new Dictionary<string, object?>
            {
                ["autoRefresh"] = _settings.AutoRefresh,
                ["anisetteServer"] = _settings.AnisetteServer,
                ["useCustomAnisette"] = _settings.UseCustomAnisette,
                ["customAnisette"] = _settings.CustomAnisette,
                ["bridgeUrl"] = _bridgeUrl,
                ["bridgePort"] = _bridgePort,
                ["bridgeToken"] = _bridgeToken,
                ["runInBackground"] = _settings.RunInBackground,
                ["autoStart"] = _settings.AutoStart,
                ["autoPlacePairing"] = _settings.AutoPlacePairing,
                ["defaultAnisette"] = _anisetteOptions.Where(o => !o.IsCustom).Select(o => new Dictionary<string, object?> { ["label"] = o.Label, ["url"] = o.Url }).ToList(),
            },
            ["installing"] = _installing,
            ["loggingIn"] = _loggingIn,
            ["refreshingAll"] = _refreshingAll,
            ["installedOnDevice"] = _installedOnDevice?.ToList(),
            ["mobileInstalled"] = PairingApps.Any(x => x.IsMobile),
            ["liveContainerInstalled"] = _installedOnDevice?.Any(b => b.ToLowerInvariant().Contains("com.kdt.livecontainer")) ?? false,
            ["sideStoreInstalled"] = _installedOnDevice?.Any(b => b.ToLowerInvariant().Contains("com.sidestore.sidestore")) ?? false,
        };
    }

    // ============================================================ routing

    private async Task<(int status, string body, string contentType)> BridgeRouteAsync(BridgeHttpRequest req)
    {
        const string json = "application/json; charset=utf-8";
        var method = req.Method;
        var path = req.Path;
        if (method == "OPTIONS") return (204, "", "text/plain");
        if (path == "/" || path == "/index.html")
            return (200, "<!doctype html><meta charset=utf-8><title>Hoshino Sideload</title><body style='font-family:system-ui;background:#0e1016;color:#f1f4fa;padding:40px'><h2>Hoshino Sideload bridge đang chạy</h2><p>Mở ứng dụng Hoshino Mobile trên iPhone và kết nối tới địa chỉ này (cần mã kết nối hiển thị trong ứng dụng trên máy tính).</p></body>", "text/html; charset=utf-8");
        if (path == "/api/ping")
            return (200, BridgeJson(new Dictionary<string, object?> { ["app"] = "HoshinoSideload", ["version"] = "1.1.0", ["mock"] = App.MockMode, ["time"] = DateTime.Now.ToString("HH:mm:ss") }), json);

        var token = req.Headers.TryGetValue("X-Hoshino-Token", out var ht) ? ht : null;
        if (token == null && req.Query.TryGetValue("token", out var qt)) token = qt;
        if (!string.Equals(token, _bridgeToken, StringComparison.Ordinal))
            return (401, BridgeJson(new Dictionary<string, object?> { ["error"] = "Sai mã kết nối (token)." }), json);

        JsonElement body = default;
        if (!string.IsNullOrWhiteSpace(req.Body))
        {
            try
            {
                using var doc = JsonDocument.Parse(req.Body);
                body = doc.RootElement.Clone();
            }
            catch { }
        }
        string BStr(string name) => body.ValueKind == JsonValueKind.Object && body.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() ?? "" : "";
        var p = path.TrimEnd('/');

        switch (p)
        {
            case "/api/state":
                return (200, BridgeJson(await Dispatcher.InvokeAsync(BridgeBuildState)), json);

            case "/api/events":
            {
                long since = 0;
                if (req.Query.TryGetValue("since", out var sv)) long.TryParse(sv, out since);
                var timeout = 20;
                if (req.Query.TryGetValue("timeout", out var tv)) int.TryParse(tv, out timeout);
                timeout = Math.Clamp(timeout, 0, 28);
                return (200, await Task.Run(() => BridgeWaitEvents(since, timeout)), json);
            }

            case "/api/login" when method == "POST":
            {
                var email = BStr("email");
                var password = BStr("password");
                var anisetteUrl = BStr("anisetteUrl");
                var teamId = BStr("teamId");
                var started = await Dispatcher.InvokeAsync(() =>
                {
                    if (_loggingIn) return false;
                    EmailBox.Text = email;
                    PasswordBox.Password = password;
                    if (!string.IsNullOrEmpty(anisetteUrl))
                    {
                        var opt = _anisetteOptions.FirstOrDefault(o =>
                            string.Equals(o.Url, anisetteUrl, StringComparison.OrdinalIgnoreCase) ||
                            string.Equals("https://" + o.Url, anisetteUrl, StringComparison.OrdinalIgnoreCase));
                        _suppressAnisetteEvent = true;
                        if (opt != null && !opt.IsCustom)
                        {
                            AnisetteCombo.SelectedItem = opt;
                        }
                        else
                        {
                            AnisetteCombo.SelectedIndex = _anisetteOptions.Count - 1;
                            CustomAnisetteBox.Text = anisetteUrl;
                        }
                        _suppressAnisetteEvent = false;
                        UpdateCustomBoxVisibility();
                    }
                    _ = DoLoginAsync(teamId);
                    return true;
                });
                return started ? (200, "{\"started\":true}", json) : (409, BridgeJson(new Dictionary<string, object?> { ["error"] = "Đang có phiên đăng nhập khác." }), json);
            }

            case "/api/logout" when method == "POST":
            {
                var t = await Dispatcher.InvokeAsync(() => LogoutCoreAsync());
                await t;
                return (200, "{\"ok\":true}", json);
            }

            case "/api/reset_anisette" when method == "POST":
            {
                if (_engine != null && _engine.IsRunning)
                {
                    try { await _engine.CallAsync("reset_anisette", null, 10000); } catch { }
                }
                var t = await Dispatcher.InvokeAsync(() => LogoutCoreAsync());
                await t;
                return (200, "{\"ok\":true}", json);
            }

            case "/api/2fa" when method == "POST":
            {
                var action = BStr("action");
                var code = BStr("code");
                uint? numberId = null;
                if (body.ValueKind == JsonValueKind.Object && body.TryGetProperty("numberId", out var nv) && nv.ValueKind == JsonValueKind.Number && nv.TryGetUInt32(out var n)) numberId = n;
                var t = await Dispatcher.InvokeAsync(() => SendTfaAsync(action, code, numberId));
                await t;
                return (200, "{\"ok\":true}", json);
            }

            case "/api/max_certs" when method == "POST":
            {
                List<string>? serials = null;
                if (body.ValueKind == JsonValueKind.Object && body.TryGetProperty("serials", out var sv2) && sv2.ValueKind == JsonValueKind.Array)
                    serials = sv2.EnumerateArray().Where(x => x.ValueKind == JsonValueKind.String).Select(x => x.GetString()!).ToList();
                var t = await Dispatcher.InvokeAsync(() => SendMaxCertsAsync(serials));
                await t;
                return (200, "{\"ok\":true}", json);
            }

            case "/api/team" when method == "POST":
            {
                var teamId = BStr("teamId");
                var t = await Dispatcher.InvokeAsync(() => SelectTeamCoreAsync(teamId));
                var (ok, error) = await t;
                return ok ? (200, "{\"ok\":true}", json) : (400, BridgeJson(new Dictionary<string, object?> { ["error"] = error }), json);
            }

            case "/api/install" when method == "POST":
            {
                var ipaPath = BStr("path");
                if (string.IsNullOrEmpty(ipaPath)) return (400, BridgeJson(new Dictionary<string, object?> { ["error"] = "Thiếu đường dẫn IPA trên máy tính." }), json);
                var started = await Dispatcher.InvokeAsync(() =>
                {
                    if (_installing) return false;
                    _ = RunInstallAsync(ipaPath, null);
                    return true;
                });
                return started ? (200, "{\"started\":true}", json) : (409, BridgeJson(new Dictionary<string, object?> { ["error"] = "Đang có tác vụ cài đặt khác." }), json);
            }

            case "/api/refresh" when method == "POST":
            {
                var bundleId = BStr("bundleId");
                var started = await Dispatcher.InvokeAsync(() =>
                {
                    if (_installing) return false;
                    var app = Library.FirstOrDefault(a => a.BundleId == bundleId);
                    if (app == null) return false;
                    if (app.Deactivated) _ = ActivateAppAsync(app);
                    else _ = RefreshSingleAsync(app);
                    return true;
                });
                return started ? (200, "{\"started\":true}", json) : (409, BridgeJson(new Dictionary<string, object?> { ["error"] = "Không tìm thấy ứng dụng hoặc đang bận." }), json);
            }

            case "/api/deactivate" when method == "POST":
            {
                var bundleId = BStr("bundleId");
                var t = await Dispatcher.InvokeAsync(() =>
                {
                    var app = Library.FirstOrDefault(a => a.BundleId == bundleId);
                    return app == null ? Task.FromResult((false, "Không tìm thấy ứng dụng trong thư viện.")) : DeactivateCoreAsync(app);
                });
                var (ok, error) = await t;
                return ok ? (200, "{\"ok\":true}", json) : (400, BridgeJson(new Dictionary<string, object?> { ["error"] = error }), json);
            }

            case "/api/activate" when method == "POST":
            {
                var bundleId = BStr("bundleId");
                var (started, error) = await Dispatcher.InvokeAsync(() =>
                {
                    if (_installing) return (false, "Đang có tác vụ cài đặt khác chạy.");
                    var app = Library.FirstOrDefault(a => a.BundleId == bundleId);
                    if (app == null) return (false, "Không tìm thấy ứng dụng trong thư viện.");
                    if (InstallSourceFor(app) == null) return (false, "Không tìm thấy bản sao lưu IPA của ứng dụng.");
                    _ = ActivateAppAsync(app);
                    return (true, "");
                });
                return started ? (200, "{\"started\":true}", json) : (409, BridgeJson(new Dictionary<string, object?> { ["error"] = error }), json);
            }

            case "/api/refresh_all" when method == "POST":
            {
                var started = await Dispatcher.InvokeAsync(() =>
                {
                    if (_installing || _refreshingAll) return false;
                    _ = RefreshAllAsync();
                    return true;
                });
                return started ? (200, "{\"started\":true}", json) : (409, BridgeJson(new Dictionary<string, object?> { ["error"] = "Đang có tác vụ khác." }), json);
            }

            case "/api/uninstall" when method == "POST":
            {
                var bundleId = BStr("bundleId");
                var t = await Dispatcher.InvokeAsync(() => UninstallCoreAsync(bundleId));
                var (ok, error) = await t;
                return ok ? (200, "{\"ok\":true}", json) : (400, BridgeJson(new Dictionary<string, object?> { ["error"] = error }), json);
            }

            case "/api/remove" when method == "POST":
            {
                var bundleId = BStr("bundleId");
                var ok = await Dispatcher.InvokeAsync(() =>
                {
                    var app = Library.FirstOrDefault(a => a.BundleId == bundleId);
                    if (app == null) return false;
                    DeleteBackup(app);
                    Library.Remove(app);
                    Store.SaveLibrary(Library);
                    UpdateLibraryDerived();
                    PushBridgeEvent("state_changed", new() { ["reason"] = "remove" });
                    return true;
                });
                return ok ? (200, "{\"ok\":true}", json) : (404, BridgeJson(new Dictionary<string, object?> { ["error"] = "Không tìm thấy ứng dụng." }), json);
            }

            case "/api/sources" when method == "POST":
            {
                var url = BStr("url");
                var t = await Dispatcher.InvokeAsync(() => AddSourceCoreAsync(url));
                var (ok, error, name, count) = await t;
                return ok
                    ? (200, BridgeJson(new Dictionary<string, object?> { ["ok"] = true, ["name"] = name, ["appCount"] = count }), json)
                    : (400, BridgeJson(new Dictionary<string, object?> { ["error"] = error }), json);
            }

            case "/api/sources/remove" when method == "POST":
            {
                var url = BStr("url");
                var t = await Dispatcher.InvokeAsync(() => RemoveSourceCoreAsync(url));
                await t;
                return (200, "{\"ok\":true}", json);
            }

            case "/api/sources/refresh" when method == "POST":
            {
                var t = await Dispatcher.InvokeAsync(() => LoadSourcesAsync(true));
                await t;
                return (200, "{\"ok\":true}", json);
            }

            case "/api/sources/install" when method == "POST":
            {
                var sourceUrl = BStr("sourceUrl");
                var bundleId = BStr("bundleId");
                var started = await Dispatcher.InvokeAsync(() =>
                {
                    if (_installing) return false;
                    var row = SourceRows.FirstOrDefault(r => r.App.BundleId == bundleId && (string.IsNullOrEmpty(sourceUrl) || string.Equals(r.App.SourceUrl, sourceUrl, StringComparison.OrdinalIgnoreCase)))
                              ?? SourceRows.FirstOrDefault(r => r.App.BundleId == bundleId);
                    if (row == null) return false;
                    _ = InstallFromSourceAsync(row);
                    return true;
                });
                return started ? (200, "{\"started\":true}", json) : (409, BridgeJson(new Dictionary<string, object?> { ["error"] = "Không tìm thấy ứng dụng trong nguồn hoặc đang bận." }), json);
            }

            case "/api/settings" when method == "POST":
            {
                await Dispatcher.InvokeAsync(() => ApplyBridgeSettings(body));
                return (200, "{\"ok\":true}", json);
            }

            case "/api/check_anisette" when method == "POST":
            {
                var url = BStr("url");
                if (_engine == null || !_engine.IsRunning) return (500, BridgeJson(new Dictionary<string, object?> { ["error"] = "Engine chưa chạy." }), json);
                try
                {
                    var res = await _engine.CallAsync("check_anisette", new { url }, 25000);
                    return (200, res.GetRawText(), json);
                }
                catch (EngineException ex)
                {
                    return (200, BridgeJson(new Dictionary<string, object?> { ["ok"] = false, ["error"] = ex.Message }), json);
                }
            }

            case "/api/pairing" when method == "GET":
            {
                var dev = await Dispatcher.InvokeAsync(() => _selectedDevice);
                if (dev == null || !dev.Trusted) return (400, BridgeJson(new Dictionary<string, object?> { ["error"] = "Chưa có thiết bị." }), json);
                if (_engine == null || !_engine.IsRunning) return (500, BridgeJson(new Dictionary<string, object?> { ["error"] = "Engine chưa chạy." }), json);
                try
                {
                    var res = await _engine.CallAsync("pairing_status", new { udid = dev.Udid }, 45000);
                    return (200, res.GetRawText(), json);
                }
                catch (EngineException ex)
                {
                    return (500, BridgeJson(new Dictionary<string, object?> { ["error"] = ex.Message }), json);
                }
            }

            case "/api/pairing/place" when method == "POST":
            {
                var dev = await Dispatcher.InvokeAsync(() => _selectedDevice);
                if (dev == null || !dev.Trusted) return (400, BridgeJson(new Dictionary<string, object?> { ["error"] = "Chưa có thiết bị." }), json);
                if (_engine == null || !_engine.IsRunning) return (500, BridgeJson(new Dictionary<string, object?> { ["error"] = "Engine chưa chạy." }), json);
                try
                {
                    var res = await _engine.CallAsync("pairing_place", new { udid = dev.Udid }, 150000);
                    var t = await Dispatcher.InvokeAsync(() => LoadPairingAsync());
                    await t;
                    return (200, res.GetRawText(), json);
                }
                catch (EngineException ex)
                {
                    return (500, BridgeJson(new Dictionary<string, object?> { ["error"] = ex.Message }), json);
                }
            }

            case "/api/provision_mobile" when method == "POST":
            {
                var t = await Dispatcher.InvokeAsync(() => ProvisionMobileAsync(false));
                var ok = await t;
                return ok ? (200, "{\"ok\":true}", json) : (400, BridgeJson(new Dictionary<string, object?> { ["error"] = "Không gửi được cấu hình (Hoshino Mobile chưa cài hoặc thiết bị chưa sẵn sàng)." }), json);
            }

            case "/api/send_cert_livecontainer" when method == "POST":
            {
                var dev = await Dispatcher.InvokeAsync(() => _selectedDevice);
                if (dev == null || !dev.Trusted) return (400, BridgeJson(new Dictionary<string, object?> { ["error"] = "Chưa có thiết bị." }), json);
                if (_engine == null || !_engine.IsRunning) return (500, BridgeJson(new Dictionary<string, object?> { ["error"] = "Engine chưa chạy." }), json);
                try
                {
                    var res = await _engine.CallAsync("livecontainer_cert", new { udid = dev.Udid, url = _bridgeUrl ?? "", token = _bridgeToken ?? "" }, 120000);
                    await Dispatcher.InvokeAsync(() => AddLog("info", "bridge", "Đã gửi chứng chỉ ký vào LiveContainer."));
                    return (200, res.GetRawText(), json);
                }
                catch (EngineException ex)
                {
                    return (500, BridgeJson(new Dictionary<string, object?> { ["error"] = ex.Message }), json);
                }
            }

            case "/api/quick_install" when method == "POST":
            {
                var variant = BStr("variant");
                if (string.IsNullOrEmpty(variant)) variant = "livecontainer";
                var started = await Dispatcher.InvokeAsync(() =>
                {
                    if (_installing) return false;
                    _ = QuickInstallAsync(variant);
                    return true;
                });
                return started ? (200, "{\"started\":true}", json) : (409, BridgeJson(new Dictionary<string, object?> { ["error"] = "Đang có tác vụ khác." }), json);
            }

            default:
                return (404, BridgeJson(new Dictionary<string, object?> { ["error"] = "Không có API này." }), json);
        }
    }
}
