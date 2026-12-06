using System.Numerics;
using System.Text.Json;

namespace Dazzle.Slides;

/// Where the letters of text laid out flat land on a WordArt warp's paths
/// (`body.warp`): the counterpart of Web/app/warp.js.
sealed class TextWarp
{
    sealed class Guide
    {
        public readonly List<Vector2> Points = new();
        public readonly List<float> Distances = new();
        public float Length;

        public Guide(JsonElement flat)
        {
            var values = flat.EnumerateArray().Select(value => (float)value.GetDouble()).ToArray();
            for (var index = 0; index + 1 < values.Length; index += 2)
            {
                var point = new Vector2(values[index], values[index + 1]);
                if (Points.Count > 0) Length += Vector2.Distance(point, Points[^1]);
                Points.Add(point);
                Distances.Add(Length);
            }
        }

        /// The point a fraction of the way along, and which way the path runs there.
        public (Vector2 At, Vector2 Along) Position(float fraction)
        {
            if (Points.Count < 2 || Length <= 0) return (Points.Count > 0 ? Points[0] : Vector2.Zero, Vector2.UnitX);
            var distance = fraction * Length;
            int low = 0, high = Distances.Count - 1;
            while (high - low > 1)
            {
                var middle = (low + high) / 2;
                if (Distances[middle] <= distance) low = middle;
                else high = middle;
            }
            while (low > 0 && Distances[low + 1] - Distances[low] <= 0) low--;
            var span = Distances[low + 1] - Distances[low];
            if (span <= 0) return (Points[low], Vector2.UnitX);
            var along = (Points[low + 1] - Points[low]) / span;
            return (Points[low] + along * (distance - Distances[low]), along);
        }
    }

    sealed record Band(Guide? Top, Guide? Bottom, Guide? Along, bool Out);

    public readonly record struct Place(int Band, float Top, float Height, float Baseline);

    readonly List<Band> bands;

    public TextWarp(JsonElement warp)
    {
        bands = warp.EnumerateArray().Select(band => band.Get("along") is JsonElement along
            ? new Band(null, null, new Guide(along), band.Flag("out"))
            : new Band(new Guide(band.Get("top") ?? default), new Guide(band.Get("bottom") ?? default), null, false)).ToList();
    }

    public bool IsEmpty => bands.Count == 0;

    public int BandForLine(int index, int count) =>
        count == 0 || bands.Count == 0 ? 0 : Math.Min(index * bands.Count / count, bands.Count - 1);

    /// Letters that would stand out of the box hang from the path by their tops.
    public Place Placement(int band, float top, float bottom, float baseline)
    {
        var found = bands[Math.Clamp(band, 0, bands.Count - 1)];
        return new Place(band, top, Math.Max(bottom - top, 0.01f), found.Along != null && found.Out ? top : baseline);
    }

    Vector2 Point(Place place, float x, float lineWidth, float y)
    {
        var fraction = lineWidth > 0 ? x / lineWidth : 0.5f;
        var band = bands[Math.Clamp(place.Band, 0, bands.Count - 1)];
        if (band.Along != null)
        {
            var (at, along) = band.Along.Position(fraction);
            var below = y - place.Baseline;
            return new Vector2(at.X - along.Y * below, at.Y + along.X * below);
        }
        var v = place.Height > 0 ? (y - place.Top) / place.Height : 0;
        var upper = band.Top!.Position(fraction).At;
        var lower = band.Bottom!.Position(fraction).At;
        return upper + (lower - upper) * v;
    }

    /// Takes a letter from its own space (its origin on the baseline where it starts, y upwards)
    /// to where it lands: it runs from `start` to `end` along a line `lineWidth` long.
    public Matrix3x2 Letter(Place place, float start, float end, float lineWidth, float baseline, float ascent)
    {
        var band = bands[Math.Clamp(place.Band, 0, bands.Count - 1)];
        if (band.Along != null)
        {
            var width = end - start;
            var scale = lineWidth > band.Along.Length && lineWidth > 0 ? band.Along.Length / lineWidth : 1;
            var (_, along) = band.Along.Position(lineWidth > 0 ? (start + width / 2) / lineWidth : 0.5f);
            var foot = Point(place, start + width / 2, lineWidth, baseline);
            return new Matrix3x2(along.X * scale, along.Y * scale, along.Y * scale, -along.X * scale,
                foot.X - along.X * scale * width / 2, foot.Y - along.Y * scale * width / 2);
        }
        var across = Math.Max(end - start, 0.01f);
        var rise = Math.Max(ascent, 0.01f);
        var middle = start + across / 2;
        var origin = Point(place, start, lineWidth, baseline);
        var right = Point(place, start + across, lineWidth, baseline);
        var bottom = Point(place, middle, lineWidth, baseline);
        var head = Point(place, middle, lineWidth, baseline - rise);
        return new Matrix3x2((right.X - origin.X) / across, (right.Y - origin.Y) / across,
            (head.X - bottom.X) / rise, (head.Y - bottom.Y) / rise, origin.X, origin.Y);
    }
}
