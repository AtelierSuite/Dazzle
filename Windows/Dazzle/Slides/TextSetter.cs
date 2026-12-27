using System.Numerics;
using System.Text;
using System.Text.Json;
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Geometry;
using Microsoft.Graphics.Canvas.Text;
using Microsoft.UI.Text;
using Windows.Foundation;
using Windows.UI;
using Windows.UI.Text;

namespace Dazzle.Slides;

/// A text body the engine describes (WebRenderer.text), set with DirectWrite:
/// a layout for each paragraph, stacked down the box, with its bullet beside
/// its first line. The counterpart of the text half of Web/app/slide.js.
sealed class TextSetter : IDisposable
{
    sealed class Paragraph
    {
        public required CanvasTextLayout Layout;
        public int Index;
        public CanvasTextLayout? Bullet;
        public CanvasBitmap? BulletPicture;
        public float BulletSize;
        /// Where the text and the bullet start, from the left of the box.
        public float Left, BulletLeft;
        public float Top, Before, After;
        public List<(int Start, int Length, Color Color)> Highlights = new();
        public string Text = "";
        public List<(int Start, int Length, JsonElement Run)> Runs = new();
        public CanvasTextFormat? Format;
        public JsonElement? Equation;
        public float EquationSize;
        public float Height => Equation?.Num("h") * EquationSize ?? (float)Layout.LayoutBounds.Height;
    }

    /// One piece of a paragraph's text and the run it came from.
    public readonly record struct Piece(int Paragraph, int Run, int Start, int Length);

    readonly List<Paragraph> paragraphs = new();
    public readonly List<Piece> Pieces = new();
    public float Height { get; private set; }
    public float Width { get; private set; }
    /// The shrink the text was set with, when it shrinks to fit.
    public float Scale { get; private set; } = 1;
    public JsonElement? Looks;

    public static TextSetter Fitted(ICanvasResourceCreator creator, MediaStore? media, JsonElement body, float width, float height, bool prompt = false)
    {
        var scale = body.Num("scale", 1);
        var reduce = body.Num("reduce");
        var setter = new TextSetter(creator, media, body, width, scale, reduce, prompt);
        if (body.Str("fit") != "shrink" || height <= 0 || setter.Height <= height + 1) return setter;
        // Shrunk a step at a time, as PowerPoint would have when it last saved; the least step stands.
        foreach (var step in body.Items("steps"))
        {
            setter.Dispose();
            setter = new TextSetter(creator, media, body, width, (float)step[0].GetDouble(), (float)step[1].GetDouble(), prompt);
            if (setter.Height <= height + 1) break;
        }
        return setter;
    }

    readonly ICanvasResourceCreator creator;

    TextSetter(ICanvasResourceCreator creator, MediaStore? media, JsonElement body, float width, float scale, float reduce, bool prompt)
    {
        this.creator = creator;
        Scale = scale;
        var wraps = body.Get("wrap") is not JsonElement wrap || wrap.ValueKind != JsonValueKind.False;
        float top = 0;
        foreach (var json in body.Items("paras"))
        {
            var paragraph = Set(creator, media, json, wraps ? width : 0, scale, reduce, prompt);
            top += paragraph.Before;
            paragraph.Top = top;
            top += paragraph.Height + paragraph.After;
            var measured = paragraph.Equation?.Num("w") * paragraph.EquationSize
                ?? (float)(wraps ? paragraph.Layout.LayoutBounds.Width : paragraph.Layout.LayoutBoundsIncludingTrailingWhitespace.Width);
            Width = Math.Max(Width, paragraph.Left + measured);
            paragraphs.Add(paragraph);
        }
        Height = top;
        if (!wraps)
        {
            // Unwrapped text is as wide as its longest line; each paragraph is aligned across that.
            foreach (var paragraph in paragraphs) paragraph.Layout.RequestedSize = new Size(Math.Max(Width - paragraph.Left, 1), paragraph.Layout.RequestedSize.Height);
        }
    }

