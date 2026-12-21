using System.Runtime.InteropServices.WindowsRuntime;
using System.Text.Json.Nodes;
using System.Text.Json;
using Microsoft.Graphics.Canvas.UI.Xaml;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Dazzle.Slides;
using Dazzle.Engine;
using Microsoft.Graphics.Canvas;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;

namespace Dazzle;

public sealed partial class MainWindow
{
    async Task ViewModel3D()
    {
        var first = await engine.Call("viewModel");
        if (!first.Ok || first.Payload == null) return;
        int size = (int)first.Result.Num("size");
        var bitmap = new Microsoft.UI.Xaml.Media.Imaging.WriteableBitmap(size, size);
        void Draw(byte[] data)
        {
            if (data.Length != size * size * 4) return;
            for (int i = 0; i < data.Length; i += 4)
            {
                int alpha = data[i + 3];
                (data[i], data[i + 2]) = ((byte)(data[i + 2] * alpha / 255), (byte)(data[i] * alpha / 255));
                data[i + 1] = (byte)(data[i + 1] * alpha / 255);
            }
            using var stream = bitmap.PixelBuffer.AsStream();
            stream.Write(data);
            bitmap.Invalidate();
        }
        bool textured = false;
        foreach (var entry in first.Result.Items("images"))
        {
            int id = entry.GetInt32();
            var source = await engine.Call("modelImage", new JsonObject { ["id"] = id });
            if (source.Payload == null) continue;
            try
            {
                using var input = new InMemoryRandomAccessStream();
                await input.WriteAsync(source.Payload.AsBuffer());
                input.Seek(0);
                var decoder = await BitmapDecoder.CreateAsync(input);
                var scale = Math.Min(1, 2048.0 / Math.Max(decoder.PixelWidth, decoder.PixelHeight));
                var width = Math.Max(1u, (uint)Math.Round(decoder.PixelWidth * scale));
                var height = Math.Max(1u, (uint)Math.Round(decoder.PixelHeight * scale));
                var pixels = await decoder.GetPixelDataAsync(BitmapPixelFormat.Rgba8, BitmapAlphaMode.Straight,
                    new BitmapTransform { ScaledWidth = width, ScaledHeight = height },
                    ExifOrientationMode.IgnoreExifOrientation, ColorManagementMode.ColorManageToSRgb);
                var loaded = await engine.Call("modelPixels", new JsonObject { ["id"] = id, ["width"] = width, ["height"] = height }, pixels.DetachPixelData());
                if (loaded.Ok && loaded.Result.GetBoolean()) textured = true;
            }
            catch (Exception) { continue; }
        }
        Draw(textured ? (await engine.Call("rotateModel")).Payload ?? first.Payload : first.Payload);
        var image = new Image { Source = bitmap, Width = 360, Height = 360,
            ManipulationMode = Microsoft.UI.Xaml.Input.ManipulationModes.TranslateX | Microsoft.UI.Xaml.Input.ManipulationModes.TranslateY };
        double yaw = 0, pitch = 0;
        bool busy = false, changed = false, open = true;
        image.ManipulationDelta += async (_, e) =>
        {
            yaw += e.Delta.Translation.X / 100.0;
            pitch += e.Delta.Translation.Y / 100.0;
            changed = true;
            if (busy) return;
            busy = true;
            try
            {
                while (changed && open)
                {
                    changed = false;
                    var frame = await engine.Call("rotateModel", new JsonObject { ["yaw"] = yaw, ["pitch"] = pitch });
                    if (frame.Payload != null) Draw(frame.Payload);
                }
            }
            finally { busy = false; }
        };
        await new ContentDialog { XamlRoot = Root.XamlRoot, Title = Loc.T("Model.View"), Content = image, CloseButtonText = Loc.T("Common.OK") }.ShowAsync();
        open = false;
        await engine.Call("closeModel");
    }

