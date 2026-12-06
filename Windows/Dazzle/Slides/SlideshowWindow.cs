using System.Diagnostics;
using System.Globalization;
using System.Numerics;
using System.Text.Json;
using System.Text.Json.Nodes;
using Dazzle.Engine;
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Geometry;
using Microsoft.Graphics.Canvas.UI.Xaml;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;
using Windows.System;

namespace Dazzle.Slides;

public sealed partial class SlideshowWindow : Window
{
    sealed class Layer
    {
        public string Content = "";
        public List<(float Offset, float Opacity, Matrix3x2 Matrix, string Clip)> Keys = new();
    }

    sealed class Pair
    {
        public string From = "", To = "";
        public List<(float Offset, Matrix3x2 From, Matrix3x2 To, float Mix)> Keys = new();
    }

    sealed class Transition
    {
        public double Duration;
        public List<Layer> Layers = new();
        public List<Pair> Pairs = new();
        public CanvasRenderTarget? Outgoing, Incoming;
        public JsonElement OutgoingScene;
        public JsonElement? OutgoingFrame;
        public double Began;
    }

    readonly EngineClient engine;
    readonly ScenePainter painter;
    readonly CanvasControl canvas = new() { ClearColor = Microsoft.UI.Colors.Black };
    readonly List<string> slides;
    readonly Dictionary<string, JsonElement> scenes = new();
    readonly Dictionary<string, JsonElement> timelines = new();
    readonly Stopwatch clock = Stopwatch.StartNew();
    readonly bool preview;
    readonly DispatcherTimer advance = new();
    int index, builds, turn;
    double buildBegan = double.NegativeInfinity;
    JsonElement? scene, frame;
    string? shown;
    Transition? transition;
    bool asking, closed;

    public SlideshowWindow(EngineClient engine, MediaStore media, List<string> slides, int start, bool preview = false)
    {
        this.engine = engine;
        this.slides = slides;
        this.preview = preview;
        index = Math.Clamp(start, 0, Math.Max(slides.Count - 1, 0));
        painter = new ScenePainter(media);
        var root = new Grid { Background = new SolidColorBrush(Microsoft.UI.Colors.Black), IsTabStop = true };
        root.Children.Add(canvas);
        root.Children.Add(overlay);
        canvas.SizeChanged += (_, _) => PlaceMedia();
        Content = root;
        Title = "Dazzle";
        canvas.Draw += (_, e) => Draw(e.DrawingSession);
        media.Loaded += canvas.Invalidate;
        CompositionTarget.Rendering += Tick;
        advance.Tick += (_, _) =>
        {
            advance.Stop();
            _ = Next();
        };
        Closed += (_, _) =>
        {
            closed = true;
            advance.Stop();
            CloseMedia();
            stage?.Dispose();
            media.Loaded -= canvas.Invalidate;
            CompositionTarget.Rendering -= Tick;
        };
        root.Loaded += (_, _) => root.Focus(FocusState.Programmatic);
        root.KeyDown += OnKey;
        root.PointerPressed += (_, e) =>
        {
            var point = e.GetCurrentPoint(root).Properties;
            if (point.IsLeftButtonPressed && MediaAt(e.GetCurrentPoint(canvas).Position) is string media) _ = PlayMedia(media);
            else if (point.IsLeftButtonPressed) _ = Next();
            else if (point.IsRightButtonPressed) _ = Previous();
        };
        AppWindow.SetPresenter(AppWindowPresenterKind.FullScreen);
        _ = ShowSlide(false, false);
    }

#if DEBUG
    public static bool ForceMotion;
#else
    const bool ForceMotion = false;
#endif

    double Now => clock.Elapsed.TotalSeconds;

    public void Advance() => _ = Next();

