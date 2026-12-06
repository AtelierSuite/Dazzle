using System.Numerics;
using System.Text.Json;
using System.Text.Json.Nodes;
using Dazzle.Engine;
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Geometry;
using Microsoft.Graphics.Canvas.UI.Xaml;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.Foundation;
using Windows.System;
using Windows.UI;

namespace Dazzle.Slides;

/// The slide being edited, with its selection: shapes are picked, moved,
/// turned and resized with handles. The counterpart of Web/app/canvas.js.
public sealed partial class SlideCanvas : UserControl
{
    const float Margin = 28;
    const float HandleSize = 8;
    const float RotateReach = 26;
    const float SnapReach = 6;

    /// A shape where it stands on the slide: a group's member turned and flipped as its group is.
    readonly record struct Piece(JsonElement Node, string Id, Rect Box, float Rot, bool FlipH, bool FlipV)
    {
        public bool Locked => Node.Flag("locked");
        public bool IsGroup => Node.Flag("grp");
        public bool IsArt => Node.Flag("art");
        public JsonElement? Ends => Node.Get("ends");
        public Vector2 Centre => new((float)(Box.X + Box.Width / 2), (float)(Box.Y + Box.Height / 2));
    }

    readonly record struct Frame(Rect Box, float Rot);

    readonly EngineClient engine;
    readonly MediaStore media;
    readonly ScenePainter painter;
    readonly CanvasControl canvas = new();

    JsonElement? scene;
    CanvasCommandList? recording, lifted;
    string? slideId;
    int revision = -1, asked;
    List<string> selection = new();
    /// The groups opened to pick their members, outermost first.
    List<string> openGroups = new();
    float scale = 1;
    Vector2 origin;

    enum Drag { None, Move, Resize, Rotate, Band, End }
    Drag drag;
    Vector2 dragStart, dragNow;
    int dragHandle;
    bool dragMoved, dragUnsnapped, dragStepped;
    /// Where a drag has the shapes it moves, and the lines it is caught on.
    Dictionary<string, Frame> preview = new();
    List<(bool Across, float At)> guides = new();
    /// A connector's end being dragged: where it is, the site it has settled on and those nearby.
    string dragEnd = "end";
    Vector2 endPoint;
    JsonElement? endSite;
    List<JsonElement> sites = new(), nearSites = new();

    public Color Accent = Color.FromArgb(255, 0xE8, 0x61, 0x2E);
    /// 0 fits the slide in the window; otherwise slide points to pixels.
    public double Zoom { get; private set; }
    public event Action<Point>? ContextRequested;
    public event Action? ZoomChanged;
    public event Action? CropRequested;

    public SlideCanvas(EngineClient engine, MediaStore media)
    {
        this.engine = engine;
        this.media = media;
        painter = new ScenePainter(media) { Editing = true };
        var layers = new Grid();
        layers.Children.Add(canvas);
        layers.Children.Add(overlay);
        Content = layers;
        canvas.SizeChanged += (_, _) => EndText();
        IsTabStop = true;
        UseSystemFocusVisuals = false;
        canvas.Draw += (_, e) => Draw(e.DrawingSession);
        canvas.CreateResources += (_, _) =>
        {
            recording = null;
            lifted = null;
            DropPreview();
        };
        settle.Tick += (_, _) =>
        {
            settle.Stop();
            DropPreview();
            canvas.Invalidate();
        };
        media.Loaded += Redraw;
        PointerPressed += OnPressed;
        PointerMoved += OnMoved;
        PointerReleased += OnReleased;
        PointerCanceled += (_, _) => Cancel();
        DoubleTapped += OnDoubleTapped;
        RightTapped += (_, e) => ContextRequested?.Invoke(e.GetPosition(this));
        KeyDown += OnKey;
        PointerWheelChanged += OnWheel;
    }

    public float Scale => scale;
    public JsonElement? Scene => scene;

    public void Redraw()
    {
        recording = null;
        lifted = null;
        DropPreview();
        canvas.Invalidate();
    }

