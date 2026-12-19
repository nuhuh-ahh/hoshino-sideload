using System.Collections.ObjectModel;
using System.Diagnostics;
using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Microsoft.Win32;
using Drawing = System.Drawing;
using WinForms = System.Windows.Forms;

namespace HoshinoSideload;

public partial class MainWindow
{
    public ObservableCollection<SourceInfo> Sources { get; } = new();
    public ObservableCollection<SourceAppRow> SourceRows { get; } = new();
    private readonly List<SourceApp> _allSourceApps = new();
    public ObservableCollection<PairingAppInfo> PairingApps { get; } = new();

    private bool _sourcesBusy;
    private SourceAppRow? _sourceInstallRow;
    private bool _suppressTeamEvent, _suppressBgEvent, _suppressAutoPlaceEvent;
    private WinForms.NotifyIcon? _trayIcon;
    private bool _reallyExit;
    private bool _pairingAutoRunning;
    private bool _trayHintShown;
    private string _autoPlaceForUdid = "";
    private bool _selftestMode;

    // ============================================================ init

    private void InitFeatures()
    {
        _selftestMode = App.Selftest || !string.IsNullOrEmpty(App.RenderDir);
        SourcesList.ItemsSource = Sources;
        SourceAppsList.ItemsSource = SourceRows;
        PairingAppsList.ItemsSource = PairingApps;
        if (_selftestMode) _settings.SourceUrls.Clear(); // hermetic tests: no internet sources

        _suppressBgEvent = true;
        RunInBackgroundSwitch.IsChecked = _settings.RunInBackground;
        AutoStartSwitch.IsChecked = _settings.AutoStart;
        _suppressBgEvent = false;
        _suppressAutoPlaceEvent = true;
        AutoPlaceSwitch.IsChecked = _settings.AutoPlacePairing;
        _suppressAutoPlaceEvent = false;

        if (string.IsNullOrEmpty(_settings.BridgeToken))
        {
            _settings.BridgeToken = GenerateBridgeToken();
            Store.SaveSettings(_settings);
        }
        _bridgePort = _settings.BridgePort > 0 ? _settings.BridgePort : 8765;
        _bridgeToken = _settings.BridgeToken;

        InitTray();
        StartBridge();
        UpdateBridgeInfo();
        if (!_selftestMode) _ = LoadSourcesAsync(false);
    }

    // ============================================================ tray / background / autostart

    private void InitTray()
    {
        if (_selftestMode) return; // keep tests clean: no tray icon
        try
        {
            var menu = new WinForms.ContextMenuStrip();
            menu.Items.Add("Mở Hoshino Sideload", null, (_, _) => Dispatcher.BeginInvoke(ShowFromTray));
            menu.Items.Add("Làm mới tất cả", null, (_, _) => Dispatcher.BeginInvoke(async () => await RefreshAllAsync()));
            menu.Items.Add(new WinForms.ToolStripSeparator());
            menu.Items.Add("Thoát", null, (_, _) => Dispatcher.BeginInvoke(ExitApplication));

            _trayIcon = new WinForms.NotifyIcon
            {
                Icon = CreateTrayIcon(),
                Text = "Hoshino Sideload",
                Visible = true,
                ContextMenuStrip = menu,
            };
            _trayIcon.DoubleClick += (_, _) => Dispatcher.BeginInvoke(ShowFromTray);
        }
        catch (Exception ex)
        {
            AddLog("warn", "ui", "Không tạo được biểu tượng khay: " + ex.Message);
        }
    }

    private static Drawing.Icon CreateTrayIcon()
    {
        using var bmp = new Drawing.Bitmap(32, 32);
        using (var g = Drawing.Graphics.FromImage(bmp))
        {
            g.SmoothingMode = Drawing.Drawing2D.SmoothingMode.AntiAlias;
            g.Clear(Drawing.Color.Transparent);
            using var brush = new Drawing.Drawing2D.LinearGradientBrush(new Drawing.Rectangle(0, 0, 32, 32), Drawing.Color.FromArgb(0x6C, 0x8C, 0xFF), Drawing.Color.FromArgb(0xA7, 0x8B, 0xFA), 45f);
            using var path = RoundedRect(new Drawing.Rectangle(1, 1, 30, 30), 8);
            g.FillPath(brush, path);
            using var font = new Drawing.Font("Segoe UI", 16f, Drawing.FontStyle.Bold, Drawing.GraphicsUnit.Pixel);
            using var sf = new Drawing.StringFormat { Alignment = Drawing.StringAlignment.Center, LineAlignment = Drawing.StringAlignment.Center };
            g.DrawString("H", font, Drawing.Brushes.White, new Drawing.RectangleF(0, 1, 32, 32), sf);
        }
        var hIcon = bmp.GetHicon();
        return (Drawing.Icon)Drawing.Icon.FromHandle(hIcon).Clone();
    }

    private static Drawing.Drawing2D.GraphicsPath RoundedRect(Drawing.Rectangle r, int radius)
    {
        var p = new Drawing.Drawing2D.GraphicsPath();
        int d = radius * 2;
        p.AddArc(r.X, r.Y, d, d, 180, 90);
        p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        p.CloseFigure();
        return p;
    }

