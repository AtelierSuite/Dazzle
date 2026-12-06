using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;
using Windows.Media.Core;
using Windows.Media.Playback;

namespace Dazzle.Slides;

/// The slideshow's movies and sounds: each plays over the picture that stands for it.
public sealed partial class SlideshowWindow
{
    sealed class Player
    {
        public required MediaPlayer Media;
        public required JsonElement Node;
        public MediaPlayerElement? View;
        public double Start, TrimEnd, FadeIn, FadeOut, Volume;
        public bool Loops, Rewinds, Hides, Full, Began;
    }

    readonly Canvas overlay = new() { IsHitTestVisible = false };
    readonly Dictionary<string, Player> players = new();
    readonly HashSet<string> loading = new();
    readonly string folder = Path.Combine(Path.GetTempPath(), "Dazzle", "show-" + Guid.NewGuid().ToString("N"));
    MediaPlayer? sound;

    static IEnumerable<JsonElement> MediaNodes(JsonElement slide) => slide.Items("shapes").Where(node => node.Has("media"));

    /// A part of the presentation as a file a player can open.
    async Task<Uri?> PartFile(string part)
    {
        var file = Path.Combine(folder, Convert.ToHexString(System.Security.Cryptography.SHA1.HashData(System.Text.Encoding.UTF8.GetBytes(part)))[..16] + Path.GetExtension(part));
        if (!File.Exists(file))
        {
            var result = await engine.Call("media", new JsonObject { ["path"] = part }, quiet: true);
            if (!result.Ok || result.Payload == null) return null;
            Directory.CreateDirectory(folder);
            await File.WriteAllBytesAsync(file, result.Payload);
        }
        return new Uri(file);
    }

    /// The movies and sounds that start with the slide, and those of the steps already begun.
    void StartSlideMedia(JsonElement timeline)
    {
        if (scene is not JsonElement slide) return;
        var ids = new HashSet<string>();
        var steps = timeline.ValueKind == JsonValueKind.Object ? timeline.Items("media").ToList() : [];
        for (var step = 0; step < Math.Min(builds, steps.Count); step++)
        {
            foreach (var id in steps[step].EnumerateArray()) ids.Add(id.GetString() ?? "");
        }
        foreach (var node in MediaNodes(slide))
        {
            if (node.Get("media")?.Flag("auto") == true) ids.Add(node.Str("id") ?? "");
        }
        foreach (var id in ids) _ = PlayMedia(id, true);
    }

    void StartStepMedia(JsonElement timeline, int step)
    {
        var steps = timeline.ValueKind == JsonValueKind.Object ? timeline.Items("media").ToList() : [];
        if (step < 0 || step >= steps.Count) return;
        foreach (var id in steps[step].EnumerateArray()) _ = PlayMedia(id.GetString() ?? "", true);
    }

    async Task PlayMedia(string id, bool? play = null)
    {
        if (scene is not JsonElement slide || shown is not string showing) return;
        if (players.TryGetValue(id, out var known))
        {
            var running = known.Media.PlaybackSession.PlaybackState == MediaPlaybackState.Playing;
            if (play ?? !running)
            {
                if (known.View != null) known.View.Visibility = Visibility.Visible;
                known.Media.Play();
            }
            else known.Media.Pause();
            canvas.Invalidate();
            return;
        }
        if (play == false || !loading.Add(id)) return;
        var node = MediaNodes(slide).FirstOrDefault(found => found.Str("id") == id);
        if (node.ValueKind != JsonValueKind.Object || node.Get("media") is not JsonElement media || media.Str("path") is not string part)
        {
            loading.Remove(id);
            return;
        }
        var file = await PartFile(part);
        loading.Remove(id);
        if (file == null || closed || shown != showing) return;

        var trim = media.Items("trim").Select(value => value.GetDouble()).ToList();
        var fade = media.Items("fade").Select(value => value.GetDouble()).ToList();
        var player = new Player
        {
            Media = new MediaPlayer { Source = MediaSource.CreateFromUri(file), AutoPlay = false },
            Node = node,
            Start = trim.Count > 0 ? trim[0] : 0, TrimEnd = trim.Count > 1 ? trim[1] : 0,
            FadeIn = fade.Count > 0 ? fade[0] : 0, FadeOut = fade.Count > 1 ? fade[1] : 0,
            Volume = Math.Clamp(media.Num("volume", 1), 0, 1),
            Loops = media.Flag("loop"), Rewinds = media.Flag("rewind"), Hides = media.Flag("hide"), Full = media.Flag("full"),
        };
        player.Media.Volume = player.FadeIn > 0 ? 0 : player.Volume;
        if (media.Str("kind") == "video")
        {
            player.View = new MediaPlayerElement { AreTransportControlsEnabled = false, Stretch = Stretch.Uniform, IsHitTestVisible = false };
            player.View.SetMediaPlayer(player.Media);
            overlay.Children.Add(player.View);
        }
        players[id] = player;
        PlaceMedia();
        if (player.Start > 0) player.Media.PlaybackSession.Position = TimeSpan.FromSeconds(player.Start);
        player.Media.Play();
        canvas.Invalidate();
    }

