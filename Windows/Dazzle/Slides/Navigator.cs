using System.Numerics;
using System.Text.Json;
using System.Text.Json.Nodes;
using Dazzle.Engine;
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.UI.Xaml;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;

namespace Dazzle.Slides;

/// The slides down the side of the window, each drawn small, under the names
/// of their sections. The counterpart of Web/app/navigator.js.
public sealed class Navigator : UserControl
{
    const double ThumbnailWidth = 148;

    sealed class Row
    {
        public required string Id;
        public required ListViewItem Item;
        public required Image Picture;
        public required TextBlock Number, Name;
        public int Revision = -1;
        public JsonElement? Scene;
    }

    readonly EngineClient engine;
    readonly ScenePainter painter;
    readonly ListView list = new()
    {
        SelectionMode = ListViewSelectionMode.Extended, Padding = new Thickness(4, 4, 4, 8),
        CanReorderItems = true, CanDragItems = true, AllowDrop = true,
    };
    readonly List<Row> rows = new();
    readonly Dictionary<string, ListViewItem> headers = new();
    /// Sections whose slides are folded away.
    readonly HashSet<string> folded = new();
    List<string> shown = new();
    EngineState? state;
    double aspect = 16.0 / 9;
    bool syncing;

    public event Action<Point, UIElement>? ContextRequested;
    public event Action<string, Point, UIElement>? SectionContextRequested;
    public event Action<string>? SectionRenameRequested;

    public Navigator(EngineClient engine, MediaStore media)
    {
        this.engine = engine;
        painter = new ScenePainter(media);
        Content = list;
        media.Loaded += () =>
        {
            foreach (var row in rows) Paint(row);
        };
        list.SelectionChanged += (_, _) =>
        {
            if (syncing || list.SelectedItem is not ListViewItem item || item.Tag is not string id || id.StartsWith("section:")) return;
            _ = engine.Call("select", new JsonObject { ["slide"] = id, ["shapes"] = new JsonArray() });
        };
        list.RightTapped += (_, e) =>
        {
            var header = (e.OriginalSource as DependencyObject)?.Ancestor<ListViewItem>();
            if (header?.Tag is string tag && tag.StartsWith("section:")) SectionContextRequested?.Invoke(tag[8..], e.GetPosition(list), list);
            else ContextRequested?.Invoke(e.GetPosition(list), list);
        };
        list.DragItemsStarting += (_, e) =>
        {
            // Sections are moved from their menu; only slides are dragged.
            if (e.Items.OfType<ListViewItem>().Any(item => item.Tag is string tag && tag.StartsWith("section:"))) e.Cancel = true;
        };
        list.DragItemsCompleted += (_, e) => Reordered(e.Items.OfType<ListViewItem>().Select(item => (string)item.Tag).ToList());
    }

    /// The slides picked in the list, the one being edited among them.
    public List<string> SelectedIds =>
        list.SelectedItems.OfType<ListViewItem>().Select(item => (string)item.Tag).Where(id => !id.StartsWith("section:")).ToList();

    /// Slides were dragged to another place in the list: the engine moves them, and into the section they were dropped under.
    void Reordered(List<string> moved)
    {
        if (state == null || moved.Count == 0) return;
        var order = list.Items.OfType<ListViewItem>().Select(item => (string)item.Tag).ToList();
        if (order.SequenceEqual(shown)) return;
        var last = order.FindLastIndex(moved.Contains);
        var next = order.Skip(last + 1).FirstOrDefault(id => !id.StartsWith("section:"));
        var to = next == null ? state.Slides.Count : state.Slides.FindIndex(slide => slide.Id == next);
        var ids = new JsonArray();
        foreach (var id in moved.OrderBy(id => state.Slides.FindIndex(slide => slide.Id == id))) ids.Add(id);
        var section = order.Take(order.FindIndex(moved.Contains)).LastOrDefault(id => id.StartsWith("section:"))?[8..];
        var before = state.Sections.FirstOrDefault(entry => entry.Slides.Contains(moved[0]))?.Id;
        _ = Move();

        async Task Move()
        {
            if (section != null && section != before) await engine.Call("moveSlidesToSection", new JsonObject { ["section"] = section, ["ids"] = ids.DeepClone() });
            await engine.Call("moveSlides", new JsonObject { ["ids"] = ids, ["to"] = Math.Max(to, 0) });
            // Whatever the engine made of it is what shows.
            shown = new();
            if (engine.State is EngineState latest) Show(latest, [], aspect);
        }
    }