    Paragraph Set(ICanvasResourceCreator creator, MediaStore? media, JsonElement json, float width, float scale, float reduce, bool prompt)
    {
        var index = (int)json.Num("i");
        var text = new StringBuilder();
        var runs = new List<(int Start, int Length, JsonElement Run)>();
        foreach (var run in json.Items("runs"))
        {
            var start = text.Length;
            if (run.Flag("br")) text.Append('\n');
            else text.Append(run.Str("t") ?? "");
            runs.Add((start, text.Length - start, run));
            Pieces.Add(new Piece(index, (int)run.Num("r"), start, text.Length - start));
        }
        var end = json.Get("end") ?? default;
        var basis = runs.Count > 0 ? runs[0].Run : end;

        var marginLeft = json.Num("ml");
        var firstLeft = Math.Max(marginLeft + json.Num("ind"), 0);
        var bulletJson = prompt ? null : json.Get("bullet");
        var size = (runs.Count > 0 ? runs[0].Run.Num("sz", 18) : end.Num("sz", 18)) * scale;
        var left = bulletJson != null ? (marginLeft > firstLeft ? marginLeft : firstLeft + size * 0.6f) : Math.Min(marginLeft, firstLeft);

        var format = new CanvasTextFormat
        {
            FontFamily = Family(basis.Str("f"), basis.Flag("b"), basis.Flag("i")),
            FontSize = Math.Max(basis.Num("sz", 18) * scale, 1),
            WordWrapping = width > 0 ? CanvasWordWrapping.EmergencyBreak : CanvasWordWrapping.NoWrap,
            HorizontalAlignment = json.Str("align") switch
            {
                "ctr" => CanvasHorizontalAlignment.Center,
                "r" => CanvasHorizontalAlignment.Right,
                "just" or "dist" => CanvasHorizontalAlignment.Justified,
                _ => CanvasHorizontalAlignment.Left,
            },
            Options = CanvasDrawTextOptions.EnableColorFont,
        };
        if (json.Flag("rtl")) format.Direction = CanvasTextDirection.RightToLeftThenTopToBottom;
        if (json.Num("dts") > 0) format.IncrementalTabStop = json.Num("dts");
        if (json.Get("lh") is JsonElement spacing && spacing.Has("pt"))
        {
            var points = Math.Max(spacing.Num("pt"), 1);
            format.LineSpacingMode = CanvasLineSpacingMode.Uniform;
            format.LineSpacing = points;
            format.LineSpacingBaseline = points * 0.8f;
        }
        else
        {
            var factor = Math.Max((json.Get("lh")?.Num("pct", 1) ?? 1) - reduce, 0.5f);
            if (Math.Abs(factor - 1) > 0.001f)
            {
                format.LineSpacingMode = CanvasLineSpacingMode.Proportional;
                format.LineSpacing = factor;
                format.LineSpacingBaseline = factor;
            }
        }

        var layout = new CanvasTextLayout(creator, text.ToString(), format, width > 0 ? Math.Max(width - left, 1) : 100_000, 0);
        var paragraph = new Paragraph
        {
            Index = index, Text = text.ToString(), Runs = runs, Format = format,
            Layout = layout, Left = left, BulletLeft = firstLeft,
            Before = json.Num("sb") * scale, After = json.Num("sa") * scale,
        };
        if (runs.Count == 1 && runs[0].Run.Get("equationLayout") is JsonElement equation)
        {
            paragraph.Equation = equation;
            paragraph.EquationSize = Math.Max(runs[0].Run.Num("sz", 18) * scale, 1);
        }
        foreach (var (start, length, run) in runs)
        {
            if (length == 0) continue;
            Style(layout, start, length, run, scale, prompt);
            if (run.Str("hl") is string highlight) paragraph.Highlights.Add((start, length, Json.Color(highlight)));
            // Chinese, Japanese and Korean in the run's East Asian face.
            if (run.Str("ea") is string eastAsian && eastAsian != run.Str("f"))
            {
                var from = -1;
                for (var offset = start; offset <= start + length; offset++)
                {
                    var wide = offset < start + length && IsWide(text[offset]);
                    if (wide && from < 0) from = offset;
                    if (!wide && from >= 0)
                    {
                        layout.SetFontFamily(from, offset - from, Family(eastAsian, run.Flag("b"), run.Flag("i")));
                        from = -1;
                    }
                }
            }
        }

        if (bulletJson is JsonElement bullet)
        {
            var bulletSize = Math.Max(bullet.Num("sz", 18) * scale, 1);
            paragraph.BulletSize = bulletSize;
            if (bullet.Str("img") is string picture)
            {
                paragraph.BulletPicture = media?.Peek(picture);
            }
            else if (bullet.Str("t") is string label && label.Length > 0)
            {
                using var bulletFormat = new CanvasTextFormat
                {
                    FontFamily = Family(bullet.Str("f")), FontSize = bulletSize, WordWrapping = CanvasWordWrapping.NoWrap,
                    Options = CanvasDrawTextOptions.EnableColorFont,
                };
                paragraph.Bullet = new CanvasTextLayout(creator, label, bulletFormat, 100_000, 0);
                Style(paragraph.Bullet, 0, label.Length, bullet, scale, false);
            }
        }
        return paragraph;
    }

