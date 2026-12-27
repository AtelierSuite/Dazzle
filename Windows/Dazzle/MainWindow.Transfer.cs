using System.Numerics;
using System.Runtime.InteropServices.WindowsRuntime;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Dazzle.Engine;
using Dazzle.Slides;
using Microsoft.Graphics.Canvas;
using Microsoft.UI.Xaml;
using Windows.ApplicationModel.DataTransfer;
using Windows.Graphics.Imaging;
using Windows.Storage;
using Windows.Storage.Pickers;
using Windows.Storage.Streams;

namespace Dazzle;

public sealed partial class MainWindow
{
    // MARK: - Export

    /// The slides a slideshow plays, each drawn `width` pixels wide.
    async IAsyncEnumerable<CanvasRenderTarget> Pictures(float width)
    {
        var order = await engine.Call("slideshowOrder", quiet: true);
        if (!order.Ok || order.Result.ValueKind != JsonValueKind.Array) yield break;
        var painter = new ScenePainter(media);
        foreach (var id in order.Result.EnumerateArray().Select(id => id.GetString()))
        {
            var result = await engine.Call("scene", new JsonObject { ["slide"] = id }, quiet: true);
            if (!result.Ok || result.Result.Num("w") <= 0) continue;
            var scene = result.Result;
            var scale = width / scene.Num("w");
            var target = new CanvasRenderTarget(CanvasDevice.GetSharedDevice(), width, MathF.Round(scene.Num("h") * scale), 96);
            // Drawn again once the pictures it asked for have been read.
            for (var pass = 0; pass < 40; pass++)
            {
                using (var session = target.CreateDrawingSession())
                {
                    session.Clear(Microsoft.UI.Colors.White);
                    session.Transform = Matrix3x2.CreateScale(scale);
                    painter.Draw(session, scene);
                }
                if (!media.Busy) break;
                await Task.Delay(50);
            }
            yield return target;
        }
    }