    /// Where each movie lies over the slide as the window shows it.
    void PlaceMedia()
    {
        if (scene is not JsonElement slide) return;
        float across = (float)canvas.ActualWidth, down = (float)canvas.ActualHeight, width = slide.Num("w"), height = slide.Num("h");
        if (across < 1 || down < 1 || width <= 0 || height <= 0) return;
        var scale = Math.Min(across / width, down / height);
        var left = (across - width * scale) / 2;
        var top = (down - height * scale) / 2;
        foreach (var player in players.Values)
        {
            if (player.View is not MediaPlayerElement view) continue;
            var frame = player.Full
                ? new Rect(left, top, width * scale, height * scale)
                : new Rect(left + player.Node.Num("x") * scale, top + player.Node.Num("y") * scale, player.Node.Num("w") * scale, player.Node.Num("h") * scale);
            Canvas.SetLeft(view, frame.X);
            Canvas.SetTop(view, frame.Y);
            view.Width = Math.Max(frame.Width, 1);
            view.Height = Math.Max(frame.Height, 1);
            view.RenderTransformOrigin = new Point(0.5, 0.5);
            view.RenderTransform = player.Full || player.Node.Num("rot") == 0 ? null : new RotateTransform { Angle = player.Node.Num("rot") };
        }
    }

    /// Fades, trimmed ends and what a movie leaves behind once it is over.
    void TickMedia()
    {
        foreach (var (id, player) in players)
        {
            var session = player.Media.PlaybackSession;
            var playing = session.PlaybackState == MediaPlaybackState.Playing;
            if (playing) player.Began = true;
            var length = session.NaturalDuration.TotalSeconds;
            var end = length > 0 ? Math.Max(length - player.TrimEnd, player.Start) : double.MaxValue;
            var time = session.Position.TotalSeconds;
            if (playing && (player.FadeIn > 0 || player.FadeOut > 0))
            {
                var level = 1.0;
                if (player.FadeIn > 0) level = Math.Min(level, (time - player.Start) / player.FadeIn);
                if (player.FadeOut > 0 && length > 0) level = Math.Min(level, (end - time) / player.FadeOut);
                level = Math.Clamp(level, 0, 1);
                player.Media.Volume = player.Volume * level;
                if (player.View != null) player.View.Opacity = level;
            }
            var over = player.Began && length > 0
                && (playing ? time >= end - 0.02 && (player.TrimEnd > 0 || time >= length - 0.02) : session.PlaybackState == MediaPlaybackState.Paused && time >= length - 0.05);
            if (!over) continue;
            if (player.Loops)
            {
                session.Position = TimeSpan.FromSeconds(player.Start);
                player.Media.Play();
                continue;
            }
            player.Media.Pause();
            player.Began = false;
            if (player.Rewinds) session.Position = TimeSpan.FromSeconds(player.Start);
            // Back to its picture, or out of sight if it shows only while playing.
            if (player.View != null && (player.Rewinds || player.Hides || player.Full)) player.View.Visibility = Visibility.Collapsed;
            canvas.Invalidate();
        }
    }

    /// The pictures of movies and sounds that show only while they play.
    HashSet<string>? HiddenMedia()
    {
        if (scene is not JsonElement slide) return null;
        HashSet<string>? hidden = null;
        foreach (var node in MediaNodes(slide))
        {
            if (node.Get("media")?.Flag("hide") != true || node.Str("id") is not string id) continue;
            if (players.TryGetValue(id, out var player) && player.Media.PlaybackSession.PlaybackState == MediaPlaybackState.Playing) continue;
            (hidden ??= new()).Add(id);
        }
        return hidden;
    }

    void StopMedia()
    {
        foreach (var player in players.Values)
        {
            player.Media.Pause();
            player.View?.SetMediaPlayer(null);
            player.Media.Dispose();
        }
        players.Clear();
        loading.Clear();
        overlay.Children.Clear();
    }

    /// The movie or sound under a point of the window, if its picture is there.
    string? MediaAt(Point point)
    {
        if (scene is not JsonElement slide || transition != null) return null;
        float across = (float)canvas.ActualWidth, down = (float)canvas.ActualHeight, width = slide.Num("w"), height = slide.Num("h");
        if (width <= 0 || height <= 0) return null;
        var scale = Math.Min(across / width, down / height);
        var x = (point.X - (across - width * scale) / 2) / scale;
        var y = (point.Y - (down - height * scale) / 2) / scale;
        var hidden = HiddenMedia();
        foreach (var node in MediaNodes(slide).Reverse())
        {
            if (node.Str("id") is not string id || hidden?.Contains(id) == true || node.Get("media")?.Str("path") == null) continue;
            if (x >= node.Num("x") && y >= node.Num("y") && x <= node.Num("x") + node.Num("w") && y <= node.Num("y") + node.Num("h")) return id;
        }
        return null;
    }

    /// The sound a slide's transition plays, in place of the one playing; a looping sound plays on until then.
    async Task TransitionSound(JsonElement timeline)
    {
        if (timeline.ValueKind != JsonValueKind.Object || timeline.Get("sound") is not JsonElement next || next.ValueKind != JsonValueKind.Object) return;
        sound?.Dispose();
        sound = null;
        if (next.Flag("stop") || next.Str("path") is not string part) return;
        var file = await PartFile(part);
        if (file == null || closed) return;
        sound = new MediaPlayer { Source = MediaSource.CreateFromUri(file), IsLoopingEnabled = next.Flag("loop") };
        sound.Play();
    }

    void CloseMedia()
    {
        StopMedia();
        sound?.Dispose();
        sound = null;
        try
        {
            if (Directory.Exists(folder)) Directory.Delete(folder, true);
        }
        catch (IOException)
        {
        }
    }
}
