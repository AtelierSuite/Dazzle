using System.Numerics;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;
using Windows.System;

namespace Dazzle.Slides;

public sealed partial class SlideCanvas
{
    const char LineBreak = '\u2028';

    readonly Canvas overlay = new();
    TextBox? editor;
    JsonElement editedNode;
    Frame editedFrame;
    List<JsonElement> editedParagraphs = new();
    (int Row, int Column)? editedCell;
    Rect editedBox;
    string editedText = "";
    string? editedAnchor, editedAlignment;
    bool editedWraps;
    float editedTurn;

    public bool IsEditingText => editor != null;

    void BeginText(string id, Vector2? at)
    {
        if (editor != null || scene == null || Find(id) is not Piece piece || piece.Locked || piece.IsGroup) return;
        var node = piece.Node;
        var frame = piece.Box;
        editedFrame = new Frame(piece.Box, piece.Rot);
        JsonElement? body = null;
        JsonElement? look = null;
        Rect box = default;
        editedCell = null;
        editedTurn = 0;

        if (node.Str("kind") == "table")
        {
            if (node.Get("table") is not JsonElement table) return;
            var grid = painter.Grid(canvas, table);
            var nominal = table.Items("rows").Select(height => (float)height.GetDouble()).ToArray();
            var local = at is Vector2 point ? new Point(point.X - frame.X, point.Y - frame.Y) : new Point(1, 1);
            foreach (var cell in table.Items("cells"))
            {
                int row = (int)cell.Num("r"), column = (int)cell.Num("c");
                var rect = grid.Cell(row, column, (int)cell.Num("rs", 1), (int)cell.Num("cs", 1));
                if (!rect.Contains(local) || cell.Get("text") is not JsonElement text || row >= nominal.Length) continue;
                var below = nominal[row] - text.Num("y") - text.Num("h");
                box = new Rect(frame.X + rect.X + text.Num("x"), frame.Y + rect.Y + text.Num("y"), Math.Max(text.Num("w"), 1), Math.Max(rect.Height - text.Num("y") - below, 1));
                body = look = text;
                editedCell = (row, column);
                break;
            }
            if (editedCell == null) return;
        }
        else
        {
            body = node.Get("text");
            look = body is JsonElement own && own.Items("paras").Any() ? own : node.Get("prompt") ?? body;
            if (look is not JsonElement shown) return;
            var (inner, turn) = ScenePainter.TextBox(shown);
            editedTurn = turn;
            box = new Rect(frame.X + inner.X, frame.Y + inner.Y, Math.Max(inner.Width, 1), Math.Max(inner.Height, 1));
        }

        editedNode = node;
        editedBox = box;
        editedParagraphs = body?.Items("paras").ToList() ?? new();
        editedText = string.Join('\r', editedParagraphs.Select(Plain));
        var style = look!.Value;
        editedAnchor = style.Str("anchor");
        editedWraps = style.Get("wrap") is not JsonElement wrap || wrap.ValueKind != JsonValueKind.False;
        var first = style.Items("paras").FirstOrDefault();
        editedAlignment = first.Str("align");
        var basis = first.Items("runs").FirstOrDefault();
        if (basis.ValueKind != JsonValueKind.Object) basis = first.Get("end") ?? default;

        var colour = new SolidColorBrush(Json.Color(basis.Str("c")));
        var clear = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        var family = basis.Str("f");
        var box2 = new TextBox
        {
            Text = editedText, AcceptsReturn = true, IsSpellCheckEnabled = false,
            TextWrapping = editedWraps ? TextWrapping.Wrap : TextWrapping.NoWrap,
            FontFamily = new FontFamily(string.IsNullOrEmpty(family) ? "Segoe UI"
                : EmbeddedFonts.Address(family, basis.Flag("b"), basis.Flag("i")) is string carried ? carried : family),
            FontSize = Math.Max(basis.Num("sz", 18) * style.Num("scale", 1) * scale, 1),
            FontWeight = basis.Flag("b") ? FontWeights.Bold : FontWeights.Normal,
            FontStyle = basis.Flag("i") ? Windows.UI.Text.FontStyle.Italic : Windows.UI.Text.FontStyle.Normal,
            TextAlignment = editedAlignment switch
            {
                "ctr" => TextAlignment.Center,
                "r" => TextAlignment.Right,
                "just" or "dist" => TextAlignment.Justify,
                _ => TextAlignment.Left,
            },
            Padding = new Thickness(0), BorderThickness = new Thickness(0), MinHeight = 0, MinWidth = 4,
            Background = clear, Foreground = colour,
        };
        if (editedWraps) box2.Width = box.Width * scale;
        foreach (var key in new[] { "TextControlBackground", "TextControlBackgroundPointerOver", "TextControlBackgroundFocused", "TextControlBorderBrush", "TextControlBorderBrushPointerOver", "TextControlBorderBrushFocused" })
        {
            box2.Resources[key] = clear;
        }
        foreach (var key in new[] { "TextControlForeground", "TextControlForegroundPointerOver", "TextControlForegroundFocused" }) box2.Resources[key] = colour;
        foreach (var key in new[] { "TextControlBorderThemeThickness", "TextControlBorderThemeThicknessFocused" }) box2.Resources[key] = new Thickness(0);
        ScrollViewer.SetVerticalScrollBarVisibility(box2, ScrollBarVisibility.Hidden);
        ScrollViewer.SetHorizontalScrollBarVisibility(box2, ScrollBarVisibility.Hidden);

        box2.SizeChanged += (_, _) => PlaceEditor();
        box2.Loaded += (_, _) =>
        {
            box2.Focus(FocusState.Programmatic);
            box2.SelectAll();
        };
        box2.LostFocus += (_, _) =>
        {
            var focused = Microsoft.UI.Xaml.Input.FocusManager.GetFocusedElement(XamlRoot);
            if (ReferenceEquals(focused, box2)) return;
            // The click that began the edit hands focus back to the canvas as it ends.
            if (ReferenceEquals(focused, this)) DispatcherQueue.TryEnqueue(() => box2.Focus(FocusState.Programmatic));
            else EndText();
        };
        box2.KeyDown += (_, e) =>
        {
            if (e.Key != VirtualKey.Escape) return;
            e.Handled = true;
            EndText();
            Focus(FocusState.Programmatic);
        };

        editor = box2;
        painter.HiddenText = id;
        painter.HiddenCell = editedCell;
        overlay.Children.Add(box2);
        PlaceEditor();
        Redraw();

        _ = engine.Call("beginText", new JsonObject { ["shape"] = id });
        if (editedCell is var (cellRow, cellColumn))
        {
            _ = engine.Call("selectCell", new JsonObject { ["r"] = cellRow, ["c"] = cellColumn, ["editing"] = true });
        }
    }