    void OnKey(object sender, KeyRoutedEventArgs e)
    {
        switch (e.Key)
        {
            case VirtualKey.Escape: Close(); break;
            case VirtualKey.Right or VirtualKey.Down or VirtualKey.Space or VirtualKey.Enter or VirtualKey.PageDown: _ = Next(); break;
            case VirtualKey.Left or VirtualKey.Up or VirtualKey.Back or VirtualKey.PageUp: _ = Previous(); break;
            case VirtualKey.Home: _ = Go(0); break;
            case VirtualKey.End: _ = Go(slides.Count - 1); break;
        }
    }

    // MARK: - Stepping

    async Task<JsonElement> Timeline(string id)
    {
        if (timelines.TryGetValue(id, out var known)) return known;
        var result = await engine.Call("timeline", new JsonObject { ["slide"] = id }, quiet: true);
        return timelines[id] = result.Ok ? result.Result : default;
    }

    static int Count(JsonElement timeline, string key) => timeline.ValueKind == JsonValueKind.Object ? (int)timeline.Num(key) : 0;

    static double Duration(JsonElement timeline, int step)
    {
        var durations = timeline.ValueKind == JsonValueKind.Object ? timeline.Items("durations").ToList() : [];
        return step >= 0 && step < durations.Count ? durations[step].GetDouble() : 0;
    }

    async Task Next()
    {
        if (closed || index >= slides.Count) return;
        if (transition != null)
        {
            EndTransition();
            return;
        }
        var timeline = await Timeline(slides[index]);
        if (builds < Count(timeline, "steps"))
        {
            builds++;
            buildBegan = Now;
            StartStepMedia(timeline, builds - 1);
            Schedule(timeline);
            return;
        }
        if (index < slides.Count - 1) index++;
        else if (!preview && timeline.ValueKind == JsonValueKind.Object && timeline.Flag("loop")) index = 0;
        else
        {
            Close();
            return;
        }
        await ShowSlide(false, true);
    }

    async Task Previous()
    {
        if (closed) return;
        if (transition != null) EndTransition();
        var timeline = await Timeline(slides[index]);
        if (builds > Count(timeline, "initial"))
        {
            builds--;
            buildBegan = double.NegativeInfinity;
            await Ask();
            return;
        }
        if (index == 0) return;
        index--;
        await ShowSlide(true, false);
    }

    async Task Go(int to)
    {
        if (closed || to < 0 || to >= slides.Count) return;
        var moving = to != index;
        index = to;
        await ShowSlide(false, moving);
    }

    async Task ShowSlide(bool built, bool moving)
    {
        if (index >= slides.Count) return;
        var mine = ++turn;
        var id = slides[index];
        var leftAt = builds;
        advance.Stop();
        var timeline = await Timeline(id);
        if (!scenes.ContainsKey(id))
        {
            var result = await engine.Call("scene", new JsonObject { ["slide"] = id }, quiet: true);
            if (result.Ok) scenes[id] = result.Result;
        }
        if (mine != turn || closed || !scenes.TryGetValue(id, out var arriving)) return;

        Transition? next = null;
        if (moving && scene is JsonElement leaving && shown != null && timeline.ValueKind == JsonValueKind.Object && timeline.Num("transition") > 0)
        {
            var reduce = !ForceMotion && !new Windows.UI.ViewManagement.UISettings().AnimationsEnabled;
            var result = await engine.Call("transition", new JsonObject
            {
                ["slide"] = id, ["reduceMotion"] = reduce, ["seed"] = index, ["from"] = shown, ["fromBegun"] = leftAt,
            }, quiet: true);
            if (mine != turn || closed) return;
            if (result.Ok && result.Result.ValueKind == JsonValueKind.Object) next = Read(result.Result, leaving, frame);
        }

        builds = built ? Count(timeline, "steps") : Count(timeline, "initial");
        var opening = await engine.Call("frame", new JsonObject { ["slide"] = id, ["begun"] = builds, ["elapsed"] = built ? 1e6 : 0 }, quiet: true);
        if (mine != turn || closed) return;
        EndTransition();
        StopMedia();
        scene = arriving;
        shown = id;
        frame = opening.Ok && opening.Result.ValueKind == JsonValueKind.Object ? opening.Result : null;
        transition = next;
        if (next != null) next.Began = Now;
        buildBegan = built ? double.NegativeInfinity : Now + (next?.Duration ?? 0);
        canvas.Invalidate();
        Schedule(timeline);
        if (moving) _ = TransitionSound(timeline);
        StartSlideMedia(timeline);
    }

