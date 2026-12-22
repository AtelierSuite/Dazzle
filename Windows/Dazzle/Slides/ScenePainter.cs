using System.Numerics;
using System.Text.Json;
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Brushes;
using Microsoft.Graphics.Canvas.Effects;
using Microsoft.Graphics.Canvas.Geometry;
using Microsoft.Graphics.Canvas.Text;
using Windows.Foundation;
using Windows.UI;

namespace Dazzle.Slides;

/// Draws a slide from the scene the engine describes (Engine/DazzleBridge/WebRenderer.swift)
/// with Win2D: the background, the master's and layout's artwork, then each
/// shape's outline, picture and text in its own space. The counterpart of
/// Web/app/slide.js; one slide point is one unit, and whoever shows the slide scales it.
public sealed class ScenePainter
{
    readonly MediaStore media;

    /// Prompts in empty placeholders and badges on media.
    public bool Editing;
    public (int Row, int Column)? HiddenCell;
    /// A shape whose text is left out, being typed into elsewhere.
    public string? HiddenText;
    /// Shapes of the slide left out, drawn apart while they are dragged.
    public HashSet<string>? Skipped;
    /// How a slideshow's animations leave each shape for now.
    public JsonElement? Frame;
    JsonElement? paragraphLooks;
    internal List<(Rect Bounds, Vector2 Delta)>? TextMoves;
    internal float TextProgress;

    public ScenePainter(MediaStore media)
    {
        this.media = media;
    }

    public void Draw(CanvasDrawingSession session, JsonElement scene, bool background = true, bool shapes = true)
    {
        var view = session.Transform;
        var size = new Rect(0, 0, scene.Num("w"), scene.Num("h"));
        // A zoom's picture of a slide without its background has none.
        if (background && scene.Get("bg") is JsonElement fill)
        {
            session.FillRectangle(size, Microsoft.UI.Colors.White);
            using var area = CanvasGeometry.CreateRectangle(session, size);
            Fill(session, area, fill, size);
        }
        if (background)
            foreach (var node in scene.Items("art")) Node(session, node, Matrix3x2.Identity, view);
        if (!shapes) { session.Transform = view; return; }
        foreach (var node in scene.Items("shapes"))
        {
            if (Skipped != null && node.Str("id") is string id && Skipped.Contains(id)) continue;
            Animated(session, node, view);
        }
        session.Transform = view;
    }

    void Animated(CanvasDrawingSession session, JsonElement node, Matrix3x2 view)
    {
        var id = node.Str("id") ?? "";
        var look = Frame?.Get("shapes")?.Get(id);
#if DEBUG
        if (DebugLook != null) look = DebugLook;
#endif
        paragraphLooks = Frame?.Get("paras")?.Get(id);
        if (look is not JsonElement how || how.ValueKind != JsonValueKind.Object || !how.EnumerateObject().Any())
        {
            Node(session, node, Matrix3x2.Identity, view);
            paragraphLooks = null;
            return;
        }
        var opacity = how.Has("o") ? Math.Clamp(how.Num("o"), 0, 1) : 1;
        if (opacity <= 0)
        {
            paragraphLooks = null;
            return;
        }
        recolour = how;
        using var list = new CanvasCommandList(session);
        using (var recording = list.CreateDrawingSession()) Node(recording, node, Matrix3x2.Identity, Matrix3x2.Identity);
        recolour = null;
        paragraphLooks = null;

        DrawAnimated(session, list, how, opacity, node.Box(), Turn(node), view);
    }

    static void DrawAnimated(CanvasDrawingSession session, CanvasCommandList list, JsonElement how, float opacity,
                             Rect bounds, Matrix3x2 turn, Matrix3x2 view)
    {
        float x = (float)bounds.X, y = (float)bounds.Y, width = (float)bounds.Width, height = (float)bounds.Height;
        var centre = new Vector2(x + width / 2, y + height / 2);
        float scaleX = how.Num("s", 1) * how.Num("sx", 1), scaleY = how.Num("s", 1) * how.Num("sy", 1);
        var matrix = Matrix3x2.CreateScale(Math.Max(scaleX, 0.0001f), Math.Max(scaleY, 0.0001f), centre)
            * Matrix3x2.CreateRotation(how.Num("r") * MathF.PI / 180, centre)
            * Matrix3x2.CreateTranslation(how.Num("dx"), how.Num("dy"));
        session.Transform = matrix * view;

        CanvasGeometry? clip = null;
        var own = Matrix3x2.CreateTranslation(x, y) * turn;
        if (how.Get("reveal") is JsonElement reveal)
        {
            const float far = 4000;
            var part = Math.Clamp(reveal.Num("f"), 0, 1);
            var rect = reveal.Str("edge") switch
            {
                "t" => new Rect(-far, -far, width + far * 2, far + height * part),
                "b" => new Rect(-far, height * (1 - part), width + far * 2, far + height * part),
                "l" => new Rect(-far, -far, far + width * part, height + far * 2),
                _ => new Rect(width * (1 - part), -far, far + width * part, height + far * 2),
            };
            clip = CanvasGeometry.CreateRectangle(session, rect).Transform(own);
        }
        else if (how.Has("mask"))
        {
            var data = how.Str("mask") ?? "";
            if (data.Length == 0) return;
            using var outline = SvgPath.Geometry(session, data);
            clip = outline.Transform(own);
        }
        if (clip != null)
        {
            using (session.CreateLayer(opacity, clip)) session.DrawImage(list);
            clip.Dispose();
        }
        else if (opacity < 1)
        {
            using (session.CreateLayer(opacity)) session.DrawImage(list);
        }
        else
        {
            session.DrawImage(list);
        }
    }

#if DEBUG
    public static JsonElement? DebugLook;
#endif
    JsonElement? recolour;

    /// Only the slide's own shapes named, with nothing behind them.
    public void DrawShapes(CanvasDrawingSession session, JsonElement scene, HashSet<string> ids)
    {
        var view = session.Transform;
        foreach (var node in scene.Items("shapes"))
        {
            if (node.Str("id") is string id && ids.Contains(id)) Node(session, node, Matrix3x2.Identity, view);
        }
        session.Transform = view;
    }

    // MARK: - Shapes

    /// A node's turn and flips about its middle, in slide space.
    public static Matrix3x2 Turn(JsonElement node)
    {
        var centre = new Vector2(node.Num("x") + node.Num("w") / 2, node.Num("y") + node.Num("h") / 2);
        var matrix = Matrix3x2.Identity;
        if (node.Flag("fh") || node.Flag("fv")) matrix *= Matrix3x2.CreateScale(node.Flag("fh") ? -1 : 1, node.Flag("fv") ? -1 : 1, centre);
        if (node.Num("rot") != 0) matrix *= Matrix3x2.CreateRotation(node.Num("rot") * MathF.PI / 180, centre);
        return matrix;
    }