    public void Show(EngineState state, IReadOnlyList<string> changed, double aspect)
    {
        this.state = state;
        this.aspect = aspect;
        syncing = true;
        var known = rows.ToDictionary(row => row.Id);
        rows.Clear();
        var sectionOf = new Dictionary<string, SectionEntry>();
        foreach (var section in state.Sections)
        {
            foreach (var id in section.Slides) sectionOf[id] = section;
        }
        folded.IntersectWith(state.Sections.Select(section => section.Id));
        // A slide picked from elsewhere shows, even in a folded section.
        if (state.SelectedSlide is string current && sectionOf.TryGetValue(current, out var owner)) folded.Remove(owner.Id);

        var items = new List<ListViewItem>();
        var reached = -1;
        void Headers(int through)
        {
            // Headers of the sections up to this one, empty ones included.
            while (reached < through)
            {
                reached++;
                items.Add(Header(state.Sections[reached]));
            }
        }
        var number = 0;
        foreach (var slide in state.Slides)
        {
            number++;
            var row = known.GetValueOrDefault(slide.Id) ?? Make(slide.Id);
            rows.Add(row);
            var hidden = false;
            if (sectionOf.TryGetValue(slide.Id, out var section))
            {
                Headers(state.Sections.IndexOf(section));
                hidden = folded.Contains(section.Id);
            }
            row.Number.Text = slide.Role == null ? number.ToString() : "";
            row.Name.Text = slide.Role == "layout" ? slide.Name ?? "" : "";
            row.Name.Visibility = row.Name.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
            row.Item.Opacity = slide.Hidden ? 0.45 : 1;
            row.Item.Visibility = hidden ? Visibility.Collapsed : Visibility.Visible;
            // A master stands out from the layouts made from it.
            row.Picture.Width = slide.Role == "layout" ? ThumbnailWidth - 20 : ThumbnailWidth;
            row.Picture.Height = row.Picture.Width / Math.Max(aspect, 0.1);
            items.Add(row.Item);
            if (row.Revision != slide.Revision)
            {
                row.Revision = slide.Revision;
                _ = Load(row);
            }
        }
        Headers(state.Sections.Count - 1);

        var order = items.Select(item => (string)item.Tag).ToList();
        if (!order.SequenceEqual(shown))
        {
            shown = order;
            list.Items.Clear();
            foreach (var item in items) list.Items.Add(item);
        }
        var selected = rows.FirstOrDefault(row => row.Id == state.SelectedSlide);
        if (selected != null && !list.SelectedItems.Contains(selected.Item))
        {
            list.SelectedItem = selected.Item;
            list.ScrollIntoView(selected.Item);
        }
        syncing = false;
    }

