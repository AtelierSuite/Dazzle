using System.Text.Json;
using System.Text.Json.Nodes;
using Dazzle.Engine;
using Dazzle.Slides;
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.UI.Xaml;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Foundation;
using Windows.Graphics.Imaging;
using Windows.Storage.Pickers;
using Windows.UI;

namespace Dazzle;

public sealed partial class MainWindow
{
    // MARK: - Cropping

    async Task Crop()
    {
        var data = await engine.Call("inspect", quiet: true);
        if (!data.Ok || data.Result.Get("shape") is not JsonElement shape || shape.Get("image") is not JsonElement image) return;
        var id = shape.Str("id") ?? "";
        if (canvas.Source(id) is not string source || media.Peek(source) is not CanvasBitmap bitmap) return;
        double x = image.Num("x"), y = image.Num("y"), w = Math.Max(image.Num("w"), 1), h = Math.Max(image.Num("h"), 1);
        var fit = Math.Min(480 / w, 320 / h);
        double width = w * fit, height = h * fit;
        double left = (shape.Num("x") - x) / w, top = (shape.Num("y") - y) / h;
        double right = (x + w - shape.Num("x") - shape.Num("w")) / w, bottom = (y + h - shape.Num("y") - shape.Num("h")) / h;
        left = Math.Clamp(left, 0, 0.98);
        top = Math.Clamp(top, 0, 0.98);
        right = Math.Clamp(right, 0, 0.98 - left);
        bottom = Math.Clamp(bottom, 0, 0.98 - top);

        var view = new CanvasControl { Width = width, Height = height };
        Rect Visible() => new(left * width, top * height, (1 - left - right) * width, (1 - top - bottom) * height);
        IEnumerable<(string Name, Point At)> Handles()
        {
            var box = Visible();
            double midX = box.X + box.Width / 2, midY = box.Y + box.Height / 2, endX = box.X + box.Width, endY = box.Y + box.Height;
            yield return ("nw", new Point(box.X, box.Y));
            yield return ("n", new Point(midX, box.Y));
            yield return ("ne", new Point(endX, box.Y));
            yield return ("e", new Point(endX, midY));
            yield return ("se", new Point(endX, endY));
            yield return ("s", new Point(midX, endY));
            yield return ("sw", new Point(box.X, endY));
            yield return ("w", new Point(box.X, midY));
        }
        view.Draw += (_, e) =>
        {
            var session = e.DrawingSession;
            var whole = new Rect(0, 0, width, height);
            var box = Visible();
            session.DrawImage(bitmap, whole, bitmap.Bounds, 0.35f);
            using (session.CreateLayer(1, box)) session.DrawImage(bitmap, whole, bitmap.Bounds);
            session.DrawRectangle(box, canvas.Accent, 1.5f);
            foreach (var (_, at) in Handles())
            {
                var knob = new Rect(at.X - 4, at.Y - 4, 8, 8);
                session.FillRectangle(knob, Microsoft.UI.Colors.White);
                session.DrawRectangle(knob, canvas.Accent, 1);
            }
        };
        string? grabbed = null;
        Point began = default;
        (double L, double T, double R, double B) start = default;
        view.PointerPressed += (_, e) =>
        {
            var point = e.GetCurrentPoint(view).Position;
            grabbed = Handles().Where(handle => Math.Abs(handle.At.X - point.X) <= 9 && Math.Abs(handle.At.Y - point.Y) <= 9).Select(handle => handle.Name).FirstOrDefault()
                ?? (Visible().Contains(point) ? "move" : null);
            if (grabbed == null) return;
            began = point;
            start = (left, top, right, bottom);
            view.CapturePointer(e.Pointer);
        };
        view.PointerMoved += (_, e) =>
        {
            if (grabbed == null) return;
            var point = e.GetCurrentPoint(view).Position;
            double dx = (point.X - began.X) / width, dy = (point.Y - began.Y) / height;
            (left, top, right, bottom) = start;
            if (grabbed == "move")
            {
                double spanX = 1 - left - right, spanY = 1 - top - bottom;
                left = Math.Clamp(left + dx, 0, 1 - spanX);
                top = Math.Clamp(top + dy, 0, 1 - spanY);
                right = 1 - spanX - left;
                bottom = 1 - spanY - top;
            }
            else
            {
                if (grabbed.Contains('w')) left = Math.Clamp(left + dx, 0, 1 - right - 0.02);
                if (grabbed.Contains('e')) right = Math.Clamp(right - dx, 0, 1 - left - 0.02);
                if (grabbed.Contains('n')) top = Math.Clamp(top + dy, 0, 1 - bottom - 0.02);
                if (grabbed.Contains('s')) bottom = Math.Clamp(bottom - dy, 0, 1 - top - 0.02);
            }
            view.Invalidate();
        };
        view.PointerReleased += (_, e) =>
        {
            grabbed = null;
            view.ReleasePointerCapture(e.Pointer);
        };

        var dialog = Sheet(Loc.T("Picture.Crop"), view, Loc.T("Picture.DoneCropping"));
        if (await dialog.ShowAsync() != ContentDialogResult.Primary) return;
        await Report(await engine.Call("setCrop", new JsonObject
        {
            ["shape"] = id, ["crop"] = new JsonArray(left, top, right, bottom),
            ["frame"] = new JsonObject
            {
                ["x"] = x + left * w, ["y"] = y + top * h, ["w"] = w * (1 - left - right), ["h"] = h * (1 - top - bottom),
            },
        }));
    }

