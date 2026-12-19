using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using System.Windows;

namespace HoshinoSideload;

public partial class MainWindow
{
    /// <summary>Tiny static HTTP server used to test source fetching without internet.</summary>
    private sealed class MiniSourceServer : IDisposable
    {
        private readonly TcpListener _listener;
        private readonly CancellationTokenSource _cts = new();
        public int Port { get; }
        public string BaseUrl => $"http://127.0.0.1:{Port}";
        private static readonly byte[] TinyPng = Convert.FromBase64String("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==");

        public MiniSourceServer()
        {
            _listener = new TcpListener(IPAddress.Loopback, 0);
            _listener.Start();
            Port = ((IPEndPoint)_listener.LocalEndpoint).Port;
            _ = Task.Run(AcceptLoopAsync);
        }

        private string SourceJson() => JsonSerializer.Serialize(new Dictionary<string, object?>
        {
            ["name"] = "Local Test Source",
            ["identifier"] = "com.test.source",
            ["apps"] = new object[]
            {
                new Dictionary<string, object?>
                {
                    ["name"] = "Demo Source App",
                    ["bundleIdentifier"] = "com.source.demo",
                    ["developerName"] = "Hoshino Lab",
                    ["subtitle"] = "demo",
                    ["localizedDescription"] = "Ứng dụng thử nghiệm từ nguồn cục bộ",
                    ["iconURL"] = BaseUrl + "/icon.png",
                    ["tintColor"] = "#38BDF8",
                    ["versions"] = new object[]
                    {
                        new Dictionary<string, object?>
                        {
                            ["version"] = "2.1.0",
                            ["date"] = "2026-12-01",
                            ["downloadURL"] = BaseUrl + "/app.ipa",
                            ["size"] = 2048,
                            ["minOSVersion"] = "15.0",
                        },
                    },
                },
                new Dictionary<string, object?>
                {
                    ["name"] = "Second App",
                    ["bundleIdentifier"] = "com.source.second",
                    ["developerName"] = "Hoshino Lab",
                    ["iconURL"] = BaseUrl + "/icon.png",
                    ["versions"] = new object[]
                    {
                        new Dictionary<string, object?>
                        {
                            ["version"] = "1.0.0",
                            ["downloadURL"] = BaseUrl + "/app2.ipa",
                            ["size"] = 2048,
                        },
                    },
                },
            },
        });

        private async Task AcceptLoopAsync()
        {
            while (!_cts.IsCancellationRequested)
            {
                TcpClient client;
                try { client = await _listener.AcceptTcpClientAsync(_cts.Token); }
                catch { break; }
                _ = Task.Run(() => Serve(client));
            }
        }

        private void Serve(TcpClient client)
        {
            try
            {
                using (client)
                using (var s = client.GetStream())
                {
                    var buf = new byte[8192];
                    var sb = new StringBuilder();
                    while (!sb.ToString().Contains("\r\n\r\n"))
                    {
                        int n = s.Read(buf, 0, buf.Length);
                        if (n <= 0) return;
                        sb.Append(Encoding.ASCII.GetString(buf, 0, n));
                    }
                    var first = sb.ToString().Split("\r\n")[0];
                    var parts = first.Split(' ');
                    var path = parts.Length > 1 ? parts[1] : "/";
                    byte[] body;
                    string type;
                    if (path == "/source.json") { body = Encoding.UTF8.GetBytes(SourceJson()); type = "application/json"; }
                    else if (path == "/app.ipa" || path == "/app2.ipa") { body = new byte[2048]; type = "application/octet-stream"; }
                    else if (path == "/icon.png") { body = TinyPng; type = "image/png"; }
                    else { body = Array.Empty<byte>(); type = "text/plain"; }
                    var head = $"HTTP/1.1 200 OK\r\nContent-Type: {type}\r\nContent-Length: {body.Length}\r\nConnection: close\r\n\r\n";
                    s.Write(Encoding.ASCII.GetBytes(head));
                    s.Write(body);
                    s.Flush();
                }
            }
            catch { }
        }

