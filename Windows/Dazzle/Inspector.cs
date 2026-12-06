using System.Text.Json;
using System.Text.Json.Nodes;
using Dazzle.Engine;
using Dazzle.Slides;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.UI;

namespace Dazzle;

/// The panel beside the slide: the selection's format, the slide's
/// animations and its comments, in the Mac app's order.
public sealed partial class Inspector : UserControl
{
    static readonly string[] Standard =
        ["#000000", "#434343", "#7F7F7F", "#BFBFBF", "#FFFFFF", "#C00000", "#FF0000", "#FFC000", "#FFFF00", "#92D050", "#00B050", "#00B0F0", "#0070C0", "#002060", "#7030A0"];

    readonly EngineClient engine;
    readonly SelectorBar tabs = new();
    readonly StackPanel form = new() { Spacing = 6, Padding = new Thickness(16, 8, 16, 24) };
    JsonElement inspection, info, look;
    string tab = "format";
    bool building;

    public Inspector(EngineClient engine)
    {
        this.engine = engine;
        foreach (var (key, label) in new[] { ("format", "ActionBar.Format"), ("animations", "ActionBar.Animations"), ("comments", "ActionBar.Comments") })
        {
            tabs.Items.Add(new SelectorBarItem { Text = Loc.T(label), Tag = key, IsSelected = key == tab });
        }
        tabs.SelectionChanged += (_, _) =>
        {
            tab = tabs.SelectedItem?.Tag as string ?? "format";
            Build();
        };
        var grid = new Grid();
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        grid.RowDefinitions.Add(new RowDefinition());
        tabs.HorizontalAlignment = HorizontalAlignment.Center;
        grid.Children.Add(tabs);
        var scroller = new ScrollViewer { Content = form, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        Grid.SetRow(scroller, 1);
        grid.Children.Add(scroller);
        Content = grid;
    }

    public async void Show(JsonElement inspection, JsonElement info)
    {
        this.inspection = inspection;
        this.info = info;
        var result = await engine.Call("look", quiet: true);
        look = result.Ok ? result.Result : default;
        // Typing in one of its own boxes sent the change; building again would take the box away.
        if (FocusManager.GetFocusedElement(XamlRoot) is TextBox box && IsInside(box)) return;
        Build();
    }

    bool IsInside(DependencyObject element)
    {
        for (var parent = element; parent != null; parent = VisualTreeHelper.GetParent(parent))
        {
            if (ReferenceEquals(parent, this)) return true;
        }
        return false;
    }

    // MARK: - Building

    void Build()
    {
        building = true;
        form.Children.Clear();
        switch (tab)
        {
            case "animations": BuildAnimations(); break;
            case "comments": BuildComments(); break;
            default: BuildFormat(); break;
        }
        building = false;
    }

    void Section(string title)
    {
        form.Children.Add(new TextBlock
        {
            Text = title, Margin = new Thickness(0, form.Children.Count == 0 ? 4 : 14, 0, 2),
            Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"],
        });
    }

    void Row(string label, FrameworkElement control)
    {
        var row = new Grid { ColumnSpacing = 8 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(92) });
        row.ColumnDefinitions.Add(new ColumnDefinition());
        row.Children.Add(new TextBlock
        {
            Text = label, VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis,
            Style = (Style)Application.Current.Resources["SecondaryText"],
        });
        control.HorizontalAlignment = HorizontalAlignment.Stretch;
        Grid.SetColumn(control, 1);
        row.Children.Add(control);
        form.Children.Add(row);
    }

    void Note(string text)
    {
        form.Children.Add(new TextBlock
        {
            Text = text, TextWrapping = TextWrapping.Wrap, Style = (Style)Application.Current.Resources["SecondaryCaption"],
        });
    }

    NumberBox Number(double value, Action<double> changed, double minimum = double.MinValue, double maximum = double.MaxValue, double step = 1)
    {
        var box = new NumberBox
        {
            Value = Math.Round(value, 2), Minimum = minimum, Maximum = maximum, SmallChange = step, LargeChange = step * 10,
            SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Compact,
        };
        box.ValueChanged += (_, e) =>
        {
            if (!building && !double.IsNaN(e.NewValue)) changed(e.NewValue);
        };
        return box;
    }

    ComboBox Choice(IEnumerable<(string Id, string Label)> choices, string? selected, Action<string> changed)
    {
        var box = new ComboBox();
        foreach (var (id, label) in choices)
        {
            var item = new ComboBoxItem { Content = label, Tag = id };
            box.Items.Add(item);
            if (id == selected) box.SelectedItem = item;
        }
        box.SelectionChanged += (_, _) =>
        {
            if (!building && box.SelectedItem is ComboBoxItem { Tag: string id }) changed(id);
        };
        return box;
    }

