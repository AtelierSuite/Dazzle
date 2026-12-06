using System.Globalization;
using System.Numerics;
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Geometry;

namespace Dazzle.Slides;

/// The outlines the engine writes as SVG path data (M, L, H, V, Q, C and Z, absolute), as geometry.
static class SvgPath
{
    public static CanvasGeometry Geometry(ICanvasResourceCreator creator, string data, bool evenOdd = true)
    {
        using var builder = new CanvasPathBuilder(creator);
        builder.SetFilledRegionDetermination(evenOdd ? CanvasFilledRegionDetermination.Alternate : CanvasFilledRegionDetermination.Winding);
        var index = 0;
        var open = false;
        var current = Vector2.Zero;
        var start = Vector2.Zero;
        var command = ' ';

        void Skip()
        {
            while (index < data.Length && (data[index] == ' ' || data[index] == ',' || data[index] == '\n')) index++;
        }
        bool MoreNumbers()
        {
            Skip();
            return index < data.Length && (char.IsDigit(data[index]) || data[index] == '-' || data[index] == '.' || data[index] == '+');
        }
        float Number()
        {
            Skip();
            var from = index;
            if (index < data.Length && (data[index] == '-' || data[index] == '+')) index++;
            while (index < data.Length && (char.IsDigit(data[index]) || data[index] == '.')) index++;
            if (index < data.Length && (data[index] == 'e' || data[index] == 'E'))
            {
                index++;
                if (index < data.Length && (data[index] == '-' || data[index] == '+')) index++;
                while (index < data.Length && char.IsDigit(data[index])) index++;
            }
            return float.TryParse(data.AsSpan(from, index - from), NumberStyles.Float, CultureInfo.InvariantCulture, out var value) ? value : 0;
        }
        Vector2 Point() => new(Number(), Number());
        void Begin(Vector2 at)
        {
            if (open) builder.EndFigure(CanvasFigureLoop.Open);
            builder.BeginFigure(at);
            open = true;
            current = start = at;
        }
        void Ensure()
        {
            if (!open) Begin(current);
        }

        while (true)
        {
            Skip();
            if (index >= data.Length) break;
            if (char.IsLetter(data[index])) command = data[index++];
            else if (!MoreNumbers()) { index++; continue; }
            switch (command)
            {
                case 'M':
                    Begin(Point());
                    command = 'L';
                    break;
                case 'L':
                    Ensure();
                    builder.AddLine(current = Point());
                    break;
                case 'H':
                    Ensure();
                    builder.AddLine(current = new Vector2(Number(), current.Y));
                    break;
                case 'V':
                    Ensure();
                    builder.AddLine(current = new Vector2(current.X, Number()));
                    break;
                case 'Q':
                {
                    Ensure();
                    var control = Point();
                    builder.AddQuadraticBezier(control, current = Point());
                    break;
                }
                case 'C':
                {
                    Ensure();
                    var first = Point();
                    var second = Point();
                    builder.AddCubicBezier(first, second, current = Point());
                    break;
                }
                case 'Z':
                case 'z':
                    if (open) builder.EndFigure(CanvasFigureLoop.Closed);
                    open = false;
                    current = start;
                    command = ' ';
                    break;
                default:
                    if (MoreNumbers()) Number();
                    break;
            }
        }
        if (open) builder.EndFigure(CanvasFigureLoop.Open);
        return CanvasGeometry.CreatePath(builder);
    }
}
