using System.Collections.ObjectModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using Microsoft.Win32;

namespace HoshinoSideload;

public sealed class IpaMeta
{
    public string BundleId { get; set; } = "";
    public string Name { get; set; } = "";
    public string Version { get; set; } = "";
    public string Build { get; set; } = "";
    public string MinOs { get; set; } = "";
    public long SizeBytes { get; set; }
    public string IconBase64 { get; set; } = "";
}

public sealed class MaxCertItem : ObservableObject
{
    private bool _selected;
    public string Name { get; set; } = "";
    public string SerialNumber { get; set; } = "";
    public string Sub { get; set; } = "";
    public bool Selected { get => _selected; set => Set(ref _selected, value); }
}

public sealed class TfaNumber
{
    public uint Id { get; init; }
    public string Label { get; init; } = "";
}

public partial class MainWindow : Window
{
    private static readonly Dictionary<string, Brush> BrushCache = new();

    public ObservableCollection<DeviceInfo> Devices { get; } = new();
    public ObservableCollection<LibraryApp> Library { get; } = new();
    public ObservableCollection<CertInfo> Certs { get; } = new();
    public ObservableCollection<AppIdInfo> AppIds { get; } = new();
    public ObservableCollection<LogLine> Logs { get; } = new();
    private readonly List<LogLine> _allLogs = new();
    private readonly List<MaxCertItem> _maxCertItems = new();

    private EngineClient? _engine;
    private AppSettings _settings = new();
    private EngineInfo? _engineInfo;
    private AccountState? _account;
    private DeviceInfo? _selectedDevice;

    private readonly List<AnisetteOption> _anisetteOptions = new();
    private readonly List<AnisetteOption> _logLevels = new()
    {
        new() { Label = "Tất cả", Url = "all" },
        new() { Label = "Info", Url = "info" },
        new() { Label = "Cảnh báo", Url = "warn" },
        new() { Label = "Lỗi", Url = "error" },
    };
    private readonly Dictionary<Button, string> _navButtons = new();
    private readonly DispatcherTimer _deviceTimer = new() { Interval = TimeSpan.FromSeconds(2.5) };
    private readonly DispatcherTimer _tickTimer = new() { Interval = TimeSpan.FromSeconds(30) };
    private readonly DispatcherTimer _autoRefreshTimer = new() { Interval = TimeSpan.FromSeconds(45) };

    private bool _devicesBusy, _installedBusy, _suppressDeviceChange, _suppressAutoRefreshEvent;
    private bool _suppressAnisetteEvent, _suppressLogFilter;
    private HashSet<string>? _installedOnDevice;
    private string _page = "device";
    private bool _installing;
    private bool _refreshingAll;
    private LibraryApp? _installTarget;
    private string _lastDeviceSignature = "";
    private bool _loggingIn;
    private bool _closing;
    private Action? _confirmAction;
    private string _logFilter = "all";
    private int _installedTickCounter;

    // install page state
    private IpaMeta? _ipaMeta;
    private string? _ipaPath;
    private bool _quickInstalling;

    public MainWindow()
    {
        InitializeComponent();
        _navButtons[NavDevice] = "device";
        _navButtons[NavApps] = "apps";
        _navButtons[NavInstall] = "install";
        _navButtons[NavCerts] = "certs";
        _navButtons[NavAppIds] = "appids";
        _navButtons[NavLogs] = "logs";
        _navButtons[NavSettings] = "settings";
        _navButtons[NavSources] = "sources";
        _navButtons[NavPairing] = "pairing";
    }

    // ============================================================ helpers

    private static Brush HexBrush(string hex)
    {
        if (BrushCache.TryGetValue(hex, out var b)) return b;
        var brush = (Brush)new BrushConverter().ConvertFromString(hex)!;
        brush.Freeze();
        BrushCache[hex] = brush;
        return brush;
    }

    private static string Str(JsonElement e, string name)
    {
        if (e.ValueKind != JsonValueKind.Object || !e.TryGetProperty(name, out var v)) return "";
        return v.ValueKind switch
        {
            JsonValueKind.String => v.GetString() ?? "",
            JsonValueKind.Number => v.GetRawText(),
            JsonValueKind.True => "true",
            JsonValueKind.False => "false",
            _ => "",
        };
    }

    private static bool Bool(JsonElement e, string name)
        => e.ValueKind == JsonValueKind.Object && e.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.True;

    private static string FirstLine(string? text)
    {
        if (string.IsNullOrWhiteSpace(text)) return "Lỗi không rõ";
        var line = text.Split('\n', StringSplitOptions.RemoveEmptyEntries).Select(s => s.Trim()).FirstOrDefault(s => s.Length > 0) ?? "Lỗi không rõ";
        return line.Length > 180 ? line[..180] + "…" : line;
    }

    private static string ShortSerial(string s) => s.Length > 12 ? s[..12] + "…" : s;

    private static string FormatSize(long bytes)
    {
        if (bytes <= 0) return "?";
        if (bytes >= 1024 * 1024) return $"{bytes / 1048576.0:0.0} MB";
        return $"{bytes / 1024.0:0} KB";
    }

    private static string StageLabel(string phase, double value)
    {
        return phase switch
        {
            "prepare" => "Đang chuẩn bị…",
            "sign" => value < 0.12 ? "Đang lấy chứng chỉ ký…" : value < 0.32 ? "Đang tạo App ID & profile…" : "Đang ký ứng dụng…",
            "upload" => $"Đang truyền IPA sang iPhone… {(int)(value * 100)}%",
            "installing" => $"iPhone đang cài đặt… {(int)(value * 100)}%",
            "done" => "Hoàn tất!",
            _ => "Đang xử lý…",
        };
    }

    private static string[] SuggestionsFor(string kind) => kind switch
    {
        "auth" => new[]
        {
            "Kiểm tra lại email và mật khẩu Apple ID.",
            "Nếu mật khẩu đúng vẫn lỗi, hãy thử đăng nhập lại hoặc dùng Apple ID khác.",
            "Tài khoản bị khoá? Mở khoá tại iforgot.apple.com. Apple ID dùng Security Key chưa được hỗ trợ.",
        },
        "anisette" => new[]
        {
            "Kiểm tra kết nối mạng của máy tính.",
            "Đổi sang máy chủ Anisette khác trong Cài đặt (StikStore, SideStore, iloader, Jkcoxson).",
            "Bấm \"Kiểm tra\" cạnh máy chủ Anisette để xem máy chủ có phản hồi không.",
        },
        "usbmuxd" => new[]
        {
            "Cài iTunes (bản tải từ apple.com) hoặc ứng dụng Apple Devices của Microsoft Store.",
            "Cắm lại cáp USB và thử cổng USB khác.",
            "Khởi động lại dịch vụ Apple Mobile Device Service rồi bấm Kiểm tra lại.",
        },
        "trust" => new[]
        {
            "Mở khoá iPhone và bấm \"Tin cậy\" khi máy hỏi.",
            "Rút cáp ra cắm lại, sau đó mở khoá máy và thử lại.",
            "Đảm bảo iPhone đã đặt mật mã (passcode).",
        },
        "device_coms" => new[]
        {
            "Dùng cáp Lightning còn tốt, cắm trực tiếp vào máy tính (không qua hub).",
            "Rút ra cắm lại rồi thử lại.",
        },
        "no_device" => new[]
        {
            "Cắm iPhone qua cáp USB và mở khoá máy.",
            "Bấm \"Tin cậy\" trên iPhone khi được hỏi.",
        },
        "not_logged_in" => new[] { "Vào mục Cài đặt và đăng nhập Apple ID trước." },
        "app_ids_limit" => new[]
        {
            "Tài khoản miễn phí chỉ có 10 App ID cho mỗi 7 ngày.",
            "Xoá bớt App ID không dùng trong mục App ID hoặc đợi App ID cũ hết hạn.",
        },
        "certs_limit" => new[]
        {
            "Chọn chứng chỉ cũ để thu hồi khi được hỏi, hoặc thu hồi bớt trong mục Chứng chỉ.",
            "Tài khoản miễn phí tối đa 3 chứng chỉ phát triển.",
        },
        "invalid_ipa" => new[]
        {
            "Đảm bảo file có đuôi .ipa và không bị hỏng.",
            "Tải lại IPA từ nguồn tin cậy.",
        },
        "filesystem" => new[] { "Kiểm tra quyền ghi vào thư mục dữ liệu và dung lượng ổ đĩa còn trống." },
        "download" => new[]
        {
            "Kiểm tra kết nối mạng.",
            "Tải SideStore thủ công từ github.com/SideStore/SideStore/releases rồi chọn file IPA để cài.",
        },
        "timeout" => new[] { "Thử lại; nếu vẫn lỗi hãy đổi máy chủ Anisette trong Cài đặt." },
        "engine_missing" or "engine_start" or "engine_exit" => new[]
        {
            "Đảm bảo file hoshino-engine.exe nằm cùng thư mục với HoshinoSideload.exe.",
            "Bấm \"Khởi động lại\" trong mục Cài đặt.",
        },
        _ => new[]
        {
            "Thử lại; khởi động lại ứng dụng, máy tính hoặc iPhone nếu cần.",
            "Xem tab Nhật ký để biết chi tiết lỗi.",
        },
    };

    // ============================================================ startup

    private async void Window_Loaded(object sender, RoutedEventArgs e)
    {
        try
        {
            await InitAsync();
        }
        catch (Exception ex)
        {
            App.WriteCrashLog(ex);
            AddLog("error", "ui", "Khởi động thất bại: " + ex.Message);
            Toast("Khởi động thất bại: " + ex.Message, "error");
        }
    }