    void Node(CanvasDrawingSession session, JsonElement node, Matrix3x2 chain, Matrix3x2 view)
    {
        var parent = chain;
        chain = Turn(node) * chain;
        var shadow = node.Get("shadow");
        var effects = node.Get("effects");
        var glow = effects?.Get("glow");
        var reflection = node.Get("reflection");
        var soft = effects?.Num("soft") ?? 0;
        var blur = effects?.Get("blur")?.Num("r") ?? 0;
        var inner = effects?.Get("inner");
        var preset = effects?.Get("preset");
        if (shadow == null && glow == null && reflection == null && soft <= 0 && blur <= 0 && inner == null && preset == null)
        {
            Body(session, node, chain, view);
            return;
        }
        // The shape drawn apart, so its shadow, glow and reflection come from all of it.
        using var list = new CanvasCommandList(session);
        using (var recording = list.CreateDrawingSession()) Body(recording, node, chain, Matrix3x2.Identity);
        var made = new List<IDisposable>();
        ICanvasImage body = list;
        if (soft > 0)
        {
            var inset = new MorphologyEffect { Source = body, Mode = MorphologyEffectMode.Erode, Width = (int)Math.Clamp(soft / 2, 1, 100), Height = (int)Math.Clamp(soft / 2, 1, 100) };
            var feather = new GaussianBlurEffect { Source = inset, BlurAmount = soft / 4, BorderMode = EffectBorderMode.Soft };
            var faded = new AlphaMaskEffect { Source = body, AlphaMask = feather };
            made.AddRange([inset, feather, faded]);
            body = faded;
        }
        if (blur > 0)
        {
            var blurred = new GaussianBlurEffect { Source = body, BlurAmount = blur / 2, BorderMode = EffectBorderMode.Soft };
            made.Add(blurred);
            body = blurred;
        }
        session.Transform = view;
        if (shadow is JsonElement cast)
        {
            using var effect = new ShadowEffect { Source = body, BlurAmount = cast.Num("blur") / 2, ShadowColor = Json.Color(cast.Str("c")) };
            session.DrawImage(effect, cast.Num("dx"), cast.Num("dy"));
        }
        if (glow is JsonElement halo)
        {
            using var effect = new ShadowEffect { Source = body, BlurAmount = halo.Num("r") / 2, ShadowColor = Json.Color(halo.Str("c")) };
            session.DrawImage(effect);
            session.DrawImage(effect);
        }
        if (reflection is JsonElement mirrored) Reflect(session, node, mirrored, body, parent, chain, view);
        var own = Matrix3x2.CreateTranslation(node.Num("x"), node.Num("y")) * chain;
        if (preset is JsonElement copies && Matrix3x2.Invert(own, out var back))
        {
            using var silhouette = new ShadowEffect { Source = body, BlurAmount = 0, ShadowColor = Json.Color(copies.Str("c")) };
            foreach (var copy in copies.Items("casts"))
            {
                session.Transform = back * Matrix(copy) * own * view;
                session.DrawImage(silhouette);
            }
        }
        session.Transform = view;
        session.DrawImage(body);
        if (inner is JsonElement within)
        {
            // The shape in the shadow's colour, less the shape itself set off and softened.
            var offset = Vector2.TransformNormal(new Vector2(within.Num("dx"), within.Num("dy")), chain);
            using var tone = new ShadowEffect { Source = body, BlurAmount = 0, ShadowColor = Json.Color(within.Str("c")) };
            using var moved = new Transform2DEffect { Source = body, TransformMatrix = Matrix3x2.CreateTranslation(offset) };
            using var soften = new GaussianBlurEffect { Source = moved, BlurAmount = within.Num("blur") / 2, BorderMode = EffectBorderMode.Soft };
            using var cut = new CompositeEffect { Mode = CanvasComposite.DestinationOut };
            cut.Sources.Add(tone);
            cut.Sources.Add(soften);
            session.DrawImage(cut);
        }
        foreach (var effect in made) effect.Dispose();
    }

    static Matrix3x2 Matrix(JsonElement six) => new((float)six[0].GetDouble(), (float)six[1].GetDouble(), (float)six[2].GetDouble(),
        (float)six[3].GetDouble(), (float)six[4].GetDouble(), (float)six[5].GetDouble());

    /// The shape again, upside down below its bottom edge and fading away from where the two meet.
    static void Reflect(CanvasDrawingSession session, JsonElement node, JsonElement reflection, ICanvasImage body, Matrix3x2 parent, Matrix3x2 chain, Matrix3x2 view)
    {
        float y = node.Num("y"), width = node.Num("w"), height = node.Num("h"), turn = node.Num("rot");
        var turned = turn != 0 && reflection.Flag("turns");
        // Mirrored about the shape's own bottom edge, turning with it; or upright, below what the turned shape covers.
        var space = turned || turn == 0 ? chain : parent;
        var bottom = y + height;
        if (turn != 0 && !turned)
        {
            var radians = turn * MathF.PI / 180;
            bottom = y + height / 2 + (MathF.Abs(MathF.Sin(radians)) * width + MathF.Abs(MathF.Cos(radians)) * height) / 2;
        }
        if (!Matrix3x2.Invert(space, out var back)) return;
        var mirror = back * Matrix3x2.CreateScale(1, -1) * Matrix3x2.CreateTranslation(0, 2 * bottom + reflection.Num("dist")) * space;
        var middle = node.Num("x") + width / 2;
        var from = Vector2.Transform(new Vector2(middle, bottom), space);
        var to = Vector2.Transform(new Vector2(middle, bottom - Math.Max(reflection.Num("endPos"), 0.001f) * height), space);
        var stops = new[]
        {
            new CanvasGradientStop { Position = 0, Color = Color.FromArgb((byte)(255 * Math.Clamp(reflection.Num("start"), 0, 1)), 0, 0, 0) },
            new CanvasGradientStop { Position = 0.999f, Color = Color.FromArgb((byte)(255 * Math.Clamp(reflection.Num("end"), 0, 1)), 0, 0, 0) },
            new CanvasGradientStop { Position = 1, Color = Color.FromArgb(0, 0, 0, 0) },
        };
        session.Transform = mirror * view;
        using var fade = new CanvasLinearGradientBrush(session, stops) { StartPoint = from, EndPoint = to };
        ICanvasImage image = body;
        GaussianBlurEffect? soften = null;
        if (reflection.Num("blur") > 0) image = soften = new GaussianBlurEffect { Source = body, BlurAmount = reflection.Num("blur") / 2, BorderMode = EffectBorderMode.Soft };
        using (session.CreateLayer(fade)) session.DrawImage(image);
        soften?.Dispose();
    }

