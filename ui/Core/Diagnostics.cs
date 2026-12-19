using System.Collections.Concurrent;
using System.Diagnostics;

namespace HoshinoSideload;

/// <summary>
/// Captures WPF data-binding errors. Failed bindings are silent at runtime, so the
/// self-test fails whenever this monitor records anything.
/// </summary>
public sealed class BindingErrorMonitor : TraceListener
{
    private readonly ConcurrentQueue<string> _errors = new();

    public int Count => _errors.Count;
    public IReadOnlyList<string> Errors => _errors.ToArray();

    public static BindingErrorMonitor Start()
    {
        var monitor = new BindingErrorMonitor();
        PresentationTraceSources.Refresh();
        PresentationTraceSources.DataBindingSource.Listeners.Add(monitor);
        PresentationTraceSources.DataBindingSource.Switch.Level = SourceLevels.Error;
        return monitor;
    }

    private void Record(string? text)
    {
        if (!string.IsNullOrWhiteSpace(text)) _errors.Enqueue(text!);
    }

    public override void Write(string? message) => Record(message);
    public override void WriteLine(string? message) => Record(message);

    public override void TraceData(TraceEventCache? eventCache, string source, TraceEventType eventType, int id, object? data)
        => Record(data?.ToString());

    public override void TraceData(TraceEventCache? eventCache, string source, TraceEventType eventType, int id, params object?[]? data)
    {
        if (data is null) return;
        foreach (var d in data) Record(d?.ToString());
    }
}