    private async Task InitAsync()
    {
        _settings = Store.LoadSettings();
        foreach (var d in Store.LoadLibrary())
        {
            var app = new LibraryApp
            {
                BundleId = d.BundleId,
                OriginalBundleId = d.OriginalBundleId,
                Name = d.Name,
                Version = d.Version,
                IpaPath = d.IpaPath,
                IconBase64 = d.IconBase64 ?? "",
                Color = string.IsNullOrEmpty(d.Color) ? LibraryApp.PickColor(d.BundleId) : d.Color,
                ProfileName = d.ProfileName,
                InstalledAt = d.InstalledAt,
                ExpiresAt = d.ExpiresAt,
                Deactivated = d.Deactivated,
            };
            Library.Add(app);
        }

        AppsList.ItemsSource = Library;
        CertsList.ItemsSource = Certs;
        AppIdsList.ItemsSource = AppIds;
        LogList.ItemsSource = Logs;
        DeviceCombo.ItemsSource = Devices;
        DeviceCombo.DisplayMemberPath = "Display";

        InitAnisetteOptions();
        InitLogLevels();

        _suppressAutoRefreshEvent = true;
        AutoRefreshSwitch.IsChecked = _settings.AutoRefresh;
        AutoRefreshSwitch2.IsChecked = _settings.AutoRefresh;
        _suppressAutoRefreshEvent = false;
        EmailBox.Text = _settings.Email;
        DataDirText.Text = App.DataDir;

        ShowPage("device");
        UpdateLibraryDerived();
        UpdateAccountUi();
        UpdateCertsEmpty();
        UpdateAppIdsEmpty();
        UpdateIpaCard();
        InitFeatures();

        await StartEngineAsync();

        _deviceTimer.Tick += async (_, _) => await RefreshDevicesAsync(true);
        _tickTimer.Tick += (_, _) => OnClockTick();
        _autoRefreshTimer.Tick += async (_, _) => await AutoRefreshTickAsync();
        _deviceTimer.Start();
        _tickTimer.Start();
        _autoRefreshTimer.Start();

        await RefreshDevicesAsync(false);
        await LoadAccountAsync();

        if (App.StartMinimized && !_selftestMode)
            _ = Dispatcher.BeginInvoke(new Action(HideToTray), DispatcherPriority.ApplicationIdle);

        if (App.Selftest || !string.IsNullOrEmpty(App.RenderDir))
            _ = RunSelftestAsync();
    }

    private async Task StartEngineAsync()
    {
        if (_engine != null)
        {
            _engine.LogReceived -= OnEngineLog;
            _engine.TwoFactorRequested -= OnTwoFactorRequested;
            _engine.MaxCertsRequested -= OnMaxCertsRequested;
            _engine.ProgressReceived -= OnEngineProgress;
            _engine.Exited -= OnEngineExited;
            _engine.Dispose();
            _engine = null;
        }

        var enginePath = EngineClient.ResolveEnginePath(App.EnginePathArg);
        var engineDataDir = Path.Combine(App.DataDir, "engine");
        _engine = new EngineClient(enginePath, App.MockMode, engineDataDir);
        _engine.LogReceived += OnEngineLog;
        _engine.TwoFactorRequested += OnTwoFactorRequested;
        _engine.MaxCertsRequested += OnMaxCertsRequested;
        _engine.ProgressReceived += OnEngineProgress;
        _engine.Exited += OnEngineExited;

        try
        {
            await _engine.StartAsync();
            var info = await _engine.CallAsync("engine_info", null, 15000);
            _engineInfo = new EngineInfo
            {
                Version = Str(info, "version"),
                Mock = Bool(info, "mock"),
                DataDir = Str(info, "dataDir"),
                UsbmuxdOk = Bool(info, "usbmuxdOk"),
            };
            EngineInfoText.Text = $"v{_engineInfo.Version}{(_engineInfo.Mock ? " (mock)" : "")} · usbmuxd: {(_engineInfo.UsbmuxdOk ? "sẵn sàng" : "không phản hồi")} · {Path.GetFileName(_engine.EnginePath)}";
            AddLog("info", "ui", $"Engine đã khởi động (v{_engineInfo.Version}{(_engineInfo.Mock ? ", mock" : "")})");
            if (!_engineInfo.UsbmuxdOk)
                AddLog("warn", "ui", "Không thấy Apple Mobile Device Service trên cổng 27015. Hãy cài iTunes hoặc Apple Devices.");
        }
        catch (Exception ex)
        {
            AddLog("error", "ui", $"Không khởi động được engine: {ex.Message}");
            EngineInfoText.Text = "Engine chưa chạy: " + FirstLine(ex.Message);
            Toast("Không khởi động được engine. " + FirstLine(ex.Message), "error");
        }
    }

    private void OnEngineExited(string code)
    {
        if (_closing) return;
        Dispatcher.BeginInvoke(() =>
        {
            AddLog("error", "ui", $"Engine đã dừng (mã {code}).");
            EngineInfoText.Text = "Engine đã dừng. Bấm \"Khởi động lại\" để chạy lại.";
            Toast("Engine đã dừng đột ngột.", "error");
        });
    }

    private void OnEngineLog(LogLine line)
    {
        PushBridgeEvent("log", new() { ["level"] = line.Level, ["message"] = line.Message });
        Dispatcher.BeginInvoke(() => AddLog(line.Level, line.Source, line.Message));
    }

    private void AddLog(string level, string source, string message)
    {
        var line = new LogLine { Time = DateTime.Now.ToString("HH:mm:ss"), Level = level, Source = source, Message = message };
        _allLogs.Add(line);
        if (_allLogs.Count > 3000) _allLogs.RemoveRange(0, 500);
        if (MatchesFilter(line))
        {
            Logs.Add(line);
            while (Logs.Count > 1500) Logs.RemoveAt(0);
            if (_page == "logs") LogScroll.ScrollToEnd();
        }
        try
        {
            File.AppendAllText(Path.Combine(App.DataDir, "logs", "app.log"), $"[{DateTime.Now:yyyy-MM-dd HH:mm:ss}] [{level}] {message}\n");
        }
        catch
        {
            // file logging must never crash the UI
        }
    }

    private bool MatchesFilter(LogLine line) => _logFilter switch
    {
        "info" => line.Level is "info" or "debug",
        "warn" => line.Level is "warn" or "error",
        "error" => line.Level == "error",
        _ => true,
    };

    private void Window_Closing(object? sender, System.ComponentModel.CancelEventArgs e)
    {
        // Run in background: closing the window only hides it to the tray.
        if (!_selftestMode && !_reallyExit && _settings.RunInBackground && _trayIcon != null)
        {
            e.Cancel = true;
            HideToTray();
            return;
        }
        _closing = true;
        _deviceTimer.Stop();
        _tickTimer.Stop();
        _autoRefreshTimer.Stop();
        Store.SaveSettings(_settings);
        Store.SaveLibrary(Library);
        StopBridge();
        DisposeTray();
        try { _engine?.Dispose(); } catch { }
    }

    // ============================================================ navigation / title bar

    private void TitleBar_MouseDown(object sender, MouseButtonEventArgs e)
    {
        if (e.ClickCount == 2)
        {
            ToggleMaximize();
            return;
        }
        if (e.LeftButton == MouseButtonState.Pressed)
        {
            try { DragMove(); } catch { }
        }
    }

    private void ToggleMaximize()
        => WindowState = WindowState == WindowState.Maximized ? WindowState.Normal : WindowState.Maximized;

    private void Min_Click(object sender, RoutedEventArgs e) => WindowState = WindowState.Minimized;
    private void Max_Click(object sender, RoutedEventArgs e) => ToggleMaximize();
    private void Close_Click(object sender, RoutedEventArgs e) => Close();