    /// The session changed: show the selected slide as it is now, and what is selected on it.
    public void Show(EngineState state)
    {
        selection = state.SelectedShapes;
        openGroups = state.OpenGroups;
        var entry = state.Slides.FirstOrDefault(slide => slide.Id == state.SelectedSlide);
        if (entry == null)
        {
            scene = null;
            slideId = null;
            Redraw();
            return;
        }
        if (entry.Id != slideId || entry.Revision != revision)
        {
            slideId = entry.Id;
            revision = entry.Revision;
            _ = Load(entry.Id);
        }
        canvas.Invalidate();
    }

    async Task Load(string id)
    {
        var request = ++asked;
        var result = await engine.Call("scene", new JsonObject { ["slide"] = id, ["editing"] = true }, quiet: true);
        if (request != asked || !result.Ok) return;
        scene = result.Result;
        if (editor == null) painter.HiddenText = null;
        // What a drag showed stays until the slide is drawn with it.
        if (drag == Drag.None)
        {
            preview.Clear();
            painter.Skipped = null;
        }
        Redraw();
    }

    // MARK: - Drawing

    void Draw(CanvasDrawingSession session)
    {
        if (scene is not JsonElement slide) return;
        float width = slide.Num("w"), height = slide.Num("h");
        if (width <= 0 || height <= 0) return;
        scale = Zoom > 0 ? (float)Zoom : FitScale(width, height);
        if (Zoom == 0 && zoomGoal == 0) pan = panGoal = Vector2.Zero;
        pan = Clamped(pan, scale);
        origin = (Viewport - new Vector2(width, height) * scale) / 2 + pan;
        var view = Matrix3x2.CreateScale(scale) * Matrix3x2.CreateTranslation(origin);

        var frame = new Rect(origin.X, origin.Y, width * scale, height * scale);
        for (var spread = 4; spread >= 1; spread--)
        {
            session.FillRoundedRectangle(new Rect(frame.X - spread, frame.Y - spread + 2, frame.Width + spread * 2, frame.Height + spread * 2), spread, spread, Color.FromArgb(10, 0, 0, 0));
        }
        if (recording == null)
        {
            recording = new CanvasCommandList(session);
            using var record = recording.CreateDrawingSession();
            painter.Draw(record, slide);
        }
        if (Moving && Preview(new Vector2(width, height)) is CanvasRenderTarget picture)
        {
            session.DrawImage(picture, frame, picture.Bounds, 1, CanvasImageInterpolation.Linear);
        }
        else
        {
            session.Transform = view;
            using (session.CreateLayer(1, new Rect(0, 0, width, height)))
            {
                session.DrawImage(recording);
                if (painter.Skipped is HashSet<string> moving && moving.Count > 0)
                {
                    if (lifted == null)
                    {
                        lifted = new CanvasCommandList(session);
                        using var record = lifted.CreateDrawingSession();
                        painter.DrawShapes(record, slide, moving);
                    }
                    // Every shape of a move goes the same way.
                    var first = Find(moving.First());
                    var offset = first is Piece piece && preview.TryGetValue(piece.Id, out var now)
                        ? new Vector2((float)(now.Box.X - piece.Box.X), (float)(now.Box.Y - piece.Box.Y)) : Vector2.Zero;
                    session.Transform = Matrix3x2.CreateTranslation(offset) * view;
                    session.DrawImage(lifted);
                }
            }
            session.Transform = Matrix3x2.Identity;
        }

        foreach (var (across, at) in guides)
        {
            if (across) session.DrawLine(origin.X, origin.Y + at * scale, origin.X + width * scale, origin.Y + at * scale, Accent, 1);
            else session.DrawLine(origin.X + at * scale, origin.Y, origin.X + at * scale, origin.Y + height * scale, Accent, 1);
        }
        if (openGroups.Count > 0 && Opened(openGroups.Take(openGroups.Count - 1)).FirstOrDefault(piece => piece.Id == openGroups[^1]) is { Id: not null } open)
        {
            using var dashes = new CanvasStrokeStyle { CustomDashStyle = [4, 3] };
            using var around = CanvasGeometry.CreatePolygon(session, Corners(open.Box, open.Rot));
            session.DrawGeometry(around, Color.FromArgb(150, Accent.R, Accent.G, Accent.B), 1, dashes);
        }
        var chosen = Selected().ToList();
        foreach (var piece in chosen)
        {
            var now = preview.TryGetValue(piece.Id, out var moved) ? moved : new Frame(piece.Box, piece.Rot);
            var alone = chosen.Count == 1 && !piece.Locked;
            if (alone && piece.Ends is JsonElement ends)
            {
                Ends(session, piece, ends, now);
                continue;
            }
            Outline(session, now, alone && drag is Drag.None or Drag.Resize or Drag.Rotate);
        }
        if (drag == Drag.Band)
        {
            var band = Band();
            session.FillRectangle(band, Color.FromArgb(40, Accent.R, Accent.G, Accent.B));
            session.DrawRectangle(band, Accent, 1);
        }
    }