    async Task ExportImages()
    {
        var picker = new FolderPicker();
        WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(this));
        picker.FileTypeFilter.Add("*");
        var folder = await picker.PickSingleFolderAsync();
        if (folder == null) return;
        var name = Path.GetFileNameWithoutExtension(fileName);
        var number = 0;
        try
        {
            await foreach (var picture in Pictures(1920))
            {
                using (picture) await picture.SaveAsync(Path.Combine(folder.Path, $"{name} {++number:00}.png"), CanvasBitmapFileFormat.Png);
            }
        }
        catch (Exception error)
        {
            await Report(new EngineResult { Error = error.Message });
        }
    }

    /// An MP4 that holds each slide for its own time, or five seconds.
    async Task ExportMovie()
    {
        var picker = new FileSavePicker { SuggestedFileName = Path.GetFileNameWithoutExtension(fileName) };
        WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(this));
        picker.FileTypeChoices.Add("MP4", [".mp4"]);
        var file = await picker.PickSaveFileAsync();
        if (file == null) return;
        var scratch = Path.Combine(Path.GetTempPath(), "Dazzle-movie-" + Guid.NewGuid().ToString("N"));
        try
        {
            Directory.CreateDirectory(scratch);
            var order = await engine.Call("slideshowOrder", quiet: true);
            var ids = order.Ok && order.Result.ValueKind == JsonValueKind.Array ? order.Result.EnumerateArray().Select(id => id.GetString()).ToList() : [];
            var composition = new Windows.Media.Editing.MediaComposition();
            uint width = 1920, height = 1080;
            var number = 0;
            await foreach (var picture in Pictures(1920))
            {
                var seconds = 5.0;
                if (number < ids.Count)
                {
                    var timeline = await engine.Call("timeline", new JsonObject { ["slide"] = ids[number] }, quiet: true);
                    if (timeline.Ok && timeline.Result.Get("after") is JsonElement after && after.ValueKind == JsonValueKind.Number) seconds = Math.Max(after.GetDouble(), 0.5);
                }
                var path = Path.Combine(scratch, $"{++number:0000}.png");
                using (picture)
                {
                    width = picture.SizeInPixels.Width / 2 * 2;
                    height = picture.SizeInPixels.Height / 2 * 2;
                    await picture.SaveAsync(path, CanvasBitmapFileFormat.Png);
                }
                var still = await StorageFile.GetFileFromPathAsync(path);
                composition.Clips.Add(await Windows.Media.Editing.MediaClip.CreateFromImageFileAsync(still, TimeSpan.FromSeconds(seconds)));
            }
            if (composition.Clips.Count == 0) return;
            var profile = Windows.Media.MediaProperties.MediaEncodingProfile.CreateMp4(Windows.Media.MediaProperties.VideoEncodingQuality.HD1080p);
            profile.Video.Width = width;
            profile.Video.Height = height;
            profile.Audio = null;
            await composition.RenderToFileAsync(file, Windows.Media.Editing.MediaTrimmingPreference.Precise, profile);
        }
        catch (Exception error)
        {
            await Report(new EngineResult { Error = error.Message });
        }
        finally
        {
            try { Directory.Delete(scratch, true); }
            catch { }
        }
    }

    async Task ExportPDF()
    {
        var picker = new FileSavePicker { SuggestedFileName = Path.GetFileNameWithoutExtension(fileName) };
        WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(this));
        picker.FileTypeChoices.Add("PDF", [".pdf"]);
        var file = await picker.PickSaveFileAsync();
        if (file == null) return;
        var size = engine.Info.Get("size") ?? default;
        float width = size.Num("w", 960), height = size.Num("h", 540);
        try
        {
            var pages = new List<(byte[] Jpeg, int Width, int Height)>();
            await foreach (var picture in Pictures(MathF.Min(width * 2.5f, 3200)))
            {
                using (picture)
                using (var stream = new InMemoryRandomAccessStream())
                {
                    await picture.SaveAsync(stream, CanvasBitmapFileFormat.Jpeg, 0.92f);
                    var bytes = new byte[stream.Size];
                    using var reader = new DataReader(stream.GetInputStreamAt(0));
                    await reader.LoadAsync((uint)stream.Size);
                    reader.ReadBytes(bytes);
                    pages.Add((bytes, (int)picture.SizeInPixels.Width, (int)picture.SizeInPixels.Height));
                }
            }
            await WriteAtomically(file.Path, PDF(pages, width, height));
        }
        catch (Exception error)
        {
            await Report(new EngineResult { Error = error.Message });
        }
    }

    /// A PDF with a page for each slide, the slide as a picture across it.
    static byte[] PDF(List<(byte[] Jpeg, int Width, int Height)> pages, float width, float height)
    {
        using var output = new MemoryStream();
        var offsets = new List<long>();
        void Text(string text) => output.Write(Encoding.ASCII.GetBytes(text));
        void Begin()
        {
            offsets.Add(output.Position);
            Text($"{offsets.Count} 0 obj\n");
        }
        string Number(float value) => value.ToString("0.###", System.Globalization.CultureInfo.InvariantCulture);
        Text("%PDF-1.4\n");
        Begin();
        Text("<< /Type /Catalog /Pages 2 0 R >>\nendobj\n");
        Begin();
        Text($"<< /Type /Pages /Count {pages.Count} /Kids [{string.Join(' ', pages.Select((_, index) => $"{3 + index * 3} 0 R"))}] >>\nendobj\n");
        for (var index = 0; index < pages.Count; index++)
        {
            var first = 3 + index * 3;
            var (jpeg, pixelWidth, pixelHeight) = pages[index];
            Begin();
            Text($"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 {Number(width)} {Number(height)}] /Resources << /XObject << /S {first + 2} 0 R >> >> /Contents {first + 1} 0 R >>\nendobj\n");
            var content = $"q {Number(width)} 0 0 {Number(height)} 0 0 cm /S Do Q\n";
            Begin();
            Text($"<< /Length {content.Length} >>\nstream\n{content}endstream\nendobj\n");
            Begin();
            Text($"<< /Type /XObject /Subtype /Image /Width {pixelWidth} /Height {pixelHeight} /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Length {jpeg.Length} >>\nstream\n");
            output.Write(jpeg);
            Text("\nendstream\nendobj\n");
        }
        var table = output.Position;
        Text($"xref\n0 {offsets.Count + 1}\n0000000000 65535 f \n");
        foreach (var offset in offsets) Text($"{offset:0000000000} 00000 n \n");
        Text($"trailer\n<< /Size {offsets.Count + 1} /Root 1 0 R >>\nstartxref\n{table}\n%%EOF\n");
        return output.ToArray();
    }

    // MARK: - Clipboard

    const string ClipboardMark = "Dazzle.Shapes";
    const string ClipboardPackage = "Dazzle.Selection.Presentation";
    string? clipboardID;

    async Task Copy(bool cut)
    {
        var arguments = new JsonObject();
        if (engine.State?.SelectedShapes.Count == 0 && navigator.SelectedIds.Count > 0) arguments["slides"] = SlideIds();
        var copied = await engine.Call(cut ? "cut" : "copy", arguments);
        if (!copied.Ok || copied.Result.ValueKind != JsonValueKind.Object) return;
        var package = new DataPackage();
        var id = Guid.NewGuid().ToString();
        clipboardID = id;
        package.SetData(ClipboardMark, id);
        var exported = await engine.Call("clipboardPackage", quiet: true);
        if (id != clipboardID) return;
        if (exported.Ok && exported.Payload != null)
            package.SetData(ClipboardPackage, copied.Result.Str("kind") + ":" + Convert.ToBase64String(exported.Payload));
        if (copied.Result.Str("text") is string text && text.Length > 0) package.SetText(text);
        try
        {
            Clipboard.SetContent(package);
        }
        catch
        {
            // Another app holds the clipboard; the copy still pastes within this window.
        }
    }

    async Task Paste()
    {
        DataPackageView? content = null;
        try
        {
            content = Clipboard.GetContent();
        }
        catch
        {
            // Read as nothing to paste from outside.
        }
        if (content == null)
        {
            await engine.Call("paste");
            return;
        }
        try
        {
            if (content.Contains(ClipboardMark))
            {
                if (clipboardID != null && await content.GetDataAsync(ClipboardMark) is string id && id == clipboardID)
                {
                    await engine.Call("paste");
                    return;
                }
                if (content.Contains(ClipboardPackage) && await content.GetDataAsync(ClipboardPackage) is string data)
                {
                    var parts = data.Split(':', 2);
                    if (parts.Length != 2 || parts[0] is not ("slides" or "shapes")) return;
                    var result = await engine.Call("paste", new JsonObject { ["kind"] = parts[0] }, Convert.FromBase64String(parts[1]));
                    await Report(result);
                    return;
                }
                if (!content.Contains(StandardDataFormats.Text)) return;
            }
            if (content.Contains(StandardDataFormats.StorageItems))
            {
                var pasted = false;
                foreach (var item in await content.GetStorageItemsAsync())
                {
                    if (item is StorageFile file && IsPicture(file.Path)) pasted |= await InsertPictureFile(file.Path, null);
                }
                if (pasted) return;
            }
            if (content.Contains(StandardDataFormats.Bitmap))
            {
                var reference = await content.GetBitmapAsync();
                using var stream = await reference.OpenReadAsync();
                await InsertPictureStream(stream, Loc.T("Object.Picture"), null);
                return;
            }
            if (content.Contains(StandardDataFormats.Text))
            {
                await engine.Call("pasteText", new JsonObject { ["text"] = (await content.GetTextAsync()).Replace("\r\n", "\n") });
                return;
            }
        }
        catch (Exception error)
        {
            await Report(new EngineResult { Error = error.Message });
            return;
        }
        await engine.Call("paste");
    }

    // MARK: - Pictures

    static bool IsPicture(string path) => Path.GetExtension(path).ToLowerInvariant() is ".png" or ".jpg" or ".jpeg" or ".gif" or ".bmp" or ".tif" or ".tiff" or ".webp" or ".heic";

    /// A picture file onto the slide, at a point on it when it was dropped there.
    async Task<bool> InsertPictureFile(string path, Vector2? at)
    {
        var extension = Path.GetExtension(path).TrimStart('.').ToLowerInvariant();
        if (extension is "png" or "jpg" or "jpeg" or "gif")
        {
            var bytes = await File.ReadAllBytesAsync(path);
            using var stream = new InMemoryRandomAccessStream();
            await stream.WriteAsync(bytes.AsBuffer());
            var decoder = await BitmapDecoder.CreateAsync(stream);
            return await InsertPictureBytes(bytes, extension, decoder.OrientedPixelWidth, decoder.OrientedPixelHeight, Path.GetFileNameWithoutExtension(path), at);
        }
        var file = await StorageFile.GetFileFromPathAsync(path);
        using var opened = await file.OpenReadAsync();
        return await InsertPictureStream(opened, Path.GetFileNameWithoutExtension(path), at);
    }

    /// Any picture Windows can read, as a PNG.
    async Task<bool> InsertPictureStream(IRandomAccessStream stream, string name, Vector2? at)
    {
        var decoder = await BitmapDecoder.CreateAsync(stream);
        using var bitmap = await decoder.GetSoftwareBitmapAsync(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied);
        using var output = new InMemoryRandomAccessStream();
        var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, output);
        encoder.SetSoftwareBitmap(bitmap);
        await encoder.FlushAsync();
        var bytes = new byte[output.Size];
        using var reader = new DataReader(output.GetInputStreamAt(0));
        await reader.LoadAsync((uint)output.Size);
        reader.ReadBytes(bytes);
        return await InsertPictureBytes(bytes, "png", (uint)bitmap.PixelWidth, (uint)bitmap.PixelHeight, name, at);
    }

    async Task<bool> InsertPictureBytes(byte[] bytes, string extension, uint width, uint height, string name, Vector2? at)
    {
        var arguments = new JsonObject { ["ext"] = extension, ["w"] = (double)width, ["h"] = (double)height, ["name"] = name };
        if (at is Vector2 point) arguments["at"] = new JsonObject { ["x"] = (double)point.X, ["y"] = (double)point.Y };
        var result = await engine.Call("insertPicture", arguments, bytes);
        await Report(result);
        return result.Ok;
    }

    // MARK: - Dropping files

    void AcceptDrops()
    {
        Root.AllowDrop = true;
        Root.DragOver += (_, e) =>
        {
            if (e.DataView.Contains(StandardDataFormats.StorageItems)) e.AcceptedOperation = DataPackageOperation.Copy;
        };
        Root.Drop += async (_, e) =>
        {
            if (!e.DataView.Contains(StandardDataFormats.StorageItems)) return;
            var deferral = e.GetDeferral();
            var where = e.GetPosition(canvas);
            var items = await e.DataView.GetStorageItemsAsync();
            deferral.Complete();
            var files = items.OfType<StorageFile>().Select(file => file.Path).ToList();
            var presentation = files.FirstOrDefault(path => OpenTypes.Contains(Path.GetExtension(path).ToLowerInvariant()));
            if (presentation != null)
            {
                if (await ConfirmDiscard()) await Open(presentation);
                return;
            }
            var inside = where.X >= 0 && where.Y >= 0 && where.X <= canvas.ActualWidth && where.Y <= canvas.ActualHeight;
            var offset = 0f;
            foreach (var path in files.Where(IsPicture))
            {
                try
                {
                    await InsertPictureFile(path, inside ? canvas.SlidePoint(where) + new Vector2(offset) : null);
                }
                catch (Exception error)
                {
                    await Report(new EngineResult { Error = error.Message });
                }
                offset += 16;
            }
        };
    }
}