    private void Nav_Click(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is string page) ShowPage(page);
    }

    private void GoDevice_Click(object sender, RoutedEventArgs e) => ShowPage("device");
    private void GoSettings_Click(object sender, RoutedEventArgs e) => ShowPage("settings");
    private void GoInstall_Click(object sender, RoutedEventArgs e) => ShowPage("install");
    private void GoCerts_Click(object sender, RoutedEventArgs e) => ShowPage("certs");
    private void GoAppIds_Click(object sender, RoutedEventArgs e) => ShowPage("appids");

    private void ShowPage(string page)
    {
        _page = page;
        PageDevice.Visibility = page == "device" ? Visibility.Visible : Visibility.Collapsed;
        PageApps.Visibility = page == "apps" ? Visibility.Visible : Visibility.Collapsed;
        PageInstall.Visibility = page == "install" ? Visibility.Visible : Visibility.Collapsed;
        PageCerts.Visibility = page == "certs" ? Visibility.Visible : Visibility.Collapsed;
        PageAppIds.Visibility = page == "appids" ? Visibility.Visible : Visibility.Collapsed;
        PageSources.Visibility = page == "sources" ? Visibility.Visible : Visibility.Collapsed;
        PagePairing.Visibility = page == "pairing" ? Visibility.Visible : Visibility.Collapsed;
        PageLogs.Visibility = page == "logs" ? Visibility.Visible : Visibility.Collapsed;
        PageSettings.Visibility = page == "settings" ? Visibility.Visible : Visibility.Collapsed;

        (PageTitle.Text, PageSubtitle.Text) = page switch
        {
            "device" => ("Thiết bị", "Thông tin iPhone đang kết nối qua cáp USB Lightning"),
            "apps" => ("Ứng dụng", "Quản lý ứng dụng đã cài — theo dõi hạn 7 ngày và làm mới"),
            "install" => ("Cài đặt IPA", "Ký bằng Apple ID của bạn và cài lên iPhone qua USB"),
            "certs" => ("Chứng chỉ", "Chứng chỉ phát triển trên tài khoản Apple ID"),
            "appids" => ("App ID", "Các App ID đã đăng ký cho tài khoản phát triển"),
            "sources" => ("Nguồn ứng dụng", "Thêm nguồn AltStore/SideStore (JSON) để tải và cài ứng dụng trực tiếp"),
            "pairing" => ("Pairing file", "Tạo pairing file (lockdown + RPPairing) và tự đặt vào SideStore, LiveContainer, StikDebug…"),
            "logs" => ("Nhật ký", "Toàn bộ hoạt động của engine và giao diện"),
            "settings" => ("Cài đặt", "Apple ID, team, máy chủ Anisette và tuỳ chọn chung"),
            _ => ("", ""),
        };

        foreach (var (btn, key) in _navButtons)
        {
            var active = key == page;
            btn.Background = active ? (Brush)FindResource("AccentSoft") : Brushes.Transparent;
            btn.Foreground = active ? (Brush)FindResource("Accent") : (Brush)FindResource("TextSecondary");
        }

        if (page == "apps")
        {
            UpdateLibraryDerived();
            _ = RefreshInstalledAppsAsync();
        }
        else if (page == "certs")
        {
            _ = LoadCertsAsync();
        }
        else if (page == "appids")
        {
            _ = LoadAppIdsAsync();
        }
        else if (page == "sources")
        {
            UpdateSourceAppsEmptyState();
        }
        else if (page == "pairing")
        {
            _ = LoadPairingAsync();
        }
        else if (page == "logs")
        {
            Dispatcher.BeginInvoke(new Action(() => LogScroll.ScrollToEnd()), DispatcherPriority.Background);
        }
    }

    // ============================================================ devices

    private async Task RefreshDevicesAsync(bool silent)
    {
        if (_engine == null || !_engine.IsRunning || _devicesBusy) return;
        _devicesBusy = true;
        try
        {
            var res = await _engine.CallAsync("list_devices", null, 20000);
            var list = new List<DeviceInfo>();
            if (res.TryGetProperty("devices", out var arr) && arr.ValueKind == JsonValueKind.Array)
                foreach (var d in arr.EnumerateArray()) list.Add(DeviceInfo.FromJson(d));
            ApplyDevices(list);
            if (!silent) AddLog("info", "ui", $"Đã quét thiết bị: tìm thấy {list.Count}");
        }
        catch (EngineException ex)
        {
            if (!silent)
            {
                AddLog("error", "ui", $"Không quét được thiết bị: {FirstLine(ex.Message)}");
                ApplyDevices(new List<DeviceInfo>(), FirstLine(ex.Message));
            }
            else
            {
                DeviceEmptyHint.Text = "Không quét được thiết bị: " + FirstLine(ex.Message);
            }
        }
        finally
        {
            _devicesBusy = false;
        }
    }

    private void ApplyDevices(List<DeviceInfo> list, string? errorHint = null)
    {
        var sig = string.Join(";", list.Select(d => d.Signature));
        if (sig != _lastDeviceSignature)
        {
            _lastDeviceSignature = sig;
            var prevUdid = _selectedDevice?.Udid ?? _settings.SelectedDeviceUdid;
            _suppressDeviceChange = true;
            Devices.Clear();
            foreach (var d in list) Devices.Add(d);
            DeviceInfo? pick = null;
            if (!string.IsNullOrEmpty(prevUdid)) pick = Devices.FirstOrDefault(d => d.Udid == prevUdid);
            pick ??= Devices.FirstOrDefault(d => d.Trusted) ?? Devices.FirstOrDefault();
            DeviceCombo.SelectedItem = pick;
            _suppressDeviceChange = false;

            var changed = _selectedDevice?.Udid != pick?.Udid;
            _selectedDevice = pick;
            if (pick != null && _settings.SelectedDeviceUdid != pick.Udid)
            {
                _settings.SelectedDeviceUdid = pick.Udid;
                Store.SaveSettings(_settings);
            }
            UpdateDeviceUi(errorHint);
            PushBridgeEvent("state_changed", new() { ["reason"] = "device" });
            if (changed)
            {
                _installedOnDevice = null;
                _ = OnDeviceChangedAsync();
            }
            else
            {
                UpdateLibraryDerived();
            }
        }
        else
        {
            UpdateDeviceUi(errorHint);
        }
        OnDevicesApplied();
    }

    private void UpdateDeviceUi(string? errorHint = null)
    {
        var d = _selectedDevice;
        if (d == null)
        {
            DeviceEmpty.Visibility = Visibility.Visible;
            DeviceContent.Visibility = Visibility.Collapsed;
            SideDeviceDot.Fill = (Brush)FindResource("TextMuted");
            SideDeviceText.Text = "Chưa kết nối iPhone";
            DeviceEmptyHint.Text = errorHint ?? (_engineInfo is { UsbmuxdOk: false }
                ? "Không thấy Apple Mobile Device Service. Hãy cài iTunes (tải từ apple.com) hoặc Apple Devices từ Microsoft Store."
                : "");
            UpdateActionAvailability();
            return;
        }

        DeviceEmpty.Visibility = Visibility.Collapsed;
        DeviceContent.Visibility = Visibility.Visible;
        DevName.Text = d.Name;
        DevSub.Text = $"{d.ModelName} · {d.ConnectionLabel}";
        DevModel.Text = d.ModelName;
        DevIos.Text = string.IsNullOrEmpty(d.ProductVersion) ? "—" : "iOS " + d.ProductVersion;
        DevBattery.Text = d.BatteryText;
        DevBatteryBar.Value = d.Battery >= 0 ? d.Battery : 0;
        DevBatteryBar.Foreground = HexBrush(d.Battery >= 0 && d.Battery <= 20 ? "#F26D6D" : "#2FD6A8");
        DevConnection.Text = d.ConnectionLabel;
        DevUdid.Text = string.IsNullOrEmpty(d.Udid) ? "—" : d.Udid;
        DevSerial.Text = string.IsNullOrEmpty(d.SerialNumber) ? "—" : d.SerialNumber;
        if (d.Trusted)
        {
            DevBadge.Background = HexBrush("#15332B");
            DevBadgeDot.Fill = HexBrush("#2FD6A8");
            DevBadgeText.Text = "Đã kết nối";
            DevBadgeText.Foreground = HexBrush("#2FD6A8");
            DevTrustHint.Text = "Thiết bị đã được tin cậy. Bạn có thể cài IPA và làm mới ứng dụng ngay bây giờ.";
            SideDeviceDot.Fill = HexBrush("#2FD6A8");
        }
        else
        {
            DevBadge.Background = HexBrush("#3A2E17");
            DevBadgeDot.Fill = HexBrush("#F5B84A");
            DevBadgeText.Text = "Chưa tin cậy";
            DevBadgeText.Foreground = HexBrush("#F5B84A");
            DevTrustHint.Text = "Mở khoá iPhone và bấm \"Tin cậy\" trên màn hình để tiếp tục.";
            SideDeviceDot.Fill = HexBrush("#F5B84A");
        }
        SideDeviceText.Text = d.Name;
        UpdateActionAvailability();
    }

    private void DeviceCombo_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_suppressDeviceChange) return;
        if (DeviceCombo.SelectedItem is not DeviceInfo d) return;
        if (_selectedDevice?.Udid == d.Udid) return;
        _selectedDevice = d;
        _settings.SelectedDeviceUdid = d.Udid;
        Store.SaveSettings(_settings);
        UpdateDeviceUi();
        _installedOnDevice = null;
        _ = OnDeviceChangedAsync();
    }

    private void RefreshDevices_Click(object sender, RoutedEventArgs e)
        => _ = RefreshDevicesAsync(false);

    private async Task OnDeviceChangedAsync()
    {
        _installedOnDevice = null;
        var connected = _selectedDevice?.Trusted == true;
        foreach (var app in Library) app.SetDeviceConnected(connected);
        UpdateLibraryDerived();
        if (connected) await RefreshInstalledAppsAsync();
        UpdateActionAvailability();
    }

    private async Task RefreshInstalledAppsAsync()
    {
        var dev = _selectedDevice;
        if (dev == null || !dev.Trusted || _engine == null || !_engine.IsRunning || _installing || _installedBusy) return;
        _installedBusy = true;
        try
        {
            var res = await _engine.CallAsync("list_installed_apps", new { udid = dev.Udid }, 20000);
            var set = new HashSet<string>(StringComparer.Ordinal);
            if (res.TryGetProperty("apps", out var apps) && apps.ValueKind == JsonValueKind.Array)
                foreach (var a in apps.EnumerateArray())
                {
                    var b = Str(a, "bundleId");
                    if (!string.IsNullOrEmpty(b)) set.Add(b);
                }
            var changedSet = _installedOnDevice == null || !set.SetEquals(_installedOnDevice);
            _installedOnDevice = set;
            foreach (var app in Library)
            {
                app.SetDeviceConnected(true);
                app.IsInstalledOnDevice = set.Contains(app.BundleId);
            }
            if (changedSet) PushBridgeEvent("state_changed", new() { ["reason"] = "installed_apps" });
        }
        catch (EngineException ex)
        {
            AddLog("warn", "ui", $"Không lấy được danh sách ứng dụng trên máy: {FirstLine(ex.Message)}");
            _installedOnDevice = null;
            foreach (var app in Library) app.SetDeviceConnected(false);
        }
        finally
        {
            _installedBusy = false;
        }
    }

    // ============================================================ account / anisette

    private void InitAnisetteOptions()
    {
        _anisetteOptions.Clear();
        _anisetteOptions.Add(new AnisetteOption { Label = "StikStore (ani3.stikstore.app)", Url = "ani3.stikstore.app" });
        _anisetteOptions.Add(new AnisetteOption { Label = "SideStore (new.ani.sidestore.io)", Url = "new.ani.sidestore.io" });
        _anisetteOptions.Add(new AnisetteOption { Label = "StikStore dự phòng (ani.stikstore.app)", Url = "ani.stikstore.app" });
        _anisetteOptions.Add(new AnisetteOption { Label = "iloader (ani.iloader.app)", Url = "ani.iloader.app" });
        _anisetteOptions.Add(new AnisetteOption { Label = "Jkcoxson (mac-ani.jkcoxson.com)", Url = "mac-ani.jkcoxson.com" });
        _anisetteOptions.Add(new AnisetteOption { Label = "Tuỳ chỉnh…", Url = "", IsCustom = true });
        AnisetteCombo.ItemsSource = _anisetteOptions;

        _suppressAnisetteEvent = true;
        if (_settings.UseCustomAnisette)
        {
            AnisetteCombo.SelectedIndex = _anisetteOptions.Count - 1;
            CustomAnisetteBox.Text = _settings.CustomAnisette;
        }
        else
        {
            var i = _anisetteOptions.FindIndex(o => !o.IsCustom && o.Url == _settings.AnisetteServer);
            AnisetteCombo.SelectedIndex = i >= 0 ? i : 0;
        }
        _suppressAnisetteEvent = false;
        UpdateCustomBoxVisibility();
    }

    private void UpdateCustomBoxVisibility()
    {
        var custom = (AnisetteCombo.SelectedItem as AnisetteOption)?.IsCustom == true;
        CustomAnisetteBox.Visibility = custom ? Visibility.Visible : Visibility.Collapsed;
        AnisetteHint.Foreground = (Brush)FindResource("TextMuted");
        AnisetteHint.Text = "Máy chủ Anisette cung cấp dữ liệu giả lập thiết bị Apple để đăng nhập. Nếu đăng nhập lỗi, hãy thử máy chủ khác.";
    }

    private string ResolveAnisetteUrl()
    {
        if (AnisetteCombo.SelectedItem is AnisetteOption opt)
        {
            if (opt.IsCustom)
            {
                var c = CustomAnisetteBox.Text.Trim();
                return string.IsNullOrEmpty(c) ? "ani3.stikstore.app" : c;
            }
            return opt.Url;
        }
        return "ani3.stikstore.app";
    }

    private void AnisetteCombo_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_suppressAnisetteEvent) return;
        UpdateCustomBoxVisibility();
        if (AnisetteCombo.SelectedItem is AnisetteOption opt)
        {
            _settings.UseCustomAnisette = opt.IsCustom;
            if (!opt.IsCustom) _settings.AnisetteServer = opt.Url;
            Store.SaveSettings(_settings);
        }
    }

    private async void CheckAnisette_Click(object sender, RoutedEventArgs e)
    {
        if (_engine == null || !_engine.IsRunning) { Toast("Engine chưa chạy.", "error"); return; }
        var url = ResolveAnisetteUrl();
        AnisetteHint.Foreground = (Brush)FindResource("TextSecondary");
        AnisetteHint.Text = $"Đang kiểm tra {url}…";
        try
        {
            var res = await _engine.CallAsync("check_anisette", new { url }, 25000);
            var ok = Bool(res, "ok");
            var status = Str(res, "status");
            var latency = Str(res, "latencyMs");
            if (ok)
            {
                AnisetteHint.Foreground = HexBrush("#2FD6A8");
                AnisetteHint.Text = $"✓ {url} hoạt động (HTTP {status}, {latency} ms).";
            }
            else
            {
                AnisetteHint.Foreground = HexBrush("#F26D6D");
                var err = Str(res, "error");
                AnisetteHint.Text = $"✗ {url} không phản hồi{(string.IsNullOrEmpty(err) ? $" (HTTP {status})" : ": " + FirstLine(err))}. Hãy thử máy chủ khác.";
            }
        }
        catch (EngineException ex)
        {
            AnisetteHint.Foreground = HexBrush("#F26D6D");
            AnisetteHint.Text = "✗ Kiểm tra thất bại: " + FirstLine(ex.Message);
        }
    }

    private async void EmailBox_KeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Enter) PasswordBox.Focus();
    }

    private async void PasswordBox_KeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Enter) await DoLoginAsync();
    }

    private async void Login_Click(object sender, RoutedEventArgs e) => await DoLoginAsync();

    private async Task DoLoginAsync(string? teamId = null)
    {
        if (_loggingIn) return;
        var email = EmailBox.Text.Trim();
        var password = PasswordBox.Password;
        var url = ResolveAnisetteUrl();
        if (string.IsNullOrEmpty(email) || string.IsNullOrEmpty(password))
        {
            LoginStatusText.Foreground = HexBrush("#F26D6D");
            LoginStatusText.Text = "Vui lòng nhập email và mật khẩu Apple ID.";
            return;
        }
        if (_engine == null || !_engine.IsRunning)
        {
            LoginStatusText.Foreground = HexBrush("#F26D6D");
            LoginStatusText.Text = "Engine chưa chạy.";
            return;
        }

        _settings.Email = email;
        if (AnisetteCombo.SelectedItem is AnisetteOption opt)
        {
            _settings.UseCustomAnisette = opt.IsCustom;
            if (opt.IsCustom) _settings.CustomAnisette = CustomAnisetteBox.Text.Trim();
            else _settings.AnisetteServer = opt.Url;
        }
        Store.SaveSettings(_settings);

        _loggingIn = true;
        LoginBtn.IsEnabled = false;
        TfaSubmitBtn.IsEnabled = true;
        LoginStatusText.Foreground = (Brush)FindResource("TextSecondary");
        LoginStatusText.Text = $"Đang đăng nhập {email} qua {url}…";
        AddLog("info", "ui", $"Đăng nhập Apple ID {email} (anisette: {url})");

        try
        {
            var chosenTeam = !string.IsNullOrEmpty(teamId) ? teamId : _settings.SelectedTeamId;
            var res = await _engine.CallAsync("login", new { email, password, anisetteUrl = url, teamId = string.IsNullOrEmpty(chosenTeam) ? null : chosenTeam }, 300000);
            _account = ParseAccount(res, true);
            _loggingIn = false;
            PasswordBox.Password = "";
            UpdateAccountUi();
            _settings.SelectedTeamId = _account.TeamId;
            Store.SaveSettings(_settings);
            PushBridgeEvent("login_done", new() { ["ok"] = true });
            PushBridgeEvent("state_changed", new() { ["reason"] = "login" });
            LoginStatusText.Foreground = HexBrush("#2FD6A8");
            LoginStatusText.Text = $"Đăng nhập thành công: {_account.Email}";
            HideOverlays();
            Toast("Đăng nhập Apple ID thành công.", "success");
            UpdateActionAvailability();
            _ = LoadCertsAsync();
            _ = LoadAppIdsAsync();
        }
        catch (EngineException ex)
        {
            _loggingIn = false;
            PushBridgeEvent("login_done", new() { ["ok"] = false, ["error"] = FirstLine(ex.Message), ["kind"] = ex.Kind });
            LoginStatusText.Foreground = HexBrush("#F26D6D");
            LoginStatusText.Text = "Đăng nhập thất bại: " + FirstLine(ex.Message) + "\n" + string.Join(" ", SuggestionsFor(ex.Kind).Take(2));
            HideOverlays();
            AddLog("error", "ui", $"Đăng nhập thất bại: {ex.Message}");
            Toast("Đăng nhập thất bại: " + FirstLine(ex.Message), "error");
        }
        catch (Exception ex)
        {
            _loggingIn = false;
            PushBridgeEvent("login_done", new() { ["ok"] = false, ["error"] = FirstLine(ex.Message), ["kind"] = "misc" });
            LoginStatusText.Foreground = HexBrush("#F26D6D");
            LoginStatusText.Text = "Đăng nhập thất bại: " + FirstLine(ex.Message);
            HideOverlays();
            AddLog("error", "ui", $"Đăng nhập lỗi: {ex.Message}");
        }
        finally
        {
            _loggingIn = false;
            LoginBtn.IsEnabled = true;
            TfaSubmitBtn.IsEnabled = true;
        }
    }

    private static AccountState ParseAccount(JsonElement res, bool forceLoggedIn = false)
    {
        return new AccountState
        {
            LoggedIn = forceLoggedIn || Bool(res, "loggedIn"),
            Email = Str(res, "email"),
            FirstName = Str(res, "firstName"),
            LastName = Str(res, "lastName"),
            TeamId = Str(res, "teamId"),
            TeamName = Str(res, "teamName"),
            AnisetteUrl = Str(res, "anisetteUrl"),
            Teams = ParseTeams(res),
        };
    }

    private async Task LoadAccountAsync()
    {
        if (_engine == null || !_engine.IsRunning) return;
        try
        {
            var res = await _engine.CallAsync("account_info", null, 10000);
            if (Bool(res, "loggedIn"))
            {
                _account = ParseAccount(res);
                UpdateAccountUi();
            }
        }
        catch (EngineException ex)
        {
            AddLog("warn", "ui", "Không lấy được thông tin tài khoản: " + FirstLine(ex.Message));
        }
    }

    private void UpdateAccountUi()
    {
        var logged = _account?.LoggedIn == true;
        LoginForm.Visibility = logged ? Visibility.Collapsed : Visibility.Visible;
        LoggedInPanel.Visibility = logged ? Visibility.Visible : Visibility.Collapsed;
        if (logged && _account != null)
        {
            AccAvatarText.Text = _account.Initial;
            AccName.Text = _account.DisplayName;
            AccEmail.Text = _account.Email;
            var team = $"Team {_account.TeamId}";
            if (!string.IsNullOrEmpty(_account.TeamName)) team += $" · {_account.TeamName}";
            if (!string.IsNullOrEmpty(_account.AnisetteUrl)) team += $" · Anisette: {_account.AnisetteUrl}";
            AccTeam.Text = team;
            SideAvatar.Background = (Brush)FindResource("AccentSoft");
            SideAvatarText.Text = _account.Initial;
            SideAvatarText.Foreground = (Brush)FindResource("Accent");
            SideAccountEmail.Text = _account.DisplayName;
            SideAccountStatus.Text = _account.Email;
            HeaderAccountText.Text = _account.DisplayName;
        }
        else
        {
            SideAvatar.Background = HexBrush("#232838");
            SideAvatarText.Text = "?";
            SideAvatarText.Foreground = (Brush)FindResource("TextSecondary");
            SideAccountEmail.Text = "Chưa đăng nhập";
            SideAccountStatus.Text = "Apple ID";
            HeaderAccountText.Text = "Đăng nhập Apple ID";
        }
        UpdateTeamUi();
        UpdateActionAvailability();
    }

    private void Logout_Click(object sender, RoutedEventArgs e)
    {
        ShowConfirm("Đăng xuất Apple ID?", "Phiên đăng nhập sẽ bị xoá khỏi ứng dụng. Chứng chỉ và App ID trên tài khoản Apple vẫn được giữ nguyên.", "Đăng xuất", async () =>
        {
            await LogoutCoreAsync();
            LoginStatusText.Text = "";
            Toast("Đã đăng xuất.", "info");
        });
    }

    private void ResetAnisette_Click(object sender, RoutedEventArgs e)
    {
        ShowConfirm("Đặt lại trạng thái Anisette?", "Dữ liệu giả lập thiết bị Apple sẽ bị xoá và bạn cần đăng nhập lại Apple ID (có thể phải nhập lại mã 2FA).", "Đặt lại", async () =>
        {
            if (_engine == null || !_engine.IsRunning) return;
            try
            {
                await _engine.CallAsync("reset_anisette", null, 10000);
                await _engine.CallAsync("logout", null, 10000);
                _account = null;
                Certs.Clear();
                AppIds.Clear();
                UpdateAccountUi();
                UpdateCertsEmpty();
                UpdateAppIdsEmpty();
                AnisetteHint.Foreground = HexBrush("#2FD6A8");
                AnisetteHint.Text = "✓ Đã đặt lại trạng thái Anisette. Hãy đăng nhập lại Apple ID.";
                Toast("Đã đặt lại trạng thái Anisette.", "success");
            }
            catch (EngineException ex)
            {
                Toast("Đặt lại thất bại: " + FirstLine(ex.Message), "error");
            }
        });
    }

    // ============================================================ 2FA dialog

    /// Bumped every time the 2FA dialog is (re)shown so a late engine response
    /// cannot wipe an error that a newer two_factor event already displayed.
    private int _tfaSeq;

    private void OnTwoFactorRequested(JsonElement root)
    {
        var data = new Dictionary<string, object?>();
        if (root.TryGetProperty("params", out var pp)) data["params"] = pp.Clone();
        PushBridgeEvent("two_factor", data);
        Dispatcher.BeginInvoke(() => ShowTfa(root));
    }

    private void ShowTfa(JsonElement root)
    {
        _tfaSeq++;
        var p = root.TryGetProperty("params", out var pp) ? pp : default;
        var sms = p.ValueKind == JsonValueKind.Object && Bool(p, "sms");
        var unknown = p.ValueKind == JsonValueKind.Object && Bool(p, "unknown");
        var lastError = Str(p, "lastError");
        uint selectedId = 0;
        if (p.ValueKind == JsonValueKind.Object && p.TryGetProperty("selectedNumberId", out var sn) && sn.ValueKind == JsonValueKind.Number)
            selectedId = sn.GetUInt32();

        var numbers = new List<(uint Id, string Number)>();
        if (p.ValueKind == JsonValueKind.Object && p.TryGetProperty("numbers", out var arr) && arr.ValueKind == JsonValueKind.Array)
        {
            foreach (var n in arr.EnumerateArray())
            {
                var id = n.TryGetProperty("id", out var idp) && idp.ValueKind == JsonValueKind.Number ? idp.GetUInt32() : 0;
                numbers.Add((id, Str(n, "numberWithDialCode")));
            }
        }

        var selectedNumber = numbers.FirstOrDefault(x => x.Id == selectedId).Number;
        if (unknown)
            TfaDesc.Text = "Phương thức xác thực trước đó không thành công. Hãy chọn gửi mã tới thiết bị Apple hoặc số điện thoại bên dưới.";
        else if (sms)
            TfaDesc.Text = $"Nhập mã xác thực 6 chữ số được gửi qua SMS tới {(string.IsNullOrEmpty(selectedNumber) ? "số điện thoại tin cậy" : selectedNumber)}.";
        else
            TfaDesc.Text = "Nhập mã xác thực 6 chữ số hiển thị trên thiết bị Apple của bạn.";

        if (!string.IsNullOrWhiteSpace(lastError))
        {
            TfaError.Text = lastError;
            TfaError.Visibility = Visibility.Visible;
        }
        else
        {
            TfaError.Visibility = Visibility.Collapsed;
        }

        var others = numbers.Where(n => n.Id != selectedId || unknown || !sms)
            .Select(n => new TfaNumber { Id = n.Id, Label = "Gửi SMS tới " + n.Number }).ToList();
        TfaNumbersList.ItemsSource = others;
        TfaNumbersPanel.Visibility = others.Count > 0 ? Visibility.Visible : Visibility.Collapsed;

        TfaSubmitBtn.IsEnabled = true;
        TfaCodeBox.Text = "";
        OverlayHost.Visibility = Visibility.Visible;
        TfaDialog.Visibility = Visibility.Visible;
        Dispatcher.BeginInvoke(new Action(() => { TfaCodeBox.Focus(); Keyboard.Focus(TfaCodeBox); }), DispatcherPriority.Input);
    }

    private async void TfaSubmit_Click(object sender, RoutedEventArgs e) => await SubmitTfaCodeAsync();

    private async void TfaCodeBox_KeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Enter) await SubmitTfaCodeAsync();
    }

    private async Task SubmitTfaCodeAsync()
    {
        var code = TfaCodeBox.Text.Trim();
        if (code.Length < 6)
        {
            TfaError.Text = "Mã xác thực gồm 6 chữ số.";
            TfaError.Visibility = Visibility.Visible;
            return;
        }
        TfaSubmitBtn.IsEnabled = false;
        await SendTfaAsync("submit_code", code);
    }

    private async void TfaDevices_Click(object sender, RoutedEventArgs e)
        => await SendTfaAsync("send_to_devices");

    private async void TfaResend_Click(object sender, RoutedEventArgs e)
        => await SendTfaAsync("resend");

    private async void TfaAbort_Click(object sender, RoutedEventArgs e)
    {
        await SendTfaAsync("abort");
        HideOverlays();
    }

    private async void TfaSendSms_Click(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is TfaNumber n)
            await SendTfaAsync("send_sms", null, n.Id);
    }

    private async Task SendTfaAsync(string action, string? code = null, uint? numberId = null)
    {
        if (_engine == null) return;
        try
        {
            object payload = action switch
            {
                "submit_code" => new { action, code = code ?? "" },
                "send_sms" => new { action, numberId = numberId ?? 1u },
                _ => new { action },
            };
            var seq = _tfaSeq;
            await _engine.CallAsync("two_factor_response", payload, 15000);
            if (_tfaSeq != seq) return; // a newer two_factor event (e.g. wrong code error) already refreshed the dialog
            if (action == "submit_code")
            {
                TfaError.Visibility = Visibility.Collapsed;
                TfaDesc.Text = "Đang kiểm tra mã xác thực…";
            }
            else if (action == "send_sms")
            {
                TfaDesc.Text = "Đã yêu cầu gửi mã qua SMS. Vui lòng nhập mã khi nhận được.";
            }
        }
        catch (EngineException ex)
        {
            TfaError.Text = ex.Message;
            TfaError.Visibility = Visibility.Visible;
        }
    }

    // ============================================================ max certs dialog

    private void OnMaxCertsRequested(JsonElement root)
    {
        var data = new Dictionary<string, object?>();
        if (root.TryGetProperty("certs", out var cc)) data["certs"] = cc.Clone();
        PushBridgeEvent("max_certs", data);
        Dispatcher.BeginInvoke(() => ShowMaxCerts(root));
    }

    private void ShowMaxCerts(JsonElement root)
    {
        _maxCertItems.Clear();
        if (root.TryGetProperty("certs", out var arr) && arr.ValueKind == JsonValueKind.Array)
        {
            foreach (var c in arr.EnumerateArray())
            {
                var serial = Str(c, "serialNumber");
                _maxCertItems.Add(new MaxCertItem
                {
                    Name = string.IsNullOrEmpty(Str(c, "name")) ? "(Không tên)" : Str(c, "name"),
                    SerialNumber = serial,
                    Sub = $"Máy: {Str(c, "machineName")} · Serial: {ShortSerial(serial)}",
                });
            }
        }
        MaxCertsList.ItemsSource = null;
        MaxCertsList.ItemsSource = _maxCertItems;
        OverlayHost.Visibility = Visibility.Visible;
        MaxCertsDialog.Visibility = Visibility.Visible;
    }

    private async void MaxCertsConfirm_Click(object sender, RoutedEventArgs e)
    {
        var serials = _maxCertItems.Where(c => c.Selected && !string.IsNullOrEmpty(c.SerialNumber)).Select(c => c.SerialNumber).ToList();
        if (serials.Count == 0)
        {
            Toast("Hãy chọn ít nhất một chứng chỉ để thu hồi.", "warn");
            return;
        }
        await SendMaxCertsAsync(serials);
    }

    private async void MaxCertsCancel_Click(object sender, RoutedEventArgs e)
        => await SendMaxCertsAsync(null);

    private async Task SendMaxCertsAsync(List<string>? serials)
    {
        MaxCertsDialog.Visibility = Visibility.Collapsed;
        OverlayHost.Visibility = Visibility.Collapsed;
        if (_engine == null) return;
        try
        {
            await _engine.CallAsync("max_certs_response", new { serials }, 15000);
            if (serials != null) AddLog("info", "ui", $"Đã chọn thu hồi {serials.Count} chứng chỉ.");
        }
        catch (EngineException ex)
        {
            AddLog("warn", "ui", "Không gửi được phản hồi thu hồi chứng chỉ: " + FirstLine(ex.Message));
        }
    }

    // ============================================================ confirm dialog / overlays / toasts

    private void ShowConfirm(string title, string message, string okLabel, Action onOk)
    {
        ConfirmTitle.Text = title;
        ConfirmMessage.Text = message;
        ConfirmOkBtn.Content = okLabel;
        _confirmAction = onOk;
        OverlayHost.Visibility = Visibility.Visible;
        ConfirmDialog.Visibility = Visibility.Visible;
    }

    private void ConfirmOk_Click(object sender, RoutedEventArgs e)
    {
        var act = _confirmAction;
        _confirmAction = null;
        HideOverlays();
        act?.Invoke();
    }

    private void ConfirmCancel_Click(object sender, RoutedEventArgs e)
    {
        _confirmAction = null;
        HideOverlays();
    }

    private void HideOverlays()
    {
        TfaDialog.Visibility = Visibility.Collapsed;
        MaxCertsDialog.Visibility = Visibility.Collapsed;
        ConfirmDialog.Visibility = Visibility.Collapsed;
        OverlayHost.Visibility = Visibility.Collapsed;
    }

    private void Toast(string message, string kind = "info")
    {
        if (!Dispatcher.CheckAccess())
        {
            Dispatcher.BeginInvoke(() => Toast(message, kind));
            return;
        }
        var (bg, fg) = kind switch
        {
            "success" => ("#15332B", "#2FD6A8"),
            "error" => ("#3A1D24", "#F26D6D"),
            "warn" => ("#3A2E17", "#F5B84A"),
            _ => ("#1E2748", "#C7D2FF"),
        };
        var border = new Border
        {
            Background = HexBrush(bg),
            BorderBrush = HexBrush(fg),
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(10),
            Padding = new Thickness(14, 10, 14, 10),
            Margin = new Thickness(0, 8, 0, 0),
            MaxWidth = 440,
            Child = new TextBlock { Text = message, Foreground = HexBrush(fg), FontSize = 12.5, TextWrapping = TextWrapping.Wrap },
        };
        ToastHost.Children.Add(border);
        while (ToastHost.Children.Count > 4) ToastHost.Children.RemoveAt(0);
        var timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(kind == "error" ? 6 : 4) };
        timer.Tick += (_, _) =>
        {
            timer.Stop();
            ToastHost.Children.Remove(border);
        };
        timer.Start();
    }

    // ============================================================ library / install / refresh

    private void UpdateLibraryDerived()
    {
        var now = DateTime.Now;
        foreach (var app in Library) app.RefreshDerived(now);
        UpdateLibraryEmptyState();
        UpdateActionAvailability();
    }

    private void UpdateLibraryEmptyState()
    {
        AppsEmpty.Visibility = Library.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        AppsScroll.Visibility = Library.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
    }

    private void UpdateActionAvailability()
    {
        var logged = _account?.LoggedIn == true;
        var devOk = _selectedDevice?.Trusted == true;
        if (BtnInstall != null)
            BtnInstall.IsEnabled = !_installing && logged && devOk && _ipaMeta != null;
        if (BtnRefreshAll != null)
            BtnRefreshAll.IsEnabled = !_installing && logged && devOk && Library.Any(a => !a.Deactivated);

        if (InstallHint == null) return;
        if (_installing)
            InstallHint.Text = "Đang xử lý, vui lòng đợi…";
        else if (!logged)
            InstallHint.Text = "Bạn cần đăng nhập Apple ID trước khi cài đặt (vào mục Cài đặt).";
        else if (_selectedDevice == null)
            InstallHint.Text = "Chưa có iPhone nào được kết nối. Cắm cáp USB Lightning và bấm \"Tin cậy\" trên máy.";
        else if (!devOk)
            InstallHint.Text = "iPhone chưa được tin cậy. Mở khoá máy và bấm \"Tin cậy\" rồi thử lại.";
        else if (_ipaMeta == null)
            InstallHint.Text = "Chọn một file .ipa để bắt đầu. Ứng dụng sẽ được ký bằng Apple ID của bạn và cài qua USB.";
        else
            InstallHint.Text = $"Sẵn sàng cài {_ipaMeta.Name} lên {_selectedDevice.Name}. Ứng dụng sẽ hết hạn sau 7 ngày và có thể làm mới bất cứ lúc nào.";
    }

    private void UpdateIpaCard()
    {
        if (_ipaMeta == null || _ipaPath == null)
        {
            IpaCard.Visibility = Visibility.Collapsed;
            return;
        }
        IpaCard.Visibility = Visibility.Visible;
        IpaName.Text = _ipaMeta.Name;
        IpaBundle.Text = _ipaMeta.BundleId;
        IpaVersion.Text = "v" + (_ipaMeta.Version + (string.IsNullOrEmpty(_ipaMeta.Build) ? "" : $" ({_ipaMeta.Build})"));
        IpaSize.Text = FormatSize(_ipaMeta.SizeBytes);
        IpaMinOs.Text = string.IsNullOrEmpty(_ipaMeta.MinOs) ? "iOS ?" : $"iOS {_ipaMeta.MinOs}+";
        IpaLetter.Text = string.IsNullOrEmpty(_ipaMeta.Name) ? "?" : _ipaMeta.Name.Trim()[..1].ToUpperInvariant();
        IpaIconTile.Background = HexBrush(LibraryApp.PickColor(_ipaMeta.BundleId));
        if (!string.IsNullOrEmpty(_ipaMeta.IconBase64))
        {
            try
            {
                var bytes = Convert.FromBase64String(_ipaMeta.IconBase64);
                var bmp = new System.Windows.Media.Imaging.BitmapImage();
                bmp.BeginInit();
                bmp.CacheOption = System.Windows.Media.Imaging.BitmapCacheOption.OnLoad;
                bmp.StreamSource = new MemoryStream(bytes);
                bmp.EndInit();
                IpaIconImage.Source = bmp;
                IpaIconImage.Visibility = Visibility.Visible;
            }
            catch
            {
                IpaIconImage.Visibility = Visibility.Collapsed;
            }
        }
        else
        {
            IpaIconImage.Visibility = Visibility.Collapsed;
        }
    }

    private void DropZone_DragOver(object sender, DragEventArgs e)
    {
        e.Effects = e.Data.GetDataPresent(DataFormats.FileDrop) ? DragDropEffects.Copy : DragDropEffects.None;
        e.Handled = true;
    }

    private async void DropZone_Drop(object sender, DragEventArgs e)
    {
        if (e.Data.GetData(DataFormats.FileDrop) is string[] files && files.Length > 0)
        {
            var ipa = files.FirstOrDefault(f => f.EndsWith(".ipa", StringComparison.OrdinalIgnoreCase)) ?? files[0];
            await SelectIpaAsync(ipa);
        }
    }

    private async void DropZone_Click(object sender, RoutedEventArgs e)
    {
        if (_installing) return;
        var dlg = new OpenFileDialog
        {
            Title = "Chọn file IPA",
            Filter = "Ứng dụng iOS (*.ipa)|*.ipa|Tất cả file (*.*)|*.*",
            CheckFileExists = true,
        };
        if (dlg.ShowDialog(this) == true) await SelectIpaAsync(dlg.FileName);
    }

    private async Task SelectIpaAsync(string path)
    {
        if (_installing) return;
        if (!File.Exists(path))
        {
            ShowInstallError("invalid_ipa", "Không tìm thấy file: " + path);
            return;
        }
        if (!path.EndsWith(".ipa", StringComparison.OrdinalIgnoreCase))
        {
            ShowInstallError("invalid_ipa", "File phải có đuôi .ipa.");
            return;
        }
        if (_engine == null || !_engine.IsRunning)
        {
            Toast("Engine chưa chạy.", "error");
            return;
        }
        try
        {
            var res = await _engine.CallAsync("inspect_ipa", new { path }, 30000);
            _ipaMeta = new IpaMeta
            {
                BundleId = Str(res, "bundleId"),
                Name = Str(res, "name"),
                Version = Str(res, "version"),
                Build = Str(res, "build"),
                MinOs = Str(res, "minOs"),
                SizeBytes = res.TryGetProperty("sizeBytes", out var sb) && sb.TryGetInt64(out var n) ? n : 0,
                IconBase64 = Str(res, "iconBase64"),
            };
            _ipaPath = path;
            UpdateIpaCard();
            InstallResult.Visibility = Visibility.Collapsed;
            InstallProgressCard.Visibility = Visibility.Collapsed;
            UpdateActionAvailability();
            AddLog("info", "ui", $"Đã chọn IPA: {_ipaMeta.Name} ({_ipaMeta.BundleId}) v{_ipaMeta.Version}");
        }
        catch (EngineException ex)
        {
            _ipaMeta = null;
            _ipaPath = null;
            UpdateIpaCard();
            ShowInstallError(ex.Kind, ex.Message);
            Toast("File IPA không hợp lệ.", "error");
        }
    }

    private async void InstallIpa_Click(object sender, RoutedEventArgs e)
    {
        if (_ipaPath == null) return;
        await RunInstallAsync(_ipaPath, null);
    }

    private void ShowInstallProgress(bool visible)
    {
        InstallProgressCard.Visibility = visible ? Visibility.Visible : Visibility.Collapsed;
        if (visible)
        {
            InstallProgressBar.Value = 0;
            InstallPercentText.Text = "0%";
            InstallResult.Visibility = Visibility.Collapsed;
            SetSteps("prepare");
        }
    }

    private void SetSteps(string phase)
    {
        var muted = (Brush)FindResource("TextMuted");
        var accent = (Brush)FindResource("Accent");
        var mint = HexBrush("#2FD6A8");
        var order = new[] { "prepare", "sign", "upload", "installing", "done" };
        int cur = Array.IndexOf(order, phase);
        void Set(TextBlock tb, string key)
        {
            int idx = Array.IndexOf(order, key);
            tb.Foreground = idx < cur ? mint : idx == cur ? accent : muted;
            tb.FontWeight = idx == cur ? FontWeights.SemiBold : FontWeights.Normal;
        }
        Set(StepPrepare, "prepare");
        Set(StepSign, "sign");
        Set(StepUpload, "upload");
        Set(StepInstall, "installing");
    }

    private void OnEngineProgress(string op, string phase, double value)
    {
        Dispatcher.BeginInvoke(() =>
        {
            if (op != "install") return;
            value = Math.Clamp(value, 0, 1);
            PushBridgeProgress(phase, value);
            OnSourceRowProgress(phase, value);
            if (_installTarget != null)
            {
                _installTarget.Progress = value;
                _installTarget.BusyText = StageLabel(phase, value);
                return;
            }
            if (_quickInstalling && InstallProgressCard.Visibility == Visibility.Visible && phase == "prepare") return;
            InstallProgressCard.Visibility = Visibility.Visible;
            InstallProgressBar.Value = value;
            InstallPercentText.Text = $"{(int)(value * 100)}%";
            InstallStageText.Text = StageLabel(phase, value);
            SetSteps(phase);
        });
    }

    private void ShowInstallError(string kind, string message)
    {
        InstallProgressCard.Visibility = Visibility.Collapsed;
        InstallResult.Visibility = Visibility.Visible;
        InstallResult.Background = HexBrush("#2A171D");
        InstallResult.BorderBrush = HexBrush("#5A2A34");
        InstallResultTitle.Foreground = HexBrush("#F26D6D");
        InstallResultTitle.Text = "Cài đặt thất bại";
        InstallResultText.Text = message.Trim();
        InstallResultSuggest.Foreground = (Brush)FindResource("TextSecondary");
        InstallResultSuggest.Text = "Gợi ý:\n• " + string.Join("\n• ", SuggestionsFor(kind));
        InstallResultSuggest.Visibility = Visibility.Visible;
    }

    private void ShowInstallSuccess(LibraryApp app)
    {
        InstallResult.Visibility = Visibility.Visible;
        InstallResult.Background = HexBrush("#15332B");
        InstallResult.BorderBrush = HexBrush("#1F5A48");
        InstallResultTitle.Foreground = HexBrush("#2FD6A8");
        InstallResultTitle.Text = "Cài đặt thành công!";
        var exp = app.ExpiresAt?.ToLocalTime().ToString("HH:mm dd/MM/yyyy") ?? "—";
        InstallResultText.Text = $"{app.Name} v{app.Version} đã được cài lên {_selectedDevice?.Name ?? "iPhone"}.\nHồ sơ: {app.ProfileName}\nHạn sử dụng: {exp} — bạn có thể làm mới bất cứ lúc nào trong mục Ứng dụng.";
        InstallResultSuggest.Visibility = Visibility.Collapsed;
    }

    private LibraryApp ApplyInstallResult(JsonElement res, string path, LibraryApp? target)
    {
        var bundleId = Str(res, "bundleId");
        var now = DateTime.UtcNow;
        var expiresRaw = Str(res, "expiresAt");
        var expires = DateTime.TryParse(expiresRaw, CultureInfo.InvariantCulture, DateTimeStyles.AdjustToUniversal | DateTimeStyles.AssumeUniversal, out var dt)
            ? dt
            : now.AddDays(7);
        var app = target ?? Library.FirstOrDefault(a => a.BundleId == bundleId || string.Equals(a.IpaPath, path, StringComparison.OrdinalIgnoreCase));
        if (app == null)
        {
            app = new LibraryApp { BundleId = bundleId, IpaPath = path, Color = LibraryApp.PickColor(bundleId) };
            Library.Add(app);
        }
        // Reinstalling from a backup copy can report a filename-derived identity (mock engine);
        // keep the library identity when the bundle id does not actually match the stored app.
        var orig = Str(res, "originalBundleId");
        var keepIdentity = target != null && !string.IsNullOrEmpty(target.OriginalBundleId) && !string.IsNullOrEmpty(orig) && orig != target.OriginalBundleId;
        if (!keepIdentity)
        {
            app.BundleId = bundleId;
            if (!string.IsNullOrEmpty(orig)) app.OriginalBundleId = orig;
            app.Name = Str(res, "name");
            app.Version = Str(res, "version");
        }
        app.IpaPath = path;
        app.ProfileName = Str(res, "profileName");
        app.InstalledAt = now;
        app.ExpiresAt = expires;
        app.Deactivated = false;
        var icon = Str(res, "iconBase64");
        if (!string.IsNullOrEmpty(icon)) app.IconBase64 = icon;
        app.SetDeviceConnected(true);
        app.IsInstalledOnDevice = true;
        app.RefreshDerived(DateTime.Now);
        UpdateLibraryEmptyState();
        return app;
    }

    private async Task<bool> RunInstallAsync(string path, LibraryApp? target)
    {
        if (_installing)
        {
            Toast("Đang có một tác vụ cài đặt khác chạy, vui lòng đợi.", "warn");
            return false;
        }
        if (_account?.LoggedIn != true)
        {
            Toast("Bạn cần đăng nhập Apple ID trước.", "warn");
            ShowPage("settings");
            return false;
        }
        var dev = _selectedDevice;
        if (dev == null || !dev.Trusted)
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
        if (string.IsNullOrEmpty(path) || !File.Exists(path))
        {
            var msg = $"Không tìm thấy file IPA: {path}";
            AddLog("error", "ui", msg);
            if (target != null)
            {
                Toast($"Không tìm thấy file IPA gốc của {target.Name}. Hãy xoá khỏi thư viện và cài lại từ file IPA.", "error");
            }
            else
            {
                ShowInstallError("invalid_ipa", msg);
            }
            return false;
        }

        _installing = true;
        _installTarget = target;
        var wasDeactivated = target?.Deactivated == true;
        UpdateActionAvailability();

        if (target != null)
        {
            target.IsBusy = true;
            target.Progress = 0;
            target.BusyText = wasDeactivated ? "Đang bật lại ứng dụng…" : "Đang chuẩn bị…";
        }
        else
        {
            ShowInstallProgress(true);
            InstallStageText.Text = StageLabel("prepare", 0.02);
        }

        try
        {
            var res = await _engine.CallAsync("install_ipa", new { udid = dev.Udid, path, increasedMemoryLimit = true }, 900000);
            var app = ApplyInstallResult(res, path, target);
            if (target == null)
            {
                SetSteps("done");
                InstallProgressBar.Value = 1;
                InstallPercentText.Text = "100%";
                InstallStageText.Text = StageLabel("done", 1);
                ShowInstallSuccess(app);
                Toast($"Đã cài {app.Name} lên iPhone.", "success");
            }
            else
            {
                var exp = app.ExpiresAt?.ToLocalTime().ToString("HH:mm dd/MM/yyyy") ?? "—";
                if (wasDeactivated) Toast($"Đã bật lại {app.Name}. Hạn mới: {exp}.", "success");
                else Toast($"Đã làm mới {app.Name}. Hạn mới: {exp}.", "success");
            }
            _installedOnDevice ??= new HashSet<string>(StringComparer.Ordinal);
            _installedOnDevice.Add(app.BundleId);
            app.IsInstalledOnDevice = true;
            Store.SaveLibrary(Library);
            PushBridgeEvent("install_done", new() { ["ok"] = true, ["name"] = app.Name, ["bundleId"] = app.BundleId, ["refresh"] = target != null, ["activate"] = wasDeactivated });
            PushBridgeEvent("state_changed", new() { ["reason"] = "install" });
            OnInstallCompletedHook();
            return true;
        }
        catch (EngineException ex)
        {
            AddLog("error", "ui", $"Cài đặt thất bại: {ex.Message}");
            PushBridgeEvent("install_done", new() { ["ok"] = false, ["error"] = FirstLine(ex.Message), ["kind"] = ex.Kind, ["refresh"] = target != null, ["activate"] = wasDeactivated });
            if (target != null)
            {
                Toast(wasDeactivated ? $"Bật lại {target.Name} thất bại: {FirstLine(ex.Message)}" : $"Làm mới {target.Name} thất bại: {FirstLine(ex.Message)}", "error");
            }
            else
            {
                ShowInstallError(ex.Kind, ex.Message);
                Toast("Cài đặt thất bại: " + FirstLine(ex.Message), "error");
            }
            return false;
        }
        catch (Exception ex)
        {
            AddLog("error", "ui", "Lỗi không mong đợi khi cài đặt: " + ex.Message);
            if (target == null) ShowInstallError("misc", ex.Message);
            Toast("Có lỗi xảy ra: " + FirstLine(ex.Message), "error");
            return false;
        }
        finally
        {
            _installing = false;
            _installTarget = null;
            if (target != null)
            {
                target.IsBusy = false;
                target.BusyText = "";
                target.Progress = 0;
            }
            UpdateActionAvailability();
        }
    }

    private async void RefreshApp_Click(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is LibraryApp app) await RefreshSingleAsync(app);
    }

    private async Task RefreshSingleAsync(LibraryApp app)
    {
        if (_installing)
        {
            Toast("Đang có tác vụ cài đặt khác chạy, vui lòng đợi.", "warn");
            return;
        }
        if (string.IsNullOrEmpty(app.IpaPath) || !File.Exists(app.IpaPath))
        {
            Toast($"Không tìm thấy file IPA gốc của {app.Name}. Hãy xoá khỏi thư viện và cài lại từ file IPA.", "error");
            AddLog("error", "ui", $"Không tìm thấy IPA gốc: {app.IpaPath}");
            return;
        }
        AddLog("info", "ui", $"Làm mới {app.Name} ({app.BundleId})…");
        await RunInstallAsync(app.IpaPath, app);
    }

    private async void RefreshAll_Click(object sender, RoutedEventArgs e) => await RefreshAllAsync();

    private async Task RefreshAllAsync()
    {
        if (_installing || _refreshingAll) return;
        if (_account?.LoggedIn != true) { Toast("Bạn cần đăng nhập Apple ID trước.", "warn"); ShowPage("settings"); return; }
        if (_selectedDevice?.Trusted != true) { Toast("Chưa có iPhone nào được kết nối.", "warn"); return; }
        if (Library.Count == 0) return;
        _refreshingAll = true;
        BtnRefreshAll.IsEnabled = false;
        int ok = 0, fail = 0;
        try
        {
            foreach (var app in Library.ToList())
            {
                if (app.Deactivated) continue; // deactivated apps stay off until activated again
                if (string.IsNullOrEmpty(app.IpaPath) || !File.Exists(app.IpaPath))
                {
                    fail++;
                    AddLog("warn", "ui", $"Bỏ qua {app.Name}: không tìm thấy IPA gốc.");
                    continue;
                }
                var success = await RunInstallAsync(app.IpaPath, app);
                if (success) ok++; else fail++;
            }
            if (ok == 0 && fail == 0) Toast("Không có ứng dụng nào đang bật để làm mới.", "info");
            else Toast(fail == 0 ? $"Đã làm mới {ok} ứng dụng." : $"Đã làm mới {ok}, thất bại {fail} ứng dụng.", fail == 0 ? "success" : "warn");
        }
        finally
        {
            _refreshingAll = false;
            UpdateActionAvailability();
        }
    }

    private void UninstallApp_Click(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is not LibraryApp app) return;
        if (_selectedDevice?.Trusted != true)
        {
            Toast("Chưa có iPhone nào được kết nối.", "warn");
            return;
        }
        ShowConfirm($"Gỡ {app.Name} khỏi iPhone?", "Ứng dụng sẽ bị xoá khỏi thiết bị nhưng vẫn còn trong thư viện để cài lại sau.", "Gỡ khỏi máy", async () => await UninstallAsync(app));
    }

    private async Task UninstallAsync(LibraryApp app)
    {
        var dev = _selectedDevice;
        if (dev == null || _engine == null || !_engine.IsRunning) return;
        try
        {
            if (!app.Deactivated && app.IsInstalledOnDevice != false)
                await _engine.CallAsync("uninstall_app", new { udid = dev.Udid, bundleId = app.BundleId }, 60000);
            app.IsInstalledOnDevice = false;
            _installedOnDevice?.Remove(app.BundleId);
            AddLog("info", "ui", $"Đã gỡ {app.Name} khỏi iPhone.");
            Toast($"Đã gỡ {app.Name} khỏi iPhone.", "success");
        }
        catch (EngineException ex)
        {
            AddLog("error", "ui", $"Gỡ ứng dụng thất bại: {ex.Message}");
            Toast("Gỡ thất bại: " + FirstLine(ex.Message), "error");
        }
    }

    private void RemoveApp_Click(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is not LibraryApp app) return;
        ShowConfirm($"Xoá {app.Name} khỏi thư viện?", "Ứng dụng trên iPhone (nếu có) sẽ không bị ảnh hưởng. Bản sao lưu IPA trong thư viện cũng sẽ bị xoá — bạn sẽ cần chọn lại file IPA nếu muốn cài hoặc làm mới sau này.", "Xoá khỏi thư viện", () =>
        {
            DeleteBackup(app);
            Library.Remove(app);
            Store.SaveLibrary(Library);
            UpdateLibraryDerived();
            Toast($"Đã xoá {app.Name} khỏi thư viện.", "info");
        });
    }

    private void AutoRefresh_Changed(object sender, RoutedEventArgs e)
    {
        if (_suppressAutoRefreshEvent) return;
        // Use the switch that actually fired: the other one may still hold the old value.
        var on = sender is CheckBox cb && cb.IsChecked == true;
        _settings.AutoRefresh = on;
        Store.SaveSettings(_settings);
        _suppressAutoRefreshEvent = true;
        AutoRefreshSwitch.IsChecked = on;
        AutoRefreshSwitch2.IsChecked = on;
        _suppressAutoRefreshEvent = false;
    }

    private void OnClockTick()
    {
        UpdateLibraryDerived();
        _installedTickCounter++;
        if (_installedTickCounter % 2 == 0 && _selectedDevice?.Trusted == true && !_installing)
            _ = RefreshInstalledAppsAsync();
    }

    private async Task AutoRefreshTickAsync()
    {
        if (!_settings.AutoRefresh || _installing || _loggingIn || _refreshingAll) return;
        if (_account?.LoggedIn != true || _selectedDevice?.Trusted != true) return;
        if (_engine == null || !_engine.IsRunning) return;
        var now = DateTime.Now;
        var due = Library.FirstOrDefault(a => !a.IsBusy
            && !a.Deactivated
            && a.ExpiresAt != null
            && a.ExpiresAt.Value - now < TimeSpan.FromHours(24)
            && !string.IsNullOrEmpty(a.IpaPath) && File.Exists(a.IpaPath));
        if (due == null) return;
        AddLog("info", "ui", $"Tự động làm mới {due.Name} (còn {(due.ExpiresAt!.Value - now).TotalHours:0.0} giờ)…");
        await RunInstallAsync(due.IpaPath, due);
    }

    private async void QuickSideStore_Click(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is string variant) await QuickInstallAsync(variant);
    }

    private async Task QuickInstallAsync(string variant)
    {
        if (_installing) return;
        if (_account?.LoggedIn != true)
        {
            Toast("Bạn cần đăng nhập Apple ID trước.", "warn");
            ShowPage("settings");
            return;
        }
        if (_selectedDevice?.Trusted != true)
        {
            Toast("Chưa có iPhone nào được kết nối.", "warn");
            return;
        }
        var (url, fileName) = variant switch
        {
            "sidestore" => ("https://github.com/SideStore/SideStore/releases/latest/download/SideStore.ipa", "SideStore.ipa"),
            "livecontainer_only" => ("https://github.com/LiveContainer/LiveContainer/releases/latest/download/LiveContainer.ipa", "LiveContainer.ipa"),
            _ => ("https://github.com/LiveContainer/LiveContainer/releases/latest/download/LiveContainer+SideStore.ipa", "LiveContainer+SideStore.ipa"),
        };
        var cacheDir = Path.Combine(App.DataDir, "cache");
        Directory.CreateDirectory(cacheDir);
        var dest = Path.Combine(cacheDir, fileName);
        _quickInstalling = true;
        try
        {
            if (!App.MockMode)
            {
                ShowInstallProgress(true);
                InstallStageText.Text = $"Đang tải {fileName}…";
                using var http = new System.Net.Http.HttpClient { Timeout = TimeSpan.FromMinutes(10) };
                using var resp = await http.GetAsync(url, System.Net.Http.HttpCompletionOption.ResponseHeadersRead);
                resp.EnsureSuccessStatusCode();
                var total = resp.Content.Headers.ContentLength ?? -1;
                await using (var fs = File.Create(dest))
                await using (var stream = await resp.Content.ReadAsStreamAsync())
                {
                    var buffer = new byte[81920];
                    long read = 0;
                    int n;
                    var last = DateTime.MinValue;
                    while ((n = await stream.ReadAsync(buffer)) > 0)
                    {
                        await fs.WriteAsync(buffer.AsMemory(0, n));
                        read += n;
                        if ((DateTime.UtcNow - last).TotalMilliseconds > 120)
                        {
                            last = DateTime.UtcNow;
                            var pct = total > 0 ? (double)read / total : 0;
                            InstallStageText.Text = $"Đang tải {fileName}… {(total > 0 ? (pct * 100).ToString("0") + "%" : (read / 1048576.0).ToString("0.0") + " MB")}";
                            InstallProgressBar.Value = total > 0 ? pct * 0.4 : 0.2;
                            InstallPercentText.Text = total > 0 ? (pct * 100).ToString("0") + "%" : "";
                        }
                    }
                    AddLog("info", "ui", $"Đã tải {fileName} ({read / 1048576.0:0.0} MB)");
                }
            }
            else
            {
                if (!File.Exists(dest)) await File.WriteAllBytesAsync(dest, new byte[1024]);
            }
            InstallProgressCard.Visibility = Visibility.Collapsed;
            await SelectIpaAsync(dest);
            if (_ipaPath != null) await RunInstallAsync(_ipaPath, null);
        }
        catch (Exception ex)
        {
            AddLog("error", "ui", $"Tải {fileName} thất bại: {ex.Message}");
            ShowInstallError("download", ex.Message);
            Toast("Tải SideStore thất bại. " + FirstLine(ex.Message), "error");
        }
        finally
        {
            _quickInstalling = false;
        }
    }

    // ============================================================ certificates

    private void UpdateCertsEmpty()
    {
        var logged = _account?.LoggedIn == true;
        if (!logged)
        {
            CertsEmptyText.Text = "Đăng nhập Apple ID để xem chứng chỉ.";
            CertsEmpty.Visibility = Visibility.Visible;
        }
        else if (Certs.Count == 0)
        {
            CertsEmptyText.Text = "Chưa có chứng chỉ nào. Chứng chỉ sẽ được tạo tự động khi bạn cài IPA lần đầu.";
            CertsEmpty.Visibility = Visibility.Visible;
        }
        else
        {
            CertsEmpty.Visibility = Visibility.Collapsed;
        }
    }

    private async Task LoadCertsAsync()
    {
        if (_account?.LoggedIn != true)
        {
            Certs.Clear();
            UpdateCertsEmpty();
            return;
        }
        if (_engine == null || !_engine.IsRunning) return;
        try
        {
            var res = await _engine.CallAsync("list_certs", null, 30000);
            Certs.Clear();
            if (res.TryGetProperty("certs", out var arr) && arr.ValueKind == JsonValueKind.Array)
            {
                foreach (var c in arr.EnumerateArray())
                {
                    Certs.Add(new CertInfo
                    {
                        Name = Str(c, "name"),
                        MachineName = Str(c, "machineName"),
                        SerialNumber = Str(c, "serialNumber"),
                        CertificateId = Str(c, "certificateId"),
                        Status = Str(c, "status"),
                        ExpirationDate = Str(c, "expirationDate"),
                    });
                }
            }
            CertsInfo.Text = Certs.Count == 0
                ? "Không có chứng chỉ phát triển nào."
                : $"{Certs.Count} chứng chỉ · tài khoản miễn phí tối đa 3 chứng chỉ";
            UpdateCertsEmpty();
        }
        catch (EngineException ex)
        {
            AddLog("warn", "ui", $"Không tải được chứng chỉ: {FirstLine(ex.Message)}");
            CertsInfo.Text = "Không tải được chứng chỉ: " + FirstLine(ex.Message);
            UpdateCertsEmpty();
        }
    }

    private async void RefreshCerts_Click(object sender, RoutedEventArgs e) => await LoadCertsAsync();

    private void RevokeCert_Click(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is not CertInfo cert) return;
        ShowConfirm($"Thu hồi chứng chỉ \"{cert.Name}\"?", "Mọi ứng dụng được ký bằng chứng chỉ này sẽ ngừng hoạt động cho tới khi được ký lại. Hành động này không thể hoàn tác.", "Thu hồi", async () =>
        {
            if (_engine == null || !_engine.IsRunning) return;
            try
            {
                await _engine.CallAsync("revoke_cert", new { serialNumber = cert.SerialNumber }, 30000);
                Toast("Đã thu hồi chứng chỉ.", "success");
                await LoadCertsAsync();
            }
            catch (EngineException ex)
            {
                AddLog("error", "ui", $"Thu hồi chứng chỉ thất bại: {ex.Message}");
                Toast("Thu hồi thất bại: " + FirstLine(ex.Message), "error");
            }
        });
    }

    // ============================================================ app ids

    private void UpdateAppIdsEmpty()
    {
        var logged = _account?.LoggedIn == true;
        if (!logged)
        {
            AppIdsEmptyText.Text = "Đăng nhập Apple ID để xem App ID.";
            AppIdsEmpty.Visibility = Visibility.Visible;
            AppIdsInfo.Text = "App ID đã đăng ký.";
            AppIdsQuotaBar.Value = 0;
            AppIdsQuotaBar.Maximum = 10;
        }
        else if (AppIds.Count == 0)
        {
            AppIdsEmptyText.Text = "Chưa có App ID nào. App ID được tạo tự động khi bạn cài IPA.";
            AppIdsEmpty.Visibility = Visibility.Visible;
        }
        else
        {
            AppIdsEmpty.Visibility = Visibility.Collapsed;
        }
    }

    private async Task LoadAppIdsAsync()
    {
        if (_account?.LoggedIn != true)
        {
            AppIds.Clear();
            UpdateAppIdsEmpty();
            return;
        }
        if (_engine == null || !_engine.IsRunning) return;
        try
        {
            var res = await _engine.CallAsync("list_app_ids", null, 30000);
            AppIds.Clear();
            if (res.TryGetProperty("appIds", out var arr) && arr.ValueKind == JsonValueKind.Array)
            {
                foreach (var a in arr.EnumerateArray())
                {
                    AppIds.Add(new AppIdInfo
                    {
                        AppIdId = Str(a, "appIdId"),
                        Identifier = Str(a, "identifier"),
                        Name = Str(a, "name"),
                        ExpirationDate = Str(a, "expirationDate"),
                    });
                }
            }
            var max = res.TryGetProperty("maxQuantity", out var mq) && mq.ValueKind == JsonValueKind.Number && mq.TryGetInt32(out var m) && m > 0 ? m : 10;
            AppIdsInfo.Text = $"{AppIds.Count} / {max} App ID đã dùng";
            AppIdsQuotaBar.Maximum = max;
            AppIdsQuotaBar.Value = AppIds.Count;
            UpdateAppIdsEmpty();
        }
        catch (EngineException ex)
        {
            AddLog("warn", "ui", $"Không tải được App ID: {FirstLine(ex.Message)}");
            AppIdsInfo.Text = "Không tải được App ID: " + FirstLine(ex.Message);
            UpdateAppIdsEmpty();
        }
    }

    private async void RefreshAppIds_Click(object sender, RoutedEventArgs e) => await LoadAppIdsAsync();

    private void DeleteAppId_Click(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is not AppIdInfo appId) return;
        ShowConfirm($"Xoá App ID \"{appId.Identifier}\"?", "Các ứng dụng đang dùng App ID này sẽ không thể làm mới cho tới khi được cài lại (App ID mới sẽ được tạo).", "Xoá App ID", async () =>
        {
            if (_engine == null || !_engine.IsRunning) return;
            try
            {
                await _engine.CallAsync("delete_app_id", new { appIdId = appId.AppIdId }, 30000);
                Toast("Đã xoá App ID.", "success");
                await LoadAppIdsAsync();
            }
            catch (EngineException ex)
            {
                AddLog("error", "ui", $"Xoá App ID thất bại: {ex.Message}");
                Toast("Xoá thất bại: " + FirstLine(ex.Message), "error");
            }
        });
    }

    // ============================================================ logs page

    private void InitLogLevels()
    {
        _suppressLogFilter = true;
        LogFilterCombo.ItemsSource = _logLevels;
        LogFilterCombo.SelectedIndex = 0;
        _suppressLogFilter = false;
    }

    private void LogFilter_Changed(object sender, SelectionChangedEventArgs e)
    {
        if (_suppressLogFilter) return;
        if (LogFilterCombo.SelectedItem is not AnisetteOption opt) return;
        _logFilter = opt.Url;
        Logs.Clear();
        foreach (var line in _allLogs.Where(MatchesFilter)) Logs.Add(line);
        if (_page == "logs") Dispatcher.BeginInvoke(new Action(() => LogScroll.ScrollToEnd()), DispatcherPriority.Background);
    }

    private void CopyLogs_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            var sb = new StringBuilder();
            foreach (var l in Logs) sb.AppendLine($"{l.Time} [{l.LevelLabel}] {l.Message}");
            Clipboard.SetText(sb.ToString());
            Toast("Đã sao chép nhật ký vào clipboard.", "info");
        }
        catch (Exception ex)
        {
            Toast("Không sao chép được: " + ex.Message, "error");
        }
    }

    private void OpenLogsFolder_Click(object sender, RoutedEventArgs e)
    {
        try { Process.Start("explorer.exe", Path.Combine(App.DataDir, "logs")); }
        catch (Exception ex) { Toast("Không mở được thư mục: " + ex.Message, "error"); }
    }

    private void ClearLogs_Click(object sender, RoutedEventArgs e)
    {
        _allLogs.Clear();
        Logs.Clear();
    }

    // ============================================================ settings misc

    private void OpenDataDir_Click(object sender, RoutedEventArgs e)
    {
        try { Process.Start("explorer.exe", App.DataDir); }
        catch (Exception ex) { Toast("Không mở được thư mục: " + ex.Message, "error"); }
    }

    private async void RestartEngine_Click(object sender, RoutedEventArgs e)
    {
        AddLog("info", "ui", "Đang khởi động lại engine…");
        await StartEngineAsync();
        await RefreshDevicesAsync(false);
        await LoadAccountAsync();
        Toast("Đã khởi động lại engine.", "success");
    }
}