    void Body(CanvasDrawingSession session, JsonElement node, Matrix3x2 chain, Matrix3x2 view)
    {
        var kind = node.Str("kind");
        if (kind == "group")
        {
            var groupColor = recolour;
            var groupParagraphs = paragraphLooks;
            foreach (var child in node.Items("children"))
            {
                if (Skipped != null && child.Str("id") is string id && Skipped.Contains(id)) continue;
                if (Frame == null) Node(session, child, chain, view);
                else Animated(session, child, chain * view);
                recolour = groupColor;
                paragraphLooks = groupParagraphs;
            }
            return;
        }
        // Its own space: the frame's top left corner at the origin.
        session.Transform = Matrix3x2.CreateTranslation(node.Num("x"), node.Num("y")) * chain * view;
        var bounds = new Rect(0, 0, Math.Max(node.Num("w"), 0), Math.Max(node.Num("h"), 0));
        switch (kind)
        {
            case "picture": Picture(session, node, bounds); break;
            case "table": Table(session, node); break;
            case "chart": Chart(session, node, bounds); break;
            case "standin": StandIn(session, node, bounds); break;
            default: Shape(session, node, bounds); break;
        }
    }

    void Shape(CanvasDrawingSession session, JsonElement node, Rect bounds)
    {
        var evenOdd = node.Str("rule") != "nonzero";
        if (node.Str("path") is string path)
        {
            using var outline = SvgPath.Geometry(session, path, evenOdd);
            Depth(session, node, outline);
            if (node.Get("fill") is JsonElement fill)
            {
                if (recolour?.Str("fill") is string tint) session.FillGeometry(outline, Json.Color(tint));
                else Fill(session, outline, fill, bounds);
                // Shaded parts (a cube's sides, a scroll's curls): the fill again, with black or white over it.
                foreach (var shade in node.Items("shades"))
                {
                    using var part = SvgPath.Geometry(session, shade.Str("d") ?? "");
                    Fill(session, part, fill, bounds);
                    var tone = Json.Color(shade.Str("c"));
                    tone.A = (byte)(255 * Math.Clamp(shade.Num("o"), 0, 1));
                    session.FillGeometry(part, tone);
                }
                Bevel(session, node, outline);
            }
        }
        if (node.Get("line") is JsonElement line && (node.Str("strokePath") ?? node.Str("path")) is string strokePath)
        {
            if (recolour?.Str("stroke") is string tint)
            {
                using var edge = SvgPath.Geometry(session, strokePath);
                session.DrawGeometry(edge, Json.Color(tint), Math.Max(line.Num("w", 1), 0.5f));
            }
            else Stroke(session, strokePath, line, bounds);
        }
        var body = node.Get("text");
        var prompt = node.Get("prompt");
        if (body is JsonElement text && !(prompt != null && IsEmpty(text)))
        {
            if (HiddenText == null || HiddenCell != null || node.Str("id") != HiddenText) Text(session, text, node);
        }
        else if (prompt is JsonElement placeholder && Editing)
        {
            if (node.Get("promptRect") is JsonElement rect)
            {
                using var dashes = new CanvasStrokeStyle { CustomDashStyle = [4, 3] };
                session.DrawRectangle(rect.Box(), Color.FromArgb(110, 128, 128, 140), 1, dashes);
            }
            if (HiddenText == null || node.Str("id") != HiddenText) Text(session, placeholder, node, prompt: true);
        }
    }

    static bool IsEmpty(JsonElement body) =>
        body.Items("paras").All(paragraph => paragraph.Items("runs").All(run => run.Flag("br") || string.IsNullOrEmpty(run.Str("t"))));

    /// A shape's sides, as copies of its outline set off behind it, and its contour round its edge.
    /// A bevel, as bands of white or black over the face: each what stays inside the outline set off one way but not the other.
    static void Bevel(CanvasDrawingSession session, JsonElement node, CanvasGeometry outline)
    {
        foreach (var band in node.Get("look3d")?.Items("bands") ?? [])
        {
            using var kept = outline.Transform(Matrix3x2.CreateTranslation(band.Num("kx"), band.Num("ky")));
            using var cut = outline.Transform(Matrix3x2.CreateTranslation(band.Num("xx"), band.Num("xy")));
            using var inside = outline.CombineWith(kept, Matrix3x2.Identity, CanvasGeometryCombine.Intersect);
            using var strip = inside.CombineWith(cut, Matrix3x2.Identity, CanvasGeometryCombine.Exclude);
            var tone = Json.Color(band.Str("c"));
            tone.A = (byte)(255 * Math.Clamp(band.Num("o"), 0, 1));
            session.FillGeometry(strip, tone);
        }
    }

    static void Depth(CanvasDrawingSession session, JsonElement node, CanvasGeometry outline)
    {
        if (node.Get("look3d") is not JsonElement look) return;
        if (look.Get("sides") is JsonElement sides)
        {
            var colours = sides.Items("cs").Select(colour => Json.Color(colour.GetString())).ToList();
            var index = 0;
            foreach (var cast in sides.Items("casts"))
            {
                using var side = outline.Transform(Matrix(cast));
                if (index < colours.Count) session.FillGeometry(side, colours[index]);
                index++;
            }
        }
        if (look.Get("contour") is JsonElement contour)
        {
            using var round = new CanvasStrokeStyle { LineJoin = CanvasLineJoin.Round };
            session.DrawGeometry(outline, Json.Color(contour.Str("c")), contour.Num("w"), round);
        }
    }

    // MARK: - Paint

    /// `box` set in from each edge by `[l, t, r, b]`, fractions of its size.
    static Rect Inset(Rect box, JsonElement? insets)
    {
        if (insets is not JsonElement values || values.ValueKind != JsonValueKind.Array || values.GetArrayLength() < 4) return box;
        double l = values[0].GetDouble(), t = values[1].GetDouble(), r = values[2].GetDouble(), b = values[3].GetDouble();
        return new Rect(box.X + box.Width * l, box.Y + box.Height * t, Math.Max(box.Width * (1 - l - r), 0), Math.Max(box.Height * (1 - t - b), 0));
    }

    static CanvasGradientStop[] Stops(JsonElement paint, float from = 0)
    {
        var stops = paint.Items("stops")
            .Select(stop => new CanvasGradientStop { Position = from + (float)stop[0].GetDouble() * (1 - from), Color = Json.Color(stop[1].GetString()) })
            .ToArray();
        return stops.Length > 0 ? stops : [new CanvasGradientStop { Position = 0, Color = Microsoft.UI.Colors.Transparent }];
    }