    private void ShowFromTray()
    {
        Show();
        if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
        Activate();
        Topmost = true;
        Topmost = false;
    }

    private void HideToTray()
    {
        Hide();
        if (_trayIcon != null && !_trayHintShown)
        {
            _trayHintShown = true;
            try
            {
                _trayIcon.ShowBalloonTip(2500, "Hoshino Sideload", "Ứng dụng vẫn chạy nền để tự động làm mới. Nhấp đúp biểu tượng khay để mở lại.", WinForms.ToolTipIcon.Info);
            }
            catch { }
        }
    }

    private void ExitApplication()
    {
        _reallyExit = true;
        Close();
    }

    private void DisposeTray()
    {
        try
        {
            if (_trayIcon != null)
            {
                _trayIcon.Visible = false;
                _trayIcon.Dispose();
                _trayIcon = null;
            }
        }
        catch { }
    }

    private void BgSetting_Changed(object sender, RoutedEventArgs e)
    {
        if (_suppressBgEvent) return;
        _settings.RunInBackground = RunInBackgroundSwitch.IsChecked == true;
        _settings.AutoStart = AutoStartSwitch.IsChecked == true;
        Store.SaveSettings(_settings);
        if (!_selftestMode) ApplyAutoStart();
    }

    private static string AutoStartCommand()
    {
        var exe = Environment.ProcessPath ?? Process.GetCurrentProcess().MainModule?.FileName ?? "";
        return $"\"{exe}\" --minimized";
    }