        public void Dispose()
        {
            try { _cts.Cancel(); } catch { }
            try { _listener.Stop(); } catch { }
        }
    }

    private async Task<(int status, string body)> HttpCallAsync(string method, string url, string? token = null, string? jsonBody = null)
    {
        try
        {
            using var http = new System.Net.Http.HttpClient { Timeout = TimeSpan.FromSeconds(40) };
            var req = new System.Net.Http.HttpRequestMessage(new System.Net.Http.HttpMethod(method), url);
            if (token != null) req.Headers.Add("X-Hoshino-Token", token);
            if (jsonBody != null) req.Content = new System.Net.Http.StringContent(jsonBody, Encoding.UTF8, "application/json");
            using var resp = await http.SendAsync(req);
            return ((int)resp.StatusCode, await resp.Content.ReadAsStringAsync());
        }
        catch (Exception ex)
        {
            return (0, ex.Message);
        }
    }

    private async Task<(long next, List<JsonElement> events)> BridgePollAsync(long since, int timeout)
    {
        var (status, body) = await HttpCallAsync("GET", $"http://127.0.0.1:{_bridgePort}/api/events?since={since}&timeout={timeout}&token={_bridgeToken}");
        var list = new List<JsonElement>();
        long next = since;
        if (status != 200) return (next, list);
        try
        {
            using var doc = JsonDocument.Parse(body);
            var root = doc.RootElement;
            if (root.TryGetProperty("next", out var nx) && nx.TryGetInt64(out var n)) next = n;
            if (root.TryGetProperty("events", out var evs) && evs.ValueKind == JsonValueKind.Array)
                foreach (var e in evs.EnumerateArray()) list.Add(e.Clone());
        }
        catch { }
        return (next, list);
    }

    private async Task<JsonElement?> BridgeWaitEventAsync(string type, long since, int timeoutMs)
    {
        var deadline = DateTime.UtcNow.AddMilliseconds(timeoutMs);
        long cursor = since;
        while (DateTime.UtcNow < deadline)
        {
            var (next, events) = await BridgePollAsync(cursor, 2);
            foreach (var e in events)
            {
                if (e.TryGetProperty("seq", out var sq) && sq.TryGetInt64(out var s) && s > cursor) cursor = s;
                if (e.TryGetProperty("type", out var t) && t.GetString() == type) return e;
            }
            if (events.Count == 0) await Task.Delay(40);
        }
        return null;
    }

    private static JsonElement? TryProp(JsonElement e, params string[] path)
    {
        var cur = e;
        foreach (var p in path)
        {
            if (cur.ValueKind != JsonValueKind.Object || !cur.TryGetProperty(p, out var next)) return null;
            cur = next;
        }
        return cur;
    }

