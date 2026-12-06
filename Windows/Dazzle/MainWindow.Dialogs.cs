using System.Text.Json;
using System.Text.Json.Nodes;
using Dazzle.Engine;
using Dazzle.Slides;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.UI;

namespace Dazzle;

public sealed partial class MainWindow
{
    // MARK: - Sheets

    static StackPanel Form() => new() { Spacing = 10, MinWidth = 400 };

    static TextBlock Heading(string text) => new()
    {
        Text = text, Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"], Margin = new Thickness(0, 6, 0, 0),
    };

    static TextBlock Caption(string text) => new()
    {
        Text = text, TextWrapping = TextWrapping.Wrap, Style = (Style)Application.Current.Resources["SecondaryCaption"],
    };

    static Grid Field(string label, FrameworkElement control)
    {
        var row = new Grid { ColumnSpacing = 12 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(130) });
        row.ColumnDefinitions.Add(new ColumnDefinition());
        row.Children.Add(new TextBlock { Text = label, VerticalAlignment = VerticalAlignment.Center, TextWrapping = TextWrapping.Wrap, Style = (Style)Application.Current.Resources["SecondaryText"] });
        control.HorizontalAlignment = HorizontalAlignment.Stretch;
        Grid.SetColumn(control, 1);
        row.Children.Add(control);
        return row;
    }

    ContentDialog Sheet(string title, UIElement content, string? primary = null, string? secondary = null) => new()
    {
        XamlRoot = Root.XamlRoot, Title = title,
        Content = new ScrollViewer { Content = content, MaxHeight = 520, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Padding = new Thickness(0, 0, 14, 0) },
        PrimaryButtonText = primary ?? "", SecondaryButtonText = secondary ?? "",
        CloseButtonText = primary == null ? Loc.T("Common.Done") : Loc.T("Common.Cancel"),
        DefaultButton = primary == null ? ContentDialogButton.Close : ContentDialogButton.Primary,
    };

    // MARK: - Properties

    async Task ShowProperties()
    {
        var result = await engine.Call("properties", quiet: true);
        if (!result.Ok) return;
        var properties = result.Result;
        var form = Form();
        var boxes = new Dictionary<string, TextBox>();
        foreach (var (key, label) in new[]
        {
            ("title", "Properties.Title"), ("subject", "Properties.Subject"), ("author", "Properties.Author"), ("company", "Properties.Company"),
            ("keywords", "Properties.Keywords"), ("category", "Properties.Category"),
        })
        {
            boxes[key] = new TextBox { Text = properties.Str(key) ?? "" };
            form.Children.Add(Field(Loc.T(label), boxes[key]));
        }
        boxes["comments"] = new TextBox { Text = properties.Str("comments") ?? "", AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, Height = 72 };
        form.Children.Add(Field(Loc.T("Properties.Comments"), boxes["comments"]));

        form.Children.Add(Heading(Loc.T("Properties.Section.History")));
        string When(string key) => DateTimeOffset.TryParse(properties.Str(key), out var date) ? date.ToLocalTime().ToString("g") : "—";
        void Fact(string label, string value) => form.Children.Add(Field(Loc.T(label), new TextBlock { Text = value, TextWrapping = TextWrapping.Wrap }));
        Fact("Properties.Created", When("created"));
        Fact("Properties.Modified", When("modified"));
        Fact("Properties.LastModifiedBy", string.IsNullOrEmpty(properties.Str("lastModifiedBy")) ? "—" : properties.Str("lastModifiedBy")!);
        if (properties.Get("revision") is JsonElement revision && revision.ValueKind == JsonValueKind.Number) Fact("Properties.Revision", revision.ToString());
        if (properties.Str("application") is string application && application.Length > 0) Fact("Properties.Application", application);
        if (properties.Flag("keynote")) form.Children.Add(Caption(Loc.T("Properties.Keynote.Footer")));

        if (await Sheet(Loc.T("Panel.Properties.Title"), form, Loc.T("Common.Done")).ShowAsync() != ContentDialogResult.Primary) return;
        var arguments = new JsonObject();
        foreach (var (key, box) in boxes) arguments[key] = box.Text.Replace("\r\n", "\n").Replace('\r', '\n');
        await Report(await engine.Call("setProperties", arguments));
    }

    // MARK: - Header and footer

    async Task ShowHeaderFooter()
    {
        var inspection = await engine.Call("inspect", quiet: true);
        if (!inspection.Ok) return;
        var settings = inspection.Result.Get("headerFooter") ?? default;
        var form = Form();
        var date = new CheckBox { Content = Loc.T("HeaderFooter.Date"), IsChecked = settings.Flag("date") };
        var updates = settings.Get("updates") is not JsonElement kind || kind.ValueKind != JsonValueKind.False;
        var automatic = new RadioButton { Content = Loc.T("HeaderFooter.Automatic"), GroupName = "DateKind", IsChecked = updates };
        var formats = new ComboBox { HorizontalAlignment = HorizontalAlignment.Stretch };
        foreach (var format in engine.Info.Get("choices")?.Items("dateFormats") ?? [])
        {
            formats.Items.Add(new ComboBoxItem { Content = format.Str("label"), Tag = format.Str("id") });
            if (format.Str("id") == settings.Str("dateFormat")) formats.SelectedIndex = formats.Items.Count - 1;
        }
        if (formats.SelectedIndex < 0 && formats.Items.Count > 0) formats.SelectedIndex = 0;
        var fixedKind = new RadioButton { Content = Loc.T("HeaderFooter.Fixed"), GroupName = "DateKind", IsChecked = !updates };
        var fixedDate = new TextBox { Text = settings.Str("fixedDate") ?? "", PlaceholderText = Loc.T("HeaderFooter.FixedDate") };
        var number = new CheckBox { Content = Loc.T("HeaderFooter.SlideNumber"), IsChecked = settings.Flag("number") };
        var footer = new CheckBox { Content = Loc.T("HeaderFooter.Footer"), IsChecked = settings.Flag("footer") };
        var footerText = new TextBox { Text = settings.Str("footerText") ?? "", PlaceholderText = Loc.T("HeaderFooter.FooterText") };
        var hideOnTitle = new CheckBox { Content = Loc.T("HeaderFooter.HideOnTitle") };
        var dateRows = new StackPanel { Spacing = 6, Margin = new Thickness(28, 0, 0, 0) };
        foreach (var element in new FrameworkElement[] { automatic, formats, fixedKind, fixedDate }) dateRows.Children.Add(element);
        foreach (var element in new FrameworkElement[] { date, dateRows, number, footer }) form.Children.Add(element);
        footerText.Margin = new Thickness(28, 0, 0, 0);
        form.Children.Add(footerText);
        form.Children.Add(hideOnTitle);

        var choice = await Sheet(Loc.T("Panel.HeaderFooter.Title"), form, Loc.T("HeaderFooter.ApplyToAll"), Loc.T("HeaderFooter.Apply")).ShowAsync();
        if (choice == ContentDialogResult.None) return;
        await Report(await engine.Call("headerFooter", new JsonObject
        {
            ["date"] = date.IsChecked == true, ["updates"] = automatic.IsChecked == true,
            ["dateFormat"] = (formats.SelectedItem as ComboBoxItem)?.Tag as string, ["fixedDate"] = fixedDate.Text,
            ["number"] = number.IsChecked == true, ["footer"] = footer.IsChecked == true, ["footerText"] = footerText.Text,
            ["hideOnTitle"] = hideOnTitle.IsChecked == true, ["toAll"] = choice == ContentDialogResult.Primary,
        }));
    }

    // MARK: - Theme

    static string Hex(Color color) => $"#{color.R:x2}{color.G:x2}{color.B:x2}";

    async Task ShowTheme()
    {
        var inspection = await engine.Call("inspect", quiet: true);
        if (!inspection.Ok || inspection.Result.Get("themeSettings") is not JsonElement theme) return;
        var form = Form();
        form.Children.Add(Heading(Loc.T("Theme.Colors")));
        var colours = new Dictionary<string, Color>();
        foreach (var entry in theme.Items("colors"))
        {
            var slot = entry.Str("slot") ?? "";
            colours[slot] = Json.Color(entry.Str("color"));
            var swatch = new Border { Width = 56, Height = 20, CornerRadius = new CornerRadius(3), Style = (Style)Application.Current.Resources["Hairline"], Background = new SolidColorBrush(colours[slot]) };
            var picker = new ColorPicker { Color = colours[slot], IsAlphaEnabled = false, IsMoreButtonVisible = false, ColorSpectrumShape = ColorSpectrumShape.Box };
            picker.ColorChanged += (_, change) =>
            {
                colours[slot] = change.NewColor;
                swatch.Background = new SolidColorBrush(change.NewColor);
            };
            var well = new Button { Content = swatch, Flyout = new Flyout { Content = picker }, HorizontalAlignment = HorizontalAlignment.Left };
            form.Children.Add(Field(entry.Str("label") ?? slot, well));
        }
        form.Children.Add(Heading(Loc.T("Theme.Fonts")));
        var heading = new TextBox { Text = theme.Str("heading") ?? "" };
        var body = new TextBox { Text = theme.Str("body") ?? "" };
        form.Children.Add(Field(Loc.T("Theme.HeadingFont"), heading));
        form.Children.Add(Field(Loc.T("Theme.BodyFont"), body));
        form.Children.Add(Caption(Loc.T("Theme.Footer")));
        if (!theme.Flag("canEdit")) form.IsHitTestVisible = false;

        var sheet = Sheet(Loc.T("Panel.Theme.Title"), form, Loc.T("Common.Done"));
        sheet.IsPrimaryButtonEnabled = theme.Flag("canEdit");
        if (await sheet.ShowAsync() != ContentDialogResult.Primary) return;
        var changed = new JsonObject();
        foreach (var (slot, colour) in colours) changed[slot] = Hex(colour);
        await Report(await engine.Call("setTheme", new JsonObject { ["colors"] = changed, ["heading"] = heading.Text, ["body"] = body.Text }));
    }

    // MARK: - Find and replace

    async Task ShowFind()
    {
        var form = Form();
        var find = new TextBox { PlaceholderText = Loc.T("Find.Placeholder") };
        var replace = new TextBox { PlaceholderText = Loc.T("Find.ReplacePlaceholder") };
        var matchCase = new CheckBox { Content = Loc.T("Find.MatchCase") };
        var wholeWords = new CheckBox { Content = Loc.T("Find.WholeWords") };
        var options = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 16 };
        options.Children.Add(matchCase);
        options.Children.Add(wholeWords);
        var count = Caption("");
        var results = new ListView { MaxHeight = 220, SelectionMode = ListViewSelectionMode.Single };
        var replaceOne = new Button { Content = Loc.T("Find.Replace"), IsEnabled = false };
        var replaceAll = new Button { Content = Loc.T("Find.ReplaceAll"), IsEnabled = false };
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        buttons.Children.Add(replaceOne);
        buttons.Children.Add(replaceAll);
        foreach (var element in new FrameworkElement[] { find, replace, options, buttons, count, results }) form.Children.Add(element);

        JsonObject Query() => new() { ["text"] = find.Text, ["matchCase"] = matchCase.IsChecked == true, ["wholeWords"] = wholeWords.IsChecked == true };
        var asked = 0;
        async Task Search()
        {
            var request = ++asked;
            var found = await engine.Call("find", Query(), quiet: true);
            if (request != asked) return;
            results.Items.Clear();
            var matches = found.Ok && found.Result.ValueKind == JsonValueKind.Array ? found.Result.EnumerateArray().ToList() : [];
            foreach (var match in matches)
            {
                var number = engine.State?.Slides.FindIndex(slide => slide.Id == match.Str("slide")) + 1 ?? 0;
                var where = match.Flag("notes") ? Loc.T("Find.Notes") : match.Has("cell") ? Loc.T("Find.Table") : "";
                var line = new StackPanel();
                line.Children.Add(new TextBlock { Text = match.Str("excerpt") ?? "", TextTrimming = TextTrimming.CharacterEllipsis });
                line.Children.Add(Caption(string.Join(" · ", new[] { Loc.T("Find.Slide", number), where }.Where(part => part.Length > 0))));
                results.Items.Add(new ListViewItem { Content = line, Tag = match });
            }
            count.Text = find.Text.Length == 0 ? "" : matches.Count == 0 ? Loc.T("Web.Find.NoMatches") : Loc.T("Find.Count", matches.Count);
            replaceAll.IsEnabled = matches.Count > 0;
            replaceOne.IsEnabled = false;
        }
        find.TextChanged += (_, _) => _ = Search();
        matchCase.Click += (_, _) => _ = Search();
        wholeWords.Click += (_, _) => _ = Search();
        results.SelectionChanged += (_, _) =>
        {
            replaceOne.IsEnabled = results.SelectedItem != null;
            if ((results.SelectedItem as ListViewItem)?.Tag is not JsonElement match) return;
            var shapes = new JsonArray();
            if (match.Str("select") is string shape) shapes.Add(shape);
            _ = engine.Call("select", new JsonObject { ["slide"] = match.Str("slide"), ["shapes"] = shapes });
        };
        replaceOne.Click += async (_, _) =>
        {
            if ((results.SelectedItem as ListViewItem)?.Tag is not JsonElement match) return;
            var only = new JsonObject { ["slide"] = match.Str("slide"), ["loc"] = (int)match.Num("loc") };
            if (match.Flag("notes")) only["notes"] = true;
            if (match.Str("shape") is string shape) only["shape"] = shape;
            if (match.Get("cell") is JsonElement cell) only["cell"] = new JsonObject { ["r"] = (int)cell.Num("r"), ["c"] = (int)cell.Num("c") };
            var arguments = Query();
            arguments["with"] = replace.Text;
            arguments["only"] = only;
            await engine.Call("replace", arguments);
            await Search();
        };
        replaceAll.Click += async (_, _) =>
        {
            var arguments = Query();
            arguments["with"] = replace.Text;
            await engine.Call("replace", arguments);
            await Search();
        };
        await Sheet(Loc.T("Panel.Find.Title"), form).ShowAsync();
    }

    // MARK: - Custom shows

    async Task ShowCustomShows()
    {
        var form = Form();
        var shows = new ComboBox { HorizontalAlignment = HorizontalAlignment.Stretch };
        var name = new TextBox();
        var slides = new StackPanel { Spacing = 2 };
        var add = new Button { Content = Loc.T("CustomShow.New") };
        var duplicate = new Button { Content = Loc.T("CustomShow.Duplicate") };
        var delete = new Button { Content = Loc.T("CustomShow.Delete") };
        var play = new Button { Content = Loc.T("CustomShow.Play") };
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        foreach (var button in new[] { add, duplicate, delete, play }) buttons.Children.Add(button);
        var empty = Caption(Loc.T("CustomShow.Empty"));
        foreach (var element in new FrameworkElement[] { buttons, shows, Field(Loc.T("CustomShow.Name"), name), Heading(Loc.T("CustomShow.InShow")), slides, empty, Caption(Loc.T("CustomShow.Footer")) })
        {
            form.Children.Add(element);
        }
        var building = false;
        int? selected = null;
        var playing = false;
        ContentDialog? sheet = null;

        List<JsonElement> Shows() => engine.Info.Items("customShows").ToList();
        void Fill()
        {
            building = true;
            var all = Shows();
            if (selected == null || all.All(show => (int)show.Num("id") != selected)) selected = all.Count > 0 ? (int)all[0].Num("id") : null;
            shows.Items.Clear();
            foreach (var show in all)
            {
                shows.Items.Add(new ComboBoxItem { Content = show.Str("name"), Tag = (int)show.Num("id") });
                if ((int)show.Num("id") == selected) shows.SelectedIndex = shows.Items.Count - 1;
            }
            var current = all.FirstOrDefault(show => (int)show.Num("id") == selected);
            var any = current.ValueKind == JsonValueKind.Object;
            name.Text = any ? current.Str("name") ?? "" : "";
            name.IsEnabled = duplicate.IsEnabled = delete.IsEnabled = shows.IsEnabled = any;
            empty.Visibility = any ? Visibility.Collapsed : Visibility.Visible;
            slides.Children.Clear();
            var inShow = any ? current.Items("slides").Select(id => id.GetString()).ToList() : [];
            play.IsEnabled = inShow.Count > 0;
            if (any)
            {
                var number = 0;
                foreach (var entry in engine.Info.Items("outline"))
                {
                    number++;
                    var id = entry.Str("id");
                    var title = entry.Str("title");
                    var box = new CheckBox { Content = string.IsNullOrEmpty(title) ? Loc.T("Find.Slide", number) : $"{number}. {title}", IsChecked = inShow.Contains(id), Tag = id };
                    box.Click += async (_, _) =>
                    {
                        var kept = new JsonArray();
                        foreach (var other in slides.Children.OfType<CheckBox>().Where(other => other.IsChecked == true)) kept.Add((string)other.Tag);
                        await engine.Call("setCustomShowSlides", new JsonObject { ["id"] = selected, ["slides"] = kept });
                        Fill();
                    };
                    slides.Children.Add(box);
                }
            }
            building = false;
        }
        shows.SelectionChanged += (_, _) =>
        {
            if (building || (shows.SelectedItem as ComboBoxItem)?.Tag is not int id) return;
            selected = id;
            Fill();
        };
        name.LostFocus += async (_, _) =>
        {
            if (selected == null || name.Text.Length == 0) return;
            await engine.Call("renameCustomShow", new JsonObject { ["id"] = selected, ["name"] = name.Text });
            Fill();
        };
        add.Click += async (_, _) =>
        {
            var all = new JsonArray();
            foreach (var slide in engine.State?.Slides ?? []) all.Add(slide.Id);
            var added = await engine.Call("addCustomShow", new JsonObject { ["slides"] = all });
            if (added.Ok && added.Result.ValueKind == JsonValueKind.Number) selected = added.Result.GetInt32();
            Fill();
        };
        duplicate.Click += async (_, _) =>
        {
            await engine.Call("duplicateCustomShow", new JsonObject { ["id"] = selected });
            selected = Shows().Select(show => (int?)show.Num("id")).LastOrDefault() ?? selected;
            Fill();
        };
        delete.Click += async (_, _) =>
        {
            await engine.Call("deleteCustomShow", new JsonObject { ["id"] = selected });
            Fill();
        };
        play.Click += (_, _) =>
        {
            playing = true;
            sheet?.Hide();
        };
        Fill();
        sheet = Sheet(Loc.T("CustomShow.Title"), form);
        await sheet.ShowAsync();
        if (playing && selected is int show) await Play(true, show);
    }

    // MARK: - Recent files

    static string RecentPath => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Dazzle", "recent.json");

    static List<string> Recents()
    {
        try
        {
            return JsonSerializer.Deserialize<List<string>>(File.ReadAllText(RecentPath)) ?? [];
        }
        catch
        {
            return [];
        }
    }

    static void SaveRecents(List<string> paths)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(RecentPath)!);
            File.WriteAllText(RecentPath, JsonSerializer.Serialize(paths));
        }
        catch
        {
            // The list is a convenience; a folder that can't be written loses only that.
        }
    }

    void NoteRecent(string path)
    {
        var paths = Recents();
        paths.RemoveAll(other => string.Equals(other, path, StringComparison.OrdinalIgnoreCase));
        paths.Insert(0, path);
        SaveRecents(paths.Take(12).ToList());
        FillRecents();
    }

    void FillRecents()
    {
        recentItem.Items.Clear();
        var paths = Recents().Where(File.Exists).ToList();
        foreach (var path in paths)
        {
            recentItem.Items.Add(Item(Path.GetFileName(path), async () =>
            {
                if (await ConfirmDiscard()) await Open(path);
            }));
        }
        if (paths.Count == 0)
        {
            recentItem.Items.Add(new MenuFlyoutItem { Text = Loc.T("Web.Start.NoRecent"), IsEnabled = false });
            return;
        }
        recentItem.Items.Add(Line());
        recentItem.Items.Add(Item(Loc.T("Menu.File.ClearRecent"), () =>
        {
            SaveRecents([]);
            FillRecents();
        }));
    }
}
