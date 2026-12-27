using System.Diagnostics;
using System.Globalization;
using System.Numerics;
using System.Text.Json;
using System.Text.Json.Nodes;
using Dazzle.Engine;
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Geometry;
using Microsoft.Graphics.Canvas.Effects;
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
        public List<(float Offset, float Opacity, Matrix3x2 Matrix, string Clip, Matrix4x4? Projection)> Keys = new();
    }

    sealed class Pair
    {
        public string From = "", To = "";
        public List<int[]> Matches = new();
        public List<(Rect Bounds, Vector2 Delta)> Outgoing = new(), Incoming = new();
        public List<(float Offset, Matrix3x2 From, Matrix3x2 To, float Mix)> Keys = new();
    }

    sealed class Transition
    {
        public double Duration;
        public List<Layer> Layers = new();
        public List<Pair> Pairs = new();
        public CanvasRenderTarget? Outgoing, Incoming, OutgoingBackground, IncomingBackground;
        public JsonElement OutgoingScene;
        public JsonElement? OutgoingFrame;
        public double Began;
    }

    readonly EngineClient engine;
    readonly ScenePainter painter;
    readonly CanvasControl canvas = new() { ClearColor = Microsoft.UI.Colors.Black };
    List<string> slides;
    readonly Stack<(List<string> Slides, int Index)> parents = new();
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
        root.Children.Add(cameraView);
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
            StopCamera();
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
            else if (point.IsLeftButtonPressed && !TriggerAt(e.GetCurrentPoint(canvas).Position)) _ = Next();
            else if (point.IsRightButtonPressed) _ = Previous();
        };
        AppWindow.SetPresenter(AppWindowPresenterKind.FullScreen);
        _ = Begin();
    }

    async Task Begin()
    {
        await engine.Call("beginShow", quiet: true);
        await ShowSlide(false, false);
    }

#if DEBUG
    public static bool ForceMotion;
#else
    const bool ForceMotion = false;