    static string Plain(JsonElement paragraph)
    {
        var text = new StringBuilder();
        foreach (var run in paragraph.Items("runs"))
        {
            if (run.Flag("br")) text.Append(LineBreak);
            else text.Append(run.Str("t") ?? "");
        }
        return text.ToString();
    }

    void PlaceEditor()
    {
        if (editor is not TextBox box) return;
        var height = box.ActualHeight / scale;
        var width = box.ActualWidth / scale;
        var y = editedAnchor switch
        {
            "ctr" => editedBox.Y + (editedBox.Height - height) / 2,
            "b" => editedBox.Y + editedBox.Height - height,
            _ => editedBox.Y,
        };
        var x = editedWraps ? editedBox.X : editedAlignment switch
        {
            "ctr" => editedBox.X + (editedBox.Width - width) / 2,
            "r" => editedBox.X + editedBox.Width - width,
            _ => editedBox.X,
        };
        var corner = ToView(new Vector2((float)x, (float)y));
        Canvas.SetLeft(box, corner.X);
        Canvas.SetTop(box, corner.Y);
        var frame = editedFrame.Box;
        var centre = ToView(new Vector2((float)(frame.X + frame.Width / 2), (float)(frame.Y + frame.Height / 2)));
        var angle = editedFrame.Rot;
        var turns = new TransformGroup();
        if (editedTurn != 0)
        {
            // Text that runs up or down is typed turned the way it reads.
            var middle = ToView(new Vector2((float)(editedBox.X + editedBox.Width / 2), (float)(editedBox.Y + editedBox.Height / 2)));
            turns.Children.Add(new RotateTransform { Angle = editedTurn, CenterX = middle.X - corner.X, CenterY = middle.Y - corner.Y });
        }
        if (angle != 0) turns.Children.Add(new RotateTransform { Angle = angle, CenterX = centre.X - corner.X, CenterY = centre.Y - corner.Y });
        box.RenderTransform = turns.Children.Count > 0 ? turns : null;
    }

    async void EndText()
    {
        if (editor is not TextBox box) return;
        editor = null;
        overlay.Children.Remove(box);
        var text = box.Text.Replace("\r\n", "\r").Replace('\n', '\r');
        var changed = text != editedText;
        if (changed)
        {
            var result = await engine.Call("setText", new JsonObject { ["paras"] = Paragraphs(text) });
            changed = result.Ok;
        }
        if (editedCell != null) await engine.Call("selectCell", new JsonObject());
        await engine.Call("endText");
        painter.HiddenCell = null;
        // Changed text stays hidden until the slide is drawn again with it.
        if (!changed)
        {
            painter.HiddenText = null;
            Redraw();
        }
    }