    static Matrix3x2 Turn(Rect box, float rotation)
    {
        var centre = new Vector2((float)(box.X + box.Width / 2), (float)(box.Y + box.Height / 2));
        return rotation == 0 ? Matrix3x2.Identity : Matrix3x2.CreateRotation(rotation * MathF.PI / 180, centre);
    }

    /// A frame on screen, turned as it is: its four corners.
    Vector2[] Corners(Rect box, float rotation)
    {
        var turn = Turn(box, rotation);
        Vector2[] corners = [new((float)box.Left, (float)box.Top), new((float)box.Right, (float)box.Top), new((float)box.Right, (float)box.Bottom), new((float)box.Left, (float)box.Bottom)];
        return corners.Select(corner => ToView(Vector2.Transform(corner, turn))).ToArray();
    }

    Vector2 ToView(Vector2 point) => point * scale + origin;
    Vector2 ToSlide(Point point) => (new Vector2((float)point.X, (float)point.Y) - origin) / scale;

    static readonly (float X, float Y)[] Handles = [(0, 0), (0.5f, 0), (1, 0), (1, 0.5f), (1, 1), (0.5f, 1), (0, 1), (0, 0.5f)];

    static Vector2 HandlePoint(Vector2[] corners, int handle)
    {
        var (x, y) = Handles[handle];
        var top = Vector2.Lerp(corners[0], corners[1], x);
        var bottom = Vector2.Lerp(corners[3], corners[2], x);
        return Vector2.Lerp(top, bottom, y);
    }

    /// The knob a shape is turned by, out from the middle of its top edge.
    static Vector2 RotateKnob(Vector2[] corners)
    {
        var top = Vector2.Lerp(corners[0], corners[1], 0.5f);
        var up = corners[0] - corners[3];
        return up.LengthSquared() < 0.01f ? top - new Vector2(0, RotateReach) : top + Vector2.Normalize(up) * RotateReach;
    }

    void Knob(CanvasDrawingSession session, Vector2 point, bool round = false, bool filled = false)
    {
        var rect = new Rect(point.X - HandleSize / 2, point.Y - HandleSize / 2, HandleSize, HandleSize);
        var radius = round ? HandleSize / 2 : 2;
        session.FillRoundedRectangle(rect, radius, radius, filled ? Accent : Microsoft.UI.Colors.White);
        session.DrawRoundedRectangle(rect, radius, radius, Accent, 1.25f);
    }

    void Outline(CanvasDrawingSession session, Frame frame, bool handles)
    {
        var corners = Corners(frame.Box, frame.Rot);
        using var outline = CanvasGeometry.CreatePolygon(session, corners);
        session.DrawGeometry(outline, Accent, 1.5f);
        if (!handles) return;
        var knob = RotateKnob(corners);
        session.DrawLine(Vector2.Lerp(corners[0], corners[1], 0.5f), knob, Accent, 1);
        Knob(session, knob, round: true);
        for (var handle = 0; handle < Handles.Length; handle++) Knob(session, HandlePoint(corners, handle));
    }

    /// A connector's two ends, filled where they are attached to a shape.
    void Ends(CanvasDrawingSession session, Piece piece, JsonElement ends, Frame now)
    {
        var shift = new Vector2((float)(now.Box.X - piece.Box.X), (float)(now.Box.Y - piece.Box.Y));
        Vector2 At(string name) => new Vector2(ends.Get(name)?.Num("x") ?? 0, ends.Get(name)?.Num("y") ?? 0) + shift;
        if (drag == Drag.End)
        {
            var still = At(dragEnd == "start" ? "end" : "start");
            session.DrawLine(ToView(still), ToView(endPoint), Accent, 1.5f);
            foreach (var site in nearSites)
            {
                var point = ToView(new Vector2(site.Num("x"), site.Num("y")));
                var settled = endSite is JsonElement on && on.Num("shape") == site.Num("shape") && on.Num("site") == site.Num("site");
                session.FillCircle(point, settled ? 5 : 3, settled ? Accent : Color.FromArgb(160, Accent.R, Accent.G, Accent.B));
            }
        }
        foreach (var name in new[] { "start", "end" })
        {
            var dragged = drag == Drag.End && dragEnd == name;
            var attached = dragged ? endSite != null : ends.Get(name)?.Flag("attached") ?? false;
            Knob(session, ToView(dragged ? endPoint : At(name)), round: true, filled: attached);
        }
    }