    /// Moves on by itself once the slide has settled: after its time, or in a preview after each step.
    void Schedule(JsonElement timeline)
    {
        advance.Stop();
        if (timeline.ValueKind != JsonValueKind.Object) return;
        var steps = Count(timeline, "steps");
        var settling = Math.Max(transition is Transition playing ? playing.Began + playing.Duration - Now : 0, 0);
        if (builds > 0)
        {
            var duration = Duration(timeline, builds - 1);
            if (duration < 0) return;
            settling = Math.Max(duration - (Now - buildBegan), settling);
        }
        double wait;
        if (preview) wait = settling + (builds < steps ? 0.3 : 0.8);
        else if (builds >= steps && timeline.Get("after") is JsonElement after && after.ValueKind == JsonValueKind.Number) wait = Math.Max(after.GetDouble(), 0.1) + settling;
        else return;
        advance.Interval = TimeSpan.FromSeconds(Math.Max(wait, 0.05));
        advance.Start();
    }

    // MARK: - Frames

    void Tick(object? sender, object e)
    {
        if (closed || scene == null) return;
        if (players.Count > 0) TickMedia();
        if (transition is Transition playing)
        {
            if (Now - playing.Began >= playing.Duration) EndTransition();
            canvas.Invalidate();
            return;
        }
        if (double.IsNegativeInfinity(buildBegan) || asking) return;
        _ = Ask();
    }

    async Task Ask()
    {
        if (shown is not string id || asking) return;
        asking = true;
        var mine = turn;
        var began = buildBegan;
        var elapsed = double.IsNegativeInfinity(began) ? 1e6 : Math.Max(Now - began, 0);
        var result = await engine.Call("frame", new JsonObject { ["slide"] = id, ["begun"] = builds, ["elapsed"] = elapsed }, quiet: true);
        asking = false;
        if (mine != turn || closed) return;
        if (result.Ok && result.Result.ValueKind == JsonValueKind.Object) frame = result.Result;
        canvas.Invalidate();
        if (double.IsNegativeInfinity(began) || began != buildBegan) return;
        var timeline = timelines.TryGetValue(id, out var known) ? known : default;
        var duration = builds > 0 ? Duration(timeline, builds - 1) : 0;
        if (duration >= 0 && elapsed > duration + 0.05) buildBegan = double.NegativeInfinity;
    }

    // MARK: - Transitions

    static Matrix3x2 Matrix(string? text)
    {
        if (text == null || !text.StartsWith("matrix(")) return Matrix3x2.Identity;
        var parts = text[7..].TrimEnd(')').Split(',');
        if (parts.Length != 6) return Matrix3x2.Identity;
        var n = parts.Select(part => float.Parse(part.Trim(), CultureInfo.InvariantCulture)).ToArray();
        return new Matrix3x2(n[0], n[1], n[2], n[3], n[4], n[5]);
    }