    /// Fills an outline with a scene's paint: a colour, a gradient, a pattern or a picture.
    void Fill(CanvasDrawingSession session, CanvasGeometry outline, JsonElement paint, Rect box)
    {
        var kind = paint.Str("t");
        if (kind is "rect" or "shape")
        {
            // Its end colour throughout, then the four bands from the start rectangle
            // out to the tile's edges, each its own linear gradient.
            var focus = Inset(box, paint.Get("focus"));
            var tile = Inset(box, paint.Get("tile"));
            var rings = paint.Items("rings").Select(ring => ring.GetString()).ToList();
            var from = Json.Color(paint.Str("from") ?? rings.LastOrDefault());
            var to = Json.Color(paint.Str("to") ?? rings.FirstOrDefault());
            using var layer = session.CreateLayer(1, outline);
            session.FillRectangle(box, to);
            session.FillRectangle(focus, from);
            Vector2[] outer = [new((float)tile.Left, (float)tile.Top), new((float)tile.Right, (float)tile.Top), new((float)tile.Right, (float)tile.Bottom), new((float)tile.Left, (float)tile.Bottom)];
            Vector2[] inner = [new((float)focus.Left, (float)focus.Top), new((float)focus.Right, (float)focus.Top), new((float)focus.Right, (float)focus.Bottom), new((float)focus.Left, (float)focus.Bottom)];
            var middle = new Vector2((float)(focus.X + focus.Width / 2), (float)(focus.Y + focus.Height / 2));
            (Vector2 Start, Vector2 End)[] lines =
            [
                (new(middle.X, (float)focus.Top), new(middle.X, (float)tile.Top)), (new((float)focus.Right, middle.Y), new((float)tile.Right, middle.Y)),
                (new(middle.X, (float)focus.Bottom), new(middle.X, (float)tile.Bottom)), (new((float)focus.Left, middle.Y), new((float)tile.Left, middle.Y)),
            ];
            var stops = paint.Has("stops") ? Stops(paint) : [new CanvasGradientStop { Position = 0, Color = from }, new CanvasGradientStop { Position = 1, Color = to }];
            for (var side = 0; side < 4; side++)
            {
                if (Vector2.Distance(lines[side].Start, lines[side].End) < 0.001f) continue;
                var next = (side + 1) % 4;
                using var band = CanvasGeometry.CreatePolygon(session, [outer[side], outer[next], inner[next], inner[side]]);
                using var gradient = new CanvasLinearGradientBrush(session, stops) { StartPoint = lines[side].Start, EndPoint = lines[side].End };
                session.FillGeometry(band, gradient);
            }
            return;
        }
        using var brush = Brush(session, paint, box);
        if (brush != null) session.FillGeometry(outline, brush);
    }

    ICanvasBrush? Brush(CanvasDrawingSession session, JsonElement paint, Rect box)
    {
        switch (paint.Str("t"))
        {
            case "solid":
                return new CanvasSolidColorBrush(session, Json.Color(paint.Str("c")));
            case "linear":
            {
                // Across the tile; a scaled gradient's angle is set for a unit square, then stretched to the tile.
                var tile = Inset(box, paint.Get("tile"));
                var angle = paint.Num("angle") * MathF.PI / 180;
                var scaled = paint.Flag("scaled");
                var width = scaled ? 1 : (float)tile.Width;
                var height = scaled ? 1 : (float)tile.Height;
                var half = (MathF.Abs(MathF.Cos(angle)) * width + MathF.Abs(MathF.Sin(angle)) * height) / 2;
                var reach = new Vector2(MathF.Cos(angle) * half, MathF.Sin(angle) * half);
                var transform = Matrix3x2.CreateTranslation((float)(tile.X + tile.Width / 2), (float)(tile.Y + tile.Height / 2));
                if (scaled) transform = Matrix3x2.CreateScale((float)tile.Width, (float)tile.Height) * transform;
                return new CanvasLinearGradientBrush(session, Stops(paint)) { StartPoint = -reach, EndPoint = reach, Transform = transform };
            }
            case "radial":
            {
                // From a circle around the start rectangle to one around the tile.
                var tile = Inset(box, paint.Get("tile"));
                var focus = Inset(box, paint.Get("focus"));
                var centre = new Vector2((float)(tile.X + tile.Width / 2), (float)(tile.Y + tile.Height / 2));
                var radius = MathF.Max(MathF.Sqrt((float)(tile.Width * tile.Width + tile.Height * tile.Height)) / 2, 0.01f);
                var inner = MathF.Sqrt((float)(focus.Width * focus.Width + focus.Height * focus.Height)) / 2;
                var origin = new Vector2((float)(focus.X + focus.Width / 2), (float)(focus.Y + focus.Height / 2));
                return new CanvasRadialGradientBrush(session, Stops(paint, Math.Clamp(inner / radius, 0, 0.99f)))
                {
                    Center = centre, RadiusX = radius, RadiusY = radius, OriginOffset = origin - centre,
                };
            }
            case "pattern":
            {
                // Two colours in a grid of eight by eight cells, repeated from the top left of the area.
                var cell = Math.Max(paint.Num("cell", 1), 0.1f);
                var colors = new Color[64];
                var foreground = Json.Color(paint.Str("fg"));
                var background = Json.Color(paint.Str("bg"));
                var row = 0;
                foreach (var bits in paint.Items("rows"))
                {
                    if (row >= 8) break;
                    for (var column = 0; column < 8; column++) colors[row * 8 + column] = (bits.GetInt32() & (0x80 >> column)) != 0 ? foreground : background;
                    row++;
                }
                var tile = CanvasBitmap.CreateFromColors(session, colors, 8, 8, 96, CanvasAlphaMode.Premultiplied);
                return new CanvasImageBrush(session, tile)
                {
                    ExtendX = CanvasEdgeBehavior.Wrap, ExtendY = CanvasEdgeBehavior.Wrap, Interpolation = CanvasImageInterpolation.NearestNeighbor,
                    Transform = Matrix3x2.CreateScale(cell) * Matrix3x2.CreateTranslation((float)box.X, (float)box.Y),
                };
            }
            case "image":
            {
                if (paint.Str("src") is not string source || media.Peek(source) is not CanvasBitmap bitmap) return null;
                var opacity = paint.Get("fx")?.Num("opacity", 1) ?? 1;
                var size = bitmap.Size;
                if (paint.Get("tile") is JsonElement tile && tile.ValueKind == JsonValueKind.Object)
                {
                    // At 100% a tile is the picture's own size: pixels at 96 to the inch.
                    var pixels = bitmap.SizeInPixels;
                    float sx = tile.Num("sx", 1), sy = tile.Num("sy", 1);
                    var width = pixels.Width * 0.75f * MathF.Abs(sx);
                    var height = pixels.Height * 0.75f * MathF.Abs(sy);
                    var flip = tile.Str("flip");
                    var x = (float)(box.X + (box.Width - width) * tile.Num("ax") + tile.Num("tx"));
                    var y = (float)(box.Y + (box.Height - height) * tile.Num("ay") + tile.Num("ty"));
                    return new CanvasImageBrush(session, bitmap)
                    {
                        ExtendX = flip is "x" or "xy" ? CanvasEdgeBehavior.Mirror : CanvasEdgeBehavior.Wrap,
                        ExtendY = flip is "y" or "xy" ? CanvasEdgeBehavior.Mirror : CanvasEdgeBehavior.Wrap,
                        Transform = Matrix3x2.CreateScale((float)(width / size.Width), (float)(height / size.Height)) * Matrix3x2.CreateTranslation(x, y),
                        Opacity = opacity,
                    };
                }
                return new CanvasImageBrush(session, bitmap)
                {
                    Transform = Matrix3x2.CreateScale((float)(box.Width / size.Width), (float)(box.Height / size.Height))
                        * Matrix3x2.CreateTranslation((float)box.X, (float)box.Y),
                    Opacity = opacity,
                };
            }
            default:
                return null;
        }
    }