    /// A colour well: the colour now, and a flyout of the theme's colours, standard ones and none.
    Button Colour(string? current, Action<string?> changed, bool allowsNone = true)
    {
        var swatch = new Border
        {
            Width = 44, Height = 18, CornerRadius = new CornerRadius(3), Style = (Style)Application.Current.Resources["Hairline"],
            Background = current == null ? null : new SolidColorBrush(Json.Color(current)),
        };
        var button = new Button { Content = swatch, Padding = new Thickness(6, 5, 6, 5) };
        var panel = new StackPanel { Spacing = 8, Width = 216 };
        VariableSizedWrapGrid Swatches(IEnumerable<(string Value, string Colour, string Tip)> colours)
        {
            var grid = new VariableSizedWrapGrid { Orientation = Orientation.Horizontal, ItemWidth = 36, ItemHeight = 32, MaximumRowsOrColumns = 6 };
            foreach (var (value, colour, tip) in colours)
            {
                var chip = new Button
                {
                    Width = 30, Height = 26, Padding = new Thickness(0), CornerRadius = new CornerRadius(4),
                    Background = new SolidColorBrush(Json.Color(colour)),
                };
                chip.Resources["ButtonBackgroundPointerOver"] = chip.Background;
                chip.Resources["ButtonBackgroundPressed"] = chip.Background;
                ToolTipService.SetToolTip(chip, tip);
                chip.Click += (_, _) =>
                {
                    button.Flyout?.Hide();
                    changed(value);
                };
                grid.Children.Add(chip);
            }
            return grid;
        }
        var theme = inspection.Items("theme").Select(entry => ("scheme:" + entry.Str("slot"), entry.Str("color") ?? "#000000", entry.Str("label") ?? "")).ToList();
        if (theme.Count > 0) panel.Children.Add(Swatches(theme));
        panel.Children.Add(Swatches(Standard.Select(colour => (colour, colour, colour))));
        if (allowsNone)
        {
            var none = new Button { Content = Loc.T("Format.List.None"), HorizontalAlignment = HorizontalAlignment.Stretch };
            none.Click += (_, _) =>
            {
                button.Flyout?.Hide();
                changed(null);
            };
            panel.Children.Add(none);
        }
        button.Flyout = new Flyout { Content = panel };
        return button;
    }

    Task Send(string command, JsonObject? arguments = null) => engine.Call(command, arguments);

    static JsonObject Solid(string? colour) =>
        colour == null ? new JsonObject { ["kind"] = "none" } : new JsonObject { ["kind"] = "solid", ["color"] = colour };

    // MARK: - Format

    void BuildFormat()
    {
        if (inspection.Get("shape") is JsonElement shape) BuildShape(shape);
        else if (inspection.Get("slide") is JsonElement slide) BuildSlide(slide);
    }

    void BuildShape(JsonElement shape)
    {
        Section(shape.Str("name") ?? "");
        if (!shape.Flag("editable")) Note(Loc.T("Format.Locked"));
        if (shape.Flag("hasText") || shape.Str("kind") == "table") BuildText();
        if (shape.Get("fill") is JsonElement fill)
        {
            Section(Loc.T("Format.Section.Fill"));
            Row(Loc.T("Mac.Inspector.Colour"), Colour(fill.Str("color"), colour => _ = Send("setFill", new JsonObject { ["fill"] = Solid(colour) })));
        }
        if (shape.Get("line") is JsonElement line)
        {
            Section(Loc.T("Format.Section.Outline"));
            Row(Loc.T("Mac.Inspector.Colour"), Colour(line.Str("kind") == "solid" ? line.Str("color") : null,
                colour => _ = Send("setLine", new JsonObject { ["set"] = new JsonObject { ["color"] = colour } })));
            Row(Loc.T("Format.Outline.Width"), Number(line.Num("width", 1),
                width => _ = Send("setLine", new JsonObject { ["set"] = new JsonObject { ["width"] = width } }), 0, 100, 0.25));
            var dashes = info.Get("choices")?.Items("dashes").Select(dash => (dash.Str("id") ?? "", dash.Str("label") ?? "")) ?? [];
            Row(Loc.T("Format.Outline.Dash"), Choice(dashes, line.Str("dash"),
                dash => _ = Send("setLine", new JsonObject { ["set"] = new JsonObject { ["dash"] = dash } })));
            if (shape.Str("kind") is "connector" or "shape")
            {
                var ends = info.Get("choices")?.Items("lineEnds").Select(end => (end.Str("id") ?? "", end.Str("label") ?? "")).ToList() ?? [];
                Row(Loc.T("Format.Outline.Start"), Choice(ends, line.Str("head"), end => _ = Send("setLine", new JsonObject { ["set"] = new JsonObject { ["head"] = end } })));
                Row(Loc.T("Format.Outline.End"), Choice(ends, line.Str("tail"), end => _ = Send("setLine", new JsonObject { ["set"] = new JsonObject { ["tail"] = end } })));
            }
            Section(Loc.T("Mac.Inspector.Effects"));
            var shadows = info.Get("choices")?.Items("shadows").Select(choice => (choice.Str("id") ?? "", choice.Str("label") ?? "")) ?? [];
            Row(Loc.T("Format.Shadow"), Choice(shadows, shape.Str("shadow"), id => _ = Send("setShadow", new JsonObject { ["id"] = id })));
            var reflections = info.Get("choices")?.Items("reflections").Select(choice => (choice.Str("id") ?? "", choice.Str("label") ?? "")) ?? [];
            Row(Loc.T("Format.Reflection"), Choice(reflections, shape.Str("reflection"), id => _ = Send("setReflection", new JsonObject { ["id"] = id })));
        }
        if (shape.Get("table") is JsonElement table) BuildTable(table);
        if (shape.Get("chart") is JsonElement chart) BuildChart(chart);
        if (shape.Str("kind") is "picture" or "media") BuildPicture();
        BuildArrange(shape);
    }

