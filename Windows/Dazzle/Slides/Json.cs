using System.Globalization;
using System.Text.Json;
using Windows.Foundation;
using Windows.UI;

namespace Dazzle.Slides;

/// Reading the engine's JSON.
static class Json
{
    public static bool Has(this JsonElement e, string name) =>
        e.ValueKind == JsonValueKind.Object && e.TryGetProperty(name, out var value) && value.ValueKind != JsonValueKind.Null;

    public static JsonElement? Get(this JsonElement e, string name) =>
        e.ValueKind == JsonValueKind.Object && e.TryGetProperty(name, out var value) && value.ValueKind != JsonValueKind.Null ? value : null;

    public static float Num(this JsonElement e, string name, float fallback = 0) =>
        e.Get(name) is JsonElement value && value.ValueKind == JsonValueKind.Number ? (float)value.GetDouble() : fallback;

    public static string? Str(this JsonElement e, string name) =>
        e.Get(name) is JsonElement value && value.ValueKind == JsonValueKind.String ? value.GetString() : null;

    public static bool Flag(this JsonElement e, string name) => e.Get(name) is JsonElement value && value.ValueKind == JsonValueKind.True;

    public static IEnumerable<JsonElement> Items(this JsonElement e, string name) =>
        e.Get(name) is JsonElement value && value.ValueKind == JsonValueKind.Array ? value.EnumerateArray() : Enumerable.Empty<JsonElement>();

    public static Rect Box(this JsonElement e) => new(e.Num("x"), e.Num("y"), Math.Max(e.Num("w"), 0), Math.Max(e.Num("h"), 0));

    /// `#rgb`, `#rrggbb` or `rgba(r,g,b,a)`.
    public static Color Color(string? css)
    {
        if (string.IsNullOrEmpty(css)) return Microsoft.UI.Colors.Black;
        if (css[0] == '#')
        {
            var hex = css[1..];
            if (hex.Length == 3) hex = string.Concat(hex.Select(c => $"{c}{c}"));
            if (hex.Length >= 6 && uint.TryParse(hex[..6], NumberStyles.HexNumber, CultureInfo.InvariantCulture, out var value))
            {
                return Windows.UI.Color.FromArgb(255, (byte)(value >> 16), (byte)(value >> 8), (byte)value);
            }
            return Microsoft.UI.Colors.Black;
        }
        var open = css.IndexOf('(');
        var close = css.IndexOf(')');
        if (open < 0 || close < open) return Microsoft.UI.Colors.Black;
        var parts = css[(open + 1)..close].Split(',');
        double Part(int index, double fallback) =>
            index < parts.Length && double.TryParse(parts[index], NumberStyles.Float, CultureInfo.InvariantCulture, out var number) ? number : fallback;
        return Windows.UI.Color.FromArgb(
            (byte)Math.Round(Math.Clamp(Part(3, 1), 0, 1) * 255), (byte)Math.Clamp(Part(0, 0), 0, 255),
            (byte)Math.Clamp(Part(1, 0), 0, 255), (byte)Math.Clamp(Part(2, 0), 0, 255));
    }
}