    /// Strokes an outline: in its colour, or with a gradient or picture laid across the line's bounds,
    /// with its caps and joins, a compound line as its parallel strokes, and its arrowheads.
    void Stroke(CanvasDrawingSession session, string path, JsonElement line, Rect bounds)
    {
        var colour = Json.Color(line.Str("c"));
        var box = line.Get("box")?.Box() ?? bounds;
        ICanvasBrush? brush = line.Get("paint") is JsonElement paint && paint.Str("t") is not ("rect" or "shape") ? Brush(session, paint, box) : null;
        brush ??= new CanvasSolidColorBrush(session, colour);
        using var held = brush;
        var cap = line.Str("cap") switch
        {
            "round" => CanvasCapStyle.Round,
            "square" => CanvasCapStyle.Square,
            _ => CanvasCapStyle.Flat,
        };

        void Draw(string data, float width)
        {
            using var style = new CanvasStrokeStyle
            {
                StartCap = cap, EndCap = cap,
                LineJoin = line.Str("join") switch
                {
                    "bevel" => CanvasLineJoin.Bevel,
                    "miter" => CanvasLineJoin.MiterOrBevel,
                    _ => CanvasLineJoin.Round,
                },
                MiterLimit = Math.Max(line.Num("miter", 10), 1),
            };
            // Dashes are lengths along the line; Direct2D counts them in line widths.
            var dashes = line.Items("dash").Select(dash => (float)dash.GetDouble() / Math.Max(width, 0.01f)).ToArray();
            if (dashes.Length > 0) style.CustomDashStyle = dashes;
            using var geometry = SvgPath.Geometry(session, data);
            session.DrawGeometry(geometry, brush, width, style);
        }

        if (line.Has("bands"))
        {
            foreach (var band in line.Items("bands")) Draw(band.Str("d") ?? "", band.Num("w"));
        }
        else
        {
            Draw(path, line.Num("w", 1));
        }
        foreach (var head in line.Items("heads"))
        {
            using var geometry = SvgPath.Geometry(session, head.Str("d") ?? "");
            using var round = new CanvasStrokeStyle { LineJoin = CanvasLineJoin.Round };
            if (head.Flag("filled")) session.FillGeometry(geometry, brush);
            session.DrawGeometry(geometry, brush, line.Num("w", 1), round);
        }
    }

    // MARK: - Pictures

    void Picture(CanvasDrawingSession session, JsonElement node, Rect bounds)
    {
        var path = node.Str("path") ?? $"M0 0H{bounds.Width}V{bounds.Height}H0Z";
        using var outline = SvgPath.Geometry(session, path, evenOdd: false);
        Depth(session, node, outline);
        using (session.CreateLayer(1, outline))
        {
            if (node.Get("zoomScene") is JsonElement zoom)
            {
                // A zoom shows the slide it leads to as it is now, in place of the picture saved with it.
                var saved = session.Transform;
                session.Transform = Matrix3x2.CreateScale((float)bounds.Width / Math.Max(zoom.Num("w"), 1), (float)bounds.Height / Math.Max(zoom.Num("h"), 1)) * saved;
                var wasEditing = Editing;
                Editing = false;
                Draw(session, zoom);
                Editing = wasEditing;
                session.Transform = saved;
            }
            else if (node.Str("src") is string source && media.Peek(source) is CanvasBitmap bitmap && node.Get("image") is JsonElement image)
            {
                var effects = node.Get("fx");
                var opacity = effects?.Num("opacity", 1) ?? 1;
                var changed = Changed(source, bitmap, effects?.Get("change"));
                var picture = Effects(changed, effects);
                session.DrawImage(picture, image.Box(), bitmap.Bounds, opacity, CanvasImageInterpolation.HighQualityCubic);
                if (!ReferenceEquals(picture, changed)) (picture as IDisposable)?.Dispose();
            }
        }
        if (node.Get("line") is JsonElement line) Stroke(session, path, line, bounds);
        if (node.Has("media") && Editing)
        {
            // A video or sound is marked as one.
            var size = (float)Math.Min(Math.Max(Math.Min(bounds.Width, bounds.Height) * 0.18, 10), 28);
            var origin = new Vector2(size * 0.4f, (float)bounds.Height - size * 1.4f);
            session.FillCircle(origin + new Vector2(size / 2), size / 2, Color.FromArgb(140, 0, 0, 0));
            using var play = CanvasGeometry.CreatePolygon(session,
                [origin + new Vector2(size * 0.38f, size * 0.27f), origin + new Vector2(size * 0.38f, size * 0.73f), origin + new Vector2(size * 0.75f, size / 2)]);
            session.FillGeometry(play, Microsoft.UI.Colors.White);
        }
    }

    readonly Dictionary<string, CanvasBitmap> recoloured = new();

    /// The picture with one colour, and those close to it, changed to another.
    CanvasBitmap Changed(string source, CanvasBitmap bitmap, JsonElement? change)
    {
        if (change is not JsonElement swap || swap.Get("from") is not JsonElement from || swap.Get("to") is not JsonElement to) return bitmap;
        if (bitmap.Format != Windows.Graphics.DirectX.DirectXPixelFormat.B8G8R8A8UIntNormalized) return bitmap;
        var key = source + swap.GetRawText();
        if (recoloured.TryGetValue(key, out var done) && done.Device == bitmap.Device) return done;
        float[] old = from.EnumerateArray().Select(value => (float)value.GetDouble()).ToArray();
        float[] next = to.EnumerateArray().Select(value => (float)value.GetDouble()).ToArray();
        if (old.Length < 4 || next.Length < 4) return bitmap;
        var tolerance = swap.Num("tol");
        var bytes = bitmap.GetPixelBytes();
        for (var index = 0; index + 3 < bytes.Length; index += 4)
        {
            var alpha = bytes[index + 3] / 255f;
            if (alpha <= 0) continue;
            float blue = bytes[index] / 255f / alpha, green = bytes[index + 1] / 255f / alpha, red = bytes[index + 2] / 255f / alpha;
            if (Math.Abs(red - old[0]) + Math.Abs(green - old[1]) + Math.Abs(blue - old[2]) > tolerance) continue;
            var opacity = alpha * next[3];
            bytes[index] = (byte)(next[2] * opacity * 255);
            bytes[index + 1] = (byte)(next[1] * opacity * 255);
            bytes[index + 2] = (byte)(next[0] * opacity * 255);
            bytes[index + 3] = (byte)(opacity * 255);
        }
        var size = bitmap.SizeInPixels;
        var made = CanvasBitmap.CreateFromBytes(bitmap.Device, bytes, (int)size.Width, (int)size.Height, bitmap.Format, bitmap.Dpi, bitmap.AlphaMode);
        if (recoloured.Count > 24) recoloured.Clear();
        recoloured[key] = made;
        return made;
    }