    void BuildText()
    {
        if (look.ValueKind != JsonValueKind.Object || !look.Has("size")) return;
        Section(Loc.T("Format.Section.Text"));
        void Set(string key, JsonNode? value) => _ = Send("format", new JsonObject { ["set"] = new JsonObject { [key] = value } });

        var fonts = info.Items("fonts").Select(font => font.GetString() ?? "").ToList();
        var current = look.Str("font") ?? "";
        if (!fonts.Contains(current) && current.Length > 0) fonts.Insert(0, current);
        var font = new ComboBox { IsEditable = true };
        foreach (var name in fonts) font.Items.Add(name);
        font.Text = current;
        font.SelectedItem = fonts.Contains(current) ? current : null;
        font.SelectionChanged += (_, _) =>
        {
            if (!building && font.SelectedItem is string name) Set("font", name);
        };
        font.TextSubmitted += (_, e) =>
        {
            if (!building && !string.IsNullOrWhiteSpace(e.Text)) Set("font", e.Text.Trim());
        };
        Row(Loc.T("Format.Font"), font);
        Row(Loc.T("Format.Text.Size"), Number(look.Num("size", 18), size => Set("size", size), 1, 400));

        var styles = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
        foreach (var (key, glyph, label) in new[]
                 {
                     ("bold", "", "Format.Bold"), ("italic", "", "Format.Italic"),
                     ("underline", "", "Format.Underline"), ("strike", "", "Format.Strikethrough"),
                 })
        {
            var toggle = new ToggleButton { Content = new FontIcon { Glyph = glyph, FontSize = 14 }, IsChecked = look.Flag(key), Width = 40, Padding = new Thickness(0, 6, 0, 6) };
            ToolTipService.SetToolTip(toggle, Loc.T(label));
            toggle.Click += (_, _) => Set(key, true);
            styles.Children.Add(toggle);
        }
        Row(Loc.T("Mac.Inspector.Style"), styles);

        var alignments = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
        foreach (var (value, glyph, label) in new[]
                 {
                     ("l", "", "Menu.Format.AlignLeft"), ("ctr", "", "Menu.Format.Centre"),
                     ("r", "", "Menu.Format.AlignRight"), ("just", "", "Menu.Format.Justify"),
                 })
        {
            var toggle = new ToggleButton { Content = new FontIcon { Glyph = glyph, FontSize = 14 }, IsChecked = look.Str("align") == value, Width = 40, Padding = new Thickness(0, 6, 0, 6) };
            ToolTipService.SetToolTip(toggle, Loc.T(label));
            toggle.Click += (_, _) => Set("align", value);
            alignments.Children.Add(toggle);
        }
        Row(Loc.T("Format.Alignment"), alignments);
        Row(Loc.T("Format.List"), Choice(
            [("none", Loc.T("Format.List.None")), ("bullets", Loc.T("Format.List.Bullets")), ("numbers", Loc.T("Format.List.Numbers"))],
            look.Str("list"), list => Set("list", list)));
        Row(Loc.T("Format.Section.TextColor"), Colour(look.Str("color"), colour => Set("color", colour ?? "scheme:tx1"), allowsNone: false));
        Row(Loc.T("Format.Section.Highlight"), Colour(look.Str("highlight"), colour => Set("highlight", colour ?? "none")));
    }

