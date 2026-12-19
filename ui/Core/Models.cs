using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace HoshinoSideload;

public sealed class DeviceInfo
{
    public string Udid { get; set; } = "";
    public string Name { get; set; } = "";
    public string ProductType { get; set; } = "";
    public string ProductVersion { get; set; } = "";
    public string ConnectionType { get; set; } = "USB";
    public string SerialNumber { get; set; } = "";
    public long DeviceId { get; set; }
    public int Battery { get; set; } = -1;
    public bool Trusted { get; set; } = true;

    public string Display => Trusted ? $"{Name} · iOS {ProductVersion}" : $"{Name} (chưa tin cậy)";
    public string ModelName => DeviceNames.Friendly(ProductType);
    public string BatteryText => Battery >= 0 ? $"{Battery}%" : "—";
    public string ConnectionLabel => ConnectionType switch
    {
        "USB" => "USB (cáp Lightning)",
        "Network" => "Wi-Fi (không dây)",
        _ => ConnectionType,
    };
    public string Signature => $"{Udid}|{Name}|{ProductVersion}|{Battery}|{Trusted}|{ConnectionType}";

    public static DeviceInfo FromJson(JsonElement d)
    {
        static string S(JsonElement e, string k) => e.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() ?? "" : "";
        static int I(JsonElement e, string k) => e.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.Number && v.TryGetInt32(out var n) ? n : -1;
        return new DeviceInfo
        {
            Udid = S(d, "udid"),
            Name = S(d, "name"),
            ProductType = S(d, "productType"),
            ProductVersion = S(d, "productVersion"),
            ConnectionType = string.IsNullOrEmpty(S(d, "connectionType")) ? "USB" : S(d, "connectionType"),
            SerialNumber = S(d, "serialNumber"),
            DeviceId = d.TryGetProperty("deviceId", out var id) && id.TryGetInt64(out var n) ? n : 0,
            Battery = I(d, "battery"),
            Trusted = d.TryGetProperty("trusted", out var t) && t.ValueKind == JsonValueKind.True,
        };
    }
}

public static class DeviceNames
{
    private static readonly Dictionary<string, string> Map = new()
    {
        ["iPhone15,3"] = "iPhone 14 Pro Max", ["iPhone15,2"] = "iPhone 14 Pro",
        ["iPhone15,4"] = "iPhone 15", ["iPhone15,5"] = "iPhone 15 Plus",
        ["iPhone16,1"] = "iPhone 15 Pro", ["iPhone16,2"] = "iPhone 15 Pro Max",
        ["iPhone17,1"] = "iPhone 16 Pro", ["iPhone17,2"] = "iPhone 16 Pro Max",
        ["iPhone17,3"] = "iPhone 16", ["iPhone17,4"] = "iPhone 16 Plus", ["iPhone17,5"] = "iPhone 16e",
        ["iPhone18,1"] = "iPhone 17 Pro", ["iPhone18,2"] = "iPhone 17 Pro Max",
        ["iPhone18,3"] = "iPhone 17", ["iPhone18,4"] = "iPhone Air",
        ["iPhone14,7"] = "iPhone 14", ["iPhone14,8"] = "iPhone 14 Plus",
        ["iPhone14,2"] = "iPhone 13 Pro", ["iPhone14,3"] = "iPhone 13 Pro Max",
        ["iPhone14,4"] = "iPhone 13 mini", ["iPhone14,5"] = "iPhone 13",
        ["iPhone14,6"] = "iPhone SE (3)",
        ["iPhone13,1"] = "iPhone 12 mini", ["iPhone13,2"] = "iPhone 12",
        ["iPhone13,3"] = "iPhone 12 Pro", ["iPhone13,4"] = "iPhone 12 Pro Max",
        ["iPhone12,1"] = "iPhone 11", ["iPhone12,3"] = "iPhone 11 Pro", ["iPhone12,5"] = "iPhone 11 Pro Max",
        ["iPhone12,8"] = "iPhone SE (2)",
        ["iPhone11,2"] = "iPhone XS", ["iPhone11,4"] = "iPhone XS Max", ["iPhone11,6"] = "iPhone XS Max",
        ["iPhone11,8"] = "iPhone XR", ["iPhone10,3"] = "iPhone X", ["iPhone10,6"] = "iPhone X",
        ["iPhone10,1"] = "iPhone 8", ["iPhone10,4"] = "iPhone 8",
        ["iPhone10,2"] = "iPhone 8 Plus", ["iPhone10,5"] = "iPhone 8 Plus",
        ["iPad13,4"] = "iPad Pro 11 (M1)", ["iPad13,5"] = "iPad Pro 11 (M1)",
        ["iPad13,8"] = "iPad Pro 12.9 (M1)", ["iPad13,9"] = "iPad Pro 12.9 (M1)",
        ["iPad14,3"] = "iPad Pro 11 (M2)", ["iPad14,4"] = "iPad Pro 11 (M2)",
        ["iPad14,5"] = "iPad Pro 12.9 (M2)", ["iPad14,6"] = "iPad Pro 12.9 (M2)",
        ["iPad8,9"] = "iPad Pro 11", ["iPad8,10"] = "iPad Pro 11", ["iPad8,11"] = "iPad Pro 12.9", ["iPad8,12"] = "iPad Pro 12.9",
        ["iPad13,1"] = "iPad Air (4)", ["iPad13,2"] = "iPad Air (4)", ["iPad13,16"] = "iPad Air (5)", ["iPad13,17"] = "iPad Air (5)",
        ["iPad14,8"] = "iPad Air 11 (M2)", ["iPad14,9"] = "iPad Air 11 (M2)", ["iPad14,10"] = "iPad Air 13 (M2)", ["iPad14,11"] = "iPad Air 13 (M2)",
        ["iPad12,1"] = "iPad (9)", ["iPad12,2"] = "iPad (9)", ["iPad13,18"] = "iPad (10)", ["iPad13,19"] = "iPad (10)",
        ["iPad14,1"] = "iPad mini (6)", ["iPad14,2"] = "iPad mini (6)",
    };