    async Task<byte[]?> WorkbookPreview(JsonObject request)
    {
        var preview = await engine.Call("workbookPreview", (JsonObject)request.DeepClone(), quiet: true);
        if (!preview.Ok || preview.Result.ValueKind != System.Text.Json.JsonValueKind.Object) return null;
        var images = new MediaStore(engine, "workbookMedia");
        try
        {
            var scene = preview.Result;
            var width = scene.Num("w");
            var height = scene.Num("h");
            if (width <= 0 || height <= 0) return null;
            var scale = 1440f / Math.Max(width, height);
            var painter = new ScenePainter(images);
            using var target = new CanvasRenderTarget(CanvasDevice.GetSharedDevice(), Math.Max(1, MathF.Round(width * scale)),
                Math.Max(1, MathF.Round(height * scale)), 96);
            for (var pass = 0; pass < 40; pass++)
            {
                using (var drawing = target.CreateDrawingSession())
                {
                    drawing.Clear(Microsoft.UI.Colors.White);
                    drawing.Transform = System.Numerics.Matrix3x2.CreateScale(scale);
                    painter.Draw(drawing, scene);
                }
                if (!images.Busy) break;
                await Task.Delay(50);
            }
            if (images.Busy) return null;
            using var stream = new InMemoryRandomAccessStream();
            await target.SaveAsync(stream, CanvasBitmapFileFormat.Png);
            if (stream.Size > 16777216) return null;
            using var reader = new DataReader(stream.GetInputStreamAt(0));
            var bytes = new byte[stream.Size];
            await reader.LoadAsync((uint)bytes.Length);
            reader.ReadBytes(bytes);
            return bytes;
        }
        finally
        {
            images.Clear();
            await engine.Call("closeWorkbookPreview", quiet: true);
        }
    }

