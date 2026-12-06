using System.Text.Json;
using Dazzle.Engine;
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Text;

namespace Dazzle.Slides;

/// The typefaces the open presentation carries, written out as font files:
/// DirectWrite takes a family from a file named by its whole path.
static class EmbeddedFonts
{
    static readonly Dictionary<string, List<(bool Bold, bool Italic, string Address)>> faces = new(StringComparer.OrdinalIgnoreCase);
    static readonly string root = Path.Combine(Path.GetTempPath(), "Dazzle", "fonts");
    static int generation;

    public static async Task Load(EngineClient engine)
    {
        faces.Clear();
        var result = await engine.Call("fonts", null, quiet: true);
        if (!result.Ok || result.Payload is not byte[] bundle || result.Result.ValueKind != JsonValueKind.Array || result.Result.GetArrayLength() == 0) return;
        var name = $"{Environment.ProcessId}-{++generation}";
        try
        {
            Sweep();
            var folder = Path.Combine(root, name);
            Directory.CreateDirectory(folder);
            var index = 0;
            foreach (var entry in result.Result.EnumerateArray())
            {
                int offset = (int)entry.Num("offset"), length = (int)entry.Num("length");
                if (entry.Str("family") is not string family || offset < 0 || length <= 0 || offset + length > bundle.Length) continue;
                var file = Path.Combine(folder, $"{index++}.ttf");
                await File.WriteAllBytesAsync(file, bundle.AsSpan(offset, length).ToArray());
                var address = $"{file}#{family}";
                if (!Opens(address)) continue;
                if (!faces.TryGetValue(family, out var list)) faces[family] = list = new();
                list.Add((entry.Flag("bold"), entry.Flag("italic"), address));
            }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            // Nowhere to write them: the text falls back to the device's fonts.
        }
    }

    /// Whether DirectWrite reads the file and finds the family in it; setting text in one it can't would fail.
    static bool Opens(string address)
    {
        try
        {
            using var format = new CanvasTextFormat { FontFamily = address };
            using var layout = new CanvasTextLayout(CanvasDevice.GetSharedDevice(), "a", format, 100, 0);
            return true;
        }
        catch (Exception)
        {
            return false;
        }
    }

    /// The file and family to set text in, when the presentation carries the typeface.
    public static string? Address(string family, bool bold, bool italic)
    {
        if (!faces.TryGetValue(family, out var list) || list.Count == 0) return null;
        return list.OrderBy(face => (face.Bold == bold ? 0 : 2) + (face.Italic == italic ? 0 : 1)).First().Address;
    }

    /// Font files left by presentations no longer open, here or in an earlier run.
    static void Sweep()
    {
        if (!Directory.Exists(root)) return;
        foreach (var folder in Directory.GetDirectories(root))
        {
            try
            {
                Directory.Delete(folder, true);
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException)
            {
            }
        }
    }
}
