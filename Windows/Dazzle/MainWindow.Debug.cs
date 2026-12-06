#if DEBUG
using System.Text.Json;
using Dazzle.Slides;
using Microsoft.Graphics.Canvas;

namespace Dazzle;

public sealed partial class MainWindow
{
    static readonly string[] DebugLooks =
    [
        "{}",
        "{\"reveal\":{\"edge\":\"b\",\"f\":0.5}}",
        "{\"o\":0.5,\"dx\":40,\"dy\":20,\"r\":15,\"s\":0.8}",
        "{\"mask\":\"M0 0 L120 0 L120 80 L0 80 Z\"}",
        "{\"fill\":\"#00aa00\",\"stroke\":\"#ff0000\"}",
    ];

    /// `--shots=<folder>` draws every slide to a picture there and quits; `--look=<n>` tries an animated look on every shape.
    async Task DebugShots()
    {
        string? Value(string name) => Environment.GetCommandLineArgs().FirstOrDefault(argument => argument.StartsWith($"--{name}="))?[(name.Length + 3)..];
        if (Value("play") is string slide && int.TryParse(slide, out var at) && engine.State is { } state && at < state.Slides.Count)
        {
            if (int.TryParse(Value("look"), out var tried) && tried > 0 && tried < DebugLooks.Length) ScenePainter.DebugLook = JsonDocument.Parse(DebugLooks[tried]).RootElement;
            SlideshowWindow.ForceMotion = Value("motion") != null;
            var show = Value("step") == null
                ? new SlideshowWindow(engine, media, [state.Slides[at].Id], 0)
                : new SlideshowWindow(engine, media, state.Slides.Select(entry => entry.Id).ToList(), at);
            show.Activate();
            if (int.TryParse(Value("step"), out var wait))
            {
                await Task.Delay(wait);
                File.WriteAllText(Path.Combine(Path.GetTempPath(), "Dazzle-step.txt"), DateTime.Now.ToString("HH:mm:ss.fff"));
                var kept = Value("shots") ?? Path.GetTempPath();
                Directory.CreateDirectory(kept);
                for (var step = 1; step <= 2; step++)
                {
                    show.Advance();
                    foreach (var pause in new[] { 250, 300, 300, 1500 })
                    {
                        await Task.Delay(pause);
                        await show.Snapshot(Path.Combine(kept, $"show-{step}-{DateTime.Now:ssfff}.png"));
                    }
                }
                File.WriteAllText(Path.Combine(kept, "done.txt"), "show");
                closeConfirmed = true;
                show.Close();
                Close();
            }
            return;
        }
        if (Value("shots") is not string folder) return;
        try
        {
            Directory.CreateDirectory(folder);
            if (int.TryParse(Value("look"), out var look) && look > 0 && look < DebugLooks.Length) ScenePainter.DebugLook = JsonDocument.Parse(DebugLooks[look]).RootElement;
            var number = 0;
            await foreach (var picture in Pictures(1280))
            {
                number++;
                await picture.SaveAsync(Path.Combine(folder, $"{Value("look") ?? "0"}-{number}.png"), CanvasBitmapFileFormat.Png);
                picture.Dispose();
            }
            File.WriteAllText(Path.Combine(folder, "done.txt"), number.ToString());
        }
        catch (Exception error)
        {
            File.WriteAllText(Path.Combine(folder, "error.txt"), error.ToString());
        }
        closeConfirmed = true;
        Close();
    }
}
#endif