    static void Style(CanvasTextLayout layout, int start, int length, JsonElement run, float scale, bool prompt)
    {
        var raised = run.Num("base") != 0;
        layout.SetFontFamily(start, length, Family(run.Str("f"), run.Flag("b"), run.Flag("i")));
        layout.SetFontSize(start, length, Math.Max(run.Num("sz", 18) * scale * (raised ? 2f / 3 : 1), 1));
        if (run.Flag("b")) layout.SetFontWeight(start, length, FontWeights.Bold);
        if (run.Flag("i")) layout.SetFontStyle(start, length, FontStyle.Italic);
        if (run.Has("u")) layout.SetUnderline(start, length, true);
        if (run.Has("s")) layout.SetStrikethrough(start, length, true);
        if (run.Num("sp") != 0) layout.SetCharacterSpacing(start, length, 0, run.Num("sp") * scale, 0);
        var color = Json.Color(run.Str("c"));
        if (prompt) color.A = (byte)(color.A * 0.45);
        layout.SetColor(start, length, color);
    }

    static bool IsWide(char letter) => letter >= 0x2E80;

    public static string Family(string? name, bool bold = false, bool italic = false) =>
        string.IsNullOrEmpty(name) ? "Segoe UI" : EmbeddedFonts.Address(name, bold, italic) ?? name;

    public Rect? TextBounds(Rect box, string? anchor, string? alignment, int index, int start, int length)
    {
        var paragraph = paragraphs.FirstOrDefault(p => p.Index == index);
        if (paragraph == null || start < 0 || length <= 0 || start > paragraph.Text.Length - length) return null;
        var regions = paragraph.Layout.GetCharacterRegions(start, length);
        if (regions.Length == 0) return null;
        var origin = Origin(box, anchor, alignment);
        var left = regions.Min(r => r.LayoutBounds.Left);
        var top = regions.Min(r => r.LayoutBounds.Top);
        var right = regions.Max(r => r.LayoutBounds.Right);
        var bottom = regions.Max(r => r.LayoutBounds.Bottom);
        if (right <= left || bottom <= top || regions.Any(r => Math.Abs(r.LayoutBounds.Top - top) > 0.5)) return null;
        return new Rect(origin.X + paragraph.Left + left, origin.Y + paragraph.Top + top, right - left, bottom - top);
    }

    public void DrawMoving(CanvasDrawingSession session, Rect box, string? anchor, string? alignment,
                           List<(Rect Bounds, Vector2 Delta)> moves, float progress)
    {
        using var text = new CanvasCommandList(session);
        using (var recording = text.CreateDrawingSession()) Draw(recording, box, anchor, alignment);
        using var path = new CanvasPathBuilder(session);
        path.SetFilledRegionDetermination(CanvasFilledRegionDetermination.Alternate);
        void Rectangle(Rect r)
        {
            path.BeginFigure((float)r.Left, (float)r.Top);
            path.AddLine((float)r.Right, (float)r.Top);
            path.AddLine((float)r.Right, (float)r.Bottom);
            path.AddLine((float)r.Left, (float)r.Bottom);
            path.EndFigure(CanvasFigureLoop.Closed);
        }
        Rectangle(text.GetBounds(session));
        foreach (var move in moves) Rectangle(move.Bounds);
        using var rest = CanvasGeometry.CreatePath(path);
        using (session.CreateLayer(1, rest)) session.DrawImage(text);
        var saved = session.Transform;
        foreach (var move in moves)
        {
            session.Transform = Matrix3x2.CreateTranslation(move.Delta * progress) * saved;
            using (session.CreateLayer(1, move.Bounds)) session.DrawImage(text);
        }
        session.Transform = saved;
    }