    public static string Friendly(string productType)
        => string.IsNullOrEmpty(productType) ? "—" : Map.TryGetValue(productType, out var name) ? name : productType;
}

public sealed class LibraryApp : ObservableObject
{
    private static readonly string[] Palette =
        { "#6C8CFF", "#2FD6A8", "#F5B84A", "#A78BFA", "#F472B6", "#38BDF8", "#FB923C" };

    private string _bundleId = "";
    private string _originalBundleId = "";
    private string _name = "";
    private string _version = "";
    private string _ipaPath = "";
    private string _profileName = "";
    private string _color = "#6C8CFF";
    private string _iconBase64 = "";
    private DateTime? _installedAt;
    private DateTime? _expiresAt;
    private bool? _isInstalledOnDevice;
    private bool _deactivated;
    private bool _isBusy;
    private double _progress;
    private string _busyText = "";
    private ImageSource? _iconImage;
    private bool _deviceConnected;

    public string BundleId { get => _bundleId; set { if (Set(ref _bundleId, value)) RefreshDerived(DateTime.Now); } }
    public string OriginalBundleId { get => _originalBundleId; set => Set(ref _originalBundleId, value); }
    public string Name { get => _name; set { if (Set(ref _name, value)) { OnPropertyChanged(nameof(Letter)); RefreshDerived(DateTime.Now); } } }
    public string Version { get => _version; set { if (Set(ref _version, value)) OnPropertyChanged(nameof(VersionLabel)); } }
    public string IpaPath { get => _ipaPath; set => Set(ref _ipaPath, value); }
    public string ProfileName { get => _profileName; set => Set(ref _profileName, value); }
    public string Color { get => _color; set => Set(ref _color, value); }

    public string IconBase64
    {
        get => _iconBase64;
        set
        {
            if (!Set(ref _iconBase64, value)) return;
            _iconImage = DecodeImage(value);
            OnPropertyChanged(nameof(IconImage));
            OnPropertyChanged(nameof(IconVisibility));
        }
    }

    public DateTime? InstalledAt { get => _installedAt; set { if (Set(ref _installedAt, value)) RefreshDerived(DateTime.Now); } }
    public DateTime? ExpiresAt { get => _expiresAt; set { if (Set(ref _expiresAt, value)) RefreshDerived(DateTime.Now); } }

    public bool? IsInstalledOnDevice
    {
        get => _isInstalledOnDevice;
        set { if (Set(ref _isInstalledOnDevice, value)) RefreshDerived(DateTime.Now); }
    }