    /// A picture's recolouring: grey or two tones, then brightness and contrast.
    static ICanvasImage Effects(CanvasBitmap bitmap, JsonElement? effects)
    {
        if (effects is not JsonElement fx) return bitmap;
        ICanvasImage image = bitmap;
        foreach (var art in fx.Items("art"))
        {
            var size = (float)Math.Max(bitmap.Size.Width, bitmap.Size.Height);
            var before = image;
            ICanvasImage Blurred(ICanvasImage of, float amount) =>
                amount > 0 ? new GaussianBlurEffect { Source = of, BlurAmount = Math.Clamp(amount, 0, 250), BorderMode = EffectBorderMode.Hard } : of;
            switch (art.Str("k"))
            {
                case "sketch":
                {
                    // Grey, dodged by its own blurred negative: only edges stay dark.
                    var grey = new GrayscaleEffect { Source = image };
                    var negative = Blurred(new InvertEffect { Source = grey }, art.Num("s") * size);
                    image = new BlendEffect { Background = grey, Foreground = negative, Mode = BlendEffectMode.ColorDodge };
                    if (art.Flag("inv")) image = new InvertEffect { Source = image };
                    break;
                }
                case "edges":
                    image = new ConvolveMatrixEffect { Source = Blurred(image, art.Num("v") * 0.003f * size), KernelMatrix = [-1, -1, -1, -1, 8, -1, -1, -1, -1], PreserveAlpha = true };
                    image = new LinearTransferEffect { Source = image, RedSlope = 4, GreenSlope = 4, BlueSlope = 4 };
                    break;
                case "paint":
                {
                    var levels = (int)Math.Max(art.Num("n"), 2);
                    var steps = Enumerable.Range(0, levels).Select(step => step / (float)(levels - 1)).ToArray();
                    image = new DiscreteTransferEffect { Source = Blurred(image, art.Num("v") * 0.004f * size), RedTable = steps, GreenTable = steps, BlueTable = steps };
                    break;
                }
                case "grain" or "distort":
                {
                    // Noise in grains about a 600th of the picture across, or a 60th to ripple it.
                    var grain = Math.Max(art.Str("k") == "grain" ? size / 600 : size / 60, 1);
                    var noise = new TurbulenceEffect
                    {
                        Noise = TurbulenceEffectNoise.FractalSum, Frequency = new Vector2(0.5f / grain), Octaves = 1, Seed = 7,
                        Size = new Vector2((float)bitmap.Size.Width, (float)bitmap.Size.Height),
                    };
                    if (art.Str("k") == "grain")
                    {
                        var strength = art.Num("v");
                        var even = new ColorMatrixEffect
                        {
                            Source = noise,
                            ColorMatrix = new Matrix5x4
                            {
                                M11 = strength, M12 = strength, M13 = strength, M51 = 0.5f - strength / 2, M52 = 0.5f - strength / 2, M53 = 0.5f - strength / 2, M54 = 1,
                            },
                        };
                        image = new BlendEffect { Background = image, Foreground = even, Mode = BlendEffectMode.Overlay };
                    }
                    else
                    {
                        image = new DisplacementMapEffect
                        {
                            Source = image, Displacement = Blurred(noise, size * 0.004f), Amount = art.Num("v") * size,
                            XChannelSelect = EffectChannelSelect.Red, YChannelSelect = EffectChannelSelect.Green,
                        };
                    }
                    break;
                }
                case "glow":
                    image = new ArithmeticCompositeEffect { Source1 = image, Source2 = Blurred(image, size * 0.01f), MultiplyAmount = 0, Source1Amount = 1, Source2Amount = art.Num("v") * 0.75f };
                    break;
                case "matrix" when art.Get("m") is JsonElement values && values.GetArrayLength() == 20:
                    image = new ColorMatrixEffect { Source = image, ColorMatrix = Colours(values.EnumerateArray().Select(value => (float)value.GetDouble()).ToArray()) };
                    break;
                case "blur":
                    image = new GaussianBlurEffect { Source = image, BlurAmount = Math.Clamp(art.Num("s") * size, 0, 250), BorderMode = EffectBorderMode.Hard };
                    break;
                case "sharpen":
                    image = new SharpenEffect { Source = image, Amount = Math.Clamp(art.Num("v") * 10, 0, 10) };
                    break;
            }
            var through = art.Num("trans");
            if (through > 0 && !ReferenceEquals(image, before))
            {
                image = new ArithmeticCompositeEffect { Source1 = image, Source2 = before, MultiplyAmount = 0, Source1Amount = 1 - through, Source2Amount = through };
            }
        }
        if (fx.Flag("grey") || fx.Has("duotone") || fx.Has("biLevel"))
        {
            image = new GrayscaleEffect { Source = image };
            if (fx.Has("biLevel"))
            {
                var threshold = fx.Num("biLevel");
                image = new LinearTransferEffect
                {
                    Source = image, RedSlope = 1000, GreenSlope = 1000, BlueSlope = 1000,
                    RedOffset = -1000 * threshold, GreenOffset = -1000 * threshold, BlueOffset = -1000 * threshold,
                };
            }
            else if (!fx.Flag("grey") && fx.Get("duotone") is JsonElement duotone && duotone.GetArrayLength() == 2)
            {
                var dark = Json.Color(duotone[0].GetString());
                var light = Json.Color(duotone[1].GetString());
                image = new TableTransferEffect
                {
                    Source = image, RedTable = [dark.R / 255f, light.R / 255f], GreenTable = [dark.G / 255f, light.G / 255f], BlueTable = [dark.B / 255f, light.B / 255f],
                };
            }
        }
        static Matrix5x4 Colours(float[] m) => new()
        {
            M11 = m[0], M21 = m[1], M31 = m[2], M41 = m[3], M51 = m[4],
            M12 = m[5], M22 = m[6], M32 = m[7], M42 = m[8], M52 = m[9],
            M13 = m[10], M23 = m[11], M33 = m[12], M43 = m[13], M53 = m[14],
            M14 = m[15], M24 = m[16], M34 = m[17], M44 = m[18], M54 = m[19],
        };
        if (fx.Get("hsl") is JsonElement hsl && hsl.ValueKind == JsonValueKind.Array && hsl.GetArrayLength() == 20)
        {
            image = new ColorMatrixEffect { Source = image, ColorMatrix = Colours(hsl.EnumerateArray().Select(value => (float)value.GetDouble()).ToArray()) };
        }
        if (fx.Get("tint") is JsonElement tint && tint.Get("c") is JsonElement toward && toward.GetArrayLength() >= 3)
        {
            // Grey mapped from black through the hue to white, mixed in by the amount.
            ICanvasImage grey = new GrayscaleEffect { Source = image };
            var amount = tint.Num("amt");
            if (amount > 0)
            {
                grey = new TableTransferEffect
                {
                    Source = grey, RedTable = [0, (float)toward[0].GetDouble(), 1], GreenTable = [0, (float)toward[1].GetDouble(), 1], BlueTable = [0, (float)toward[2].GetDouble(), 1],
                };
            }
            var mix = Math.Clamp(Math.Abs(amount), 0, 1);
            image = new ArithmeticCompositeEffect { Source1 = grey, Source2 = image, MultiplyAmount = 0, Source1Amount = mix, Source2Amount = 1 - mix, Offset = 0 };
        }
        if (fx.Num("brightness") != 0 || fx.Num("contrast") != 0)
        {
            // Office centres contrast on mid-grey, with half the brightness before it and half after.
            var contrast = Math.Clamp(fx.Num("contrast"), -1, 1);
            var slope = contrast >= 0 ? 128 / (128 - 127 * contrast) : (128 + 127 * contrast) / 128;
            var shift = Math.Clamp(fx.Num("brightness"), -1, 1) / 2;
            var offset = shift * slope + 0.5f - 0.5f * slope + shift;
            image = new LinearTransferEffect
            {
                Source = image, RedSlope = slope, GreenSlope = slope, BlueSlope = slope, RedOffset = offset, GreenOffset = offset, BlueOffset = offset,
            };
        }
        return image;
    }