    private void ApplyAutoStart()
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run", writable: true)
                            ?? Registry.CurrentUser.CreateSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run");
            if (key == null) return;
            if (_settings.AutoStart) key.SetValue("HoshinoSideload", AutoStartCommand());
            else if (key.GetValue("HoshinoSideload") != null) key.DeleteValue("HoshinoSideload", false);
        }
        catch (Exception ex)
        {
            AddLog("warn", "ui", "Không cập nhật được khởi động cùng Windows: " + ex.Message);
        }
    }

    // ============================================================ teams

    private static List<TeamInfo> ParseTeams(JsonElement res)
    {
        var list = new List<TeamInfo>();
        if (res.ValueKind == JsonValueKind.Object && res.TryGetProperty("teams", out var arr) && arr.ValueKind == JsonValueKind.Array)
        {
            foreach (var t in arr.EnumerateArray())
                list.Add(new TeamInfo { TeamId = Str(t, "teamId"), Name = Str(t, "name"), Type = Str(t, "type"), Status = Str(t, "status") });
        }
        return list;
    }

    private void UpdateTeamUi()
    {
        if (TeamCombo == null) return;
        _suppressTeamEvent = true;
        try
        {
            var teams = _account?.Teams ?? new List<TeamInfo>();
            TeamCombo.ItemsSource = null;
            TeamCombo.ItemsSource = teams;
            var current = teams.FirstOrDefault(t => t.TeamId == _account?.TeamId) ?? teams.FirstOrDefault();
            TeamCombo.SelectedItem = current;
        }
        finally
        {
            _suppressTeamEvent = false;
        }
    }

    private async void TeamCombo_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_suppressTeamEvent) return;
        if (TeamCombo.SelectedItem is not TeamInfo team) return;
        if (_account == null || team.TeamId == _account.TeamId) return;
        var (ok, error) = await SelectTeamCoreAsync(team.TeamId);
        if (!ok) Toast("Không đổi được team: " + error, "error");
        else Toast($"Đã chuyển sang team {team.Name}.", "success");
    }

    private async Task<(bool ok, string error)> SelectTeamCoreAsync(string teamId)
    {
        if (_account == null) return (false, "Chưa đăng nhập.");
        if (_engine == null || !_engine.IsRunning) return (false, "Engine chưa chạy.");
        try
        {
            var res = await _engine.CallAsync("select_team", new { teamId }, 20000);
            _account.TeamId = Str(res, "teamId");
            _account.TeamName = Str(res, "teamName");
            _settings.SelectedTeamId = teamId;
            Store.SaveSettings(_settings);
            UpdateAccountUi();
            AddLog("info", "ui", $"Đã chọn team {_account.TeamName} ({_account.TeamId})");
            _ = LoadCertsAsync();
            _ = LoadAppIdsAsync();
            PushBridgeEvent("state_changed", new() { ["reason"] = "team" });
            return (true, "");
        }
        catch (EngineException ex)
        {
            UpdateTeamUi();
            return (false, FirstLine(ex.Message));
        }
    }

    // ============================================================ sources

    private async Task LoadSourcesAsync(bool showToast)
    {
        if (_sourcesBusy) return;
        _sourcesBusy = true;
        try
        {
            var urls = _settings.SourceUrls.Distinct(StringComparer.OrdinalIgnoreCase).ToList();
            var results = await Task.WhenAll(urls.Select(u => SourceManager.FetchAsync(u)));
            Sources.Clear();
            _allSourceApps.Clear();
            foreach (var s in results)
            {
                Sources.Add(s);
                if (s.Error == null) _allSourceApps.AddRange(s.Apps);
            }
            SourcesEmptyText.Visibility = Sources.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
            RebuildSourceRows();
            if (showToast)
            {
                var anyError = results.Any(r => r.Error != null);
                Toast(anyError ? "Đã tải nguồn (một số nguồn bị lỗi)." : $"Đã tải {Sources.Count} nguồn, {_allSourceApps.Count} ứng dụng.", anyError ? "warn" : "success");
            }
            AddLog("info", "ui", $"Nguồn ứng dụng: {Sources.Count} nguồn, {_allSourceApps.Count} ứng dụng");
            PushBridgeEvent("state_changed", new() { ["reason"] = "sources" });
        }
        finally
        {
            _sourcesBusy = false;
        }
    }

    private void RebuildSourceRows()
    {
        var existing = SourceRows.ToDictionary(r => r.App.DownloadUrl + "|" + r.App.BundleId, StringComparer.OrdinalIgnoreCase);
        SourceRows.Clear();
        foreach (var app in _allSourceApps)
        {
            var key = app.DownloadUrl + "|" + app.BundleId;
            if (existing.TryGetValue(key, out var row))
            {
                SourceRows.Add(row);
                continue;
            }
            row = new SourceAppRow(app);
            SourceRows.Add(row);
            _ = LoadSourceIconAsync(row);
        }
        UpdateSourceAppsEmptyState();
    }

    private static async Task LoadSourceIconAsync(SourceAppRow row)
    {
        if (string.IsNullOrWhiteSpace(row.App.IconUrl)) return;
        try
        {
            using var http = new System.Net.Http.HttpClient { Timeout = TimeSpan.FromSeconds(15) };
            var bytes = await http.GetByteArrayAsync(row.App.IconUrl);
            if (bytes.Length == 0 || bytes.Length > 1_500_000) return;
            await Application.Current.Dispatcher.InvokeAsync(() =>
            {
                try
                {
                    var bmp = new BitmapImage();
                    bmp.BeginInit();
                    bmp.CacheOption = BitmapCacheOption.OnLoad;
                    bmp.StreamSource = new MemoryStream(bytes);
                    bmp.EndInit();
                    bmp.Freeze();
                    row.SetIcon(bmp);
                }
                catch { }
            });
        }
        catch { }
    }

    private void UpdateSourceAppsEmptyState()
    {
        var empty = SourceRows.Count == 0;
        SourceAppsEmpty.Visibility = empty ? Visibility.Visible : Visibility.Collapsed;
        SourceAppsScroll.Visibility = empty ? Visibility.Collapsed : Visibility.Visible;
        if (!empty) return;
        SourceAppsEmptyHint.Text = Sources.Count == 0
            ? "Thêm URL nguồn AltStore/SideStore ở trên để duyệt và cài ứng dụng trực tiếp."
            : Sources.All(s => s.Error != null)
                ? "Không tải được nguồn nào. Kiểm tra URL hoặc kết nối mạng."
                : "Các nguồn đã thêm chưa có ứng dụng nào.";
    }

    private async void AddSource_Click(object sender, RoutedEventArgs e) => await AddSourceAsync(SourceUrlBox.Text);

    private async void SourceUrlBox_KeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Enter) await AddSourceAsync(SourceUrlBox.Text);
    }

    private async Task<(bool ok, string error, string name, int count)> AddSourceCoreAsync(string raw)
    {
        var url = SourceManager.NormalizeUrl(raw ?? "");
        if (string.IsNullOrEmpty(url)) return (false, "Nhập URL nguồn trước.", "", 0);
        if (!url.StartsWith("http://", StringComparison.OrdinalIgnoreCase) && !url.StartsWith("https://", StringComparison.OrdinalIgnoreCase))
            return (false, "URL không hợp lệ.", "", 0);
        if (_settings.SourceUrls.Any(u => string.Equals(SourceManager.NormalizeUrl(u), url, StringComparison.OrdinalIgnoreCase)))
            return (false, "Nguồn này đã có trong danh sách.", "", 0);
        var info = await SourceManager.FetchAsync(url);
        if (info.Error != null)
        {
            AddLog("warn", "ui", $"Không tải được nguồn {url}: {info.Error}");
            return (false, "Không tải được nguồn: " + FirstLine(info.Error), "", 0);
        }
        _settings.SourceUrls.Add(url);
        Store.SaveSettings(_settings);
        await LoadSourcesAsync(false);
        return (true, "", info.Name, info.Apps.Count);
    }

    private async Task<bool> AddSourceAsync(string raw)
    {
        var (ok, error, name, count) = await AddSourceCoreAsync(raw);
        if (!ok)
        {
            Toast(error, error.Contains("đã có") ? "info" : "warn");
            return false;
        }
        SourceUrlBox.Text = "";
        Toast($"Đã thêm nguồn {name} ({count} ứng dụng).", "success");
        return true;
    }

    private async void RemoveSource_Click(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is not SourceInfo info) return;
        _settings.SourceUrls.RemoveAll(u => string.Equals(SourceManager.NormalizeUrl(u), info.Url, StringComparison.OrdinalIgnoreCase));
        Store.SaveSettings(_settings);
        await LoadSourcesAsync(false);
        Toast($"Đã xoá nguồn {info.Name}.", "info");
    }

    private async void RefreshSources_Click(object sender, RoutedEventArgs e) => await LoadSourcesAsync(true);

    private async Task RemoveSourceCoreAsync(string url)
    {
        _settings.SourceUrls.RemoveAll(u => string.Equals(SourceManager.NormalizeUrl(u), SourceManager.NormalizeUrl(url), StringComparison.OrdinalIgnoreCase));
        Store.SaveSettings(_settings);
        await LoadSourcesAsync(false);
    }

    private async void InstallSourceApp_Click(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is SourceAppRow row) await InstallFromSourceAsync(row);
    }

    private async Task<bool> InstallFromSourceAsync(SourceAppRow row)
    {
        if (_installing)
        {
            Toast("Đang có tác vụ cài đặt khác chạy, vui lòng đợi.", "warn");
            return false;
        }
        if (_account?.LoggedIn != true)
        {
            Toast("Bạn cần đăng nhập Apple ID trước.", "warn");
            ShowPage("settings");
            return false;
        }
        if (_selectedDevice?.Trusted != true)
        {
            Toast("Chưa có iPhone nào được kết nối và tin cậy.", "warn");
            ShowPage("device");
            return false;
        }
        if (_engine == null || !_engine.IsRunning)
        {
            Toast("Engine chưa chạy.", "error");
            return false;
        }
        var app = row.App;
        var cacheDir = Path.Combine(App.DataDir, "cache", "sources");
        Directory.CreateDirectory(cacheDir);
        var safeName = string.Concat(app.Name.Select(c => char.IsLetterOrDigit(c) ? c : '_'));
        var dest = Path.Combine(cacheDir, $"{safeName}-{app.Version}.ipa");
        row.IsBusy = true;
        row.Progress = 0;
        row.BusyText = $"Đang tải {app.Name}…";
        AddLog("info", "ui", $"Tải {app.Name} v{app.Version} từ {app.SourceUrl}");
        try
        {
            await SourceManager.DownloadAsync(app.DownloadUrl, dest, p =>
            {
                Dispatcher.BeginInvoke(() =>
                {
                    row.Progress = p * 0.4;
                    row.BusyText = $"Đang tải {app.Name}… {(int)(p * 100)}%";
                });
            });
            row.BusyText = "Đang kiểm tra file IPA…";
            row.Progress = 0.42;
            _sourceInstallRow = row;
            return await RunInstallAsync(dest, null);
        }
        catch (Exception ex)
        {
            AddLog("error", "ui", $"Tải {app.Name} thất bại: {ex.Message}");
            Toast($"Tải {app.Name} thất bại: {FirstLine(ex.Message)}", "error");
            return false;
        }
        finally
        {
            row.IsBusy = false;
            row.BusyText = "";
            row.Progress = 0;
            if (_sourceInstallRow == row) _sourceInstallRow = null;
        }
    }

    private void OnSourceRowProgress(string phase, double value)
    {
        if (_sourceInstallRow == null) return;
        _sourceInstallRow.Progress = 0.42 + value * 0.58;
        _sourceInstallRow.BusyText = "Đang ký & cài đặt… " + StageLabel(phase, value);
    }

    // ============================================================ pairing

    private async Task LoadPairingAsync()
    {
        var dev = _selectedDevice;
        if (dev == null || !dev.Trusted || _engine == null || !_engine.IsRunning)
        {
            PairingApps.Clear();
            PairingSummary.Text = dev == null ? "Chưa có iPhone nào được kết nối. Cắm cáp USB và bấm Tin cậy." : "Thiết bị chưa được tin cậy.";
            PairingEmpty.Visibility = Visibility.Visible;
            return;
        }
        try
        {
            var res = await _engine.CallAsync("pairing_status", new { udid = dev.Udid }, 45000);
            var ios = Str(res, "iosVersion");
            var supportsRp = Bool(res, "supportsRppairing");
            var cached = Bool(res, "cachedRppairing");
            var apps = new List<PairingAppInfo>();
            if (res.TryGetProperty("apps", out var arr) && arr.ValueKind == JsonValueKind.Array)
            {
                foreach (var a in arr.EnumerateArray())
                {
                    bool? placed = null;
                    if (a.TryGetProperty("placed", out var pv))
                    {
                        if (pv.ValueKind == JsonValueKind.True) placed = true;
                        else if (pv.ValueKind == JsonValueKind.False) placed = false;
                    }
                    apps.Add(new PairingAppInfo
                    {
                        Name = Str(a, "name"),
                        BundleId = Str(a, "bundleId"),
                        Paths = Str(a, "paths"),
                        Placed = placed,
                        IsMobile = Bool(a, "isMobile"),
                    });
                }
            }
            PairingApps.Clear();
            foreach (var a in apps) PairingApps.Add(a);
            var summary = $"Thiết bị: {dev.Name} · iOS {ios} · {(supportsRp ? "RPPairing (iOS 17.4+)" : "lockdown pairing")} · RPPairing {(cached ? "đã tạo và lưu" : "chưa tạo")}.";
            summary += apps.Count == 0 ? " Chưa phát hiện ứng dụng nào cần pairing file trên máy." : $" Tìm thấy {apps.Count} ứng dụng nhận pairing file.";
            PairingSummary.Text = summary;
            PairingEmpty.Visibility = apps.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
            MobileStatusText.Text = apps.Any(a => a.IsMobile)
                ? "Hoshino Mobile đã được cài trên iPhone. Bấm \"Gửi pairing + cấu hình cho Hoshino Mobile\" để app tự kết nối máy chủ này qua Wi-Fi."
                : "Chưa cài Hoshino Mobile trên iPhone. IPA nằm ở mobile/HoshinoMobile.ipa (build bằng GitHub Actions — xem README).";
        }
        catch (EngineException ex)
        {
            AddLog("warn", "ui", "Không đọc được trạng thái pairing: " + FirstLine(ex.Message));
            PairingSummary.Text = "Không đọc được trạng thái pairing: " + FirstLine(ex.Message);
        }
    }

    private async void PairingPlaceAll_Click(object sender, RoutedEventArgs e) => await PlacePairingAsync(null, true);

    private async void PlacePairingApp_Click(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is not PairingAppInfo info) return;
        info.IsBusy = true;
        try
        {
            await PlacePairingAsync(new List<string> { info.BundleId }, true);
        }
        finally
        {
            info.IsBusy = false;
        }
    }

    private async Task<bool> PlacePairingAsync(List<string>? bundleIds, bool notify)
    {
        var dev = _selectedDevice;
        if (dev == null || !dev.Trusted)
        {
            if (notify) Toast("Chưa có iPhone nào được kết nối.", "warn");
            return false;
        }
        if (_engine == null || !_engine.IsRunning) return false;
        try
        {
            object p = bundleIds == null ? new { udid = dev.Udid } : new { udid = dev.Udid, bundleIds };
            var res = await _engine.CallAsync("pairing_place", p, 150000);
            int ok = 0, fail = 0;
            var fails = new List<string>();
            if (res.TryGetProperty("placed", out var arr) && arr.ValueKind == JsonValueKind.Array)
            {
                foreach (var r in arr.EnumerateArray())
                {
                    if (Bool(r, "ok")) ok++;
                    else
                    {
                        fail++;
                        fails.Add(Str(r, "name") + ": " + FirstLine(Str(r, "error")));
                    }
                }
            }
            var size = Str(res, "size");
            var hasRp = Bool(res, "hasRppairing");
            if (notify)
            {
                if (ok > 0 && fail == 0) Toast($"Đã đặt pairing file cho {ok} ứng dụng ({size} bytes{(hasRp ? ", RPPairing" : "")}).", "success");
                else if (ok > 0) Toast($"Đặt pairing thành công {ok}, lỗi {fail}. {fails.FirstOrDefault()}", "warn");
                else if (fail > 0) Toast("Không đặt được pairing file: " + (fails.FirstOrDefault() ?? "lỗi không rõ"), "error");
                else Toast("Không tìm thấy ứng dụng nào cần pairing file trên máy.", "info");
            }
            if (_page == "pairing") await LoadPairingAsync();
            return ok > 0;
        }
        catch (EngineException ex)
        {
            AddLog("error", "ui", "Đặt pairing file thất bại: " + FirstLine(ex.Message));
            if (notify) Toast("Đặt pairing file thất bại: " + FirstLine(ex.Message), "error");
            return false;
        }
    }

    private async void PairingGenerate_Click(object sender, RoutedEventArgs e) => await GeneratePairingAsync(true);

    private async Task<bool> GeneratePairingAsync(bool notify)
    {
        var dev = _selectedDevice;
        if (dev == null || !dev.Trusted)
        {
            if (notify) Toast("Chưa có iPhone nào được kết nối.", "warn");
            return false;
        }
        if (_engine == null || !_engine.IsRunning) return false;
        try
        {
            var res = await _engine.CallAsync("pairing_generate", new { udid = dev.Udid }, 90000);
            if (notify) Toast($"Đã tạo pairing file ({Str(res, "size")} bytes{(Bool(res, "hasRppairing") ? ", có RPPairing" : "")}).", "success");
            if (_page == "pairing") await LoadPairingAsync();
            return true;
        }
        catch (EngineException ex)
        {
            AddLog("error", "ui", "Tạo pairing file thất bại: " + FirstLine(ex.Message));
            if (notify) Toast("Tạo pairing file thất bại: " + FirstLine(ex.Message), "error");
            return false;
        }
    }

    private async void PairingExport_Click(object sender, RoutedEventArgs e)
    {
        var dev = _selectedDevice;
        if (dev == null || !dev.Trusted)
        {
            Toast("Chưa có iPhone nào được kết nối.", "warn");
            return;
        }
        if (_engine == null || !_engine.IsRunning) return;
        var dlg = new SaveFileDialog
        {
            Title = "Xuất pairing file",
            FileName = "pairingFile.plist",
            Filter = "Pairing file (*.plist)|*.plist|Tất cả file (*.*)|*.*",
        };
        if (dlg.ShowDialog(this) != true) return;
        try
        {
            var res = await _engine.CallAsync("pairing_export", new { udid = dev.Udid, dest = dlg.FileName }, 90000);
            Toast($"Đã xuất pairing file ({Str(res, "size")} bytes).", "success");
        }
        catch (EngineException ex)
        {
            Toast("Xuất pairing file thất bại: " + FirstLine(ex.Message), "error");
        }
    }

    private async void ProvisionMobile_Click(object sender, RoutedEventArgs e) => await ProvisionMobileAsync(true);

    private async Task<bool> ProvisionMobileAsync(bool notify)
    {
        var dev = _selectedDevice;
        if (dev == null || !dev.Trusted)
        {
            if (notify) Toast("Chưa có iPhone nào được kết nối.", "warn");
            return false;
        }
        if (_engine == null || !_engine.IsRunning) return false;
        var url = _bridgeUrl;
        if (string.IsNullOrEmpty(url))
        {
            if (notify) Toast("Máy chủ bridge chưa chạy.", "warn");
            return false;
        }
        try
        {
            var res = await _engine.CallAsync("mobile_provision", new { udid = dev.Udid, url, token = _bridgeToken }, 120000);
            if (notify) Toast($"Đã gửi pairing + cấu hình vào Hoshino Mobile ({Str(res, "bundleId")}).", "success");
            return true;
        }
        catch (EngineException ex)
        {
            if (notify) Toast("Gửi cấu hình thất bại: " + FirstLine(ex.Message), "error");
            AddLog("warn", "ui", "mobile_provision: " + FirstLine(ex.Message));
            return false;
        }
    }

    private async void SendCertLiveContainer_Click(object sender, RoutedEventArgs e) => await SendCertToLiveContainerAsync(true);

    /// <summary>
    /// Export the account's signing certificate as .p12 + password file and place
    /// both into LiveContainer's Documents (JIT-less LiveContainer signs installed
    /// apps with the same certificate that signed the host app).
    /// </summary>
    private async Task<bool> SendCertToLiveContainerAsync(bool notify)
    {
        var dev = _selectedDevice;
        if (dev == null || !dev.Trusted)
        {
            if (notify) Toast("Chưa có iPhone nào được kết nối.", "warn");
            return false;
        }
        if (_engine == null || !_engine.IsRunning) return false;
        try
        {
            var res = await _engine.CallAsync("livecontainer_cert", new { udid = dev.Udid, url = _bridgeUrl ?? "", token = _bridgeToken ?? "" }, 120000);
            var pw = Str(res, "password");
            var team = Str(res, "teamId");
            var size = Str(res, "size");
            AddLog("info", "ui", $"Đã gửi chứng chỉ ký cho LiveContainer: team {team}, mật khẩu {pw}, {size} bytes (hoshino-cert.p12 + hoshino-cert-pass.txt).");
            if (notify)
            {
                try { Clipboard.SetText(pw); } catch { }
                Toast($"Đã gửi chứng chỉ (team {team}) vào LiveContainer. Mở LiveContainer → Cài đặt → Import Certificate → chọn hoshino-cert.p12, mật khẩu (đã copy): {pw}", "success");
            }
            return true;
        }
        catch (EngineException ex)
        {
            if (notify) Toast("Gửi chứng chỉ cho LiveContainer thất bại: " + FirstLine(ex.Message), "error");
            AddLog("warn", "ui", "livecontainer_cert: " + FirstLine(ex.Message));
            return false;
        }
    }

    private void AutoPlace_Changed(object sender, RoutedEventArgs e)
    {
        if (_suppressAutoPlaceEvent) return;
        _settings.AutoPlacePairing = AutoPlaceSwitch.IsChecked == true;
        Store.SaveSettings(_settings);
    }

    private void OnDevicesApplied()
    {
        var dev = _selectedDevice;
        if (dev == null || !dev.Trusted)
        {
            _autoPlaceForUdid = "";
            return;
        }
        if (!_settings.AutoPlacePairing || _installing) return;
        if (_autoPlaceForUdid == dev.Udid) return;
        _autoPlaceForUdid = dev.Udid;
        _ = AutoPlacePairingAsync();
    }

    private async Task AutoPlacePairingAsync()
    {
        if (_pairingAutoRunning) return;
        _pairingAutoRunning = true;
        try
        {
            await Task.Delay(600);
            if (_selectedDevice?.Trusted != true || _installing) return;
            var placed = await PlacePairingAsync(null, false);
            if (placed) AddLog("info", "ui", "Tự động đặt pairing file khi kết nối thiết bị.");
            await ProvisionMobileAsync(false);
            if (_page == "pairing") await LoadPairingAsync();
        }
        finally
        {
            _pairingAutoRunning = false;
        }
    }

    private void OnInstallCompletedHook()
    {
        _autoPlaceForUdid = "";
        if (_settings.AutoPlacePairing && _selectedDevice?.Trusted == true) _ = AutoPlacePairingAsync();
    }

    // ============================================================ Hoshino Mobile install

    private static string? FindMobileIpa()
    {
        var env = Environment.GetEnvironmentVariable("HOSHINO_MOBILE_IPA");
        if (!string.IsNullOrWhiteSpace(env) && File.Exists(env)) return env;
        var baseDir = AppContext.BaseDirectory;
        var candidates = new[]
        {
            Path.Combine(baseDir, "mobile", "HoshinoMobile.ipa"),
            Path.Combine(baseDir, "HoshinoMobile.ipa"),
            Path.GetFullPath(Path.Combine(baseDir, "..", "..", "..", "..", "mobile", "HoshinoMobile.ipa")),
            Path.GetFullPath(Path.Combine(baseDir, "..", "mobile", "HoshinoMobile.ipa")),
        };
        foreach (var c in candidates)
            if (File.Exists(c)) return c;
        return null;
    }

    private async void InstallMobile_Click(object sender, RoutedEventArgs e) => await InstallMobileAsync(true);

    private async Task<bool> InstallMobileAsync(bool notify)
    {
        var ipa = FindMobileIpa();
        if (ipa == null)
        {
            if (notify) Toast("Chưa có mobile/HoshinoMobile.ipa. Hãy build bằng GitHub Actions (workflow build-ios) rồi đặt file IPA vào thư mục mobile cạnh ứng dụng.", "warn");
            AddLog("warn", "ui", "Không tìm thấy mobile/HoshinoMobile.ipa");
            return false;
        }
        ShowPage("install");
        await SelectIpaAsync(ipa);
        if (_ipaPath == null) return false;
        return await RunInstallAsync(_ipaPath, null);
    }

    // ============================================================ deactivate / activate (SideStore-style)

    private static string BackupDir => Path.Combine(App.DataDir, "backups");

    private static string BackupPathFor(LibraryApp app)
    {
        var id = string.IsNullOrEmpty(app.BundleId) ? app.OriginalBundleId : app.BundleId;
        var safe = string.Concat((id ?? "app").Select(c => char.IsLetterOrDigit(c) || c == '.' || c == '-' || c == '_' ? c : '_'));
        if (safe.Length > 80) safe = safe[..80];
        return Path.Combine(BackupDir, safe + ".ipa");
    }

    private static bool HasBackup(LibraryApp app)
    {
        try
        {
            var b = BackupPathFor(app);
            return File.Exists(b) && new FileInfo(b).Length > 0;
        }
        catch { return false; }
    }

    /// <summary>Copies the original IPA into the backup folder so the app can be activated again later.</summary>
    private bool EnsureBackup(LibraryApp app)
    {
        var backup = BackupPathFor(app);
        try
        {
            Directory.CreateDirectory(BackupDir);
            var hasBackup = File.Exists(backup) && new FileInfo(backup).Length > 0;
            var hasSource = !string.IsNullOrEmpty(app.IpaPath) && File.Exists(app.IpaPath);
            if (hasSource && string.Equals(Path.GetFullPath(app.IpaPath), Path.GetFullPath(backup), StringComparison.OrdinalIgnoreCase))
                return hasBackup;
            if (hasBackup)
            {
                if (hasSource && File.GetLastWriteTimeUtc(app.IpaPath) > File.GetLastWriteTimeUtc(backup))
                    File.Copy(app.IpaPath, backup, true);
                return true;
            }
            if (hasSource)
            {
                File.Copy(app.IpaPath, backup, true);
                AddLog("info", "ui", $"Đã lưu bản sao lưu IPA cho {app.Name} ({FormatSize(new FileInfo(backup).Length)}).");
                return true;
            }
            return false;
        }
        catch (Exception ex)
        {
            AddLog("warn", "ui", "Không tạo được bản sao lưu IPA: " + ex.Message);
            return false;
        }
    }

    private static void DeleteBackup(LibraryApp app)
    {
        try
        {
            var b = BackupPathFor(app);
            if (File.Exists(b)) File.Delete(b);
        }
        catch { }
    }

    /// <summary>Best IPA source for reinstalling: backup first, then the original path.</summary>
    private static string? InstallSourceFor(LibraryApp app)
    {
        try
        {
            var backup = BackupPathFor(app);
            if (File.Exists(backup) && new FileInfo(backup).Length > 0) return backup;
        }
        catch { }
        if (!string.IsNullOrEmpty(app.IpaPath) && File.Exists(app.IpaPath)) return app.IpaPath;
        return null;
    }

    private async Task<(bool ok, string error)> DeactivateCoreAsync(LibraryApp app)
    {
        if (app.IsBusy) return (false, "Ứng dụng đang được xử lý.");
        if (_installing) return (false, "Đang có tác vụ cài đặt khác chạy, vui lòng đợi.");
        if (_account?.LoggedIn != true) return (false, "Bạn cần đăng nhập Apple ID trước.");
        if (!EnsureBackup(app))
            return (false, "Không tìm thấy file IPA gốc để sao lưu. Hãy cài lại từ file IPA rồi thử lại.");
        var dev = _selectedDevice;
        var installedKnown = app.IsInstalledOnDevice;
        if (installedKnown == null && dev != null && dev.Trusted && _engine != null && _engine.IsRunning)
        {
            try
            {
                var res = await _engine.CallAsync("list_installed_apps", new { udid = dev.Udid }, 30000);
                installedKnown = res.TryGetProperty("apps", out var arr) && arr.ValueKind == JsonValueKind.Array &&
                                 arr.EnumerateArray().Any(x => x.TryGetProperty("bundleId", out var b) && b.ValueKind == JsonValueKind.String && b.GetString() == app.BundleId);
            }
            catch { }
        }
        if (installedKnown != false)
        {
            if (dev == null || !dev.Trusted) return (false, "Chưa có iPhone nào được kết nối và tin cậy.");
            if (_engine == null || !_engine.IsRunning) return (false, "Engine chưa chạy.");
            try
            {
                await _engine.CallAsync("uninstall_app", new { udid = dev.Udid, bundleId = app.BundleId }, 60000);
            }
            catch (EngineException ex)
            {
                // The app may already be gone from the device: verify before failing.
                var stillThere = true;
                try
                {
                    var check = await _engine.CallAsync("list_installed_apps", new { udid = dev.Udid }, 30000);
                    stillThere = check.TryGetProperty("apps", out var arr2) && arr2.ValueKind == JsonValueKind.Array &&
                                 arr2.EnumerateArray().Any(x => x.TryGetProperty("bundleId", out var b2) && b2.ValueKind == JsonValueKind.String && b2.GetString() == app.BundleId);
                }
                catch { }
                if (stillThere) return (false, FirstLine(ex.Message));
                AddLog("warn", "ui", $"Lệnh gỡ {app.Name} báo lỗi ({FirstLine(ex.Message)}) nhưng ứng dụng không còn trên máy — vẫn tắt và giữ bản sao lưu.");
            }
        }
        app.Deactivated = true;
        app.IsInstalledOnDevice = false;
        _installedOnDevice?.Remove(app.BundleId);
        Store.SaveLibrary(Library);
        UpdateLibraryDerived();
        AddLog("info", "ui", $"Đã tắt {app.Name} — đã gỡ khỏi iPhone, giữ bản sao lưu IPA.");
        PushBridgeEvent("state_changed", new() { ["reason"] = "deactivate" });
        return (true, "");
    }

    private async Task<bool> DeactivateAppAsync(LibraryApp app)
    {
        var (ok, error) = await DeactivateCoreAsync(app);
        if (!ok)
        {
            AddLog("error", "ui", $"Tắt {app.Name} thất bại: {error}");
            Toast($"Không tắt được {app.Name}: {error}", "error");
            return false;
        }
        Toast($"Đã tắt {app.Name}. Bản sao lưu IPA được giữ lại — bấm \"Bật lại\" khi cần.", "success");
        return true;
    }

    private async Task<bool> ActivateAppAsync(LibraryApp app)
    {
        if (_installing)
        {
            Toast("Đang có tác vụ cài đặt khác chạy, vui lòng đợi.", "warn");
            return false;
        }
        var src = InstallSourceFor(app);
        if (src == null)
        {
            Toast($"Không tìm thấy bản sao lưu IPA của {app.Name}. Hãy xoá khỏi thư viện và cài lại từ file IPA.", "error");
            AddLog("error", "ui", $"Không tìm thấy IPA hoặc bản sao lưu cho {app.Name}");
            return false;
        }
        var fromBackup = string.Equals(Path.GetFullPath(src), Path.GetFullPath(BackupPathFor(app)), StringComparison.OrdinalIgnoreCase);
        AddLog("info", "ui", $"Bật lại {app.Name} ({app.BundleId}) từ {(fromBackup ? "bản sao lưu" : "IPA gốc")}…");
        return await RunInstallAsync(src, app);
    }

    private async void PrimaryAppAction_Click(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is not LibraryApp app) return;
        if (app.Deactivated) await ActivateAppAsync(app);
        else await RefreshSingleAsync(app);
    }

    private async void DeactivateApp_Click(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is not LibraryApp app) return;
        ShowConfirm($"Tắt {app.Name}?", "Giống SideStore: ứng dụng bị gỡ khỏi iPhone nhưng Hoshino giữ lại bản sao lưu IPA trong thư viện. Khi cần dùng lại, bấm \"Bật lại\" để ký & cài lại (dữ liệu trong app trên máy sẽ mất như khi gỡ app).", "Tắt ứng dụng", async () => await DeactivateAppAsync(app));
    }

    // ============================================================ shared by bridge

    private async Task LogoutCoreAsync()
    {
        if (_engine != null && _engine.IsRunning)
        {
            try { await _engine.CallAsync("logout", null, 10000); }
            catch (EngineException ex) { AddLog("warn", "ui", "Đăng xuất: " + FirstLine(ex.Message)); }
        }
        _account = null;
        Certs.Clear();
        AppIds.Clear();
        UpdateAccountUi();
        UpdateCertsEmpty();
        UpdateAppIdsEmpty();
        PushBridgeEvent("state_changed", new() { ["reason"] = "logout" });
    }

    private async Task<(bool ok, string error)> UninstallCoreAsync(string bundleId)
    {
        var app = Library.FirstOrDefault(a => a.BundleId == bundleId);
        if (app == null) return (false, "Không tìm thấy ứng dụng trong thư viện.");
        var dev = _selectedDevice;
        if (dev == null || _engine == null || !_engine.IsRunning) return (false, "Chưa có thiết bị hoặc engine chưa chạy.");
        try
        {
            if (!app.Deactivated && app.IsInstalledOnDevice != false)
                await _engine.CallAsync("uninstall_app", new { udid = dev.Udid, bundleId = app.BundleId }, 60000);
            app.IsInstalledOnDevice = false;
            _installedOnDevice?.Remove(app.BundleId);
            AddLog("info", "ui", $"Đã gỡ {app.Name} khỏi iPhone.");
            PushBridgeEvent("state_changed", new() { ["reason"] = "uninstall" });
            return (true, "");
        }
        catch (EngineException ex)
        {
            return (false, FirstLine(ex.Message));
        }
    }
}