    private async Task RunFeatureChecksAsync()
    {
        var bridge = $"http://127.0.0.1:{_bridgePort}";
        var token = _bridgeToken;

        // ---------- 1. bridge basics ----------
        Check("bridge: running with token + url", _bridgeRunning && !string.IsNullOrEmpty(_bridgeUrl) && _bridgeToken.Length >= 6, _bridgeUrl);
        var (pingStatus, pingBody) = await HttpCallAsync("GET", $"{bridge}/api/ping");
        Check("bridge: /api/ping ok without token", pingStatus == 200 && pingBody.Contains("HoshinoSideload"), pingBody);
        var (unauthStatus, _) = await HttpCallAsync("GET", $"{bridge}/api/state");
        Check("bridge: /api/state rejects missing token", unauthStatus == 401, unauthStatus.ToString());
        var (badTokenStatus, _) = await HttpCallAsync("GET", $"{bridge}/api/state", "WRONGTOKEN");
        Check("bridge: /api/state rejects wrong token", badTokenStatus == 401, badTokenStatus.ToString());
        var (stateStatus, stateBody) = await HttpCallAsync("GET", $"{bridge}/api/state", token);
        Check("bridge: /api/state returns device + settings", stateStatus == 200 && stateBody.Contains("iPhone của Aikiyo") && stateBody.Contains(token), $"status={stateStatus}");

        // ---------- 2. login through the bridge (2FA via long-poll events) ----------
        // latest seq: poll with since=0 timeout=0 returns next
        var (cursor, _) = await BridgePollAsync(0, 0);
        var (loginStatus, _) = await HttpCallAsync("POST", $"{bridge}/api/login", token, JsonSerializer.Serialize(new Dictionary<string, object?>
        {
            ["email"] = "mobile@test.dev",
            ["password"] = "secret",
            ["anisetteUrl"] = "https://ani3.stikstore.app",
        }));
        Check("bridge: /api/login accepted", loginStatus == 200, loginStatus.ToString());
        var tfaEv = await BridgeWaitEventAsync("two_factor", cursor, 8000);
        Check("bridge: two_factor event delivered via long-poll", tfaEv != null, tfaEv?.GetRawText() ?? "no event");
        if (tfaEv != null && tfaEv.Value.TryGetProperty("seq", out var sq) && sq.TryGetInt64(out var s2)) cursor = s2;
        var (tfaStatus, _) = await HttpCallAsync("POST", $"{bridge}/api/2fa", token, "{\"action\":\"submit_code\",\"code\":\"123456\"}");
        Check("bridge: /api/2fa accepted", tfaStatus == 200, tfaStatus.ToString());
        var loginEv = await BridgeWaitEventAsync("login_done", cursor, 8000);
        Check("bridge: login_done event ok", loginEv != null && TryProp(loginEv.Value, "ok")?.ValueKind == JsonValueKind.True, loginEv?.GetRawText() ?? "no event");
        var (_, state2) = await HttpCallAsync("GET", $"{bridge}/api/state", token);
        Check("bridge: state shows logged in with 2 teams", state2.Contains("mobile@test.dev") && state2.Contains("HOSHINO999"), "");
        ShowPage("settings");
        await Task.Delay(150);
        Check("ui: logged in via bridge reflected in sidebar", SideAccountStatus.Text == "mobile@test.dev", SideAccountStatus.Text);
        Check("ui: team combo populated with 2 teams", TeamCombo.Items.Count == 2, $"items={TeamCombo.Items.Count}");
        Capture("20-settings-teams");

        // ---------- 3. team switch via bridge + via UI ----------
        var (teamStatus, _) = await HttpCallAsync("POST", $"{bridge}/api/team", token, "{\"teamId\":\"HOSHINO999\"}");
        Check("bridge: /api/team switches team", teamStatus == 200 && _account?.TeamId == "HOSHINO999", _account?.TeamId ?? "");
        _suppressTeamEvent = true;
        TeamCombo.SelectedItem = _account!.Teams[0];
        _suppressTeamEvent = false;
        TeamCombo_SelectionChanged(TeamCombo, null!);
        var teamBack = await WaitUntilAsync(() => _account?.TeamId == "ABCDE12345", 5000);
        Check("ui: team combo switches back to first team", teamBack, _account?.TeamId ?? "");
        var (teamBad, _) = await HttpCallAsync("POST", $"{bridge}/api/team", token, "{\"teamId\":\"NOPE\"}");
        Check("bridge: unknown team rejected", teamBad == 400, teamBad.ToString());

        // ---------- 4. sources page (local test source) ----------
        using var mini = new MiniSourceServer();
        var sourceUrl = mini.BaseUrl + "/source.json";
        ShowPage("sources");
        await Task.Delay(150);
        Capture("21-sources-empty");
        var added = await AddSourceAsync(sourceUrl);
        Check("sources: add local source", added && Sources.Count == 1 && SourceRows.Count == 2, $"sources={Sources.Count} rows={SourceRows.Count}");
        var iconLoaded = await WaitUntilAsync(() => SourceRows.Count > 0 && SourceRows[0].IconImage != null, 5000);
        Check("sources: app icon downloaded", iconLoaded);
        await Task.Delay(150);
        Capture("22-sources-list");
        var libBefore = Library.Count;
        var srcOk = await InstallFromSourceAsync(SourceRows[0]);
        Check("sources: install app from source", srcOk && Library.Count == libBefore + 1 && Library.Any(a => a.IpaPath.Contains("Demo_Source_App")), $"library={Library.Count}");
        await Task.Delay(150);
        Capture("23-sources-installed");

        // ---------- 5. bridge: sources add + install second app ----------
        var (srcAddStatus, srcAddBody) = await HttpCallAsync("POST", $"{bridge}/api/sources", token, JsonSerializer.Serialize(new Dictionary<string, object?> { ["url"] = sourceUrl }));
        Check("bridge: duplicate source rejected", srcAddStatus == 400, srcAddBody);
        var libBefore2 = Library.Count;
        var (srcInstallStatus, _) = await HttpCallAsync("POST", $"{bridge}/api/sources/install", token, "{\"bundleId\":\"com.source.second\"}");
        var srcInstalled = await WaitUntilAsync(() => !_installing && Library.Count == libBefore2 + 1 && Library.Any(a => a.IpaPath.Contains("Second_App")), 15000);
        Check("bridge: /api/sources/install downloads + installs", srcInstallStatus == 200 && srcInstalled, $"status={srcInstallStatus} library={Library.Count}");
        var (srcRemoveStatus, _) = await HttpCallAsync("POST", $"{bridge}/api/sources/remove", token, JsonSerializer.Serialize(new Dictionary<string, object?> { ["url"] = sourceUrl }));
        Check("bridge: /api/sources/remove", srcRemoveStatus == 200 && Sources.Count == 0 && SourceRows.Count == 0, $"sources={Sources.Count}");
        _ = srcAddBody;

        // ---------- 6. pairing page ----------
        ShowPage("pairing");
        var pairingLoaded = await WaitUntilAsync(() => PairingApps.Count == 3, 8000);
        Check("pairing: status lists 3 apps", pairingLoaded, $"apps={PairingApps.Count}");
        Check("pairing: summary mentions RPPairing", PairingSummary.Text.Contains("RPPairing"), PairingSummary.Text);
        await Task.Delay(150);
        Capture("24-pairing");
        var placeOk = await PlacePairingAsync(null, false);
        Check("pairing: place for all apps", placeOk, "");
        var genOk = await GeneratePairingAsync(false);
        Check("pairing: generate", genOk);
        var provOk = await ProvisionMobileAsync(false);
        Check("pairing: provision Hoshino Mobile", provOk);
        var certLcOk = await SendCertToLiveContainerAsync(false);
        Check("pairing: send cert to LiveContainer", certLcOk);
        _suppressAutoPlaceEvent = true;
        AutoPlaceSwitch.IsChecked = false;
        _suppressAutoPlaceEvent = false;
        AutoPlace_Changed(AutoPlaceSwitch, new RoutedEventArgs());
        Check("pairing: auto-place toggle persists", _settings.AutoPlacePairing == false);
        _suppressAutoPlaceEvent = true;
        AutoPlaceSwitch.IsChecked = true;
        _suppressAutoPlaceEvent = false;
        _settings.AutoPlacePairing = true;
        Store.SaveSettings(_settings);

        // ---------- 7. Hoshino Mobile IPA install (via env override) ----------
        var tempDir = Path.Combine(Path.GetTempPath(), "hoshino-selftest-" + Environment.ProcessId);
        Directory.CreateDirectory(tempDir);
        var mobileIpa = Path.Combine(tempDir, "HoshinoMobile.ipa");
        await File.WriteAllBytesAsync(mobileIpa, new byte[2048]);
        Environment.SetEnvironmentVariable("HOSHINO_MOBILE_IPA", mobileIpa);
        var mobileOk = await InstallMobileAsync(false);
        Check("mobile: install HoshinoMobile.ipa", mobileOk && Library.Any(a => a.Name.Contains("HoshinoMobile")), $"library={Library.Count}");
        Environment.SetEnvironmentVariable("HOSHINO_MOBILE_IPA", null);

        // ---------- 8. bridge: refresh / settings / check anisette ----------
        var appToRefresh = Library.FirstOrDefault(a => a.Name == "Demo App");
        if (appToRefresh != null)
        {
            var before = appToRefresh.ExpiresAt;
            await Task.Delay(1100);
            var (refStatus, _) = await HttpCallAsync("POST", $"{bridge}/api/refresh", token, JsonSerializer.Serialize(new Dictionary<string, object?> { ["bundleId"] = appToRefresh.BundleId }));
            var refreshed = await WaitUntilAsync(() => !_installing && appToRefresh.ExpiresAt > before, 15000);
            Check("bridge: /api/refresh extends expiry", refStatus == 200 && refreshed, $"{before:HH:mm:ss} -> {appToRefresh.ExpiresAt:HH:mm:ss}");
        }
        else
        {
            Check("bridge: refresh target exists", false);
        }
        var (setStatus, _) = await HttpCallAsync("POST", $"{bridge}/api/settings", token, "{\"autoRefresh\":false,\"anisetteServer\":\"ani.iloader.app\"}");
        Check("bridge: /api/settings applies", setStatus == 200 && _settings.AutoRefresh == false && _settings.AnisetteServer == "ani.iloader.app", $"{_settings.AutoRefresh} {_settings.AnisetteServer}");
        await HttpCallAsync("POST", $"{bridge}/api/settings", token, "{\"autoRefresh\":true,\"anisetteServer\":\"ani3.stikstore.app\"}");
        var (chkStatus, chkBody) = await HttpCallAsync("POST", $"{bridge}/api/check_anisette", token, "{\"url\":\"ani3.stikstore.app\"}");
        Check("bridge: /api/check_anisette ok", chkStatus == 200 && chkBody.Contains("\"ok\":true"), chkBody);
        var (placeStatus, placeBody) = await HttpCallAsync("POST", $"{bridge}/api/pairing/place", token, "{}");
        Check("bridge: /api/pairing/place ok", placeStatus == 200 && placeBody.Contains("placed"), placeBody.Substring(0, Math.Min(120, placeBody.Length)));
        var (pairStatus, pairBody) = await HttpCallAsync("GET", $"{bridge}/api/pairing", token);
        Check("bridge: /api/pairing status ok", pairStatus == 200 && pairBody.Contains("supportsRppairing"), $"status={pairStatus}");
        var (lcCertStatus, lcCertBody) = await HttpCallAsync("POST", $"{bridge}/api/send_cert_livecontainer", token, "{}");
        Check("bridge: /api/send_cert_livecontainer ok", lcCertStatus == 200 && lcCertBody.Contains("hoshino-cert.p12") && lcCertBody.Contains("\"password\""), $"status={lcCertStatus} {lcCertBody.Substring(0, Math.Min(140, lcCertBody.Length))}");
        // ---------- 8b. deactivate / activate (SideStore-style: keep IPA backup, reinstall later) ----------
        var secondApp = Library.FirstOrDefault(a => a.Name.Contains("Second_App"));
        if (secondApp != null)
        {
            var deactUi = await DeactivateCoreAsync(secondApp);
            Check("deactivate: uninstalls + keeps IPA backup", deactUi.ok && secondApp.Deactivated && HasBackup(secondApp) && secondApp.PrimaryActionText == "Bật lại" && secondApp.DeviceStatusText.Contains("Đã tắt"),
                $"ok={deactUi.ok} err={deactUi.error} backup={HasBackup(secondApp)}");
            Check("deactivate: backup file stored in data dir/backups", File.Exists(BackupPathFor(secondApp)) && BackupPathFor(secondApp).StartsWith(Path.Combine(App.DataDir, "backups")), BackupPathFor(secondApp));
            var (_, stateDeact) = await HttpCallAsync("GET", $"{bridge}/api/state", token);
            Check("bridge: state reports deactivated + hasBackup", stateDeact.Contains("\"deactivated\":true") && stateDeact.Contains("\"hasBackup\":true"), "");
            var actStatus2 = 0;
            (actStatus2, _) = await HttpCallAsync("POST", $"{bridge}/api/activate", token, JsonSerializer.Serialize(new Dictionary<string, object?> { ["bundleId"] = secondApp.BundleId }));
            var activated = await WaitUntilAsync(() => !_installing && !secondApp.Deactivated && secondApp.IsInstalledOnDevice == true, 15000);
            Check("bridge: /api/activate reinstalls from backup", actStatus2 == 200 && activated && secondApp.PrimaryActionText == "Làm mới", $"status={actStatus2} deactivated={secondApp.Deactivated}");
            var (deactStatus2, _) = await HttpCallAsync("POST", $"{bridge}/api/deactivate", token, JsonSerializer.Serialize(new Dictionary<string, object?> { ["bundleId"] = secondApp.BundleId }));
            Check("bridge: /api/deactivate ok", deactStatus2 == 200 && secondApp.Deactivated, $"status={deactStatus2}");
            var expBefore = secondApp.ExpiresAt;
            await Task.Delay(1100);
            var (raStatus, _) = await HttpCallAsync("POST", $"{bridge}/api/refresh_all", token, "{}");
            await WaitUntilAsync(() => !_refreshingAll && !_installing, 25000);
            await Task.Delay(300);
            Check("refresh all skips deactivated apps", raStatus == 200 && secondApp.Deactivated && secondApp.ExpiresAt == expBefore, $"status={raStatus}");
        }
        else
        {
            Check("deactivate: second app exists", false);
        }
        var uninstTarget = secondApp?.BundleId ?? Library.First(a => a.Name.Contains("Second_App")).BundleId;
        var (uninstStatus, _) = await HttpCallAsync("POST", $"{bridge}/api/uninstall", token, JsonSerializer.Serialize(new Dictionary<string, object?> { ["bundleId"] = uninstTarget }));
        Check("bridge: /api/uninstall ok", uninstStatus == 200, uninstStatus.ToString());
        var (logoutStatus, _) = await HttpCallAsync("POST", $"{bridge}/api/logout", token, "{}");
        var loggedOut = await WaitUntilAsync(() => _account == null && LoginForm.Visibility == Visibility.Visible, 6000);
        Check("bridge: /api/logout logs out", logoutStatus == 200 && loggedOut, "");
        var (stateAfter, stateAfterBody) = await HttpCallAsync("GET", $"{bridge}/api/state", token);
        Check("bridge: state reflects logout", stateAfter == 200 && stateAfterBody.Contains("\"loggedIn\":false"), "");

        // ---------- 9. background settings toggles ----------
        _suppressBgEvent = true;
        RunInBackgroundSwitch.IsChecked = false;
        _suppressBgEvent = false;
        BgSetting_Changed(RunInBackgroundSwitch, new RoutedEventArgs());
        Check("settings: run-in-background toggle persists", _settings.RunInBackground == false);
        _settings.RunInBackground = true;
        Store.SaveSettings(_settings);
        Check("selftest: tray skipped in test mode", _selftestMode && _trayIcon == null);

        ShowPage("apps");
        await Task.Delay(200);
        Capture("25-apps-after-features");
        await Task.Delay(120);
        Capture("26-apps-deactivated");
    }
}