    /// Draws the text in `box`, anchored to its top, middle or bottom.
    public void Draw(CanvasDrawingSession session, Rect box, string? anchor, string? flowAlignment = null)
    {
        var origin = Origin(box, anchor, flowAlignment);
        foreach (var paragraph in paragraphs)
        {
            var x = origin.X + paragraph.Left;
            var y = origin.Y + paragraph.Top;
            var saved = session.Transform;
            if (!Begin(session, paragraph, new Rect(origin.X, y, Math.Max(Width, box.Width), paragraph.Height), out var layer)) continue;
            DrawParagraph(session, paragraph, x, y, origin.X);
            layer?.Dispose();
            session.Transform = saved;
        }
    }

    void DrawParagraph(CanvasDrawingSession session, Paragraph paragraph, float x, float y, float left, bool bullet = true, float? verticalRight = null)
    {
        var look = Looks?.Get(paragraph.Index.ToString());
        foreach (var (start, length, color) in paragraph.Highlights)
        {
            var from = start;
            var to = start + length;
            if (look is JsonElement range && range.Has("hideEnd"))
            {
                if (range.Num("hideStart") == 0) from = Math.Max(from, (int)range.Num("hideEnd"));
                else to = Math.Min(to, (int)range.Num("hideStart"));
            }
            if (from >= to) continue;
            foreach (var region in paragraph.Layout.GetCharacterRegions(from, to - from))
            {
                var bounds = region.LayoutBounds;
                session.FillRectangle(new Rect(x + bounds.X, y + bounds.Y, bounds.Width, bounds.Height), color);
            }
        }
        if (paragraph.Equation is JsonElement math)
        {
            var available = verticalRight.HasValue ? math.Num("w") * paragraph.EquationSize : (float)paragraph.Layout.RequestedSize.Width;
            if (verticalRight is float edge) x = edge - available;
            var spare = available - math.Num("w") * paragraph.EquationSize;
            var inset = paragraph.Format?.HorizontalAlignment switch
            {
                CanvasHorizontalAlignment.Center => spare / 2,
                CanvasHorizontalAlignment.Right => spare,
                _ => 0,
            };
            DrawEquation(creator, session, math, x + inset, y, paragraph.EquationSize, Json.Color(paragraph.Runs[0].Run.Str("c")));
        }
        else session.DrawTextLayout(paragraph.Layout, x, y, Microsoft.UI.Colors.Black);
        if (!bullet) return;
        var lines = paragraph.Layout.LineMetrics;
        var baseline = lines.Length > 0 ? lines[0].Baseline : 0;
        var bulletX = verticalRight.HasValue ? verticalRight.Value - paragraph.BulletSize : left + paragraph.BulletLeft;
        var bulletY = verticalRight.HasValue ? y - paragraph.Left + paragraph.BulletLeft : y;
        if (paragraph.Bullet != null)
        {
            var bulletLines = paragraph.Bullet.LineMetrics;
            var bulletBaseline = bulletLines.Length > 0 ? bulletLines[0].Baseline : 0;
            session.DrawTextLayout(paragraph.Bullet, bulletX, verticalRight.HasValue ? bulletY : y + baseline - bulletBaseline, Microsoft.UI.Colors.Black);
        }
        else if (paragraph.BulletPicture is CanvasBitmap picture)
        {
            // As tall as the text, standing on its baseline.
            var height = paragraph.BulletSize;
            var width = (float)(height * picture.Size.Width / Math.Max(picture.Size.Height, 1));
            session.DrawImage(picture, new Rect(bulletX, verticalRight.HasValue ? bulletY : y + baseline - height * 0.85f, width, height));
        }
    }

