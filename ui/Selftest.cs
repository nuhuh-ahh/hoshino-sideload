using System.Diagnostics;
using System.IO;
using System.Text;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace HoshinoSideload;

public partial class MainWindow
{
    private readonly List<string> _selftestResults = new();
    private int _selftestFailures;
    private string _renderDir = "";

    private void Check(string name, bool ok, string detail = "")
    {
        _selftestResults.Add($"{(ok ? "PASS" : "FAIL")}  {name}{(string.IsNullOrEmpty(detail) ? "" : "  — " + detail)}");
        if (!ok) _selftestFailures++;
    }

    private static async Task<bool> WaitUntilAsync(Func<bool> condition, int timeoutMs = 8000, int stepMs = 50)
    {
        var sw = Stopwatch.StartNew();
        while (sw.ElapsedMilliseconds < timeoutMs)
        {
            if (condition()) return true;
            await Task.Delay(stepMs);
        }
        return condition();
    }

    private void Capture(string name)
    {
        if (string.IsNullOrEmpty(_renderDir)) return;
        try
        {
            UpdateLayout();
            if (Content is not FrameworkElement root) return;
            root.UpdateLayout();
            var w = (int)Math.Ceiling(root.ActualWidth);
            var h = (int)Math.Ceiling(root.ActualHeight);
            if (w <= 0 || h <= 0) return;
            var rtb = new RenderTargetBitmap(w, h, 96, 96, PixelFormats.Pbgra32);
            rtb.Render(root);
            var enc = new PngBitmapEncoder();
            enc.Frames.Add(BitmapFrame.Create(rtb));
            Directory.CreateDirectory(_renderDir);
            using var fs = File.Create(Path.Combine(_renderDir, name + ".png"));
            enc.Save(fs);
        }
        catch (Exception ex)
        {
            AddLog("warn", "ui", $"Không chụp được màn hình {name}: {ex.Message}");
        }
    }

