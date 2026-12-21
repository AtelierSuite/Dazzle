using System.Numerics;
using System.Runtime.InteropServices.WindowsRuntime;
using Windows.Foundation;
using Windows.Storage.Streams;
using System.Text.Json;
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Geometry;
using Microsoft.Graphics.Canvas.Text;
using Microsoft.UI.Text;
using Windows.Graphics.DirectX;
using Windows.UI;
using Windows.UI.Text;

namespace Dazzle.Slides;

static class MetafilePainter
{
    public static async Task<CanvasBitmap> Render(JsonElement drawing, byte[]? pixels)
    {
        var device = CanvasDevice.GetSharedDevice();
        var images = new Dictionary<int, CanvasBitmap>();
        try
        {
            foreach (var item in drawing.Items("marks"))
            {
                if (pixels == null || item.Get("length") is not JsonElement length) continue;
                int start = item.GetProperty("offset").GetInt32();
                using var stream = new InMemoryRandomAccessStream();
                await stream.WriteAsync(pixels.AsBuffer(start, length.GetInt32()));
                stream.Seek(0);
                try
                {
                    images[start] = await CanvasBitmap.LoadAsync(device, stream, 96);
                }
                catch (Exception)
                {
                    // A damaged image should not hide the surrounding artwork.
                }
            }
            return Draw(device, drawing, pixels, images);
        }
        finally
        {
            foreach (var bitmap in images.Values) bitmap.Dispose();
        }
    }

    sealed class Clips : List<CanvasGeometry>, IDisposable
    {
        public void Dispose()
        {
            foreach (var region in this) region.Dispose();
        }
    }