    public static void DrawEquation(ICanvasResourceCreator creator, CanvasDrawingSession session, JsonElement math, float x, float y, float size, Color color)
    {
        using var format = new CanvasTextFormat { FontFamily = "Cambria Math", WordWrapping = CanvasWordWrapping.NoWrap };
        foreach (var mark in math.Items("marks"))
        {
            var left = x + size * mark.Num("x");
            var top = y + size * mark.Num("y");
            var width = size * mark.Num("w");
            var height = size * mark.Num("h");
            if (mark.Has("stroke"))
            {
                var stroke = size * mark.Num("stroke");
                session.DrawLine(left, top, left + width, top + height, color, stroke);
                session.FillCircle(left, top, stroke / 2, color);
                continue;
            }
            if (width <= 0 || height <= 0) continue;
            if (mark.Str("t") is not string text)
            {
                session.FillRectangle(new Rect(left, top, width, height), color);
                continue;
            }
            format.FontSize = height;
            using var layout = new CanvasTextLayout(creator, text, format, 100000, 0);
            var natural = (float)layout.LayoutBoundsIncludingTrailingWhitespace.Width;
            var lines = layout.LineMetrics;
            if (natural <= 0 || lines.Length == 0) continue;
            var saved = session.Transform;
            session.Transform = Matrix3x2.CreateScale(width / natural, 1) * Matrix3x2.CreateTranslation(left, top) * saved;
            session.DrawTextLayout(layout, 0, -lines[0].Baseline, color);
            session.Transform = saved;
        }
    }

    bool Begin(CanvasDrawingSession session, Paragraph paragraph, Rect area, out CanvasActiveLayer? layer)
    {
        layer = null;
        if (Looks?.Get(paragraph.Index.ToString()) is not JsonElement look || look.ValueKind != JsonValueKind.Object) return true;
        var opacity = look.Has("o") ? Math.Clamp(look.Num("o"), 0, 1) : 1;
        if (opacity <= 0) return false;
        if (look.Has("hideEnd"))
        {
            var start = Math.Clamp((int)look.Num("hideStart"), 0, paragraph.Text.Length);
            var end = Math.Clamp((int)look.Num("hideEnd"), start, paragraph.Text.Length);
            if (paragraph.Equation != null && start == 0 && end > 0) return false;
            if (start < end) paragraph.Layout.SetColor(start, end - start, Microsoft.UI.Colors.Transparent);
        }
        var middle = new Vector2((float)(area.X + area.Width / 2), (float)(area.Y + area.Height / 2));
        if (look.Get("reveal") is JsonElement reveal)
        {
            var part = Math.Clamp(reveal.Num("f"), 0, 1);
            var shown = reveal.Str("edge") switch
            {
                "t" => new Rect(area.X, area.Y, area.Width, area.Height * part),
                "b" => new Rect(area.X, area.Y + area.Height * (1 - part), area.Width, area.Height * part),
                "l" => new Rect(area.X, area.Y, area.Width * part, area.Height),
                _ => new Rect(area.X + area.Width * (1 - part), area.Y, area.Width * part, area.Height),
            };
            layer = session.CreateLayer(opacity, shown);
        }
        else if (opacity < 1)
        {
            layer = session.CreateLayer(opacity);
        }
        var grow = look.Num("s", 1);
        session.Transform = Matrix3x2.CreateScale(Math.Max(grow * look.Num("sx", 1), 0.0001f), Math.Max(grow * look.Num("sy", 1), 0.0001f), middle)
            * Matrix3x2.CreateRotation(look.Num("r") * MathF.PI / 180, middle)
            * Matrix3x2.CreateTranslation(look.Num("dx"), look.Num("dy")) * session.Transform;
        return true;
    }