    void BuildArrange(JsonElement shape)
    {
        Section(Loc.T("Format.Section.Arrange"));
        var id = shape.Str("id") ?? "";
        double x = shape.Num("x"), y = shape.Num("y"), w = shape.Num("w"), h = shape.Num("h"), turn = shape.Num("rot");
        void Frame(double nx, double ny, double nw, double nh, double? rotation = null)
        {
            var frame = new JsonObject { ["x"] = nx, ["y"] = ny, ["w"] = Math.Max(nw, 1), ["h"] = Math.Max(nh, 1) };
            if (rotation is double angle) frame["rot"] = angle;
            _ = Send("setFrames", new JsonObject { ["frames"] = new JsonObject { [id] = frame } });
        }
        Grid Pair(string first, NumberBox one, string second, NumberBox two)
        {
            var grid = new Grid { ColumnSpacing = 8 };
            grid.ColumnDefinitions.Add(new ColumnDefinition());
            grid.ColumnDefinitions.Add(new ColumnDefinition());
            one.Header = first;
            two.Header = second;
            Grid.SetColumn(two, 1);
            grid.Children.Add(one);
            grid.Children.Add(two);
            return grid;
        }
        form.Children.Add(Pair("X", Number(x, value => Frame(value, y, w, h)), "Y", Number(y, value => Frame(x, value, w, h))));
        form.Children.Add(Pair(Loc.T("Mac.Inspector.Width"), Number(w, value => Frame(x, y, value, h), 1),
            Loc.T("Mac.Inspector.Height"), Number(h, value => Frame(x, y, w, value), 1)));
        if (shape.Flag("canRotate")) Row(Loc.T("Format.Rotation"), Number(turn, value => Frame(x, y, w, h, value), -360, 360));

        var order = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, Margin = new Thickness(0, 4, 0, 0) };
        foreach (var (how, glyph, label) in new[]
                 {
                     ("front", "", "Arrange.Front"), ("forward", "", "Arrange.Forward"),
                     ("backward", "", "Arrange.Backward"), ("back", "", "Arrange.Back"),
                 })
        {
            var button = new Button { Content = new FontIcon { Glyph = glyph, FontSize = 14 }, Width = 40, Padding = new Thickness(0, 6, 0, 6) };
            ToolTipService.SetToolTip(button, Loc.T(label));
            button.Click += (_, _) => _ = Send("arrange", new JsonObject { ["how"] = how });
            order.Children.Add(button);
        }
        form.Children.Add(order);
    }

    void BuildSlide(JsonElement slide)
    {
        Section(Loc.T("Format.Section.Background"));
        var background = slide.Get("background");
        Row(Loc.T("Mac.Inspector.Colour"), Colour(background?.Str("color"),
            colour => _ = Send("setBackground", colour == null ? new JsonObject() : new JsonObject { ["fill"] = Solid(colour) })));
        Note(Loc.T("Format.Background.Footer"));

        if (engine.State is { MasterView: true } state)
        {
            if (state.Slides.FirstOrDefault(entry => entry.Id == slide.Str("id")) is { Role: "layout" } layout)
            {
                Section(Loc.T("MasterView.Section.Layout"));
                var id = layout.Id;
                Row(Loc.T("MasterView.LayoutName"), Text(layout.Name, "", name => _ = Send("renameLayout", new JsonObject { ["ids"] = new JsonArray(id), ["name"] = name })));
            }
            return;
        }
        Section(Loc.T("Format.Section.Slide"));
        var layouts = info.Items("layouts").Select(layout => (layout.Str("path") ?? "", layout.Str("name") ?? ""));
        Row(Loc.T("Format.Slide.Layout"), Choice(layouts, slide.Str("layout"), path => _ = Send("setLayout", new JsonObject { ["layout"] = path })));
        var hidden = new CheckBox { IsChecked = slide.Flag("hidden"), Content = new TextBlock { Text = Loc.T("Format.Slide.Hidden"), TextWrapping = TextWrapping.Wrap } };
        hidden.Click += (_, _) => _ = Send("toggleHidden", new JsonObject { ["ids"] = new JsonArray(slide.Str("id")) });
        form.Children.Add(hidden);

        Section(Loc.T("Format.Section.Advance"));
        var after = slide.Get("advanceAfter") is JsonElement seconds && seconds.ValueKind == JsonValueKind.Number ? seconds.GetDouble() : (double?)null;
        Check(Loc.T("Advance.Automatically"), after != null, on => _ = Send("advance", new JsonObject { ["after"] = on ? 5 : null }));
        if (after is double wait)
        {
            Row(Loc.T("Advance.After"), Number(wait, value => _ = Send("advance", new JsonObject { ["after"] = value }), 0.5, 3600, 0.5));
            Check(Loc.T("Advance.OnTap"), slide.Flag("onClick"), on => _ = Send("advance", new JsonObject { ["onClick"] = on }));
        }
        Buttons((Loc.T("Advance.ApplyToAll"), () =>
        {
            var all = new JsonObject { ["after"] = after, ["toAll"] = true };
            if (after != null) all["onClick"] = slide.Flag("onClick");
            _ = Send("advance", all);
        }));

        Section(Loc.T("Windows.Transition"));
        var transition = slide.Get("transition") is JsonElement set && set.ValueKind == JsonValueKind.Object ? set : (JsonElement?)null;
        var effect = transition?.Str("effect") ?? "none";
        var way = transition?.Str("direction") ?? "l";
        var length = transition?.Num("duration", 1) ?? 1;
        void Transition(string name, string direction, double? seconds, bool toAll = false) => _ = Send("setTransition", new JsonObject
        {
            ["effect"] = name == "none" ? null : name, ["direction"] = direction, ["duration"] = seconds, ["toAll"] = toAll,
        });
        (string Id, string Label)[] effects =
        [
            ("none", Loc.T("Effect.None")), ("fade", Loc.T("Animation.Effect.Fade")), ("fadeBlack", Loc.T("Windows.Transition.FadeBlack")),
            ("push", Loc.T("Windows.Transition.Push")), ("wipe", Loc.T("Animation.Effect.Wipe")), ("cover", Loc.T("Windows.Transition.Cover")),
            ("uncover", Loc.T("Windows.Transition.Uncover")), ("split", Loc.T("Animation.Effect.Split")), ("zoom", Loc.T("Animation.Effect.Zoom")),
            ("dissolve", Loc.T("Animation.Effect.Dissolve")), ("blinds", Loc.T("Animation.Effect.Blinds")), ("checkerboard", Loc.T("Animation.Effect.Checkerboard")),
            ("circle", Loc.T("Animation.Effect.Circle")), ("diamond", Loc.T("Animation.Effect.Diamond")), ("plus", Loc.T("Animation.Effect.Plus")),
            ("bars", Loc.T("Animation.Effect.RandomBars")), ("wedge", Loc.T("Animation.Effect.Wedge")), ("wheel", Loc.T("Animation.Effect.Wheel")),
            ("comb", Loc.T("Windows.Transition.Comb")), ("flash", Loc.T("Windows.Transition.Flash")), ("morph", Loc.T("Windows.Transition.Morph")),
            ("random", Loc.T("Windows.Transition.Random")),
        ];
        if (effect == "other") effects = [.. effects, ("other", Loc.T("Windows.Transition.Other"))];
        Row(Loc.T("Animation.Effect"), Choice(effects, effect, name => Transition(name, way, null)));
        if (effect is "push" or "wipe" or "cover" or "uncover")
        {
            (string Id, string Label)[] ways =
            [
                ("l", Loc.T("Animation.Direction.Left")), ("r", Loc.T("Animation.Direction.Right")),
                ("u", Loc.T("Windows.Transition.Up")), ("d", Loc.T("Windows.Transition.Down")),
            ];
            Row(Loc.T("Animation.Direction"), Choice(ways, way, direction => Transition(effect, direction, length)));
        }
        if (transition != null && effect != "other") Row(Loc.T("Animation.Duration"), Number(length, value => Transition(effect, way, value), 0.1, 60, 0.25));
        if (effect != "other") Buttons((Loc.T("Advance.ApplyToAll"), () => Transition(effect, way, transition == null ? null : length, true)));

        Section(Loc.T("Format.Section.Presentation"));
        Check(Loc.T("Format.LoopSlideshow"), info.Flag("loop"), on => _ = Send("loop", new JsonObject { ["on"] = on }));
        var sizes = info.Get("choices")?.Items("sizes").Select(size => (size.Str("id") ?? "", size.Str("label") ?? "")) ?? [];
        Row(Loc.T("Format.SlideSize"), Choice(sizes, info.Str("sizePreset"), preset => _ = Send("setSlideSize", new JsonObject { ["preset"] = preset })));
    }
}