    async Task ReplacePicture()
    {
        var picker = new FileOpenPicker();
        WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(this));
        foreach (var type in new[] { ".png", ".jpg", ".jpeg", ".gif", ".bmp", ".tif", ".tiff", ".heic", ".webp" }) picker.FileTypeFilter.Add(type);
        if (await picker.PickSingleFileAsync() is not { } file) return;
        try
        {
            var extension = Path.GetExtension(file.Path).TrimStart('.').ToLowerInvariant();
            using var stream = await file.OpenReadAsync();
            var decoder = await BitmapDecoder.CreateAsync(stream);
            byte[] bytes;
            if (extension is "png" or "jpg" or "jpeg" or "gif")
            {
                bytes = await File.ReadAllBytesAsync(file.Path);
            }
            else
            {
                using var bitmap = await decoder.GetSoftwareBitmapAsync(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied);
                using var output = new Windows.Storage.Streams.InMemoryRandomAccessStream();
                var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, output);
                encoder.SetSoftwareBitmap(bitmap);
                await encoder.FlushAsync();
                bytes = new byte[output.Size];
                using var reader = new Windows.Storage.Streams.DataReader(output.GetInputStreamAt(0));
                await reader.LoadAsync((uint)output.Size);
                reader.ReadBytes(bytes);
                extension = "png";
            }
            await Report(await engine.Call("replacePicture", new JsonObject
            {
                ["ext"] = extension, ["w"] = (double)decoder.OrientedPixelWidth, ["h"] = (double)decoder.OrientedPixelHeight,
            }, bytes));
        }
        catch (Exception error)
        {
            await Report(new EngineResult { Error = error.Message });
        }
    }

    // MARK: - Chart data

    async Task ShowChartData()
    {
        var data = await engine.Call("inspect", quiet: true);
        if (!data.Ok || data.Result.Get("shape")?.Get("chart") is not JsonElement chart) return;
        var scatter = chart.Str("kind") == "scatter";
        var categories = chart.Items("categories").Select(Shown).ToList();
        var series = chart.Items("series").Select(entry => (Name: entry.Str("name") ?? "", Values: entry.Items("values").Select(Shown).ToList())).ToList();
        foreach (var entry in series)
        {
            while (entry.Values.Count < categories.Count) entry.Values.Add("");
        }

        var grid = new Grid { ColumnSpacing = 6, RowSpacing = 6 };
        void Render()
        {
            grid.Children.Clear();
            grid.ColumnDefinitions.Clear();
            grid.RowDefinitions.Clear();
            for (var column = 0; column <= series.Count + 1; column++)
            {
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = column > series.Count ? GridLength.Auto : new GridLength(column == 0 ? 150 : 110) });
            }
            for (var row = 0; row <= categories.Count + 1; row++) grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            void Place(FrameworkElement element, int row, int column)
            {
                Grid.SetRow(element, row);
                Grid.SetColumn(element, column);
                grid.Children.Add(element);
            }
            Button Remove(string tip, Action run)
            {
                var button = new Button { Content = new FontIcon { Glyph = "", FontSize = 12 }, Padding = new Thickness(6), HorizontalAlignment = HorizontalAlignment.Center };
                ToolTipService.SetToolTip(button, tip);
                button.Click += (_, _) =>
                {
                    run();
                    Render();
                };
                return button;
            }
            TextBox Cell(string value, Action<string> changed)
            {
                var box = new TextBox { Text = value };
                box.TextChanged += (_, _) => changed(box.Text);
                return box;
            }
            Place(new TextBlock { Text = Loc.T(scatter ? "Chart.Data.X" : "Chart.Data.Category"), VerticalAlignment = VerticalAlignment.Center, Style = (Style)Application.Current.Resources["SecondaryText"] }, 0, 0);
            for (var column = 0; column < series.Count; column++)
            {
                var index = column;
                Place(Cell(series[index].Name, text => series[index] = (text, series[index].Values)), 0, index + 1);
                if (series.Count > 1) Place(Remove(Loc.T("Chart.Data.DeleteSeries"), () => series.RemoveAt(index)), categories.Count + 1, index + 1);
            }
            for (var row = 0; row < categories.Count; row++)
            {
                var index = row;
                Place(Cell(categories[index], text => categories[index] = text), index + 1, 0);
                for (var column = 0; column < series.Count; column++)
                {
                    var values = series[column].Values;
                    var box = Cell(values[index], text => values[index] = text);
                    box.TextAlignment = TextAlignment.Right;
                    Place(box, index + 1, column + 1);
                }
                if (categories.Count > 1)
                {
                    Place(Remove(Loc.T("Chart.Data.DeleteCategory"), () =>
                    {
                        categories.RemoveAt(index);
                        foreach (var entry in series) entry.Values.RemoveAt(index);
                    }), index + 1, series.Count + 1);
                }
            }
        }
        Render();

        var form = new StackPanel { Spacing = 12 };
        form.Children.Add(new ScrollViewer { Content = grid, HorizontalScrollBarVisibility = ScrollBarVisibility.Auto, VerticalScrollBarVisibility = ScrollBarVisibility.Disabled, Padding = new Thickness(0, 0, 0, 12) });
        var adds = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        var addCategory = new Button { Content = Loc.T("Chart.Data.AddCategory") };
        addCategory.Click += (_, _) =>
        {
            categories.Add(scatter ? (categories.Count + 1).ToString() : Loc.T("Chart.Sample.Category", categories.Count + 1));
            foreach (var entry in series) entry.Values.Add("");
            Render();
        };
        var addSeries = new Button { Content = Loc.T("Chart.Data.AddSeries") };
        addSeries.Click += (_, _) =>
        {
            series.Add((Loc.T("Chart.Sample.Series", series.Count + 1), categories.Select(_ => "").ToList()));
            Render();
        };
        adds.Children.Add(addCategory);
        adds.Children.Add(addSeries);
        form.Children.Add(adds);

        var dialog = Sheet(Loc.T("Chart.Section.Data"), form, Loc.T("Common.Done"));
        dialog.Resources["ContentDialogMaxWidth"] = 900.0;
        if (await dialog.ShowAsync() != ContentDialogResult.Primary) return;
        var sent = new JsonArray();
        foreach (var entry in series)
        {
            sent.Add(new JsonObject { ["name"] = entry.Name, ["values"] = new JsonArray(entry.Values.Select(value => (JsonNode?)JsonValue.Create(value)).ToArray()) });
        }
        await Report(await engine.Call("chart", new JsonObject
        {
            ["set"] = new JsonObject
            {
                ["categories"] = new JsonArray(categories.Select(category => (JsonNode?)JsonValue.Create(category)).ToArray()), ["series"] = sent,
            },
        }));
    }

    static string Shown(JsonElement value) => value.ValueKind switch
    {
        JsonValueKind.String => value.GetString() ?? "",
        JsonValueKind.Number => value.GetDouble().ToString(System.Globalization.CultureInfo.InvariantCulture),
        _ => "",
    };
}
