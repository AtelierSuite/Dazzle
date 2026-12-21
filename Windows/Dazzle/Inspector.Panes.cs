using System.Text.Json;
using System.Text.Json.Nodes;
using Dazzle.Slides;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;

namespace Dazzle;

public sealed partial class Inspector
{
    public event Action<string>? CommandRequested;

    string? pickedAnimation;

    static string AuthorPath => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Dazzle", "author.txt");

    static string Author
    {
        get
        {
            try { return File.ReadAllText(AuthorPath).Trim(); }
            catch { return ""; }
        }
        set
        {
            try
            {
                Directory.CreateDirectory(Path.GetDirectoryName(AuthorPath)!);
                File.WriteAllText(AuthorPath, value);
            }
            catch { }
        }
    }

    IEnumerable<(string, string)> Choices(string key) =>
        info.Get("choices")?.Items(key).Select(choice => (choice.Get("id") is JsonElement { ValueKind: JsonValueKind.Number } number ? number.GetInt32().ToString() : choice.Str("id") ?? "", choice.Str("label") ?? "")) ?? [];

    void Buttons(params (string Label, Action Run)[] buttons)
    {
        var row = new StackPanel { Spacing = 4 };
        foreach (var (label, run) in buttons)
        {
            var button = new Button { Content = new TextBlock { Text = label, TextTrimming = TextTrimming.CharacterEllipsis }, HorizontalAlignment = HorizontalAlignment.Stretch };
            button.Click += (_, _) => run();
            row.Children.Add(button);
        }
        form.Children.Add(row);
    }

    CheckBox Check(string label, bool on, Action<bool> changed)
    {
        var box = new CheckBox { IsChecked = on, Content = new TextBlock { Text = label, TextWrapping = TextWrapping.Wrap }, MinHeight = 28 };
        box.Click += (_, _) => changed(box.IsChecked == true);
        form.Children.Add(box);
        return box;
    }

    TextBox Text(string? value, string placeholder, Action<string> committed, bool multiline = false)
    {
        var box = new TextBox { Text = value ?? "", PlaceholderText = placeholder, AcceptsReturn = multiline, TextWrapping = multiline ? TextWrapping.Wrap : TextWrapping.NoWrap };
        var sent = box.Text;
        void Commit()
        {
            if (box.Text == sent) return;
            sent = box.Text;
            committed(box.Text);
        }
        box.LostFocus += (_, _) => Commit();
        if (!multiline)
        {
            box.KeyDown += (_, e) =>
            {
                if (e.Key == Windows.System.VirtualKey.Enter) Commit();
            };
        }
        return box;
    }

    // MARK: - Tables, charts and pictures

    void BuildTable(JsonElement table)
    {
        Section(Loc.T("Format.Section.Table"));
        var options = table.Get("options");
        foreach (var (option, label) in new[]
                 {
                     ("headerRow", "Table.HeaderRow"), ("totalRow", "Table.TotalRow"), ("bandedRows", "Table.BandedRows"),
                     ("firstColumn", "Table.FirstColumn"), ("lastColumn", "Table.LastColumn"), ("bandedColumns", "Table.BandedColumns"),
                 })
        {
            Check(Loc.T(label), options?.Flag(option) ?? false, on => _ = Send("table", new JsonObject { [option] = on }));
        }
        if (table.Get("cell") is not JsonElement cell)
        {
            Note(Loc.T("Mac.Inspector.Table.PickCell"));
            return;
        }
        void Change(string op) => _ = Send("table", new JsonObject { ["op"] = op });
        Buttons((Loc.T("Table.RowAbove"), () => Change("rowAbove")), (Loc.T("Table.RowBelow"), () => Change("rowBelow")),
            (Loc.T("Table.ColumnLeft"), () => Change("columnLeft")), (Loc.T("Table.ColumnRight"), () => Change("columnRight")),
            (Loc.T("Table.DeleteRow"), () => Change("deleteRow")), (Loc.T("Table.DeleteColumn"), () => Change("deleteColumn")));
        var fill = cell.Get("fill");
        Row(Loc.T("Format.Section.CellFill"), Colour(fill?.Str("kind") == "solid" ? fill?.Str("color") : null,
            colour => _ = Send("setCellFill", new JsonObject { ["fill"] = Solid(colour) })));
    }