    private async Task RunSelftestAsync()
    {
        _renderDir = App.RenderDir ?? Path.Combine(App.DataDir, "renders");
        Directory.CreateDirectory(_renderDir);
        try
        {
            // 0. engine + mock device
            var deviceReady = await WaitUntilAsync(() => _engine is { IsRunning: true } && Devices.Count == 1 && _selectedDevice != null, 10000);
            Check("mock device detected", deviceReady, $"devices={Devices.Count}");
            ShowPage("device");
            await Task.Delay(200);
            Check("device page shows name", DevName.Text == "iPhone của Aikiyo", DevName.Text);
            Check("device page shows model + iOS", DevModel.Text == "iPhone 14 Pro Max" && DevIos.Text == "iOS 26.2", $"{DevModel.Text} / {DevIos.Text}");
            Check("sidebar device pill updated", SideDeviceText.Text == "iPhone của Aikiyo", SideDeviceText.Text);
            Capture("01-device");

            // 1. empty apps page
            ShowPage("apps");
            await Task.Delay(250);
            Check("empty library state visible", AppsEmpty.Visibility == Visibility.Visible && AppsScroll.Visibility == Visibility.Collapsed);
            Capture("02-apps-empty");

            // 2. settings / login form
            ShowPage("settings");
            await Task.Delay(200);
            Check("login form visible", LoginForm.Visibility == Visibility.Visible && LoggedInPanel.Visibility == Visibility.Collapsed);
            Check("anisette presets include SideStore + StikStore",
                _anisetteOptions.Any(o => o.Url.Contains("sidestore")) && _anisetteOptions.Any(o => o.Url.Contains("stikstore")));
            Capture("03-settings-login");

            // 3. check anisette (mock)
            CheckAnisette_Click(this, new RoutedEventArgs());
            await Task.Delay(400);
            Check("anisette check reports ok", AnisetteHint.Text.Contains("hoạt động"), AnisetteHint.Text);

            // 4. login with 2FA
            EmailBox.Text = "aikiyo@test.dev";
            PasswordBox.Password = "secret";
            var loginTask = DoLoginAsync();
            var tfaShown = await WaitUntilAsync(() => TfaDialog.Visibility == Visibility.Visible, 8000);
            Check("2FA dialog appears", tfaShown);
            await Task.Delay(150);
            Capture("04-2fa-dialog");
            TfaCodeBox.Text = "000000";
            await SubmitTfaCodeAsync();
            var tfaAgain = await WaitUntilAsync(() => TfaDialog.Visibility == Visibility.Visible && TfaError.Visibility == Visibility.Visible, 8000);
            Check("wrong 2FA code shows error", tfaAgain, TfaError.Text);
            await Task.Delay(120);
            TfaCodeBox.Text = "123456";
            await SubmitTfaCodeAsync();
            var loggedIn = await WaitUntilAsync(() => _account?.LoggedIn == true && !_loggingIn, 10000);
            Check("login completes after 2FA", loggedIn, _account?.Email ?? "");
            Check("overlay hidden after login", OverlayHost.Visibility == Visibility.Collapsed);
            Check("logged-in panel visible", LoggedInPanel.Visibility == Visibility.Visible && LoginForm.Visibility == Visibility.Collapsed);
            Check("sidebar shows account email", SideAccountStatus.Text == "aikiyo@test.dev", SideAccountStatus.Text);
            Check("header account shows name", HeaderAccountText.Text == "Aikiyo Fuuka", HeaderAccountText.Text);
            await Task.Delay(200);
            Capture("05-settings-loggedin");

            // 5. inspect + install IPA
            ShowPage("install");
            await Task.Delay(150);
            Capture("06-install-empty");
            var tempDir = Path.Combine(Path.GetTempPath(), "hoshino-selftest-" + Environment.ProcessId);
            Directory.CreateDirectory(tempDir);
            var ipa1 = Path.Combine(tempDir, "Demo App.ipa");
            await File.WriteAllBytesAsync(ipa1, new byte[2048]);
            await SelectIpaAsync(ipa1);
            Check("ipa inspected", _ipaMeta != null && _ipaMeta.Name == "Demo App", _ipaMeta?.BundleId ?? "");
            Check("install button enabled", BtnInstall.IsEnabled);
            await Task.Delay(150);
            Capture("07-install-ipa-selected");
            var installTask = RunInstallAsync(ipa1, null);
            await Task.Delay(500);
            Capture("08-install-progress");
            var installed = await WaitUntilAsync(() => !_installing && Library.Count == 1 && Library[0].ExpiresAt != null, 15000);
            Check("install completes", installed, $"library={Library.Count}");
            Check("install success banner", InstallResult.Visibility == Visibility.Visible && InstallResultTitle.Text == "Cài đặt thành công!", InstallResultTitle.Text);
            Check("installed expiry ~7 days ahead", Library.Count == 1 && Library[0].ExpiresAt > DateTime.UtcNow.AddDays(6));
            await Task.Delay(200);
            Capture("09-install-success");

            // 6. apps page + refresh single
            ShowPage("apps");
            await Task.Delay(400);
            Check("library row visible", AppsScroll.Visibility == Visibility.Visible && Library.Count == 1);
            Check("device status marks installed", Library[0].IsInstalledOnDevice == true, Library[0].DeviceStatusText);
            await Task.Delay(200);
            Capture("10-apps-list");
            var app1 = Library[0];
            var before = app1.ExpiresAt;
            await Task.Delay(1100);
            var refreshTask = RefreshSingleAsync(app1);
            await Task.Delay(450);
            Capture("11-apps-refreshing");
            var refreshed = await WaitUntilAsync(() => !_installing && !app1.IsBusy && app1.ExpiresAt > before, 15000);
            Check("refresh extends expiry", refreshed, $"{before:HH:mm:ss} -> {app1.ExpiresAt:HH:mm:ss}");
            await Task.Delay(150);
            Capture("12-apps-refreshed");

            // 7. max-certs flow
            ShowPage("install");
            await Task.Delay(150);
            var ipa2 = Path.Combine(tempDir, "maxcerts-tool.ipa");
            await File.WriteAllBytesAsync(ipa2, new byte[2048]);
            await SelectIpaAsync(ipa2);
            var install2 = RunInstallAsync(ipa2, null);
            var mcShown = await WaitUntilAsync(() => MaxCertsDialog.Visibility == Visibility.Visible, 12000);
            Check("max certs dialog appears", mcShown);
            await Task.Delay(150);
            Capture("13-max-certs-dialog");
            Check("max certs list populated", _maxCertItems.Count == 3, _maxCertItems.Count.ToString());
            if (_maxCertItems.Count > 0) _maxCertItems[0].Selected = true;
            MaxCertsConfirm_Click(this, new RoutedEventArgs());
            var installed2 = await WaitUntilAsync(() => !_installing && Library.Count == 2, 15000);
            Check("install continues after revoking certs", installed2, $"library={Library.Count}");

            // 8. refresh all
            ShowPage("apps");
            await Task.Delay(250);
            var refreshAllTask = RefreshAllAsync();
            var allDone = await WaitUntilAsync(() => !_refreshingAll && !_installing, 25000);
            Check("refresh all completes", allDone);
            await Task.Delay(150);
            Capture("14-apps-two-items");

            // 9. uninstall via confirm dialog
            var app2 = Library.FirstOrDefault(a => a.Name.Contains("maxcerts"));
            if (app2 != null)
            {
                UninstallApp_Click(new Button { Tag = app2 }, new RoutedEventArgs());
                Check("confirm dialog shows", ConfirmDialog.Visibility == Visibility.Visible);
                await Task.Delay(150);
                Capture("15-confirm-dialog");
                ConfirmOk_Click(this, new RoutedEventArgs());
                var uninstalled = await WaitUntilAsync(() => app2.IsInstalledOnDevice == false, 8000);
                Check("uninstall updates device status", uninstalled, app2.DeviceStatusText);
            }
            else
            {
                Check("uninstall target exists", false);
            }

            // 10. quick SideStore install (mock download)
            ShowPage("install");
            await Task.Delay(150);
            await QuickInstallAsync("sidestore");
            var quickOk = await WaitUntilAsync(() => !_installing && Library.Any(a => a.Name.Contains("SideStore")), 15000);
            Check("quick SideStore install (mock)", quickOk, string.Join(", ", Library.Select(a => a.Name)));

            // 11. certificates page
            ShowPage("certs");
            var certsOk = await WaitUntilAsync(() => Certs.Count == 2, 8000);
            Check("certs loaded", certsOk, $"certs={Certs.Count}");
            await Task.Delay(150);
            Capture("16-certs");
            if (Certs.Count > 0)
            {
                RevokeCert_Click(new Button { Tag = Certs[0] }, new RoutedEventArgs());
                Check("revoke confirm shows", ConfirmDialog.Visibility == Visibility.Visible);
                ConfirmOk_Click(this, new RoutedEventArgs());
                await Task.Delay(400);
            }

            // 12. app ids page
            ShowPage("appids");
            var idsOk = await WaitUntilAsync(() => AppIds.Count == 3, 8000);
            Check("app ids loaded", idsOk, $"appIds={AppIds.Count}");
            Check("app ids quota text", AppIdsInfo.Text.Contains("/ 10"), AppIdsInfo.Text);
            await Task.Delay(150);
            Capture("17-appids");

            // 13. logs page
            ShowPage("logs");
            await Task.Delay(250);
            Check("logs collected", Logs.Count > 0, $"logs={Logs.Count}");
            Capture("18-logs");

            // 14. device page populated
            ShowPage("device");
            await Task.Delay(150);
            Check("device battery shown", DevBattery.Text == "82%", DevBattery.Text);

            // 15. logout
            ShowPage("settings");
            await Task.Delay(150);
            Logout_Click(this, new RoutedEventArgs());
            Check("logout confirm shows", ConfirmDialog.Visibility == Visibility.Visible);
            ConfirmOk_Click(this, new RoutedEventArgs());
            var loggedOut = await WaitUntilAsync(() => _account == null && LoginForm.Visibility == Visibility.Visible, 6000);
            Check("logout completes", loggedOut);
            await Task.Delay(150);
            Capture("19-settings-loggedout");

            // 16. v1.1 features: bridge, teams, sources, pairing, mobile
            await RunFeatureChecksAsync();
        }
        catch (Exception ex)
        {
            Check("selftest threw", false, ex.Message);
            App.WriteCrashLog(ex);
        }

        // final checks
        var bindingErrors = App.BindingMonitor?.Errors ?? Array.Empty<string>();
        Check("no WPF binding errors", bindingErrors.Count == 0, bindingErrors.Count == 0 ? "" : bindingErrors[0]);
        Check("no dispatcher exceptions", App.DispatcherErrorCount == 0, $"count={App.DispatcherErrorCount}");
        var crashExists = File.Exists(App.CrashLogPath) && new FileInfo(App.CrashLogPath).Length > 0;
        Check("no crash log entries", !crashExists);

        var report = new StringBuilder();
        report.AppendLine($"Hoshino Sideload self-test — {DateTime.Now:yyyy-MM-dd HH:mm:ss}");
        report.AppendLine($"engine : {_engine?.EnginePath}");
        report.AppendLine($"mock   : {App.MockMode}");
        report.AppendLine($"dataDir: {App.DataDir}");
        report.AppendLine(new string('-', 72));
        foreach (var line in _selftestResults) report.AppendLine(line);
        report.AppendLine(new string('-', 72));
        report.AppendLine($"RESULT: {(_selftestFailures == 0 ? "ALL PASS" : _selftestFailures + " FAILED")} ({_selftestResults.Count} checks)");
        if (bindingErrors.Count > 0)
        {
            report.AppendLine();
            report.AppendLine("Binding errors:");
            foreach (var e in bindingErrors.Take(20)) report.AppendLine("  " + e);
        }
        var outDir = App.OutDir ?? App.DataDir;
        Directory.CreateDirectory(outDir);
        try { File.WriteAllText(Path.Combine(outDir, "selftest.log"), report.ToString()); } catch { }
        try { File.WriteAllText(Path.Combine(App.DataDir, "logs", "selftest.log"), report.ToString()); } catch { }
        Application.Current.Shutdown(_selftestFailures == 0 ? 0 : 2);
    }
}