    /// <summary>Deactivated (SideStore-style): removed from the iPhone but kept in the library with an IPA backup so it can be activated again.</summary>
    public bool Deactivated
    {
        get => _deactivated;
        set
        {
            if (!Set(ref _deactivated, value)) return;
            OnPropertyChanged(nameof(IsDeactivated));
            OnPropertyChanged(nameof(ActiveVisibility));
            OnPropertyChanged(nameof(DeactivatedVisibility));
            OnPropertyChanged(nameof(PrimaryActionText));
            RefreshDerived(DateTime.Now);
        }
    }

    public bool IsDeactivated => _deactivated;
    public Visibility ActiveVisibility => _deactivated ? Visibility.Collapsed : Visibility.Visible;
    public Visibility DeactivatedVisibility => _deactivated ? Visibility.Visible : Visibility.Collapsed;
    public string PrimaryActionText => _deactivated ? "Bật lại" : "Làm mới";

    public bool IsBusy { get => _isBusy; set { if (Set(ref _isBusy, value)) { OnPropertyChanged(nameof(BusyVisibility)); OnPropertyChanged(nameof(CanAct)); } } }
    public double Progress { get => _progress; set => Set(ref _progress, value); }
    public string BusyText { get => _busyText; set => Set(ref _busyText, value); }

    public ImageSource? IconImage => _iconImage;
    public Visibility IconVisibility => _iconImage != null ? Visibility.Visible : Visibility.Collapsed;
    public Visibility BusyVisibility => _isBusy ? Visibility.Visible : Visibility.Collapsed;
    public bool CanAct => !_isBusy;
    public string Letter => string.IsNullOrEmpty(_name) ? "?" : _name.Trim()[..1].ToUpperInvariant();
    public string VersionLabel => "v" + (string.IsNullOrEmpty(_version) ? "?" : _version);

    private string _expiryText = "Chưa cài";
    private string _expiryColor = "#9AA3B7";
    private string _expiryBg = "#1E2333";
    private string _expiryDetail = "";
    private string _deviceStatusText = "Chưa kiểm tra";
    private string _deviceStatusColor = "#667089";

    public string ExpiryText { get => _expiryText; private set => Set(ref _expiryText, value); }
    public string ExpiryColor { get => _expiryColor; private set => Set(ref _expiryColor, value); }
    public string ExpiryBg { get => _expiryBg; private set => Set(ref _expiryBg, value); }
    public string ExpiryDetail { get => _expiryDetail; private set => Set(ref _expiryDetail, value); }
    public string DeviceStatusText { get => _deviceStatusText; private set => Set(ref _deviceStatusText, value); }
    public string DeviceStatusColor { get => _deviceStatusColor; private set => Set(ref _deviceStatusColor, value); }

    public void SetDeviceConnected(bool connected)
    {
        _deviceConnected = connected;
        RefreshDerived(DateTime.Now);
    }

    public void RefreshDerived(DateTime now)
    {
        if (_deactivated)
        {
            ExpiryText = "Đã tắt";
            ExpiryColor = "#F5B84A";
            ExpiryBg = "#3A2E17";
            ExpiryDetail = "Đã tắt · có bản sao lưu IPA để bật lại";
            DeviceStatusText = "Đã tắt (không có trên máy)";
            DeviceStatusColor = "#9AA3B7";
            return;
        }
        if (ExpiresAt is null)
        {
            ExpiryText = "Chưa cài";
            ExpiryColor = "#9AA3B7";
            ExpiryBg = "#1E2333";
            ExpiryDetail = "Chưa có thông tin hết hạn";
        }
        else
        {
            var left = ExpiresAt.Value - now;
            ExpiryDetail = $"Hết hạn {ExpiresAt.Value.ToLocalTime():HH:mm dd/MM/yyyy}";
            if (left <= TimeSpan.Zero)
            {
                ExpiryText = "Đã hết hạn";
                ExpiryColor = "#F26D6D";
                ExpiryBg = "#3A1D24";
            }
            else if (left.TotalDays >= 1)
            {
                ExpiryText = $"Còn {left.Days} ngày {left.Hours} giờ";
                var warn = left.TotalHours < 36;
                ExpiryColor = warn ? "#F5B84A" : "#2FD6A8";
                ExpiryBg = warn ? "#3A2E17" : "#15332B";
            }
            else
            {
                ExpiryText = $"Còn {left.Hours} giờ {left.Minutes} phút";
                var danger = left.TotalHours < 6;
                ExpiryColor = danger ? "#F26D6D" : "#F5B84A";
                ExpiryBg = danger ? "#3A1D24" : "#3A2E17";
            }
        }

        if (!_deviceConnected)
        {
            DeviceStatusText = "Chưa kết nối iPhone";
            DeviceStatusColor = "#667089";
        }
        else if (IsInstalledOnDevice == true)
        {
            DeviceStatusText = "Đang có trên máy";
            DeviceStatusColor = "#2FD6A8";
        }
        else if (IsInstalledOnDevice == false)
        {
            DeviceStatusText = "Không thấy trên máy";
            DeviceStatusColor = "#F5B84A";
        }
        else
        {
            DeviceStatusText = "Chưa kiểm tra";
            DeviceStatusColor = "#667089";
        }
    }