    void BuildChart(JsonElement chart)
    {
        Section(Loc.T("Panel.Chart.Title"));
        void Set(string key, JsonNode? value) => _ = Send("chart", new JsonObject { ["set"] = new JsonObject { [key] = value } });
        var kinds = (chart.Has("kinds") ? chart.Items("kinds") : info.Get("choices")?.Items("charts") ?? [])
            .Select(kind => (kind.Str("kind") ?? "", kind.Str("label") ?? ""));
        Row(Loc.T("Chart.Type"), Choice(kinds, chart.Str("kind"), kind => Set("kind", kind)));
        if (chart.Flag("hasGrouping")) Row(Loc.T("Chart.Grouping"), Choice(Choices("groupings"), chart.Str("grouping"), grouping => Set("grouping", grouping)));
        Buttons((Loc.T("ActionBar.ChartData"), () => CommandRequested?.Invoke("chartData")));
        var title = chart.Str("title") ?? "";
        var first = chart.Items("series").ToList();
        Check(Loc.T("Chart.ShowTitle"), title.Length > 0,
            on => Set("title", on ? (first.Count == 1 ? first[0].Str("name") ?? "" : Loc.T("Chart.DefaultTitle")) : ""));
        if (title.Length > 0) Row(Loc.T("Chart.Title"), Text(title, "", text => Set("title", text)));
        Row(Loc.T("Chart.Legend"), Choice(
            [("none", Loc.T("Chart.Legend.None")), ("t", Loc.T("Chart.Legend.Top")), ("b", Loc.T("Chart.Legend.Bottom")), ("l", Loc.T("Chart.Legend.Left")), ("r", Loc.T("Chart.Legend.Right"))],
            chart.Str("legend"), legend => Set("legend", legend)));
        if (chart.Flag("hasAxes")) Check(Loc.T("Chart.Gridlines"), chart.Flag("gridlines"), on => Set("gridlines", on));
        Check(Loc.T("Chart.ValueLabels"), chart.Flag("labels"), on => Set("labels", on));
    }

    void BuildPicture()
    {
        Section(Loc.T("Format.Section.Picture"));
        Buttons((Loc.T("Picture.Replace"), () => CommandRequested?.Invoke("replacePicture")),
            (Loc.T("Picture.Crop"), () => CommandRequested?.Invoke("crop")),
            (Loc.T("Picture.ResetCrop"), () => _ = Send("resetCrop")));
    }

    // MARK: - Animations

