using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.Media;

namespace Dazzle;

/// Icons the system's icon font has none for, as filled paths on a 16 by 16 grid.
public static class Icons
{
    public const string Navigator = "M1.5 3h13v10h-13zM2.5 4v8h3V4zM6.5 4v8h7V4z";
    public const string Inspector = "M1.5 3h13v10h-13zM2.5 4v8h7V4zM10.5 4v8h3V4z";
    public const string Notes = "M1.5 3h13v10h-13zM2.5 4v5h11V4zM2.5 10v2h11v-2z";
    public const string Shape = "M1.5 6h8v8h-8zM2.5 7v6h6V7zM10.5 2a4 4 0 0 1 0 8v-1a3 3 0 0 0 0-6a3 3 0 0 0-2.8 2h-1.05a4 4 0 0 1 3.85-3z";
    public const string TextBox = "M2 2h12v12H2zM3 3v10h10V3zM5 5h6v1.5h-1V6H8.5v4.5h1v1h-3v-1h1V6H6v.5H5z";

    public static Geometry Geometry(string data) => (Geometry)XamlBindingHelper.ConvertValue(typeof(Geometry), data);

    /// An icon from the system's font, for a single character, or one of the paths above.
    public static UIElement Element(string icon, double size = 16)
    {
        if (icon.Length == 1) return new FontIcon { Glyph = icon, FontSize = size };
        return new Viewbox { Width = size, Height = size, Child = new PathIcon { Data = Geometry(icon) } };
    }
}
