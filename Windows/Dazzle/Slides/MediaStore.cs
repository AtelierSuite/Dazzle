using System.Runtime.InteropServices.WindowsRuntime;
using System.Text.Json.Nodes;
using Dazzle.Engine;
using Microsoft.Graphics.Canvas;
using Windows.Storage.Streams;

namespace Dazzle.Slides;

/// Pictures from the open presentation, asked of the engine once each and
/// kept as bitmaps. Until one arrives its place is left empty.
public sealed class MediaStore
{
    readonly EngineClient engine;
    readonly string command;
    readonly Dictionary<string, CanvasBitmap?> bitmaps = new();
    readonly HashSet<string> pending = new();
    int generation;

    /// A picture arrived: whatever shows it should draw again.
    public event Action? Loaded;

    public MediaStore(EngineClient engine, string command = "media")
    {
        this.engine = engine;
        this.command = command;
    }

    public bool Busy => pending.Count > 0;

    public CanvasBitmap? Peek(string path)
    {
        if (bitmaps.TryGetValue(path, out var bitmap)) return bitmap;
        if (pending.Add(path)) _ = Load(path, generation);
        return null;
    }

    async Task Load(string path, int started)
    {
        CanvasBitmap? bitmap = null;
        try
        {
            var result = await engine.Call(command, new JsonObject { ["path"] = path, ["drawing"] = true }, quiet: true);
            if (result.Ok && result.Result.Get("marks") != null)
                bitmap = await MetafilePainter.Render(result.Result, result.Payload);
            else if (result.Ok && result.Payload != null)
            {
                using var stream = new InMemoryRandomAccessStream();
                await stream.WriteAsync(result.Payload.AsBuffer());
                stream.Seek(0);
                bitmap = await CanvasBitmap.LoadAsync(CanvasDevice.GetSharedDevice(), stream);
            }
        }
        catch
        {
            // Not a picture this device can draw: its place stays empty.
        }
        if (started != generation) return;
        pending.Remove(path);
        bitmaps[path] = bitmap;
        if (bitmap != null) Loaded?.Invoke();
    }

    public void Refresh() => Loaded?.Invoke();

    /// Another presentation was opened.
    public void Clear()
    {
        generation++;
        bitmaps.Clear();
        pending.Clear();
    }
}