    // MARK: - Finding shapes

    static Piece Standing(JsonElement node) => new(node, node.Str("id") ?? "", node.Box(), node.Num("rot"), node.Flag("fh"), node.Flag("fv"));

    /// A group's member where the group shows it on the slide.
    static Piece Standing(JsonElement member, Piece group)
    {
        var box = member.Box();
        var centre = group.Centre;
        var middle = new Vector2((float)(box.X + box.Width / 2), (float)(box.Y + box.Height / 2));
        var rotation = member.Num("rot");
        bool flipH = member.Flag("fh"), flipV = member.Flag("fv");
        if (group.FlipH)
        {
            middle.X = 2 * centre.X - middle.X;
            flipH = !flipH;
            rotation = -rotation;
        }
        if (group.FlipV)
        {
            middle.Y = 2 * centre.Y - middle.Y;
            flipV = !flipV;
            rotation = -rotation;
        }
        if (group.Rot != 0) middle = Vector2.Transform(middle, Matrix3x2.CreateRotation(group.Rot * MathF.PI / 180, centre));
        rotation = ((rotation + group.Rot) % 360 + 360) % 360;
        return new Piece(member, member.Str("id") ?? "", new Rect(middle.X - box.Width / 2, middle.Y - box.Height / 2, box.Width, box.Height), rotation, flipH, flipV);
    }

    /// The slide's shapes, topmost last, with the groups named opened: each one's members in its place.
    List<Piece> Opened(IEnumerable<string> groups)
    {
        var shapes = scene?.Items("shapes").Select(Standing).ToList() ?? new();
        foreach (var id in groups)
        {
            var index = shapes.FindIndex(piece => piece.Id == id);
            if (index < 0 || !shapes[index].IsGroup) break;
            var group = shapes[index];
            shapes.RemoveAt(index);
            shapes.InsertRange(index, group.Node.Items("children").Select(child => Standing(child, group)));
        }
        return shapes;
    }

    List<Piece> Shapes() => Opened(openGroups);

    public string? Source(string id) => Find(id)?.Node.Str("src");

    Piece? Find(string id)
    {
        foreach (var piece in Shapes())
        {
            if (piece.Id == id) return piece;
        }
        return null;
    }

    IEnumerable<Piece> Selected() => Shapes().Where(piece => selection.Contains(piece.Id));

    /// The topmost of `shapes` under a point on the slide.
    Piece? Hit(List<Piece> shapes, Vector2 point)
    {
        // Lines are thin: a little room round them.
        var slack = 4 / scale;
        for (var index = shapes.Count - 1; index >= 0; index--)
        {
            var piece = shapes[index];
            if (piece.IsArt || !Matrix3x2.Invert(Turn(piece.Box, piece.Rot), out var back)) continue;
            var local = Vector2.Transform(point, back);
            if (local.X >= piece.Box.Left - slack && local.X <= piece.Box.Right + slack && local.Y >= piece.Box.Top - slack && local.Y <= piece.Box.Bottom + slack) return piece;
        }
        return null;
    }

    /// What a click picks: a group whole; clicked again, the member under the pointer inside it.
    (Piece? Piece, List<string> Groups) Pick(Vector2 point, bool entering)
    {
        var groups = new List<string>(openGroups);
        while (groups.Count > 0)
        {
            var parent = Opened(groups.Take(groups.Count - 1)).FirstOrDefault(piece => piece.Id == groups[^1]);
            var found = Hit(Opened(groups), point);
            if (found is Piece inside && parent.Id != null && parent.Node.Items("children").Any(child => child.Str("id") == inside.Id))
            {
                return entering ? Enter(inside, groups, point) : (inside, groups);
            }
            groups.RemoveAt(groups.Count - 1);
        }
        var top = Hit(Opened([]), point);
        if (top is not Piece piece) return (null, new());
        return entering ? Enter(piece, new(), point) : (piece, new());
    }