    Transition Read(JsonElement json, JsonElement leaving, JsonElement? leavingFrame)
    {
        var read = new Transition { Duration = Math.Max(json.Num("duration"), 0.01), OutgoingScene = leaving, OutgoingFrame = leavingFrame };
        foreach (var layer in json.Items("layers"))
        {
            var entry = new Layer { Content = layer.Str("content") ?? "" };
            foreach (var key in layer.Items("keyframes"))
            {
                entry.Keys.Add((key.Num("offset"), key.Num("opacity", 1), Matrix(key.Str("transform")), key.Str("clipPath") ?? "none"));
            }
            if (entry.Keys.Count > 0) read.Layers.Add(entry);
        }
        foreach (var pair in json.Items("morph"))
        {
            var entry = new Pair { From = pair.Str("from") ?? "", To = pair.Str("to") ?? "" };
            foreach (var key in pair.Items("keyframes")) entry.Keys.Add((key.Num("offset"), Matrix(key.Str("from")), Matrix(key.Str("to")), key.Num("mix")));
            if (entry.Keys.Count > 0) read.Pairs.Add(entry);
        }
        return read;
    }

    void EndTransition()
    {
        if (transition is not Transition playing) return;
        transition = null;
        playing.Outgoing?.Dispose();
        playing.Incoming?.Dispose();
        canvas.Invalidate();
    }

    /// A slide as a picture the size it shows at: layers inside layers leave the window black.
    CanvasRenderTarget Picture(JsonElement slide, JsonElement? look, IEnumerable<string> left, float scale)
    {
        var target = new CanvasRenderTarget(CanvasDevice.GetSharedDevice(), MathF.Ceiling(slide.Num("w") * scale), MathF.Ceiling(slide.Num("h") * scale), 96);
        using var session = target.CreateDrawingSession();
        session.Clear(Microsoft.UI.Colors.Transparent);
        session.Transform = Matrix3x2.CreateScale(scale);
        var skipped = left.ToHashSet();
        painter.Frame = look;
        painter.Skipped = skipped.Count > 0 ? skipped : null;
        painter.Draw(session, slide);
        painter.Skipped = null;
        return target;
    }

    static int Before<T>(List<T> keys, Func<T, float> offset, float progress)
    {
        var at = 0;
        while (at + 1 < keys.Count && offset(keys[at + 1]) <= progress) at++;
        return at;
    }

#if DEBUG
    public async Task Snapshot(string path)
    {
        using var target = new CanvasRenderTarget(CanvasDevice.GetSharedDevice(), 1280, 800, 96);
        using (var session = target.CreateDrawingSession())
        {
            session.Clear(Microsoft.UI.Colors.Black);
            Draw(session, 1280, 800);
        }
        await target.SaveAsync(path, CanvasBitmapFileFormat.Png);
    }
#endif

    CanvasRenderTarget? stage;

    /// Through a picture of its own: layers inside layers drawn straight to the window leave it black.
    void Draw(CanvasDrawingSession session)
    {
        float across = (float)canvas.ActualWidth, down = (float)canvas.ActualHeight;
        if (across < 1 || down < 1) return;
        if (stage == null || stage.Size.Width != across || stage.Size.Height != down || stage.Dpi != session.Dpi)
        {
            stage?.Dispose();
            stage = new CanvasRenderTarget(session, across, down, session.Dpi);
        }
        using (var drawing = stage.CreateDrawingSession())
        {
            drawing.Clear(Microsoft.UI.Colors.Black);
            Draw(drawing, across, down);
        }
        session.DrawImage(stage);
    }