#endif

    double Now => clock.Elapsed.TotalSeconds;

    public void Advance() => _ = Next();

    readonly MediaPlayerElement cameraView = new()
    {
        Height = 180, Width = 280, HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Bottom,
        Margin = new Thickness(20), Visibility = Visibility.Collapsed, IsHitTestVisible = false,
    };
    Windows.Media.Capture.MediaCapture? cameraCapture;
    Windows.Media.Playback.MediaPlayer? cameraPlayer;

    void StopCamera()
    {
        cameraView.Visibility = Visibility.Collapsed;
        cameraView.SetMediaPlayer(null);
        cameraPlayer?.Dispose();
        cameraPlayer = null;
        cameraCapture?.Dispose();
        cameraCapture = null;
    }

    async Task ToggleCamera()
    {
        if (cameraCapture != null) { StopCamera(); return; }
        var capture = new Windows.Media.Capture.MediaCapture();
        cameraCapture = capture;
        try
        {
            await capture.InitializeAsync(new Windows.Media.Capture.MediaCaptureInitializationSettings
            {
                StreamingCaptureMode = Windows.Media.Capture.StreamingCaptureMode.Video,
                SharingMode = Windows.Media.Capture.MediaCaptureSharingMode.SharedReadOnly,
            });
            if (closed || capture != cameraCapture) return;
            var source = capture.FrameSources.Values.First(item => item.Info.SourceKind == Windows.Media.Capture.Frames.MediaFrameSourceKind.Color);
            cameraPlayer = new Windows.Media.Playback.MediaPlayer { Source = Windows.Media.Core.MediaSource.CreateFromMediaFrameSource(source) };
            cameraView.SetMediaPlayer(cameraPlayer);
            cameraView.Visibility = Visibility.Visible;
            cameraPlayer.Play();
        }
        catch (Exception error)
        {
            if (capture != cameraCapture) return;
            StopCamera();
            if (!closed && Content is FrameworkElement root)
                await new ContentDialog { XamlRoot = root.XamlRoot, Content = error.Message, CloseButtonText = Loc.T("Common.OK") }.ShowAsync();
        }
    }

    void OnKey(object sender, KeyRoutedEventArgs e)
    {
        switch (e.Key)
        {
            case VirtualKey.C: _ = ToggleCamera(); break;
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
        var result = await engine.Call("timeline", new JsonObject { ["slide"] = id, ["playing"] = true }, quiet: true);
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
        else if (parents.TryPop(out var parent))
        {
            (slides, index) = parent;
            await ShowSlide(true, false);
            return;
        }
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
            var mine = ++turn;
            while (asking && mine == turn && !closed) await Task.Delay(15);
            if (mine == turn && !closed) await Ask();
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
            var result = await engine.Call("scene", new JsonObject { ["slide"] = id, ["playing"] = true, ["playback"] = true }, quiet: true);
            if (result.Ok) scenes[id] = result.Result;
        }
        if (mine != turn || closed || !scenes.TryGetValue(id, out var arriving)) return;

        Transition? next = null;
        if (moving && scene is JsonElement leaving && shown != null && timeline.ValueKind == JsonValueKind.Object && timeline.Num("transition") > 0)
        {
            var reduce = !ForceMotion && !new Windows.UI.ViewManagement.UISettings().AnimationsEnabled;
            var result = await engine.Call("transition", new JsonObject
            {
                ["slide"] = id, ["playing"] = true, ["reduceMotion"] = reduce, ["seed"] = index, ["from"] = shown, ["fromBegun"] = leftAt,
            }, quiet: true);
            if (mine != turn || closed) return;
            if (result.Ok && result.Result.ValueKind == JsonValueKind.Object) next = Read(result.Result, leaving, frame);
        }

        clicks.Clear();
        visibility.Clear();
        builds = built ? Count(timeline, "steps") : Count(timeline, "initial");
        var opening = await engine.Call("frame", new JsonObject { ["slide"] = id, ["playing"] = true, ["begun"] = builds, ["elapsed"] = built ? 1e6 : 0 }, quiet: true);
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

    readonly JsonObject visibility = new();
    readonly Dictionary<string, (int Count, double Start, double End)> clicks = new();

    internal static JsonElement? ButtonAt(IEnumerable<JsonElement> nodes, Vector2 point, JsonElement? looks)
    {
        foreach (var node in nodes.Reverse())
        {
            if (looks?.Get(node.Str("id") ?? "")?.Num("o", 1) <= 0 ||
                !Matrix3x2.Invert(ScenePainter.Turn(node), out var inverse)) continue;
            var local = Vector2.Transform(point, inverse);
            if (node.Has("children") && ButtonAt(node.Items("children"), local, looks) is JsonElement member) return member;
            if (node.Get("link") is JsonElement link && node.Box().Contains(new Point(local.X, local.Y))) return link;
        }
        return null;
    }

    bool Follow(JsonElement link)
    {
        if (link.Has("customShow"))
        {
            var show = engine.Info.Items("customShows").FirstOrDefault(s => s.Num("id") == link.Num("customShow"));
            var sequence = show.Items("slides").Select(s => s.GetString()).OfType<string>().ToList();
            if (sequence.Count == 0 || parents.Count >= 32) return true;
            if (link.Flag("return")) parents.Push((slides, index));
            slides = sequence;
            _ = Go(0);
            return true;
        }
        if (link.Str("slide") is string target)
        {
            _ = Go(slides.IndexOf(target));
            return true;
        }
        switch (link.Str("action"))
        {
            case "first": _ = Go(0); break;
            case "last": _ = Go(slides.Count - 1); break;
            case "previous": _ = Go(index - 1); break;
            case "next":
                if (index + 1 < slides.Count) _ = Go(index + 1);
                else _ = Next();
                break;
            case "end": Close(); break;
            default: return false;
        }
        return true;
    }

    bool TriggerAt(Point point)
    {
        if (scene is not JsonElement slide || transition != null || shown is not string id ||
            !timelines.TryGetValue(id, out var timeline) || timeline.ValueKind != JsonValueKind.Object) return false;
        double width = slide.Num("w"), height = slide.Num("h");
        if (width <= 0 || height <= 0) return false;
        var scale = Math.Min(canvas.ActualWidth / width, canvas.ActualHeight / height);
        if (scale <= 0) return false;
        var x = (point.X - (canvas.ActualWidth - width * scale) / 2) / scale;
        var y = (point.Y - (canvas.ActualHeight - height * scale) / 2) / scale;
        foreach (var target in timeline.Items("clickTargets").Reverse())
        {
            if (target.Str("key") is not string key || !Matrix3x2.Invert(ScenePainter.Turn(target), out var inverse)) continue;
            if (visibility[key]?.GetValue<bool>() == false) continue;
            var local = Vector2.Transform(new Vector2((float)x, (float)y), inverse);
            if (!target.Box().Contains(new Point(local.X, local.Y))) continue;
            if (target.Str("macro") is string macro && !target.Items("visibility").Any())
            {
                _ = RunMacro(macro, key);
                return true;
            }
            var durations = target.Items("durations").ToList();
            if (durations.Count == 0) continue;
            var step = clicks.TryGetValue(key, out var last) ? last.Count % durations.Count : 0;
            var duration = durations[step].GetDouble();
            foreach (var action in target.Items("visibility"))
            {
                if (action.Str("key") is not string targetKey) continue;
                var visible = visibility[targetKey]?.GetValue<bool>() ?? action.Flag("initial");
                visibility[targetKey] = action.Str("action") == "toggle" ? !visible : action.Str("action") == "show";
            }
            StartStepMedia(target, step);
            clicks[key] = (step + 1, Now, duration < 0 ? double.PositiveInfinity : Now + duration + 0.05);
            _ = Ask();
            return true;
        }
        return ButtonAt(slide.Items("shapes"), new Vector2((float)x, (float)y), frame?.Get("shapes")) is JsonElement link && Follow(link);
    }

    // MARK: - Macros

    bool runningMacro;

    async Task RunMacro(string name, string shape)
    {
        if (runningMacro || shown is not string id) return;
        runningMacro = true;
        try
        {
            var result = await engine.Call("runMacro", new JsonObject
            {
                ["name"] = name, ["slide"] = id, ["shape"] = shape, ["visibility"] = visibility.DeepClone(), ["playing"] = true,
            }, quiet: true);
            while (!closed && result.Ok && result.Result.ValueKind == JsonValueKind.Object && result.Result.Get("prompt") is JsonElement prompt)
            {
                var answer = await AskForMacro(prompt);
                if (closed) return;
                answer["playing"] = true;
                result = await engine.Call("answerMacro", answer, quiet: true);
            }
            if (closed || !result.Ok || result.Result.ValueKind != JsonValueKind.Object) return;
            var outcome = result.Result;
            if (outcome.Str("failure") is string failure)
            {
                if (Content is FrameworkElement root)
                    await new ContentDialog { XamlRoot = root.XamlRoot, Title = outcome.Str("title"), Content = failure, CloseButtonText = Loc.T("Common.OK") }.ShowAsync();
                return;
            }
            var modified = outcome.Flag("modified");
            if (modified)
            {
                scenes.Clear();
                timelines.Clear();
            }
            if (shown != id) return;
            if (outcome.Get("visibility") is JsonElement { ValueKind: JsonValueKind.Object } changes)
                foreach (var change in changes.EnumerateObject()) visibility[change.Name] = change.Value.GetBoolean();
            if (outcome.Get("navigation") is JsonElement link) Follow(link);
            else if (modified) await Redraw(id);
        }
        finally
        {
            runningMacro = false;
        }
    }

    async Task Redraw(string id)
    {
        var mine = turn;
        await Timeline(id);
        var changed = await engine.Call("scene", new JsonObject { ["slide"] = id, ["playing"] = true, ["playback"] = true }, quiet: true);
        if (mine != turn || closed || !changed.Ok) return;
        scene = scenes[id] = changed.Result;
        while (asking) await Task.Delay(15);
        if (mine != turn || closed) return;
        await Ask();
        PlaceMedia();
    }

    async Task<JsonObject> AskForMacro(JsonElement prompt)
    {
        var buttons = prompt.Items("buttons").Select(button => (Id: (int)button.Num("id"), Title: button.Str("title") ?? "")).ToList();
        var fallback = buttons.Any(button => button.Id == 2) ? 2 : buttons[^1].Id;
        if (Content is not FrameworkElement root) return new JsonObject { ["button"] = fallback };
        var panel = new StackPanel { Spacing = 12 };
        panel.Children.Add(new TextBlock { Text = prompt.Str("text") ?? "", TextWrapping = TextWrapping.Wrap });
        TextBox? field = null;
        if (prompt.Str("default") is string text)
        {
            field = new TextBox { Text = text };
            panel.Children.Add(field);
        }
        // A dialog's close button is the one Escape presses.
        var close = buttons.Single(button => button.Id == fallback);
        var others = buttons.Where(button => button.Id != fallback).ToList();
        var dialog = new ContentDialog
        {
            XamlRoot = root.XamlRoot, Title = prompt.Str("title") is { Length: > 0 } title ? title : null, Content = panel,
            CloseButtonText = close.Title, DefaultButton = others.Count > 0 ? ContentDialogButton.Primary : ContentDialogButton.Close,
        };
        if (others.Count > 0) dialog.PrimaryButtonText = others[0].Title;
        if (others.Count > 1) dialog.SecondaryButtonText = others[1].Title;
        var chosen = await dialog.ShowAsync() switch
        {
            ContentDialogResult.Primary => others[0].Id,
            ContentDialogResult.Secondary => others[1].Id,
            _ => fallback,
        };
        if (chosen == 1 && prompt.Str("link") is string link && Uri.TryCreate(link, UriKind.Absolute, out var uri))
            await Launcher.LaunchUriAsync(uri);
        var answer = new JsonObject { ["button"] = chosen };
        if (chosen == 1 && field != null) answer["text"] = field.Text;
        return answer;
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
        if (asking || (double.IsNegativeInfinity(buildBegan) && !clicks.Values.Any(click => !double.IsNegativeInfinity(click.End)))) return;
        _ = Ask();
    }

    async Task Ask()
    {
        if (shown is not string id || asking) return;
        asking = true;
        var mine = turn;
        var began = buildBegan;
        var elapsed = double.IsNegativeInfinity(began) ? 1e6 : Math.Max(Now - began, 0);
        var triggers = new JsonArray();
        var requested = Now;
        foreach (var (key, click) in clicks)
            triggers.Add(new JsonObject { ["key"] = key, ["count"] = click.Count, ["elapsed"] = requested - click.Start });
        var result = await engine.Call("frame", new JsonObject { ["slide"] = id, ["playing"] = true, ["begun"] = builds, ["elapsed"] = elapsed, ["clicks"] = triggers, ["visibility"] = visibility.DeepClone() }, quiet: true);
        asking = false;
        if (mine != turn || closed) return;
        foreach (var (key, click) in clicks.ToArray())
            if (click.End <= requested && double.IsFinite(click.End))
                clicks[key] = (click.Count, click.Start, double.NegativeInfinity);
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
                Matrix4x4? projection = null;
                if (key.Get("projection") is JsonElement { ValueKind: JsonValueKind.Array } values && values.GetArrayLength() == 16)
                {
                    var m = values.EnumerateArray().Select(n => n.GetSingle()).ToArray();
                    projection = new Matrix4x4(m[0], m[1], m[2], m[3], m[4], m[5], m[6], m[7],
                                               m[8], m[9], m[10], m[11], m[12], m[13], m[14], m[15]);
                }
                entry.Keys.Add((key.Num("offset"), key.Num("opacity", 1), Matrix(key.Str("transform")), key.Str("clipPath") ?? "none", projection));
            }
            if (entry.Keys.Count > 0) read.Layers.Add(entry);
        }
        foreach (var pair in json.Items("morph"))
        {
            var entry = new Pair { From = pair.Str("from") ?? "", To = pair.Str("to") ?? "" };
            foreach (var match in pair.Items("textMatches"))
                if (match.GetArrayLength() == 6) entry.Matches.Add(match.EnumerateArray().Select(value => value.GetInt32()).ToArray());
            foreach (var key in pair.Items("keyframes")) entry.Keys.Add((key.Num("offset"), Matrix(key.Str("from")), Matrix(key.Str("to")), key.Num("mix")));
            if (entry.Keys.Count > 0) read.Pairs.Add(entry);
        }
        return read;
    }

    static void PrepareText(CanvasDrawingSession session, Pair pair, JsonElement outgoing, JsonElement incoming)
    {
        var from = outgoing.Items("shapes").FirstOrDefault(s => s.Str("id") == pair.From);
        var to = incoming.Items("shapes").FirstOrDefault(s => s.Str("id") == pair.To);
        float w1 = from.Num("w"), h1 = from.Num("h"), w2 = to.Num("w"), h2 = to.Num("h");
        if (w1 <= 0 || h1 <= 0 || w2 <= 0 || h2 <= 0 ||
            from.Get("text") is not JsonElement a || to.Get("text") is not JsonElement b ||
            a.Num("cols", 1) > 1 || b.Num("cols", 1) > 1 || a.Has("warp") || b.Has("warp")) return;
        var (first, turn1) = ScenePainter.TextBox(a);
        var (second, turn2) = ScenePainter.TextBox(b);
        if (turn1 != 0 || turn2 != 0) return;
        using var before = TextSetter.Fitted(session, null, a, (float)first.Width, (float)first.Height);
        using var after = TextSetter.Fitted(session, null, b, (float)second.Width, (float)second.Height);
        static string? Alignment(JsonElement body) => body.Get("wrap")?.ValueKind == JsonValueKind.False
            ? body.Items("paras").FirstOrDefault().Str("align") : null;
        foreach (var token in pair.Matches)
        {
            var start = before.TextBounds(first, a.Str("anchor"), Alignment(a), token[0], token[1], token[2]);
            var end = after.TextBounds(second, b.Str("anchor"), Alignment(b), token[3], token[4], token[5]);
            if (start is not Rect x || end is not Rect y) continue;
            var dx = (float)((y.X + y.Width / 2) / w2 - (x.X + x.Width / 2) / w1);
            var dy = (float)((y.Y + y.Height / 2) / h2 - (x.Y + x.Height / 2) / h1);
            pair.Outgoing.Add((x, new Vector2(dx * w1, dy * h1)));
            pair.Incoming.Add((y, new Vector2(-dx * w2, -dy * h2)));
        }
    }

    void EndTransition()
    {
        if (transition is not Transition playing) return;
        transition = null;
        playing.Outgoing?.Dispose();
        playing.Incoming?.Dispose();
        playing.OutgoingBackground?.Dispose();
        playing.IncomingBackground?.Dispose();
        canvas.Invalidate();
    }

    /// A slide as a picture the size it shows at: layers inside layers leave the window black.
    CanvasRenderTarget Picture(JsonElement slide, JsonElement? look, IEnumerable<string> left, float scale, bool background = true, bool shapes = true)
    {
        var target = new CanvasRenderTarget(CanvasDevice.GetSharedDevice(), MathF.Ceiling(slide.Num("w") * scale), MathF.Ceiling(slide.Num("h") * scale), 96);
        using var session = target.CreateDrawingSession();
        session.Clear(Microsoft.UI.Colors.Transparent);
        session.Transform = Matrix3x2.CreateScale(scale);
        var skipped = left.ToHashSet();
        painter.Frame = look;
        painter.Skipped = skipped.Count > 0 ? skipped : null;
        painter.Draw(session, slide, background, shapes);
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
        var separate = playing.Layers.Any(layer => layer.Content == "outgoingBackground");
        if (separate)
        {
            playing.OutgoingBackground ??= Picture(playing.OutgoingScene, null, Array.Empty<string>(), dots, shapes: false);
            playing.IncomingBackground ??= Picture(slide, null, Array.Empty<string>(), dots, shapes: false);
        }
        playing.Outgoing ??= Picture(playing.OutgoingScene, playing.OutgoingFrame, playing.Pairs.Select(pair => pair.From), dots, !separate);
        playing.Incoming ??= Picture(slide, frame, playing.Pairs.Select(pair => pair.To), dots, !separate);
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
                if (from.Projection is Matrix4x4 first && to.Projection is Matrix4x4 second)
                {
                    var picture = layer.Content == "outgoing" ? playing.Outgoing : playing.Incoming;
                    using var effect = new Transform3DEffect
                    {
                        Source = picture,
                        TransformMatrix = Matrix4x4.CreateScale(width / (float)picture.Bounds.Width, height / (float)picture.Bounds.Height, 1)
                            * Matrix4x4.Lerp(first, second, part)
                    };
                    session.DrawImage(effect);
                    continue;
                }
                session.Transform = Matrix3x2.Lerp(from.Matrix, to.Matrix, part) * stage;
                switch (layer.Content)
                {
                    case "outgoingBackground" when playing.OutgoingBackground is { } left: session.DrawImage(left, whole, left.Bounds); break;
                    case "incomingBackground" when playing.IncomingBackground is { } right: session.DrawImage(right, whole, right.Bounds); break;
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
            if (pair.Matches.Count > 0)
            {
                PrepareText(session, pair, playing.OutgoingScene, slide);
                pair.Matches.Clear();
            }
            var at = Before(pair.Keys, key => key.Offset, progress);
            var from = pair.Keys[at];
            var to = pair.Keys[Math.Min(at + 1, pair.Keys.Count - 1)];
            var part = to.Offset > from.Offset ? Math.Clamp((progress - from.Offset) / (to.Offset - from.Offset), 0, 1) : 0;
            var mix = Math.Clamp(from.Mix + (to.Mix - from.Mix) * part, 0, 1);
            void Shape(JsonElement owner, JsonElement? look, string id, Matrix3x2 placed, float opacity, List<(Rect Bounds, Vector2 Delta)> moves)
            {
                if (opacity <= 0) return;
                // Recorded first: a layer inside a layer leaves the window black.
                using var list = new CanvasCommandList(session);
                painter.Frame = look;
                painter.TextMoves = moves;
                painter.TextProgress = 1 - opacity;
                try { using var recording = list.CreateDrawingSession(); painter.DrawShapes(recording, owner, [id]); }
                finally { painter.TextMoves = null; }
                session.Transform = placed * stage;
                using (session.CreateLayer(opacity)) session.DrawImage(list);
            }
            Shape(playing.OutgoingScene, playing.OutgoingFrame, pair.From, Matrix3x2.Lerp(from.From, to.From, part), 1 - mix, pair.Outgoing);
            Shape(slide, frame, pair.To, Matrix3x2.Lerp(from.To, to.To, part), mix, pair.Incoming);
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