    static void StandIn(CanvasDrawingSession session, JsonElement node, Rect bounds)
    {
        session.FillRoundedRectangle(bounds, 8, 8, Color.FromArgb(31, 128, 128, 140));
        session.DrawRoundedRectangle(bounds, 8, 8, Color.FromArgb(102, 128, 128, 140), 1);
        var glyph = (float)Math.Min(bounds.Width, bounds.Height) * 0.28f;
        var size = (float)Math.Max(Math.Min(bounds.Height * 0.08, 18), 7);
        var chart = node.Flag("isChart") && glyph > 8;
        if (chart)
        {
            // Three bars, the universal sign for "a chart was here".
            var bar = glyph / 4;
            float[] heights = [0.5f, 1, 0.75f];
            for (var index = 0; index < 3; index++)
            {
                session.FillRectangle((float)bounds.Width / 2 - glyph / 2 + index * bar * 1.5f, (float)bounds.Height / 2 + glyph / 2 - glyph * heights[index],
                    bar, glyph * heights[index], Color.FromArgb(140, 128, 128, 140));
            }
        }
        using var format = new CanvasTextFormat
        {
            FontSize = size, HorizontalAlignment = CanvasHorizontalAlignment.Center, VerticalAlignment = CanvasVerticalAlignment.Center,
            WordWrapping = CanvasWordWrapping.NoWrap,
        };
        var y = chart ? (float)bounds.Height / 2 + glyph / 2 + size : (float)bounds.Height / 2;
        session.DrawText(node.Str("label") ?? "", new Rect(0, y - size, bounds.Width, size * 2), Color.FromArgb(255, 102, 102, 115), format);
    }

    // MARK: - Charts

    static void Chart(CanvasDrawingSession session, JsonElement node, Rect bounds)
    {
        using var clip = session.CreateLayer(1, bounds);
        foreach (var item in node.Items("chart"))
        {
            switch (item.Str("k"))
            {
                case "rect":
                    session.FillRectangle(item.Box(), Json.Color(item.Str("fill")));
                    break;
                case "path":
                {
                    using var geometry = SvgPath.Geometry(session, item.Str("d") ?? "", evenOdd: false);
                    if (item.Str("fill") is string fill) session.FillGeometry(geometry, Json.Color(fill));
                    if (item.Str("stroke") is string stroke)
                    {
                        var round = item.Flag("round");
                        using var style = new CanvasStrokeStyle
                        {
                            LineJoin = round ? CanvasLineJoin.Round : CanvasLineJoin.Miter,
                            StartCap = round ? CanvasCapStyle.Round : CanvasCapStyle.Flat, EndCap = round ? CanvasCapStyle.Round : CanvasCapStyle.Flat,
                        };
                        session.DrawGeometry(geometry, Json.Color(stroke), item.Num("sw", 1), style);
                    }
                    break;
                }
                case "text":
                {
                    using var format = new CanvasTextFormat
                    {
                        FontFamily = item.Str("f") ?? "Segoe UI", FontSize = Math.Max(item.Num("sz", 10), 1), WordWrapping = CanvasWordWrapping.NoWrap,
                    };
                    using var layout = new CanvasTextLayout(session, item.Str("t") ?? "", format, 0, 0);
                    var size = layout.LayoutBounds;
                    var x = item.Str("anchor") switch
                    {
                        "middle" => item.Num("x") - (float)size.Width / 2,
                        "end" => item.Num("x") - (float)size.Width,
                        _ => item.Num("x"),
                    };
                    session.DrawTextLayout(layout, x, item.Num("y") - (float)size.Height / 2, Json.Color(item.Str("fill")));
                    break;
                }
            }
        }
    }

    // MARK: - Tables

    /// Where a table's rows and columns start, once its rows have grown to hold their text.
    public sealed class TableGrid
    {
        public float[] Columns = [], Rows = [];
        public float Left(int column) => Columns.Take(column).Sum();
        public float Top(int row) => Rows.Take(row).Sum();
        public float Width => Columns.Sum();
        public float Height => Rows.Sum();
        public Rect Cell(int row, int column, int rowSpan = 1, int columnSpan = 1) =>
            new(Left(column), Top(row), Columns.Skip(column).Take(columnSpan).Sum(), Rows.Skip(row).Take(rowSpan).Sum());
    }

    /// A table's grid: a row is at least as tall as it says, and as tall as its tallest cell's text.
    public TableGrid Grid(ICanvasResourceCreator creator, JsonElement table)
    {
        var grid = new TableGrid
        {
            Columns = table.Items("cols").Select(width => (float)width.GetDouble()).ToArray(),
            Rows = table.Items("rows").Select(height => (float)height.GetDouble()).ToArray(),
        };
        foreach (var cell in table.Items("cells"))
        {
            var row = (int)cell.Num("r");
            if (cell.Num("rs", 1) > 1 || row >= grid.Rows.Length || cell.Get("text") is not JsonElement text) continue;
            using var setter = TextSetter.Fitted(creator, media, text, text.Num("w"), 0);
            // The cell's margins above and below its text are what the row's own height leaves.
            var nominal = (float)table.Items("rows").ElementAt(row).GetDouble();
            var margins = nominal - text.Num("h");
            grid.Rows[row] = Math.Max(grid.Rows[row], setter.Height + margins);
        }
        return grid;
    }