    public static string PickColor(string bundleId)
    {
        unchecked
        {
            var h = 17;
            foreach (var c in bundleId) h = h * 31 + c;
            return Palette[Math.Abs(h) % Palette.Length];
        }
    }

    private static ImageSource? DecodeImage(string? base64)
    {
        if (string.IsNullOrWhiteSpace(base64)) return null;
        try
        {
            var bytes = Convert.FromBase64String(base64);
            var bmp = new BitmapImage();
            bmp.BeginInit();
            bmp.CacheOption = BitmapCacheOption.OnLoad;
            bmp.StreamSource = new MemoryStream(bytes);
            bmp.EndInit();
            bmp.Freeze();
            return bmp;
        }
        catch
        {
            return null;
        }
    }
}

public sealed class CertInfo
{
    public string Name { get; set; } = "";
    public string MachineName { get; set; } = "";
    public string SerialNumber { get; set; } = "";
    public string CertificateId { get; set; } = "";
    public string Status { get; set; } = "";
    public string ExpirationDate { get; set; } = "";
    public string SerialShort => SerialNumber.Length > 12 ? SerialNumber[..12] + "…" : SerialNumber;
    public string ExpiryText => DateTime.TryParse(ExpirationDate, out var d) ? d.ToLocalTime().ToString("dd/MM/yyyy") : "—";
    public string SubLine => $"Máy: {MachineName}  ·  Serial: {SerialShort}  ·  Hết hạn: {ExpiryText}";
}

public sealed class AppIdInfo
{
    public string AppIdId { get; set; } = "";
    public string Identifier { get; set; } = "";
    public string Name { get; set; } = "";
    public string ExpirationDate { get; set; } = "";
    public string ExpiryText => DateTime.TryParse(ExpirationDate, out var d) ? d.ToLocalTime().ToString("dd/MM/yyyy") : "—";
}

public sealed class LogLine
{
    public string Time { get; set; } = "";
    public string Level { get; set; } = "info";
    public string Source { get; set; } = "";
    public string Message { get; set; } = "";
    public string LevelLabel => Level switch
    {
        "error" => "LỖI",
        "warn" => "CẢNH BÁO",
        "debug" => "DEBUG",
        "trace" => "TRACE",
        _ => "INFO",
    };
    public string LevelColor => Level switch
    {
        "error" => "#F26D6D",
        "warn" => "#F5B84A",
        "debug" => "#8B94AA",
        "trace" => "#667089",
        _ => "#6C8CFF",
    };
}

public sealed class AnisetteOption
{
    public string Label { get; init; } = "";
    public string Url { get; init; } = "";
    public bool IsCustom { get; init; }
    public override string ToString() => Label;
}

public sealed class AccountState
{
    public bool LoggedIn { get; set; }
    public string Email { get; set; } = "";
    public string FirstName { get; set; } = "";
    public string LastName { get; set; } = "";
    public string TeamId { get; set; } = "";
    public string TeamName { get; set; } = "";
    public string AnisetteUrl { get; set; } = "";
    public List<TeamInfo> Teams { get; set; } = new();
    public string FullName => $"{FirstName} {LastName}".Trim();
    public string DisplayName => string.IsNullOrWhiteSpace(FullName) ? Email : FullName;
    public string Initial => string.IsNullOrWhiteSpace(DisplayName) ? "?" : DisplayName.Trim()[..1].ToUpperInvariant();
}

public sealed class EngineInfo
{
    public string Version { get; set; } = "";
    public bool Mock { get; set; }
    public string DataDir { get; set; } = "";
    public bool UsbmuxdOk { get; set; }
}

public sealed class EngineException : Exception
{
    public string Kind { get; }
    public EngineException(string kind, string message) : base(message) => Kind = kind;
}