    /// The text's letters set along a WordArt warp, in the shape's own space.
    public void DrawWarped(CanvasDrawingSession session, TextWarp warp)
    {
        var lines = new List<(List<(float Left, float Right, float Size, CanvasGeometry? Ink, Color Color)> Letters, float Baseline, float Top, float Bottom)>();
        foreach (var paragraph in paragraphs)
        {
            var look = Looks?.Get(paragraph.Index.ToString());
            var clusters = paragraph.Layout.ClusterMetrics;
            int cluster = 0, offset = 0;
            var top = paragraph.Top;
            foreach (var metrics in paragraph.Layout.LineMetrics)
            {
                var baseline = top + metrics.Baseline;
                var letters = new List<(float Left, float Right, float Size, CanvasGeometry? Ink, Color Color)>();
                float highest = float.MaxValue, lowest = float.MinValue;
                var end = offset + metrics.CharacterCount;
                while (cluster < clusters.Length && offset < end)
                {
                    var count = clusters[cluster].CharacterCount;
                    var newline = clusters[cluster].Properties.HasFlag(CanvasClusterProperties.Newline);
                    var blank = newline || clusters[cluster].Properties.HasFlag(CanvasClusterProperties.Whitespace);
                    cluster++;
                    var at = offset;
                    offset += count;
                    if (newline) continue;
                    var region = paragraph.Layout.GetCharacterRegions(at, count).FirstOrDefault().LayoutBounds;
                    var run = paragraph.Runs.FirstOrDefault(piece => at >= piece.Start && at < piece.Start + piece.Length).Run;
                    var size = run.ValueKind == JsonValueKind.Object ? Math.Max(run.Num("sz", 18) * Scale, 1) : (float)region.Height;
                    CanvasGeometry? ink = null;
                    var colour = Microsoft.UI.Colors.Black;
                    if (!blank && run.ValueKind == JsonValueKind.Object)
                    {
                        var letter = paragraph.Text.Substring(at, count);
                        using var single = new CanvasTextLayout(creator, letter, paragraph.Format!, 100_000, 0) { HorizontalAlignment = CanvasHorizontalAlignment.Left };
                        Style(single, 0, count, run, Scale, false);
                        if (run.Str("ea") is string eastAsian && IsWide(letter[0])) single.SetFontFamily(0, count, Family(eastAsian, run.Flag("b"), run.Flag("i")));
                        var rise = single.LineMetrics.Length > 0 ? single.LineMetrics[0].Baseline : size;
                        using var outline = CanvasGeometry.CreateText(single);
                        ink = outline.Transform(Matrix3x2.CreateTranslation(0, -rise) * Matrix3x2.CreateScale(1, -1));
                        var reach = outline.ComputeBounds();
                        highest = Math.Min(highest, baseline + (float)reach.Top - rise);
                        lowest = Math.Max(lowest, baseline + (float)reach.Bottom - rise);
                        colour = Json.Color(run.Str("c"));
                        if (look is JsonElement range && (range.Num("o", 1) == 0 ||
                            (at >= range.Num("hideStart") && at < range.Num("hideEnd")))) colour = Microsoft.UI.Colors.Transparent;
                    }
                    letters.Add((paragraph.Left + (float)region.Left, paragraph.Left + (float)region.Right, size, ink, colour));
                }
                offset = end;
                top += metrics.Height;
                if (letters.Count == 0) continue;
                if (highest > lowest) (highest, lowest) = (baseline - letters[0].Size, baseline);
                lines.Add((letters, baseline, highest, lowest));
            }
        }
        var reaches = new Dictionary<int, (float Top, float Bottom, float Baseline)>();
        for (var index = 0; index < lines.Count; index++)
        {
            var band = warp.BandForLine(index, lines.Count);
            reaches[band] = reaches.TryGetValue(band, out var reach)
                ? (Math.Min(reach.Top, lines[index].Top), Math.Max(reach.Bottom, lines[index].Bottom), reach.Baseline)
                : (lines[index].Top, lines[index].Bottom, lines[index].Baseline);
        }
        for (var index = 0; index < lines.Count; index++)
        {
            var (letters, baseline, _, _) = lines[index];
            var band = warp.BandForLine(index, lines.Count);
            var place = warp.Placement(band, reaches[band].Top, reaches[band].Bottom, reaches[band].Baseline);
            var inked = letters.Where(letter => letter.Ink != null).ToList();
            var start = letters.Min(letter => letter.Left);
            var width = (inked.Count > 0 ? inked : letters).Max(letter => letter.Right) - start;
            foreach (var letter in letters)
            {
                if (letter.Ink == null) continue;
                var matrix = warp.Letter(place, letter.Left - start, letter.Right - start, width, baseline, letter.Size);
                using var placed = letter.Ink.Transform(matrix);
                session.FillGeometry(placed, letter.Color);
                letter.Ink.Dispose();
            }
        }
    }