    async Task EditWorkbook()
    {
        var response = await engine.Call("workbook");
        if (!response.Ok) return;
        var rows = new StackPanel { Spacing = 6 };
        var cells = response.Result.Items("cells").Select(cell => (
            Id: (int)cell.Num("id"), Value: cell.Str("value") ?? "", Header: cell.Str("sheet") + "!" + cell.Str("address"),
            Display: cell.Str("displayValue") ?? "", Result: cell.Str("cachedResult") ?? "",
            Locked: cell.Flag("readOnly"), Numeric: cell.Flag("acceptsFormula"))).ToList();
        var edits = new Dictionary<int, string>();
        var search = new TextBox { PlaceholderText = Loc.T("Find.Placeholder") };
        var previous = new Button { Content = Loc.T("Workbook.Previous") };
        var next = new Button { Content = Loc.T("Workbook.Next") };
        var status = new TextBlock { VerticalAlignment = VerticalAlignment.Center };
        var controls = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { previous, status, next } };
        var scroll = new ScrollViewer { MaxHeight = 320, Content = rows };
        var panel = new StackPanel { Spacing = 8, Children = { search, scroll, controls } };
        if (cells.Any(cell => cell.Numeric))
            panel.Children.Insert(1, new TextBlock { Text = Loc.T("Workbook.FormulaHint"), TextWrapping = TextWrapping.Wrap });
        var error = new TextBlock { Text = Loc.T("Workbook.Invalid"), TextWrapping = TextWrapping.Wrap, Visibility = Visibility.Collapsed };
        panel.Children.Add(error);
        int start = 0;
        var matches = cells;
        void RenderPage()
        {
            rows.Children.Clear();
            foreach (var cell in matches.Skip(start).Take(50))
            {
                var header = cell.Locked || cell.Result.Length == 0 ? cell.Header : cell.Header + "    " + cell.Result;
                var box = new TextBox { Text = cell.Locked ? cell.Display : edits.GetValueOrDefault(cell.Id, cell.Value),
                                        Header = edits.ContainsKey(cell.Id) ? cell.Header : header, IsReadOnly = cell.Locked };
                if (!cell.Locked) box.TextChanged += (_, _) =>
                {
                    if (box.Text == cell.Value) edits.Remove(cell.Id);
                    else edits[cell.Id] = box.Text;
                    box.Header = edits.ContainsKey(cell.Id) ? cell.Header : header;
                };
                rows.Children.Add(box);
            }
            previous.IsEnabled = start > 0;
            next.IsEnabled = start + 50 < matches.Count;
            status.Text = matches.Count == 0 ? "0" : $"{start + 1}–{Math.Min(start + 50, matches.Count)} / {matches.Count}";
            scroll.ChangeView(null, 0, null, true);
        }
        previous.Click += (_, _) => { start -= 50; RenderPage(); };
        next.Click += (_, _) => { start += 50; RenderPage(); };
        search.TextChanged += (_, _) =>
        {
            var query = search.Text.Trim();
            matches = cells.Where(cell => cell.Header.Contains(query, StringComparison.CurrentCultureIgnoreCase)
                || edits.GetValueOrDefault(cell.Id, cell.Display).Contains(query, StringComparison.CurrentCultureIgnoreCase)).ToList();
            start = 0;
            RenderPage();
        };
        RenderPage();
        var dialog = new ContentDialog
        {
            XamlRoot = Root.XamlRoot, Title = Loc.T("Workbook.Title"), Content = panel,
            PrimaryButtonText = Loc.T("Common.OK"), CloseButtonText = Loc.T("Common.Cancel"),
        };
        while (await dialog.ShowAsync() == ContentDialogResult.Primary)
        {
            var changes = new JsonArray();
            foreach (var cell in cells)
                if (edits.TryGetValue(cell.Id, out var text))
                    changes.Add(new JsonObject { ["id"] = cell.Id, ["original"] = cell.Value, ["text"] = text });
            if (changes.Count == 0) break;
            var request = new JsonObject { ["path"] = response.Result.Str("path"), ["changes"] = changes };
            byte[]? preview = null;
            try { preview = await WorkbookPreview(request); }
            catch (Exception) { }
            if ((await engine.Call("updateWorkbook", request, preview)).Ok) break;
            error.Visibility = Visibility.Visible;
        }
    }

    async Task EditDiagram()
    {
        var current = await engine.Call("diagramOutline");
        if (!current.Ok) return;
        var options = current.Result.Items("layouts").ToList();
        var picker = new ComboBox { HorizontalAlignment = HorizontalAlignment.Stretch };
        foreach (var item in options) picker.Items.Add(item.Str("label") ?? "");
        picker.SelectedIndex = options.FindIndex(item => item.Str("id") == current.Result.Str("layout"));
        var text = new TextBox { Text = current.Result.Str("text") ?? "", AcceptsReturn = true, MinHeight = 180, MaxHeight = 320 };
        JsonArray? order = null;
        string? previous = null;
        JsonObject Request() => new()
        {
            ["layout"] = options[picker.SelectedIndex].Str("id"), ["text"] = text.Text,
            ["order"] = order?.DeepClone(), ["previous"] = previous,
        };
        var moves = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        foreach (var (action, symbol, key) in new[] {
            ("up", "↑", "CustomShow.MoveUp"), ("down", "↓", "CustomShow.MoveDown"),
            ("outdent", "⇤", "Format.Outdent"), ("indent", "⇥", "Format.Indent")
        })
        {
            var button = new Button { Content = symbol, MinWidth = 44 };
            ToolTipService.SetToolTip(button, Loc.T(key));
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(button, Loc.T(key));
            button.Click += async (_, _) =>
            {
                if (picker.SelectedIndex < 0) return;
                var before = text.Text;
                var request = Request();
                if (previous == null) request["previous"] = current.Result.Str("text");
                request["move"] = action;
                request["offset"] = text.SelectionStart;
                var result = await engine.Call("moveDiagramItem", request);
                if (!result.Ok || text.Text != before) return;
                if (result.Result.Str("text") is string changed)
                {
                    text.Text = changed.Replace('\n', '\r');
                    previous = text.Text;
                    order = new JsonArray();
                    foreach (var index in result.Result.Items("order")) order.Add(index.GetInt32());
                    var start = (int)result.Result.Num("start");
                    text.Select(start, (int)result.Result.Num("end") - start);
                }
                text.Focus(FocusState.Programmatic);
            };
            moves.Children.Add(button);
        }
        var dialog = new ContentDialog
        {
            XamlRoot = Root.XamlRoot, Title = Loc.T("Insert.Diagram"),
            Content = new StackPanel { Spacing = 10, Children = { picker,
                new TextBlock { Text = Loc.T("Diagram.Help"), TextWrapping = TextWrapping.Wrap }, moves, text } },
            PrimaryButtonText = Loc.T("Common.OK"), CloseButtonText = Loc.T("Common.Cancel"),
        };
        if (await dialog.ShowAsync() == ContentDialogResult.Primary && picker.SelectedIndex >= 0 && !string.IsNullOrWhiteSpace(text.Text))
            await engine.Call("setDiagram", Request());
    }

    async Task<string?> EditEquation(string value)
    {
        var box = new TextBox { Text = value, MinWidth = 320, PlaceholderText = "a^2 + b^2 = c^2" };
        var preview = new ScrollViewer
        {
            MinHeight = 70, MaxHeight = 200, HorizontalScrollMode = ScrollMode.Enabled,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
        };
        var content = new StackPanel { Spacing = 12, Children = { box, new TextBlock { Text = "sum(i=1,n,i^2)    int(0,1,x)    matrix(a,b;c,d)    root(3,x)    frac(x,y)    vec(v)", TextWrapping = Microsoft.UI.Xaml.TextWrapping.Wrap, IsTextSelectionEnabled = true }, preview } };
        var dialog = new ContentDialog
        {
            XamlRoot = Root.XamlRoot, Title = Loc.T("Insert.Equation"), Content = content,
            PrimaryButtonText = Loc.T("Common.OK"), CloseButtonText = Loc.T("Common.Cancel"),
            DefaultButton = ContentDialogButton.Primary,
        };
        int revision = 0;
        async Task Refresh()
        {
            int request = ++revision;
            string input = box.Text;
            dialog.IsPrimaryButtonEnabled = !string.IsNullOrWhiteSpace(input);
            if (!dialog.IsPrimaryButtonEnabled)
            {
                preview.Content = null;
                return;
            }
            await Task.Delay(100);
            if (request != revision) return;
            var response = await engine.Call("equationPreview", new JsonObject { ["text"] = input }, quiet: true);
            if (request != revision) return;
            if (!response.Ok || response.Result.Get("equationLayout") is not JsonElement math)
            {
                preview.Content = new TextBlock { Text = input };
                return;
            }
            try
            {
                const float size = 24;
                float width = math.Num("w") * size + 12, height = math.Num("h") * size + 12;
                var density = (float)Root.XamlRoot.RasterizationScale;
                if (Math.Max(width, height) * density > 8192 || width * height * density * density > 4000000)
                {
                    preview.Content = new TextBlock { Text = input };
                    return;
                }
                var device = CanvasDevice.GetSharedDevice();
                var source = new CanvasImageSource(device, width, height, 96 * density);
                var color = (box.Foreground as SolidColorBrush)?.Color ?? Microsoft.UI.Colors.Black;
                using (var session = source.CreateDrawingSession(Microsoft.UI.Colors.Transparent))
                    TextSetter.DrawEquation(device, session, math, 6, 6, size, color);
                preview.Content = new Image { Source = source, Width = width, Height = height, HorizontalAlignment = HorizontalAlignment.Left };
            }
            catch (System.Runtime.InteropServices.COMException) { preview.Content = new TextBlock { Text = input }; }
        }
        box.Loaded += async (_, _) =>
        {
            box.Focus(FocusState.Programmatic);
            box.SelectAll();
            await Refresh();
        };
        box.TextChanged += async (_, _) => await Refresh();
        var result = await dialog.ShowAsync();
        revision++;
        return result == ContentDialogResult.Primary ? box.Text : null;
    }
}