    JsonArray Paragraphs(string text)
    {
        var paragraphs = new JsonArray();
        var lines = text.Split('\r');
        // Paragraphs untouched at the start and the end keep their own; a new one between takes after the one before it.
        var before = editedParagraphs.Select(Plain).ToList();
        var head = 0;
        while (head < before.Count && head < lines.Length && before[head] == lines[head]) head++;
        var foot = 0;
        while (foot < before.Count - head && foot < lines.Length - head && before[^(foot + 1)] == lines[^(foot + 1)]) foot++;
        for (var index = 0; index < lines.Length; index++)
        {
            var paragraph = new JsonObject();
            var runs = new JsonArray();
            var match = index >= lines.Length - foot ? before.Count - (lines.Length - index) : index < before.Count - foot ? index : -1;
            var old = match >= 0 ? editedParagraphs[match] : (JsonElement?)null;
            var source = old is JsonElement known ? (int)known.Num("i") : -1;
            if (old == null && before.Count - foot - 1 is >= 0 and var last && last < editedParagraphs.Count)
            {
                var model = editedParagraphs[last];
                paragraph["src"] = (int)model.Num("i");
                var look = model.Items("runs").LastOrDefault(run => !run.Flag("br"));
                Pieces(lines[index], look.ValueKind == JsonValueKind.Object ? new JsonArray((int)model.Num("i"), (int)look.Num("r")) : null, runs);
                paragraph["runs"] = runs;
                paragraphs.Add(paragraph);
                continue;
            }
            if (source >= 0) paragraph["src"] = source;
            if (old is JsonElement same && Plain(same) == lines[index])
            {
                foreach (var run in same.Items("runs"))
                {
                    var entry = new JsonObject { ["src"] = new JsonArray(source, (int)run.Num("r")) };
                    if (run.Flag("br")) entry["br"] = true;
                    else entry["t"] = run.Str("t") ?? "";
                    if (run.Has("field") || run.Has("math")) entry["field"] = true;
                    runs.Add(entry);
                }
            }
            else if (old is JsonElement edited)
            {
                Rebuild(edited, source, lines[index], runs);
            }
            else
            {
                Pieces(lines[index], null, runs);
            }
            paragraph["runs"] = runs;
            paragraphs.Add(paragraph);
        }
        return paragraphs;
    }

    static void Pieces(string text, JsonArray? origin, JsonArray runs)
    {
        var pieces = text.Split(LineBreak);
        for (var piece = 0; piece < pieces.Length; piece++)
        {
            if (piece > 0) runs.Add(new JsonObject { ["br"] = true });
            if (pieces[piece].Length == 0) continue;
            var entry = new JsonObject { ["t"] = pieces[piece] };
            if (origin != null) entry["src"] = origin.DeepClone();
            runs.Add(entry);
        }
    }

    /// The paragraph's runs after an edit: what stands before and after the change keeps its runs, and what was typed takes the look of the text it follows.
    static void Rebuild(JsonElement old, int source, string text, JsonArray runs)
    {
        var before = Plain(old);
        var prefix = 0;
        while (prefix < before.Length && prefix < text.Length && before[prefix] == text[prefix]) prefix++;
        if (prefix > 0 && char.IsHighSurrogate(before[prefix - 1])) prefix--;
        var suffix = 0;
        while (suffix < before.Length - prefix && suffix < text.Length - prefix && before[^(suffix + 1)] == text[^(suffix + 1)]) suffix++;
        if (suffix > 0 && char.IsLowSurrogate(before[^suffix])) suffix--;
        var typed = text[prefix..(text.Length - suffix)];
        var tail = before.Length - suffix;
        var placed = false;
        var at = 0;
        JsonArray? first = null;
        foreach (var run in old.Items("runs"))
        {
            var content = run.Flag("br") ? LineBreak.ToString() : run.Str("t") ?? "";
            var origin = new JsonArray(source, (int)run.Num("r"));
            first ??= origin;
            int start = at, end = at + content.Length;
            at = end;
            void Keep(int from, int to)
            {
                if (to <= from) return;
                if (run.Flag("br")) runs.Add(new JsonObject { ["br"] = true, ["src"] = origin.DeepClone() });
                else
                {
                    var entry = new JsonObject { ["t"] = content[(from - start)..(to - start)], ["src"] = origin.DeepClone() };
                    if (from == start && to == end && (run.Has("field") || run.Has("math"))) entry["field"] = true;
                    runs.Add(entry);
                }
            }
            Keep(start, Math.Min(end, prefix));
            if (!placed && end >= prefix)
            {
                placed = true;
                Pieces(typed, run.Flag("br") ? first : origin, runs);
            }
            Keep(Math.Max(start, tail), end);
        }
        if (!placed) Pieces(typed, first, runs);
    }
}