    static CanvasBitmap Draw(CanvasDevice device, JsonElement drawing, byte[]? pixels, Dictionary<int, CanvasBitmap> images)
    {
        float w = drawing.Num("w"), h = drawing.Num("h"), scale = 2048 / Math.Max(w, h);
        var target = new CanvasRenderTarget(device, Math.Max(1, w * scale), Math.Max(1, h * scale), 96);
        using var session = target.CreateDrawingSession();
        session.Clear(Microsoft.UI.Colors.Transparent);
        var view = Matrix3x2.CreateTranslation(-drawing.Num("x"), -drawing.Num("y")) * Matrix3x2.CreateScale(scale);
        using var frame = CanvasGeometry.CreateRectangle(device, drawing.Num("x"), drawing.Num("y"), w, h);
        using var clips = new Clips();
        foreach (var region in drawing.Items("clips"))
        {
            using var path = new CanvasPathBuilder(device);
            path.SetFilledRegionDetermination(region.Flag("evenOdd") ? CanvasFilledRegionDetermination.Alternate : CanvasFilledRegionDetermination.Winding);
            foreach (var contour in region.Items("contours"))
            {
                var points = contour.EnumerateArray().Select(n => n.GetSingle()).ToArray();
                if (points.Length < 4) continue;
                path.BeginFigure(points[0], points[1]);
                for (int i = 2; i < points.Length; i += 2) path.AddLine(points[i], points[i + 1]);
                path.EndFigure(CanvasFigureLoop.Closed);
            }
            int index = (int)region.Num("parent", -1);
            var parent = index >= 0 ? clips[index] : frame;
            using var shape = CanvasGeometry.CreatePath(path);
            var mode = (int)region.Num("mode");
            var operation = mode switch
            {
                2 => CanvasGeometryCombine.Union,
                3 => CanvasGeometryCombine.Xor,
                4 or 5 => CanvasGeometryCombine.Exclude,
                _ => CanvasGeometryCombine.Intersect
            };
            clips.Add(mode == 5 ? shape.CombineWith(parent, Matrix3x2.Identity, operation)
                      : (mode == 0 ? frame : parent).CombineWith(shape, Matrix3x2.Identity, operation));
        }
        foreach (var item in drawing.Items("marks"))
        {
            session.Transform = view;
            using var layer = item.Has("clip") ? session.CreateLayer(1, clips[(int)item.Num("clip")]) : null;
            float opacity = item.Num("opacity", 1);
            Color Paint(string name)
            {
                int rgb = (int)item.Num(name);
                return Color.FromArgb((byte)(opacity * 255), (byte)(rgb >> 16), (byte)(rgb >> 8), (byte)rgb);
            }
            if (item.Get("offset") is JsonElement offset && pixels != null)
            {
                int width = (int)item.Num("w"), height = (int)item.Num("h");
                int start = offset.GetInt32();
                var m = item.Items("matrix").Select(n => n.GetSingle()).ToArray();
                var placement = new Matrix3x2(m[0], m[1], m[2], m[3], m[4], m[5]) * view;
                if (item.Has("length"))
                {
                    if (!images.TryGetValue(start, out var decoded)) continue;
                    var crop = item.Items("crop").Select(n => n.GetDouble()).ToArray();
                    session.Transform = placement;
                    session.DrawImage(decoded, new Rect(0, 0, 1, 1), new Rect(crop[0], crop[1], crop[2], crop[3]), opacity, CanvasImageInterpolation.NearestNeighbor);
                    continue;
                }
                var bytes = new byte[width * height * 4];
                for (int i = 0; i < bytes.Length; i += 4)
                {
                    int j = start + i;
                    byte alpha = pixels[j + 3];
                    bytes[i] = (byte)(pixels[j + 2] * alpha / 255);
                    bytes[i + 1] = (byte)(pixels[j + 1] * alpha / 255);
                    bytes[i + 2] = (byte)(pixels[j] * alpha / 255);
                    bytes[i + 3] = alpha;
                }
                using var bitmap = CanvasBitmap.CreateFromBytes(device, bytes, width, height, DirectXPixelFormat.B8G8R8A8UIntNormalized);
                session.Transform = Matrix3x2.CreateScale(1f / width, 1f / height) * placement;
                session.DrawImage(bitmap, Vector2.Zero, bitmap.Bounds, opacity);
                continue;
            }
            var p = item.Items("points").Select(n => n.GetSingle()).ToArray();
            if (p.Length < 2) continue;
            if (item.Str("text") is string text)
            {
                using var format = new CanvasTextFormat
                {
                    FontFamily = item.Str("font") ?? "Arial", FontSize = item.Num("size"),
                    FontWeight = item.Flag("bold") ? FontWeights.Bold : FontWeights.Normal,
                    FontStyle = item.Flag("italic") ? FontStyle.Italic : FontStyle.Normal,
                    WordWrapping = CanvasWordWrapping.NoWrap,
                };
                using var layout = new CanvasTextLayout(device, text, format, 0, 0);
                var box = layout.LayoutBounds;
                int alignment = (int)item.Num("alignment");
                float x = (alignment & 6) switch { 6 => -(float)box.Width / 2, 2 => -(float)box.Width, _ => 0 };
                float y = (alignment & 24) switch { 24 => -(layout.LineMetrics.FirstOrDefault().Baseline), 8 => -(float)box.Height, _ => 0 };
                session.Transform = Matrix3x2.CreateRotation(item.Num("angle") * MathF.PI / 180)
                    * Matrix3x2.CreateTranslation(p[0], p[1]) * view;
                session.DrawTextLayout(layout, x, y, Paint("fill"));
                continue;
            }
            session.Transform = view;
            using var path = new CanvasPathBuilder(device);
            path.SetFilledRegionDetermination(item.Flag("evenOdd") ? CanvasFilledRegionDetermination.Alternate : CanvasFilledRegionDetermination.Winding);
            void Figure(float[] points)
            {
                path.BeginFigure(points[0], points[1]);
                for (int i = 2; i < points.Length; i += 2) path.AddLine(points[i], points[i + 1]);
                path.EndFigure(item.Flag("closed") ? CanvasFigureLoop.Closed : CanvasFigureLoop.Open);
            }
            Figure(p);
            foreach (var contour in item.Items("contours")) Figure(contour.EnumerateArray().Select(n => n.GetSingle()).ToArray());
            using var geometry = CanvasGeometry.CreatePath(path);
            if (item.Has("fill")) session.FillGeometry(geometry, Paint("fill"));
            if (item.Has("stroke")) session.DrawGeometry(geometry, Paint("stroke"), item.Num("width"));
        }
        return target;
    }
}
