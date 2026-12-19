using System.Collections.Concurrent;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.Json;

namespace HoshinoSideload;

/// <summary>
/// Talks to hoshino-engine.exe over stdin/stdout using newline-delimited JSON.
/// Requests: {"id":N,"method":"...","params":{...}}
/// Responses: {"id":N,"ok":true,"result":{...}} or {"id":N,"ok":false,"error":"...","kind":"..."}
/// Events: {"event":"log"|"two_factor"|"max_certs"|"progress"|"ready", ...}
/// </summary>
public sealed class EngineClient : IDisposable
{
    private static readonly JsonSerializerOptions JsonOpts = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
    };

    private readonly string _enginePath;
    private readonly bool _mock;
    private readonly string _engineDataDir;
    private Process? _proc;
    private readonly ConcurrentDictionary<long, TaskCompletionSource<JsonElement>> _pending = new();
    private readonly SemaphoreSlim _writeLock = new(1, 1);
    private readonly StringBuilder _stderr = new();
    private readonly TaskCompletionSource<bool> _readyTcs = new(TaskCreationOptions.RunContinuationsAsynchronously);
    private long _nextId;
    private int _started;

    public event Action<LogLine>? LogReceived;
    public event Action<JsonElement>? TwoFactorRequested;
    public event Action<JsonElement>? MaxCertsRequested;
    public event Action<string, string, double>? ProgressReceived;
    public event Action<string>? Exited;

    public string EnginePath => _enginePath;
    public bool IsRunning => _proc is { HasExited: false };
    public string StderrTail
    {
        get { lock (_stderr) return _stderr.ToString(); }
    }

    public EngineClient(string enginePath, bool mock, string engineDataDir)
    {
        _enginePath = enginePath;
        _mock = mock;
        _engineDataDir = engineDataDir;
    }

    public static string ResolveEnginePath(string? arg)
    {
        if (!string.IsNullOrWhiteSpace(arg) && File.Exists(arg)) return arg!;
        var baseDir = AppContext.BaseDirectory;
        var candidates = new[]
        {
            Path.Combine(baseDir, "hoshino-engine.exe"),
            Path.Combine(baseDir, "engine", "hoshino-engine.exe"),
            Path.GetFullPath(Path.Combine(baseDir, "..", "..", "..", "..", "engine", "target", "release", "hoshino-engine.exe")),
        };
        foreach (var c in candidates)
            if (File.Exists(c)) return c;
        return candidates[0];
    }

    public async Task StartAsync()
    {
        if (Interlocked.Exchange(ref _started, 1) == 1)
            throw new InvalidOperationException("Engine đã được khởi động.");
        if (!File.Exists(_enginePath))
            throw new EngineException("engine_missing", $"Không tìm thấy engine tại: {_enginePath}");

        Directory.CreateDirectory(_engineDataDir);

        var psi = new ProcessStartInfo
        {
            FileName = _enginePath,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8,
            WorkingDirectory = Path.GetDirectoryName(_enginePath) ?? AppContext.BaseDirectory,
        };
        psi.StandardInputEncoding = new UTF8Encoding(false);
        if (_mock) psi.Environment["HOSHINO_ENGINE_MOCK"] = "1";
        psi.Environment["HOSHINO_ENGINE_DATA_DIR"] = _engineDataDir;

        _proc = new Process { StartInfo = psi, EnableRaisingEvents = true };
        _proc.OutputDataReceived += OnOutput;
        _proc.ErrorDataReceived += OnError;
        _proc.Exited += OnExited;
        _proc.Start();
        _proc.BeginOutputReadLine();
        _proc.BeginErrorReadLine();

        var finished = await Task.WhenAny(_readyTcs.Task, Task.Delay(20000));
        if (finished != _readyTcs.Task || !_readyTcs.Task.Result)
            throw new EngineException("engine_start", "Engine không phản hồi khi khởi động. " + StderrTail);
    }

    private void OnError(object sender, DataReceivedEventArgs e)
    {
        if (e.Data is null) return;
        lock (_stderr)
        {
            if (_stderr.Length > 8000) _stderr.Remove(0, 4000);
            _stderr.AppendLine(e.Data);
        }
    }

    private void OnExited(object? sender, EventArgs e)
    {
        var code = "";
        try { code = _proc?.ExitCode.ToString() ?? ""; } catch { }
        foreach (var kv in _pending)
            if (_pending.TryRemove(kv.Key, out var tcs))
                tcs.TrySetException(new EngineException("engine_exit", "Engine đã dừng đột ngột. " + StderrTail));
        _readyTcs.TrySetResult(false);
        Exited?.Invoke(code);
    }

    private void OnOutput(object? sender, DataReceivedEventArgs e)
    {
        if (string.IsNullOrEmpty(e.Data)) return;
        JsonElement root;
        try
        {
            using var doc = JsonDocument.Parse(e.Data);
            root = doc.RootElement.Clone();
        }
        catch
        {
            return; // stray output, ignore
        }

        if (root.TryGetProperty("id", out var idProp) && idProp.ValueKind == JsonValueKind.Number)
        {
            var id = idProp.GetInt64();
            if (_pending.TryRemove(id, out var tcs)) tcs.TrySetResult(root);
            return;
        }

        if (!root.TryGetProperty("event", out var evProp)) return;
        var ev = evProp.GetString();
        switch (ev)
        {
            case "ready":
                _readyTcs.TrySetResult(true);
                break;
            case "log":
                LogReceived?.Invoke(new LogLine
                {
                    Time = DateTime.Now.ToString("HH:mm:ss"),
                    Level = root.TryGetProperty("level", out var lv) ? lv.GetString() ?? "info" : "info",
                    Source = root.TryGetProperty("target", out var tg) ? (tg.GetString() ?? "engine") : "engine",
                    Message = root.TryGetProperty("message", out var msg) ? msg.GetString() ?? "" : "",
                });
                break;
            case "two_factor":
                TwoFactorRequested?.Invoke(root);
                break;
            case "max_certs":
                MaxCertsRequested?.Invoke(root);
                break;
            case "progress":
                var op = root.TryGetProperty("op", out var o) ? o.GetString() ?? "" : "";
                var phase = root.TryGetProperty("phase", out var p) ? p.GetString() ?? "" : "";
                var val = root.TryGetProperty("value", out var v) && v.ValueKind == JsonValueKind.Number ? v.GetDouble() : 0;
                ProgressReceived?.Invoke(op, phase, val);
                break;
        }
    }

    public async Task<JsonElement> CallAsync(string method, object? parameters = null, int timeoutMs = 600000)
    {
        if (!IsRunning) throw new EngineException("engine_exit", "Engine chưa chạy hoặc đã dừng.");
        var id = Interlocked.Increment(ref _nextId);
        var tcs = new TaskCompletionSource<JsonElement>(TaskCreationOptions.RunContinuationsAsynchronously);
        _pending[id] = tcs;

        var payload = JsonSerializer.Serialize(new Dictionary<string, object?>
        {
            ["id"] = id,
            ["method"] = method,
            ["params"] = parameters ?? new Dictionary<string, object?>(),
        }, JsonOpts);

        await _writeLock.WaitAsync().ConfigureAwait(false);
        try
        {
            var stdin = _proc!.StandardInput;
            await stdin.WriteLineAsync(payload).ConfigureAwait(false);
            await stdin.FlushAsync().ConfigureAwait(false);
        }
        catch (Exception ex)
        {
            _pending.TryRemove(id, out _);
            throw new EngineException("engine_exit", "Không gửi được yêu cầu tới engine: " + ex.Message);
        }
        finally
        {
            _writeLock.Release();
        }

        using var cts = new CancellationTokenSource(timeoutMs);
        using var reg = cts.Token.Register(() =>
        {
            if (_pending.TryRemove(id, out var t)) t.TrySetException(new EngineException("timeout", $"Hết thời gian chờ phản hồi cho {method}."));
        });

        var resp = await tcs.Task.ConfigureAwait(false);
        if (resp.TryGetProperty("ok", out var ok) && ok.ValueKind == JsonValueKind.True)
            return resp.TryGetProperty("result", out var result) ? result.Clone() : default;

        var err = resp.TryGetProperty("error", out var ep) ? ep.GetString() ?? "Lỗi không rõ" : "Lỗi không rõ";
        var kind = resp.TryGetProperty("kind", out var kp) ? kp.GetString() ?? "misc" : "misc";
        throw new EngineException(kind, err);
    }

    public void Dispose()
    {
        try
        {
            if (_proc is { HasExited: false })
            {
                try { _proc.StandardInput.Close(); } catch { }
                if (!_proc.WaitForExit(800)) _proc.Kill(entireProcessTree: true);
            }
        }
        catch
        {
            // best effort
        }
        _proc?.Dispose();
        _proc = null;
    }
}