    /// The text in vertical lines from the right of `box` leftwards, East Asian letters upright.
    public void DrawVertical(CanvasDrawingSession session, Rect box, string? anchor)
    {
        static float Thickness(Paragraph p) => p.Equation?.Num("w") * p.EquationSize ?? (float)p.Layout.LayoutBounds.Width;
        const float across = 4096;
        var total = 0f;
        foreach (var paragraph in paragraphs)
        {
            paragraph.Layout.Direction = CanvasTextDirection.TopToBottomThenRightToLeft;
            paragraph.Layout.RequestedSize = new Size(across, Math.Max(box.Height - paragraph.Left, 1));
            total += paragraph.Before + Thickness(paragraph) + paragraph.After;
        }
        var right = (float)(box.X + box.Width);
        var used = anchor switch
        {
            "ctr" => ((float)box.Width - total) / 2,
            "b" => (float)box.Width - total,
            _ => 0,
        };
        foreach (var paragraph in paragraphs)
        {
            used += paragraph.Before;
            var thickness = Thickness(paragraph);
            var saved = session.Transform;
            if (Begin(session, paragraph, new Rect(right - used - thickness, box.Y, thickness, box.Height), out var layer))
            {
                DrawParagraph(session, paragraph, right - across - used, (float)box.Y + paragraph.Left, right - used, verticalRight: right - used);
                layer?.Dispose();
            }
            session.Transform = saved;
            used += thickness + paragraph.After;
        }
    }

    /// The text flowed down `count` columns across `box`, a line at a time.
    public void DrawColumns(CanvasDrawingSession session, Rect box, int count, float gap, bool rightToLeft)
    {
        var width = (float)(box.Width - gap * (count - 1)) / count;
        float Left(int column) => (float)box.X + (rightToLeft ? count - 1 - column : column) * (width + gap);
        var column = 0;
        var used = 0f;
        foreach (var paragraph in paragraphs)
        {
            if (used > 0) used += paragraph.Before;
            if (paragraph.Equation != null)
            {
                if (used > 0 && used + paragraph.Height > box.Height && column < count - 1)
                {
                    column++;
                    used = 0;
                }
                var left = Left(column);
                var y = (float)box.Y + used;
                var transform = session.Transform;
                if (Begin(session, paragraph, new Rect(left, y, width, paragraph.Height), out var layer))
                {
                    DrawParagraph(session, paragraph, left + paragraph.Left, y, left);
                    layer?.Dispose();
                }
                session.Transform = transform;
                used += paragraph.Height + paragraph.After;
                continue;
            }
            var lines = paragraph.Layout.LineMetrics;
            var done = 0f;
            var index = 0;
            while (index < lines.Length)
            {
                var take = 0f;
                var fitting = 0;
                while (index + fitting < lines.Length
                       && (column == count - 1 || used + take + lines[index + fitting].Height <= box.Height || (used == 0 && fitting == 0)))
                {
                    take += lines[index + fitting].Height;
                    fitting++;
                }
                if (fitting == 0)
                {
                    column++;
                    used = 0;
                    continue;
                }
                var top = (float)box.Y + used;
                var x = Left(column);
                var saved = session.Transform;
                var showing = Begin(session, paragraph, new Rect(x, top, width, take), out var look);
                if (showing) using (session.CreateLayer(1, new Rect(x - 2, top, width + 4, take)))
                {
                    DrawParagraph(session, paragraph, x + paragraph.Left, top - done, x, done == 0);
                }
                look?.Dispose();
                session.Transform = saved;
                used += take;
                done += take;
                index += fitting;
                if (index < lines.Length)
                {
                    column++;
                    used = 0;
                }
            }
            used += paragraph.After;
        }
    }

    /// Where the text's top left corner lies in `box`.
    public Vector2 Origin(Rect box, string? anchor, string? flowAlignment = null)
    {
        var y = anchor switch
        {
            "ctr" => box.Y + (box.Height - Height) / 2,
            "b" => box.Y + box.Height - Height,
            _ => box.Y,
        };
        var x = flowAlignment switch
        {
            "ctr" => box.X + (box.Width - Width) / 2,
            "r" => box.X + box.Width - Width,
            _ => box.X,
        };
        return new Vector2((float)x, (float)y);
    }

    public void Dispose()
    {
        foreach (var paragraph in paragraphs)
        {
            paragraph.Layout.Dispose();
            paragraph.Bullet?.Dispose();
            paragraph.Format?.Dispose();
        }
        paragraphs.Clear();
    }
}