    (Piece? Piece, List<string> Groups) Enter(Piece piece, List<string> groups, Vector2 point)
    {
        if (!piece.IsGroup || piece.Locked || selection.Count != 1 || selection[0] != piece.Id) return (piece, groups);
        var deeper = groups.Append(piece.Id).ToList();
        if (Hit(Opened(deeper), point) is not Piece member || !piece.Node.Items("children").Any(child => child.Str("id") == member.Id)) return (piece, groups);
        return (member, deeper);
    }

    void Select(List<string> ids, List<string>? groups = null)
    {
        selection = ids;
        openGroups = groups ?? (ids.Count > 0 ? openGroups : new());
        canvas.Invalidate();
        var shapes = new JsonArray();
        foreach (var id in ids) shapes.Add(id);
        var opened = new JsonArray();
        foreach (var id in openGroups) opened.Add(id);
        _ = engine.Call("select", new JsonObject { ["shapes"] = shapes, ["groups"] = opened });
    }

    // MARK: - Pointer

    static bool Down(VirtualKey key) => InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);

    void OnPressed(object sender, PointerRoutedEventArgs e)
    {
        EndText();
        Focus(FocusState.Pointer);
        var point = e.GetCurrentPoint(canvas);
        if (!point.Properties.IsLeftButtonPressed && !point.Properties.IsRightButtonPressed) return;
        var at = ToSlide(point.Position);
        var where = new Vector2((float)point.Position.X, (float)point.Position.Y);
        dragStart = dragNow = at;
        dragMoved = false;
        preview.Clear();
        guides.Clear();
        if (painter.Skipped != null)
        {
            painter.Skipped = null;
            recording = null;
            lifted = null;
        }

        var chosen = Selected().ToList();
        if (point.Properties.IsLeftButtonPressed && chosen.Count == 1 && !chosen[0].Locked)
        {
            var single = chosen[0];
            if (single.Ends is JsonElement ends)
            {
                foreach (var name in new[] { "start", "end" })
                {
                    var end = ToView(new Vector2(ends.Get(name)?.Num("x") ?? 0, ends.Get(name)?.Num("y") ?? 0));
                    if (Vector2.Distance(end, where) > HandleSize) continue;
                    drag = Drag.End;
                    dragEnd = name;
                    endPoint = at;
                    endSite = null;
                    sites.Clear();
                    nearSites.Clear();
                    _ = LoadSites();
                    CapturePointer(e.Pointer);
                    return;
                }
            }
            else
            {
                var corners = Corners(single.Box, single.Rot);
                if (Vector2.Distance(RotateKnob(corners), where) <= HandleSize)
                {
                    drag = Drag.Rotate;
                    CapturePointer(e.Pointer);
                    return;
                }
                for (var handle = 0; handle < Handles.Length; handle++)
                {
                    if (Vector2.Distance(HandlePoint(corners, handle), where) > HandleSize) continue;
                    drag = Drag.Resize;
                    dragHandle = handle;
                    CapturePointer(e.Pointer);
                    return;
                }
            }
        }

        var extending = e.KeyModifiers.HasFlag(VirtualKeyModifiers.Shift) || e.KeyModifiers.HasFlag(VirtualKeyModifiers.Control);
        var (hit, groups) = Pick(at, !extending && point.Properties.IsLeftButtonPressed);
        if (hit is Piece piece)
        {
            if (extending)
            {
                var current = groups.SequenceEqual(openGroups) ? selection : new List<string>();
                Select(current.Contains(piece.Id) ? current.Where(other => other != piece.Id).ToList() : current.Append(piece.Id).ToList(), groups);
            }
            else if (!selection.Contains(piece.Id))
            {
                Select([piece.Id], groups);
            }
            if (point.Properties.IsLeftButtonPressed)
            {
                drag = Drag.Move;
                CapturePointer(e.Pointer);
            }
        }
        else
        {
            if (!extending && (selection.Count > 0 || openGroups.Count > 0)) Select([], new());
            if (point.Properties.IsLeftButtonPressed)
            {
                drag = Drag.Band;
                CapturePointer(e.Pointer);
            }
        }
    }

    async Task LoadSites()
    {
        var result = await engine.Call("connectionSites", quiet: true);
        if (result.Ok && result.Result.ValueKind == JsonValueKind.Array) sites = result.Result.EnumerateArray().ToList();
    }

    void OnMoved(object sender, PointerRoutedEventArgs e)
    {
        var point = e.GetCurrentPoint(canvas);
        if (drag == Drag.None)
        {
            ProtectedCursor = InputSystemCursor.Create(Hit(Shapes(), ToSlide(point.Position)) != null ? InputSystemCursorShape.SizeAll : InputSystemCursorShape.Arrow);
            return;
        }
        dragNow = ToSlide(point.Position);
        dragUnsnapped = e.KeyModifiers.HasFlag(VirtualKeyModifiers.Menu);
        dragStepped = e.KeyModifiers.HasFlag(VirtualKeyModifiers.Shift);
        if (!dragMoved && Vector2.Distance(dragNow, dragStart) * scale > 3)
        {
            dragMoved = true;
            // The slide's own shapes are lifted off it and follow the pointer.
            if (drag == Drag.Move && openGroups.Count == 0)
            {
                painter.Skipped = Selected().Where(piece => !piece.Locked).Select(piece => piece.Id).ToHashSet();
                recording = null;
                lifted = null;
            }
        }
        if (dragMoved) Follow();
        canvas.Invalidate();
    }

    /// Where the drag has what it moves, now.
    void Follow()
    {
        var delta = dragNow - dragStart;
        guides.Clear();
        switch (drag)
        {
            case Drag.Move:
            {
                var moving = Selected().Where(piece => !piece.Locked).ToList();
                if (!dragUnsnapped) delta = Snapped(moving, delta);
                foreach (var piece in moving) preview[piece.Id] = new Frame(new Rect(piece.Box.X + delta.X, piece.Box.Y + delta.Y, piece.Box.Width, piece.Box.Height), piece.Rot);
                break;
            }
            case Drag.Rotate when Selected().FirstOrDefault() is { Id: not null } piece:
            {
                var angle = MathF.Atan2(dragNow.Y - piece.Centre.Y, dragNow.X - piece.Centre.X) * 180 / MathF.PI + 90;
                // Steps of 15 degrees with Shift, and catching at each quarter turn.
                if (dragStepped) angle = MathF.Round(angle / 15) * 15;
                else foreach (var step in new[] { 0f, 90, 180, 270, 360 }) if (MathF.Abs(angle - step) < 3) angle = step;
                preview[piece.Id] = new Frame(piece.Box, MathF.Round(((angle % 360) + 360) % 360 * 10) / 10);
                break;
            }
            case Drag.Resize when Selected().FirstOrDefault() is { Id: not null } piece:
                preview[piece.Id] = new Frame(Resized(piece, delta), piece.Rot);
                break;
            case Drag.End:
            {
                float Distance(JsonElement site) => Vector2.Distance(new Vector2(site.Num("x"), site.Num("y")), dragNow) * scale;
                nearSites = sites.Where(site => Distance(site) < 90).ToList();
                var settled = nearSites.Where(site => Distance(site) < 10).OrderBy(Distance).ToList();
                endSite = settled.Count > 0 ? settled[0] : null;
                endPoint = endSite is JsonElement on ? new Vector2(on.Num("x"), on.Num("y")) : dragNow;
                break;
            }
        }
    }

    static Rect Bounds(Rect box, float rotation)
    {
        if (rotation == 0) return box;
        var turn = Turn(box, rotation);
        var corners = new[] { new Vector2((float)box.Left, (float)box.Top), new((float)box.Right, (float)box.Top), new((float)box.Right, (float)box.Bottom), new((float)box.Left, (float)box.Bottom) }
            .Select(corner => Vector2.Transform(corner, turn)).ToList();
        float left = corners.Min(corner => corner.X), top = corners.Min(corner => corner.Y);
        return new Rect(left, top, corners.Max(corner => corner.X) - left, corners.Max(corner => corner.Y) - top);
    }

    /// How far a move goes, caught on the slide's edges and middle and on other shapes' edges and middles.
    Vector2 Snapped(List<Piece> moving, Vector2 delta)
    {
        if (moving.Count == 0 || scene is not JsonElement slide) return delta;
        var box = Rect.Empty;
        foreach (var piece in moving) box.Union(Bounds(new Rect(piece.Box.X + delta.X, piece.Box.Y + delta.Y, piece.Box.Width, piece.Box.Height), piece.Rot));
        var across = new List<float> { 0, slide.Num("w") / 2, slide.Num("w") };
        var down = new List<float> { 0, slide.Num("h") / 2, slide.Num("h") };
        foreach (var other in Shapes())
        {
            if (other.IsArt || moving.Any(piece => piece.Id == other.Id)) continue;
            var bounds = Bounds(other.Box, other.Rot);
            across.AddRange([(float)bounds.Left, (float)(bounds.Left + bounds.Width / 2), (float)bounds.Right]);
            down.AddRange([(float)bounds.Top, (float)(bounds.Top + bounds.Height / 2), (float)bounds.Bottom]);
        }
        var limit = SnapReach / scale;
        (float Distance, float Target)? Best(float[] edges, List<float> targets)
        {
            (float Distance, float Target)? found = null;
            foreach (var edge in edges)
            {
                foreach (var target in targets)
                {
                    var distance = target - edge;
                    if (MathF.Abs(distance) <= limit && (found == null || MathF.Abs(distance) < MathF.Abs(found.Value.Distance))) found = (distance, target);
                }
            }
            return found;
        }
        var x = Best([(float)box.Left, (float)(box.Left + box.Width / 2), (float)box.Right], across);
        var y = Best([(float)box.Top, (float)(box.Top + box.Height / 2), (float)box.Bottom], down);
        if (x != null) guides.Add((false, x.Value.Target));
        if (y != null) guides.Add((true, y.Value.Target));
        return delta + new Vector2(x?.Distance ?? 0, y?.Distance ?? 0);
    }

    /// A frame with the handle being dragged moved: its edges move along its own axes, turned as it is.
    Rect Resized(Piece piece, Vector2 delta)
    {
        var box = piece.Box;
        var turn = Turn(box, piece.Rot);
        if (!Matrix3x2.Invert(turn, out var back)) return box;
        var local = Vector2.TransformNormal(delta, back);
        var (hx, hy) = Handles[dragHandle];
        double left = box.Left, top = box.Top, right = box.Right, bottom = box.Bottom;
        if (hx == 0) left = Math.Min(left + local.X, right - 1);
        if (hx == 1) right = Math.Max(right + local.X, left + 1);
        if (hy == 0) top = Math.Min(top + local.Y, bottom - 1);
        if (hy == 1) bottom = Math.Max(bottom + local.Y, top + 1);
        if (dragStepped && hx != 0.5f && hy != 0.5f && box.Width > 0 && box.Height > 0)
        {
            // A corner with Shift keeps the shape's proportions.
            var factor = Math.Max((right - left) / box.Width, (bottom - top) / box.Height);
            if (hx == 0) left = right - box.Width * factor; else right = left + box.Width * factor;
            if (hy == 0) top = bottom - box.Height * factor; else bottom = top + box.Height * factor;
        }
        var centre = Vector2.Transform(new Vector2((float)(left + right) / 2, (float)(top + bottom) / 2), turn);
        return new Rect(centre.X - (right - left) / 2, centre.Y - (bottom - top) / 2, right - left, bottom - top);
    }

    void OnReleased(object sender, PointerRoutedEventArgs e)
    {
        ReleasePointerCapture(e.Pointer);
        var ended = drag;
        drag = Drag.None;
        guides.Clear();
        var committed = false;
        if (ended == Drag.Band)
        {
            if (dragMoved)
            {
                var band = Band();
                var inside = Shapes()
                    .Where(piece => !piece.IsArt && Corners(piece.Box, piece.Rot).All(corner => corner.X >= band.Left && corner.X <= band.Right && corner.Y >= band.Top && corner.Y <= band.Bottom))
                    .Select(piece => piece.Id).ToList();
                Select(inside);
            }
        }
        else if (ended == Drag.End && dragMoved && Selected().FirstOrDefault() is { Id: not null } connector)
        {
            var arguments = new JsonObject { ["id"] = connector.Id, ["end"] = dragEnd, ["x"] = (double)endPoint.X, ["y"] = (double)endPoint.Y };
            if (endSite is JsonElement site)
            {
                arguments["shape"] = (int)site.Num("shape");
                arguments["site"] = (int)site.Num("site");
            }
            _ = engine.Call("setConnectorEnd", arguments);
        }
        else if (ended is Drag.Move or Drag.Resize or Drag.Rotate && dragMoved && preview.Count > 0)
        {
            var frames = new JsonObject();
            foreach (var (id, frame) in preview)
            {
                var entry = new JsonObject { ["x"] = frame.Box.X, ["y"] = frame.Box.Y, ["w"] = frame.Box.Width, ["h"] = frame.Box.Height };
                if (ended == Drag.Rotate) entry["rot"] = (double)frame.Rot;
                frames[id] = entry;
            }
            committed = true;
            _ = Commit(frames);
        }
        dragMoved = false;
        if (!committed) Settle();
        canvas.Invalidate();
    }

    /// The drag's frames, kept on screen until the engine's slide has them.
    async Task Commit(JsonObject frames)
    {
        var before = revision;
        var result = await engine.Call("setFrames", new JsonObject { ["frames"] = frames });
        if (!result.Ok || revision == before) Settle();
    }

    void Settle()
    {
        preview.Clear();
        if (painter.Skipped != null)
        {
            painter.Skipped = null;
            Redraw();
        }
    }

    void Cancel()
    {
        drag = Drag.None;
        guides.Clear();
        Settle();
        canvas.Invalidate();
    }

    Rect Band()
    {
        var from = ToView(dragStart);
        var to = ToView(dragNow);
        return new Rect(Math.Min(from.X, to.X), Math.Min(from.Y, to.Y), Math.Abs(to.X - from.X), Math.Abs(to.Y - from.Y));
    }

    void OnDoubleTapped(object sender, DoubleTappedRoutedEventArgs e)
    {
        var at = ToSlide(e.GetPosition(canvas));
        if (Hit(Shapes(), at) is not Piece piece) return;
        if (piece.Node.Str("kind") == "picture" && !piece.Locked)
        {
            if (!selection.Contains(piece.Id)) Select([piece.Id]);
            CropRequested?.Invoke();
            return;
        }
        if (piece.IsGroup) return;
        if (piece.Node.Has("text") || piece.Node.Has("prompt") || piece.Node.Str("kind") == "table")
        {
            if (!selection.Contains(piece.Id)) Select([piece.Id]);
            BeginText(piece.Id, at);
        }
    }

    // MARK: - Keys

    void OnKey(object sender, KeyRoutedEventArgs e)
    {
        if (editor != null) return;
        if (Down(VirtualKey.Control)) return;
        var step = Down(VirtualKey.Shift) ? 10 : 1;
        switch (e.Key)
        {
            case VirtualKey.Delete or VirtualKey.Back when selection.Count > 0:
                _ = engine.Call("delete");
                break;
            case VirtualKey.Escape when selection.Count > 0 || openGroups.Count > 0:
                // Out of an open group, its member's group is picked whole.
                if (openGroups.Count > 0) Select([openGroups[^1]], openGroups.Take(openGroups.Count - 1).ToList());
                else Select([], new());
                break;
            case VirtualKey.Left when selection.Count > 0: Nudge(-step, 0); break;
            case VirtualKey.Right when selection.Count > 0: Nudge(step, 0); break;
            case VirtualKey.Up when selection.Count > 0: Nudge(0, -step); break;
            case VirtualKey.Down when selection.Count > 0: Nudge(0, step); break;
            case VirtualKey.Enter or VirtualKey.F2 when selection.Count == 1:
                BeginText(selection[0], null);
                break;
            default:
                return;
        }
        e.Handled = true;
    }

    void Nudge(double dx, double dy)
    {
        var frames = new JsonObject();
        foreach (var piece in Selected())
        {
            if (piece.Locked) continue;
            frames[piece.Id] = new JsonObject { ["x"] = piece.Box.X + dx, ["y"] = piece.Box.Y + dy, ["w"] = piece.Box.Width, ["h"] = piece.Box.Height };
        }
        if (frames.Count > 0) _ = engine.Call("setFrames", new JsonObject { ["frames"] = frames });
    }
}