    /// The header of a section, made the first time, brought up to date.
    ListViewItem Header(SectionEntry section)
    {
        if (!headers.TryGetValue(section.Id, out var header))
        {
            var id = section.Id;
            var arrow = new FontIcon { FontSize = 10, Margin = new Thickness(0, 0, 6, 0) };
            var name = new TextBlock { Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"], TextTrimming = TextTrimming.CharacterEllipsis };
            var count = new TextBlock { Style = (Style)Application.Current.Resources["SecondaryCaption"], VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(8, 0, 0, 0) };
            var panel = new Grid();
            panel.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            panel.ColumnDefinitions.Add(new ColumnDefinition());
            panel.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            Grid.SetColumn(name, 1);
            Grid.SetColumn(count, 2);
            panel.Children.Add(arrow);
            panel.Children.Add(name);
            panel.Children.Add(count);
            header = new ListViewItem { Content = panel, Tag = "section:" + id, MinHeight = 30, Padding = new Thickness(8, 2, 8, 2), HorizontalContentAlignment = HorizontalAlignment.Stretch };
            header.Tapped += (_, _) =>
            {
                if (!folded.Remove(id)) folded.Add(id);
                shown = new();
                if (state != null) Show(state, [], aspect);
            };
            header.DoubleTapped += (_, _) => SectionRenameRequested?.Invoke(id);
            headers[section.Id] = header;
        }
        var parts = (Grid)header.Content;
        ((FontIcon)parts.Children[0]).Glyph = folded.Contains(section.Id) ? "" : "";
        ((TextBlock)parts.Children[1]).Text = section.Name;
        ((TextBlock)parts.Children[2]).Text = section.Slides.Count.ToString();
        return header;
    }

    Row Make(string id)
    {
        var number = new TextBlock
        {
            Width = 22, TextAlignment = TextAlignment.Right, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, 2, 8, 0),
            Style = (Style)Application.Current.Resources["SecondaryCaption"],
        };
        var picture = new Image { Width = ThumbnailWidth, Stretch = Stretch.Fill };
        var frame = new Border
        {
            Child = picture, CornerRadius = new CornerRadius(4), Style = (Style)Application.Current.Resources["Hairline"],
            Background = new SolidColorBrush(Microsoft.UI.Colors.White), HorizontalAlignment = HorizontalAlignment.Left,
        };
        var name = new TextBlock
        {
            Style = (Style)Application.Current.Resources["SecondaryCaption"], TextTrimming = TextTrimming.CharacterEllipsis,
            MaxWidth = ThumbnailWidth, Margin = new Thickness(0, 3, 0, 0), Visibility = Visibility.Collapsed,
        };
        var stack = new StackPanel();
        stack.Children.Add(frame);
        stack.Children.Add(name);
        var panel = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 6, 0, 6) };
        panel.Children.Add(number);
        panel.Children.Add(stack);
        var item = new ListViewItem { Content = panel, Tag = id, Padding = new Thickness(4, 0, 8, 0) };
        return new Row { Id = id, Item = item, Picture = picture, Number = number, Name = name };
    }

    async Task Load(Row row)
    {
        var revision = row.Revision;
        var result = await engine.Call("scene", new JsonObject { ["slide"] = row.Id }, quiet: true);
        if (!result.Ok || revision != row.Revision) return;
        row.Scene = result.Result;
        Paint(row);
    }

    void Paint(Row row)
    {
        if (row.Scene is not JsonElement scene || scene.Num("w") <= 0) return;
        var width = (float)ThumbnailWidth;
        var height = width * scene.Num("h") / scene.Num("w");
        var density = (float)(XamlRoot?.RasterizationScale ?? 2);
        try
        {
            var source = new CanvasImageSource(CanvasDevice.GetSharedDevice(), width, height, 96 * density);
            using (var session = source.CreateDrawingSession(Microsoft.UI.Colors.White))
            {
                session.Transform = Matrix3x2.CreateScale(width / scene.Num("w"));
                painter.Draw(session, scene);
            }
            row.Picture.Source = source;
        }
        catch
        {
            // The graphics device went away; the next change draws it again.
        }
    }
}

static class TreeExtensions
{
    /// The nearest element of a kind up from this one, itself included.
    public static T? Ancestor<T>(this DependencyObject element) where T : DependencyObject
    {
        for (var current = element; current != null; current = VisualTreeHelper.GetParent(current))
        {
            if (current is T found) return found;
        }
        return null;
    }
}
