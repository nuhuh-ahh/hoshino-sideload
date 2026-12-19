using System.IO;
using System.Windows;
using System.Windows.Threading;

namespace HoshinoSideload;

public partial class App : Application
{
    public static string DataDir { get; private set; } = "";
    public static bool MockMode { get; private set; }
    public static string? EnginePathArg { get; private set; }
    public static string? RenderDir { get; private set; }
    public static string? OutDir { get; private set; }
    public static bool Selftest { get; private set; }
    public static bool StartMinimized { get; private set; }
    public static BindingErrorMonitor? BindingMonitor { get; private set; }
    public static int DispatcherErrorCount;
    public static int CrashCount;
    private static int _crashDialogs;

    public static string CrashLogPath => Path.Combine(DataDir, "logs", "error.log");

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        var args = e.Args;
        string? Get(string name)
        {
            var i = Array.IndexOf(args, name);
            return i >= 0 && i + 1 < args.Length ? args[i + 1] : null;
        }

        Selftest = args.Contains("--selftest");
        StartMinimized = args.Contains("--minimized");
        EnginePathArg = Get("--engine");
        RenderDir = Get("--render");
        OutDir = Get("--out");
        MockMode = args.Contains("--mock") || Selftest || !string.IsNullOrEmpty(RenderDir);
        var dataArg = Get("--data-dir") ?? Environment.GetEnvironmentVariable("HOSHINO_DATA_DIR");
        if (!string.IsNullOrWhiteSpace(dataArg))
        {
            DataDir = dataArg!;
        }
        else if (MockMode)
        {
            // hermetic: tests never touch the real user profile
            DataDir = Path.Combine(Path.GetTempPath(), "HoshinoSideload-selftest");
            try { if (Directory.Exists(DataDir)) Directory.Delete(DataDir, true); } catch { }
        }
        else
        {
            DataDir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "HoshinoSideload");
        }
        Directory.CreateDirectory(DataDir);
        Directory.CreateDirectory(Path.Combine(DataDir, "logs"));

        BindingMonitor = BindingErrorMonitor.Start();

        DispatcherUnhandledException += (_, a) =>
        {
            DispatcherErrorCount++;
            CrashCount++;
            WriteCrashLog(a.Exception);
            a.Handled = true;
            if (++_crashDialogs > 2)
            {
                Shutdown(3);
                return;
            }
            if (_crashDialogs > 1) return;
            if (!Selftest) MessageBox.Show(a.Exception.Message, "Lỗi không mong muốn");
        };

        var win = new MainWindow();
        MainWindow = win;
        win.Show();
    }

    public static void WriteCrashLog(Exception ex)
    {
        try
        {
            File.AppendAllText(CrashLogPath, $"[{DateTime.Now:yyyy-MM-dd HH:mm:ss}] {ex}\n\n");
        }
        catch
        {
            // logging must never throw
        }
    }
}
