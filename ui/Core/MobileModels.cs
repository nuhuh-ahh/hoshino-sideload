using System.Collections.ObjectModel;
using System.Windows;
using System.Windows.Media;

namespace HoshinoSideload;

public sealed class TeamInfo
{
    public string TeamId { get; set; } = "";
    public string Name { get; set; } = "";
    public string Type { get; set; } = "";
    public string Status { get; set; } = "";
    public string Display => string.IsNullOrEmpty(Name) ? TeamId : $"{Name} · {TeamId}";
    public override string ToString() => Display;
}

public sealed class SourceApp
{
    public string SourceUrl { get; set; } = "";
    public string SourceName { get; set; } = "";
    public string Name { get; set; } = "";
    public string BundleId { get; set; } = "";
    public string Developer { get; set; } = "";
    public string Subtitle { get; set; } = "";
    public string IconUrl { get; set; } = "";
    public string Version { get; set; } = "";
    public string DownloadUrl { get; set; } = "";
    public long Size { get; set; }
    public string MinOs { get; set; } = "";
    public string Description { get; set; } = "";
    public string VersionDate { get; set; } = "";
    public string Color { get; set; } = "";
}

public sealed class SourceInfo
{
    public string Url { get; set; } = "";
    public string Name { get; set; } = "";
    public string Identifier { get; set; } = "";
    public string? Error { get; set; }
    public List<SourceApp> Apps { get; set; } = new();
    public string StatusText => Error != null ? "Lỗi: " + Error : $"{Apps.Count} ứng dụng";
}

/// <summary>Row shown on the Sources page (icon + busy state live here, not in the cached model).</summary>
public sealed class SourceAppRow : ObservableObject
{
    private ImageSource? _icon;
    private bool _isBusy;
    private double _progress;
    private string _busyText = "";

    public SourceApp App { get; }
    public string Name => App.Name;
    public string BundleId => App.BundleId;
    public string Developer => string.IsNullOrEmpty(App.Developer) ? App.SourceName : App.Developer;
    public string Letter => string.IsNullOrEmpty(App.Name) ? "?" : App.Name.Trim()[..1].ToUpperInvariant();
    public string Color { get; }
    public string VersionLabel => "v" + (string.IsNullOrEmpty(App.Version) ? "?" : App.Version);
    public string SizeText => App.Size > 0 ? (App.Size >= 1048576 ? $"{App.Size / 1048576.0:0.0} MB" : $"{App.Size / 1024.0:0} KB") : "";
    public string MinOsText => string.IsNullOrEmpty(App.MinOs) ? "" : $"iOS {App.MinOs}+";
    public string SourceLabel => "Nguồn: " + (string.IsNullOrEmpty(App.SourceName) ? App.SourceUrl : App.SourceName);

    public ImageSource? IconImage => _icon;
    public Visibility IconVisibility => _icon != null ? Visibility.Visible : Visibility.Collapsed;
    public Visibility BusyVisibility => _isBusy ? Visibility.Visible : Visibility.Collapsed;
    public bool CanAct => !_isBusy;
    public bool IsBusy { get => _isBusy; set { if (Set(ref _isBusy, value)) { OnPropertyChanged(nameof(BusyVisibility)); OnPropertyChanged(nameof(CanAct)); } } }
    public double Progress { get => _progress; set => Set(ref _progress, value); }
    public string BusyText { get => _busyText; set => Set(ref _busyText, value); }

    public SourceAppRow(SourceApp app)
    {
        App = app;
        Color = NormalizeColor(app.Color, app.BundleId);
    }

    public void SetIcon(ImageSource? img)
    {
        _icon = img;
        OnPropertyChanged(nameof(IconImage));
        OnPropertyChanged(nameof(IconVisibility));
    }

    private static string NormalizeColor(string? hex, string bundleId)
    {
        if (!string.IsNullOrWhiteSpace(hex))
        {
            var h = hex!.Trim();
            if (h.Length == 9 && h.StartsWith("#")) h = "#" + h[3..]; // #AARRGGBB -> #RRGGBB
            if (h.Length == 7 && h.StartsWith("#"))
            {
                try { _ = (Brush)new BrushConverter().ConvertFromString(h)!; return h; } catch { }
            }
        }
        return LibraryApp.PickColor(bundleId);
    }
}

public sealed class PairingAppInfo : ObservableObject
{
    private bool? _placed;
    private bool _busy;

    public string Name { get; set; } = "";
    public string BundleId { get; set; } = "";
    public string Paths { get; set; } = "";
    public bool IsMobile { get; set; }
    public string PathsShort => Paths.Split(';', StringSplitOptions.RemoveEmptyEntries).FirstOrDefault()?.Trim() ?? "";
    public string SubLine => $"{BundleId} · {PathsShort}";

    public bool? Placed
    {
        get => _placed;
        set
        {
            if (Set(ref _placed, value))
            {
                OnPropertyChanged(nameof(PlacedText));
                OnPropertyChanged(nameof(PlacedColor));
            }
        }
    }
    public bool IsBusy { get => _busy; set { if (Set(ref _busy, value)) OnPropertyChanged(nameof(CanAct)); } }
    public bool CanAct => !_busy;
    public string PlacedText => Placed == true ? "Đã có pairing file" : Placed == false ? "Chưa có pairing file" : "Chưa kiểm tra";
    public string PlacedColor => Placed == true ? "#2FD6A8" : Placed == false ? "#F5B84A" : "#667089";
}

public sealed class BridgeEvent
{
    public long Seq { get; init; }
    public string Type { get; init; } = "";
    public Dictionary<string, object?> Data { get; init; } = new();
}