    void Draw(CanvasDrawingSession session, float across, float down)
    {
        if (scene is not JsonElement slide) return;
        float width = slide.Num("w"), height = slide.Num("h");
        if (width <= 0 || height <= 0) return;
        var scale = Math.Min(across / width, down / height);
        var origin = new Vector2((across - width * scale) / 2, (down - height * scale) / 2);
        var stage = Matrix3x2.CreateScale(scale) * Matrix3x2.CreateTranslation(origin);
        var whole = new Rect(0, 0, width, height);
        session.Transform = stage;
        if (transition is not Transition playing)
        {
            painter.Frame = frame;
            painter.Skipped = HiddenMedia();
            painter.Draw(session, slide);
            painter.Skipped = null;
            Mask(session, stage, whole);
            return;
        }

        var dots = scale * session.Dpi / 96;
        playing.Outgoing ??= Picture(playing.OutgoingScene, playing.OutgoingFrame, playing.Pairs.Select(pair => pair.From), dots);
        playing.Incoming ??= Picture(slide, frame, playing.Pairs.Select(pair => pair.To), dots);
        var progress = (float)Math.Clamp((Now - playing.Began) / playing.Duration, 0, 1);
        foreach (var layer in playing.Layers)
        {
            var at = Before(layer.Keys, key => key.Offset, progress);
            var from = layer.Keys[at];
            var to = layer.Keys[Math.Min(at + 1, layer.Keys.Count - 1)];
            var part = to.Offset > from.Offset ? Math.Clamp((progress - from.Offset) / (to.Offset - from.Offset), 0, 1) : 0;
            var opacity = Math.Clamp(from.Opacity + (to.Opacity - from.Opacity) * part, 0, 1);
            if (opacity <= 0 || from.Clip.StartsWith("polygon")) continue;
            session.Transform = stage;
            CanvasGeometry? clip = null;
            if (from.Clip.StartsWith("path("))
            {
                var open = from.Clip.IndexOf('"');
                var close = from.Clip.LastIndexOf('"');
                if (close > open) clip = SvgPath.Geometry(session, from.Clip[(open + 1)..close]);
            }
            using (clip == null ? session.CreateLayer(opacity) : session.CreateLayer(opacity, clip))
            {
                session.Transform = Matrix3x2.Lerp(from.Matrix, to.Matrix, part) * stage;
                switch (layer.Content)
                {
                    case "outgoing": session.DrawImage(playing.Outgoing, whole, playing.Outgoing.Bounds); break;
                    case "incoming": session.DrawImage(playing.Incoming, whole, playing.Incoming.Bounds); break;
                    case "white": session.FillRectangle(whole, Microsoft.UI.Colors.White); break;
                    default: session.FillRectangle(whole, Microsoft.UI.Colors.Black); break;
                }
            }
            clip?.Dispose();
        }
        foreach (var pair in playing.Pairs)
        {
            var at = Before(pair.Keys, key => key.Offset, progress);
            var from = pair.Keys[at];
            var to = pair.Keys[Math.Min(at + 1, pair.Keys.Count - 1)];
            var part = to.Offset > from.Offset ? Math.Clamp((progress - from.Offset) / (to.Offset - from.Offset), 0, 1) : 0;
            var mix = Math.Clamp(from.Mix + (to.Mix - from.Mix) * part, 0, 1);
            void Shape(JsonElement owner, JsonElement? look, string id, Matrix3x2 placed, float opacity)
            {
                if (opacity <= 0) return;
                // Recorded first: a layer inside a layer leaves the window black.
                using var list = new CanvasCommandList(session);
                painter.Frame = look;
                using (var recording = list.CreateDrawingSession()) painter.DrawShapes(recording, owner, [id]);
                session.Transform = placed * stage;
                using (session.CreateLayer(opacity)) session.DrawImage(list);
            }
            Shape(playing.OutgoingScene, playing.OutgoingFrame, pair.From, Matrix3x2.Lerp(from.From, to.From, part), 1 - mix);
            Shape(slide, frame, pair.To, Matrix3x2.Lerp(from.To, to.To, part), mix);
        }
        Mask(session, stage, whole);
    }

    /// Black over whatever fell outside the slide.
    void Mask(CanvasDrawingSession session, Matrix3x2 stage, Rect whole)
    {
        session.Transform = stage;
        const float far = 100_000;
        var black = Microsoft.UI.Colors.Black;
        session.FillRectangle(new Rect(-far, -far, far * 2 + whole.Width, far), black);
        session.FillRectangle(new Rect(-far, whole.Height, far * 2 + whole.Width, far), black);
        session.FillRectangle(new Rect(-far, 0, far, whole.Height), black);
        session.FillRectangle(new Rect(whole.Width, 0, far, whole.Height), black);
    }
}