    void BuildAnimations()
    {
        Section(Loc.T("Panel.Animations.Title"));
        var groups = info.Get("choices")?.Items("animations").ToList() ?? [];
        var canEdit = inspection.Get("slide")?.Flag("canEdit") ?? false;
        if (inspection.Has("shape") && canEdit)
        {
            var add = new ComboBox { PlaceholderText = Loc.T("Animation.Add"), HorizontalAlignment = HorizontalAlignment.Stretch, MaxDropDownHeight = 480 };
            foreach (var group in groups)
            {
                foreach (var effect in group.Items("effects"))
                {
                    add.Items.Add(new ComboBoxItem
                    {
                        Content = $"{group.Str("label")} — {effect.Str("label")}", Tag = (group.Str("category") ?? "entr", effect.Str("name") ?? ""),
                    });
                }
            }
            add.SelectionChanged += async (_, _) =>
            {
                if (building || add.SelectedItem is not ComboBoxItem { Tag: (string category, string name) }) return;
                var result = await engine.Call("addAnimation", new JsonObject
                {
                    ["category"] = category, ["effect"] = new JsonObject { ["name"] = name, ["direction"] = 4 },
                });
                if (result.Ok && result.Result.ValueKind == JsonValueKind.String) pickedAnimation = result.Result.GetString();
                DispatcherQueue.TryEnqueue(Build);
            };
            form.Children.Add(add);
        }
        else
        {
            Note(Loc.T("Animation.SelectHint"));
        }
        Buttons((Loc.T("Animation.Preview"), () => CommandRequested?.Invoke("previewAnimations")));

        var animations = inspection.Items("animations").ToList();
        if (animations.Count == 0) return;
        var shape = inspection.Get("shape")?.Str("id");
        var picked = animations.FirstOrDefault(animation => animation.Str("id") == pickedAnimation);
        if (picked.ValueKind != JsonValueKind.Object) picked = animations.FirstOrDefault(animation => animation.Str("shape") == shape);
        pickedAnimation = picked.ValueKind == JsonValueKind.Object ? picked.Str("id") : null;

        Section(Loc.T("Animation.Section.Order"));
        var list = new ListView { SelectionMode = ListViewSelectionMode.Single };
        foreach (var animation in animations)
        {
            var line = new Grid { ColumnSpacing = 8, Padding = new Thickness(0, 4, 0, 4) };
            line.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(18) });
            line.ColumnDefinitions.Add(new ColumnDefinition());
            line.Children.Add(new TextBlock
            {
                Text = animation.Get("tap") is JsonElement tap && tap.ValueKind == JsonValueKind.Number ? tap.GetInt32().ToString() : "",
                VerticalAlignment = VerticalAlignment.Center, Style = (Style)Application.Current.Resources["SecondaryCaption"],
            });
            var label = new StackPanel();
            label.Children.Add(new TextBlock { Text = animation.Str("effectLabel") ?? "", TextTrimming = TextTrimming.CharacterEllipsis });
            label.Children.Add(new TextBlock { Text = animation.Str("target") ?? "", TextTrimming = TextTrimming.CharacterEllipsis, Style = (Style)Application.Current.Resources["SecondaryCaption"] });
            Grid.SetColumn(label, 1);
            line.Children.Add(label);
            var item = new ListViewItem { Content = line, Tag = animation.Str("id"), Padding = new Thickness(8, 0, 8, 0), MinHeight = 0 };
            list.Items.Add(item);
            if (animation.Str("id") == pickedAnimation) list.SelectedItem = item;
        }
        list.SelectionChanged += (_, _) =>
        {
            if (building || list.SelectedItem is not ListViewItem { Tag: string id } || id == pickedAnimation) return;
            pickedAnimation = id;
            DispatcherQueue.TryEnqueue(Build);
        };
        form.Children.Add(list);
        Note(Loc.T("Mac.Animation.Footer"));
        if (pickedAnimation is not string chosen) return;

        Section(picked.Str("target") ?? "");
        void Set(string key, JsonNode? value) =>
            _ = Send("updateAnimation", new JsonObject { ["id"] = chosen, ["set"] = new JsonObject { [key] = value } });
        var kind = groups.FirstOrDefault(group => group.Str("category") == picked.Str("category"));
        var effects = kind.ValueKind == JsonValueKind.Object ? kind.Items("effects").ToList() : [];
        var direction = picked.Num("direction", 4);
        if (picked.Flag("editable") && effects.Count > 0)
        {
            Row(Loc.T("Animation.Effect"), Choice(effects.Select(effect => (effect.Str("name") ?? "", effect.Str("label") ?? "")), picked.Str("effect"),
                name => Set("effect", new JsonObject { ["name"] = name, ["direction"] = direction })));
        }
        else
        {
            Row(Loc.T("Animation.Effect"), new TextBlock { Text = picked.Str("effectLabel") ?? "", VerticalAlignment = VerticalAlignment.Center });
            if (!picked.Flag("editable")) Note(Loc.T("Animation.Custom.Footer"));
        }
        if (effects.Any(effect => effect.Str("name") == picked.Str("effect") && effect.Flag("directional")))
        {
            Row(Loc.T("Animation.Direction"), Choice(Choices(picked.Str("effect") == "fly" ? "flightDirections" : "directions"), ((int)direction).ToString(), id => Set("direction", int.Parse(id))));
        }
        if (picked.Items("points").Any()) MotionEditor(picked, Set);
        if (picked.Get("action") is JsonElement action && action.ValueKind == JsonValueKind.Object)
            Row($"{action.Str("label")} ({action.Str("unit")})", Number(action.Num("amount"), value => Set("actionAmount", value), action.Num("min"), action.Num("max"), 1));
        Row(Loc.T("Animation.Repeat"), Choice(picked.Items("cycleLabels").Select((item, i) => (i.ToString(), item.GetString() ?? "")), picked.Str("cycle"), value => Set("cycle", value)));
        Row(Loc.T("Animation.Curve"), Choice(picked.Items("curveLabels").Select((item, i) => (i.ToString(), item.GetString() ?? "")), picked.Str("curve"), value => Set("curve", value)));
        Row(Loc.T("Animation.ClickTarget"), Choice(picked.Items("targets").Select(item => (item.Str("id") ?? "", item.Str("name") ?? ""))
            .Prepend(("", Loc.T("Animation.Anywhere"))), picked.Str("clickTarget"), value => Set("clickTarget", value)));
        Row(Loc.T("Animation.Start"), Choice(Choices("triggers"), picked.Str("trigger"), trigger => Set("trigger", trigger)));
        if (picked.Items("tableBuildLabels").Any()) Row(Loc.T("Animation.Table"), Choice(picked.Items("tableBuildLabels").Select((item, i) => (i.ToString(), item.GetString() ?? "")), "0", value => Set("tableBuild", value)));
        if (picked.Flag("canDeliver")) Row(Loc.T("Animation.Delivery"), Choice(picked.Items("deliveryLabels").Select((item, i) => (i.ToString(), item.GetString() ?? "")), picked.Str("delivery"), value => Set("delivery", value)));
        if (picked.Str("effect") != "appear" || picked.Str("delivery") != "0") Row(Loc.T("Animation.Duration"), Number(picked.Num("duration", 0.5f), value => Set("duration", value), 0.1, 60, 0.25));
        Row(Loc.T("Animation.Delay"), Number(picked.Num("delay"), value => Set("delay", value), 0, 60, 0.25));
        Buttons((Loc.T("Animation.MoveEarlier"), () => _ = Send("moveAnimation", new JsonObject { ["id"] = chosen, ["step"] = -1 })),
            (Loc.T("Animation.MoveLater"), () => _ = Send("moveAnimation", new JsonObject { ["id"] = chosen, ["step"] = 1 })),
            (Loc.T("Animation.Delete"), () => _ = Send("deleteAnimations", new JsonObject { ["ids"] = new JsonArray(chosen) })));
    }

    void MotionEditor(JsonElement animation, Action<string, JsonNode?> set)
    {
        var points = animation.Items("points").Select(p => new Point(p[0].GetDouble(), p[1].GetDouble())).ToList();
        var kinds = animation.Items("pointKinds").Select(p => p.GetString() ?? "L").ToArray();
        if (points.Count < 2 || points.Count != kinds.Length) return;
        Check(Loc.T("Animation.CurvedPath"), kinds.Contains("1"), on => set("curvedPath", on));
        Check(Loc.T("Animation.AlignToPath"), animation.Flag("alignToPath"), on => set("alignToPath", on));
        var canvas = new Canvas { Height = 140, Background = new SolidColorBrush(Windows.UI.Color.FromArgb(30, 128, 128, 128)) };
        var blue = new SolidColorBrush(Microsoft.UI.Colors.DodgerBlue);
        var orange = new SolidColorBrush(Microsoft.UI.Colors.DarkOrange);
        var line = new Microsoft.UI.Xaml.Shapes.Path { Stroke = blue, StrokeThickness = 2 };
        canvas.Children.Add(line);
        var handles = points.Select((_, i) => new Microsoft.UI.Xaml.Shapes.Ellipse
        {
            Width = 14, Height = 14, Stroke = new SolidColorBrush(Microsoft.UI.Colors.White), StrokeThickness = 1.5,
            Fill = i == 0 ? new SolidColorBrush(Microsoft.UI.Colors.SeaGreen) : kinds[i] is "1" or "2" ? orange : blue
        }).ToArray();
        foreach (var handle in handles) canvas.Children.Add(handle);
        Point Position(int index) => new(points[index].X * canvas.ActualWidth, points[index].Y * canvas.Height);
        string Kind(int index) => index < kinds.Length ? kinds[index] : "L";
        void Paint()
        {
            if (canvas.ActualWidth <= 0) return;
            var geometry = new PathGeometry();
            PathFigure? figure = null;
            for (int i = 0; i < points.Count; i++)
            {
                var p = Position(i);
                if (i < handles.Length)
                {
                    Canvas.SetLeft(handles[i], Math.Clamp(p.X, 0, canvas.ActualWidth) - 7);
                    Canvas.SetTop(handles[i], Math.Clamp(p.Y, 0, canvas.Height) - 7);
                }
                var kind = Kind(i);
                if (kind.StartsWith("M"))
                {
                    figure = new PathFigure { StartPoint = p, IsFilled = false };
                    geometry.Figures.Add(figure);
                }
                else if (kind.StartsWith("C") && i >= 2)
                    figure?.Segments.Add(new BezierSegment { Point1 = Position(i - 2), Point2 = Position(i - 1), Point3 = p });
                else if (kind.StartsWith("L")) figure?.Segments.Add(new LineSegment { Point = p });
                if (kind.EndsWith("Z") && figure != null) figure.IsClosed = true;
            }
            line.Data = geometry;
        }
        int Hit(Point p) => Array.FindIndex(handles, h => Math.Pow(Canvas.GetLeft(h) + 7 - p.X, 2) + Math.Pow(Canvas.GetTop(h) + 7 - p.Y, 2) <= 144);
        Point Normalized(Point p) => new(p.X / Math.Max(1, canvas.ActualWidth), p.Y / canvas.Height);
        var active = -1;
        var original = points.ToArray();
        canvas.SizeChanged += (_, _) =>
        {
            if (info.Get("size") is JsonElement size && size.Num("w") > 0)
                canvas.Height = Math.Clamp(canvas.ActualWidth * size.Num("h") / size.Num("w"), 80, 360);
            canvas.Clip = new RectangleGeometry { Rect = new Rect(0, 0, canvas.ActualWidth, canvas.Height) };
            Paint();
        };
        canvas.PointerPressed += (_, e) =>
        {
            if (active >= 0 || !canvas.CapturePointer(e.Pointer)) return;
            var p = e.GetCurrentPoint(canvas).Position;
            active = Hit(p);
            if (active < 0) { active = points.Count; points.Add(Normalized(p)); }
            e.Handled = true;
        };
        canvas.PointerMoved += (_, e) =>
        {
            if (active < 0 || !canvas.PointerCaptures.Any(p => p.PointerId == e.Pointer.PointerId)) return;
            points[active] = Normalized(e.GetCurrentPoint(canvas).Position);
            Paint();
        };
        canvas.PointerReleased += (_, e) =>
        {
            if (active < 0 || !canvas.PointerCaptures.Any(p => p.PointerId == e.Pointer.PointerId)) return;
            active = -1;
            canvas.ReleasePointerCapture(e.Pointer);
            if (!points.SequenceEqual(original))
                set("points", new JsonArray(points.Select(p => (JsonNode)new JsonArray(p.X, p.Y)).ToArray()));
        };
        canvas.PointerCaptureLost += (_, _) =>
        {
            if (active < 0) return;
            active = -1;
            points = original.ToList();
            Paint();
        };
        canvas.DoubleTapped += (_, e) =>
        {
            var index = Hit(e.GetPosition(canvas));
            if (index >= 0 && points.Count > 2) set("removePoint", index);
        };
        form.Children.Add(canvas);
    }

    // MARK: - Comments

    void BuildComments()
    {
        Section(Loc.T("Comments.New"));
        Row(Loc.T("Comments.CommentAs"), Text(Author, Loc.T("Comments.YourName"), name => Author = name.Trim()));
        Note(Loc.T("Comments.YourName.Footer"));
        var draft = new TextBox { PlaceholderText = Loc.T("Comments.Placeholder"), AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, MinHeight = 64 };
        form.Children.Add(draft);
        Buttons((Loc.T("Comments.Add"), () =>
        {
            var text = draft.Text.Trim();
            if (text.Length == 0) return;
            draft.Text = "";
            _ = Send("addComment", new JsonObject { ["text"] = text, ["author"] = Author });
        }));

        var threads = inspection.Items("comments").ToList();
        if (threads.Count == 0)
        {
            Section(Loc.T("Panel.Comments.Title"));
            Note(Loc.T("Comments.Empty"));
            return;
        }
        foreach (var thread in threads)
        {
            var id = thread.Str("id") ?? "";
            var resolved = thread.Flag("resolved");
            Section(thread.Str("author") is { Length: > 0 } name ? name : Loc.T("Comments.Unknown"));
            var index = 0;
            foreach (var comment in new[] { thread }.Concat(thread.Items("replies")))
            {
                var entry = new StackPanel { Opacity = resolved ? 0.55 : 1, Margin = new Thickness(0, 2, 0, 4) };
                var head = new Grid { ColumnSpacing = 6 };
                head.ColumnDefinitions.Add(new ColumnDefinition());
                head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                var who = comment.Str("author") is { Length: > 0 } author ? author : Loc.T("Comments.Unknown");
                var when = comment.Get("date") is JsonElement date && date.ValueKind == JsonValueKind.Number
                    ? DateTimeOffset.FromUnixTimeMilliseconds((long)date.GetDouble()).LocalDateTime.ToString("g") : "";
                head.Children.Add(new TextBlock { Text = index == 0 ? when : $"{who} · {when}", TextWrapping = TextWrapping.Wrap, Style = (Style)Application.Current.Resources["SecondaryCaption"] });
                if (index > 0)
                {
                    var reply = comment.Str("id") ?? "";
                    var remove = new HyperlinkButton { Content = Loc.T("Comments.Delete"), Padding = new Thickness(4, 0, 4, 0), FontSize = 12 };
                    remove.Click += (_, _) => _ = Send("deleteComment", new JsonObject { ["thread"] = id, ["reply"] = reply });
                    Grid.SetColumn(remove, 1);
                    head.Children.Add(remove);
                }
                entry.Children.Add(head);
                entry.Children.Add(new TextBlock { Text = comment.Str("text") ?? "", TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true });
                form.Children.Add(entry);
                index++;
            }
            var answer = new TextBox { PlaceholderText = Loc.T("Comments.Reply"), AcceptsReturn = true, TextWrapping = TextWrapping.Wrap };
            form.Children.Add(answer);
            Buttons((Loc.T("Comments.Send"), () =>
                {
                    var text = answer.Text.Trim();
                    if (text.Length == 0) return;
                    answer.Text = "";
                    _ = Send("replyComment", new JsonObject { ["thread"] = id, ["text"] = text, ["author"] = Author });
                }),
                (Loc.T(resolved ? "Comments.Reopen" : "Comments.Resolve"), () => _ = Send("resolveComment", new JsonObject { ["thread"] = id, ["resolved"] = !resolved })),
                (Loc.T("Comments.DeleteThread"), () => _ = Send("deleteComment", new JsonObject { ["thread"] = id })));
        }
    }
}