    void Table(CanvasDrawingSession session, JsonElement node)
    {
        if (node.Get("table") is not JsonElement table) return;
        var grid = Grid(session, table);
        var nominalRows = table.Items("rows").Select(height => (float)height.GetDouble()).ToArray();
        var looks = Frame?.Get("cells")?.Get(node.Str("id") ?? "");
        foreach (var cell in table.Items("cells")) DrawCell(cell, false);
        foreach (var cell in table.Items("cells")) DrawCell(cell, true);

        void DrawCell(JsonElement cell, bool borders)
        {
            if (borders && !cell.Has("borders")) return;
            int row = (int)cell.Num("r"), column = (int)cell.Num("c");
            var rect = grid.Cell(row, column, (int)cell.Num("rs", 1), (int)cell.Num("cs", 1));
            if (looks?.Get($"{row}:{column}") is not JsonElement look)
            {
                if (borders) Borders(session, cell, rect);
                else Paint(session, cell, rect, row, column);
                return;
            }
            var opacity = Math.Clamp(look.Num("o", 1), 0, 1);
            if (borders || opacity <= 0) return;
            using var list = new CanvasCommandList(session);
            using (var recording = list.CreateDrawingSession())
            {
                Paint(recording, cell, rect, row, column);
                Borders(recording, cell, rect);
            }
            var saved = session.Transform;
            DrawAnimated(session, list, look, opacity, rect, Matrix3x2.Identity, saved);
            session.Transform = saved;
        }

        void Paint(CanvasDrawingSession session, JsonElement cell, Rect rect, int row, int column)
        {
            if (cell.Get("fill") is JsonElement fill)
            {
                using var area = CanvasGeometry.CreateRectangle(session, rect);
                Fill(session, area, fill, rect);
            }
            var hidden = HiddenCell is (int hiddenRow, int hiddenColumn) && hiddenRow == row && hiddenColumn == column && node.Str("id") == HiddenText;
            if (!hidden && cell.Get("text") is JsonElement text && row < nominalRows.Length)
            {
                // The text's box is given in a cell of the row's own height at the origin.
                var below = nominalRows[row] - text.Num("y") - text.Num("h");
                var box = new Rect(rect.X + text.Num("x"), rect.Y + text.Num("y"), Math.Max(text.Num("w"), 0), Math.Max(rect.Height - text.Num("y") - below, 0));
                using var setter = TextSetter.Fitted(session, media, text, (float)box.Width, 0);
                setter.Draw(session, box, text.Str("anchor"));
            }
        }
        // Borders over the grid, so a cell's fill never covers its neighbour's line.
        static void Borders(CanvasDrawingSession session, JsonElement cell, Rect rect)
        {
            if (cell.Get("borders") is not JsonElement borders) return;
            float l = (float)rect.Left, t = (float)rect.Top, r = (float)rect.Right, b = (float)rect.Bottom;
            foreach (var border in borders.EnumerateObject())
            {
                var (from, to) = border.Name switch
                {
                    "t" => (new Vector2(l, t), new Vector2(r, t)),
                    "b" => (new Vector2(l, b), new Vector2(r, b)),
                    "l" => (new Vector2(l, t), new Vector2(l, b)),
                    "r" => (new Vector2(r, t), new Vector2(r, b)),
                    "d" => (new Vector2(l, t), new Vector2(r, b)),
                    _ => (new Vector2(l, b), new Vector2(r, t)),
                };
                var width = border.Value.Num("w", 1);
                using var style = new CanvasStrokeStyle();
                var dashes = border.Value.Items("dash").Select(dash => (float)dash.GetDouble() / Math.Max(width, 0.01f)).ToArray();
                if (dashes.Length > 0) style.CustomDashStyle = dashes;
                session.DrawLine(from, to, Json.Color(border.Value.Str("c")), width, style);
            }
        }
    }

    // MARK: - Text

    /// The box a text body is set in, in its shape's space: turned a quarter for text that runs up or down.
    public static (Rect Box, float Turn) TextBox(JsonElement body)
    {
        var box = body.Box();
        var turn = body.Str("vert") switch
        {
            "vert" or "eaVert" or "wordArtVertRtl" => 90f,
            "vert270" or "mongolianVert" or "wordArtVert" => -90f,
            _ => 0f,
        };
        if (turn == 0) return (box, 0);
        return (new Rect(box.X + box.Width / 2 - box.Height / 2, box.Y + box.Height / 2 - box.Width / 2, box.Height, box.Width), turn);
    }

    void Text(CanvasDrawingSession session, JsonElement body, JsonElement node, bool prompt = false)
    {
        var (box, turn) = TextBox(body);
        var saved = session.Transform;
        if (body.Str("vert") is "eaVert" or "mongolianVert")
        {
            var upright = body.Box();
            using var lines = TextSetter.Fitted(session, media, body, (float)upright.Height, (float)upright.Width, prompt);
            lines.Looks = paragraphLooks;
            lines.DrawVertical(session, upright, body.Str("anchor"));
            return;
        }
        var matrix = Matrix3x2.Identity;
        var centre = new Vector2((float)(box.X + box.Width / 2), (float)(box.Y + box.Height / 2));
        // Text in a flipped shape still reads the right way round, as PowerPoint sets it; flipped upside down it is turned over.
        var middle = new Vector2(node.Num("w") / 2, node.Num("h") / 2);
        if (node.Flag("fh")) matrix *= Matrix3x2.CreateScale(-1, 1, middle);
        if (node.Flag("fv")) matrix *= Matrix3x2.CreateScale(1, -1, middle) * Matrix3x2.CreateRotation(MathF.PI, middle);
        if (turn != 0) matrix = Matrix3x2.CreateRotation(turn * MathF.PI / 180, centre) * matrix;
        session.Transform = matrix * saved;
        var columns = (int)body.Num("cols", 1);
        if (columns > 1)
        {
            var gap = body.Num("colGap");
            using var flowed = TextSetter.Fitted(session, media, body, Math.Max(((float)box.Width - gap * (columns - 1)) / columns, 1), (float)box.Height * columns, prompt);
            flowed.Looks = paragraphLooks;
            flowed.DrawColumns(session, box, columns, gap, body.Flag("rtlCols"));
            session.Transform = saved;
            return;
        }
        using var setter = TextSetter.Fitted(session, media, body, (float)box.Width, (float)box.Height, prompt);
        if (!prompt && body.Get("warp") is JsonElement paths && paths.ValueKind == JsonValueKind.Array && paths.GetArrayLength() > 0)
        {
            setter.DrawWarped(session, new TextWarp(paths));
            session.Transform = saved;
            return;
        }
        var wraps = body.Get("wrap") is not JsonElement wrap || wrap.ValueKind != JsonValueKind.False;
        setter.Looks = paragraphLooks;
        var alignment = wraps ? null : body.Items("paras").FirstOrDefault().Str("align");
        if (TextMoves is { Count: > 0 }) setter.DrawMoving(session, box, body.Str("anchor"), alignment, TextMoves, TextProgress);
        else setter.Draw(session, box, body.Str("anchor"), alignment);
        session.Transform = saved;
    }
}
