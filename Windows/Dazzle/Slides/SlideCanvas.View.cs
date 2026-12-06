using System.Diagnostics;
using System.Numerics;
using System.Text.Json;
using Microsoft.Graphics.Canvas;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;
using Windows.System;

namespace Dazzle.Slides;

public sealed partial class SlideCanvas
{
    const double MinimumZoom = 0.1, MaximumZoom = 8;
    const float PreviewLimit = 4096;

    /// Where the view is heading: 0 fits the slide.
    double zoomGoal;
    Vector2 pan, panGoal;
    /// The point of the view a zoom keeps still, and the slide point under it.
    Vector2? anchorView;
    Vector2 anchorSlide;
    bool animating;
    long lastTick, lastMove;
    /// The slide as a picture, drawn while the view moves.
    CanvasRenderTarget? snapshot;
    readonly DispatcherTimer settle = new() { Interval = TimeSpan.FromMilliseconds(140) };

    Vector2 Viewport => new((float)canvas.ActualWidth, (float)canvas.ActualHeight);

    float FitScale(float width, float height) =>
        Math.Max(Math.Min((Viewport.X - Margin * 2) / width, (Viewport.Y - Margin * 2) / height), 0.05f);

    Vector2 SlideSize => scene is JsonElement slide ? new Vector2(slide.Num("w"), slide.Num("h")) : Vector2.Zero;

    Vector2 Clamped(Vector2 offset, float atScale)
    {
        var size = SlideSize * atScale;
        var limit = Vector2.Max((size + new Vector2(Margin * 2) - Viewport) / 2, Vector2.Zero);
        return Vector2.Clamp(offset, -limit, limit);
    }

    bool Moving => animating || Stopwatch.GetElapsedTime(lastMove) < settle.Interval;

    void StartMoving()
    {
        lastMove = Stopwatch.GetTimestamp();
        settle.Stop();
        settle.Start();
        if (animating) return;
        animating = true;
        lastTick = Stopwatch.GetTimestamp();
        CompositionTarget.Rendering += Tick;
    }

    void Tick(object? sender, object e)
    {
        var now = Stopwatch.GetTimestamp();
        var ease = 1 - MathF.Exp(-(float)Stopwatch.GetElapsedTime(lastTick, now).TotalSeconds * 22);
        lastTick = now;
        var size = SlideSize;
        if (size.X <= 0 || size.Y <= 0)
        {
            StopMoving();
            return;
        }
        var target = zoomGoal > 0 ? (float)zoomGoal : FitScale(size.X, size.Y);
        var next = scale + (target - scale) * ease;
        var zoomed = Math.Abs(target - next) <= target * 0.001f;
        if (zoomed) next = target;
        if (Math.Abs(next - scale) > 0)
        {
            Zoom = zoomed ? zoomGoal : next;
            if (anchorView is Vector2 held)
            {
                // The slide point under the pointer stays under it.
                var centre = (Viewport - size * next) / 2;
                pan = panGoal = Clamped(held - anchorSlide * next - centre, next);
            }
        }
        if (anchorView == null || zoomed)
        {
            if (zoomGoal == 0) panGoal = Vector2.Zero;
            panGoal = Clamped(panGoal, next);
            pan += (panGoal - pan) * ease;
            if (Vector2.Distance(pan, panGoal) < 0.25f) pan = panGoal;
        }
        scale = next;
        canvas.Invalidate();
        if (zoomed && pan == panGoal)
        {
            anchorView = null;
            StopMoving();
            ZoomChanged?.Invoke();
        }
    }

    void StopMoving()
    {
        if (!animating) return;
        animating = false;
        CompositionTarget.Rendering -= Tick;
    }

    /// Zooms to a scale, or to fit with 0, keeping the middle of the view still.
    public void SetZoom(double zoom)
    {
        EndText();
        zoomGoal = zoom <= 0 ? 0 : Math.Clamp(zoom, MinimumZoom, MaximumZoom);
        Hold(Viewport / 2);
        StartMoving();
    }

    public void ZoomBy(double factor) => SetZoom((zoomGoal > 0 ? zoomGoal : scale) * factor);

    /// A point of this control, on the slide.
    public Vector2 SlidePoint(Point point) => ToSlide(point);

    void Hold(Vector2 point)
    {
        anchorView = point;
        anchorSlide = (point - origin) / scale;
    }

    void OnWheel(object sender, PointerRoutedEventArgs e)
    {
        var point = e.GetCurrentPoint(canvas);
        var delta = point.Properties.MouseWheelDelta;
        if (delta == 0 || scene == null) return;
        EndText();
        if (e.KeyModifiers.HasFlag(VirtualKeyModifiers.Control))
        {
            var from = zoomGoal > 0 ? zoomGoal : scale;
            zoomGoal = Math.Clamp(from * Math.Pow(1.2, delta / 120.0), MinimumZoom, MaximumZoom);
            Hold(new Vector2((float)point.Position.X, (float)point.Position.Y));
        }
        else
        {
            anchorView = null;
            if (zoomGoal == 0 && Zoom == 0) return;
            var across = point.Properties.IsHorizontalMouseWheel || e.KeyModifiers.HasFlag(VirtualKeyModifiers.Shift);
            var step = delta * 0.6f;
            // A sideways wheel turns the other way round from an upright one.
            panGoal = Clamped(panGoal + (across ? new Vector2(point.Properties.IsHorizontalMouseWheel ? -step : step, 0) : new Vector2(0, step)), scale);
        }
        StartMoving();
        e.Handled = true;
    }

    /// The slide's picture for a moving view, as sharp as the view was when it began to move.
    CanvasRenderTarget? Preview(Vector2 size)
    {
        if (snapshot != null || recording == null) return snapshot;
        var density = canvas.Dpi / 96;
        var sharpness = Math.Min(scale * density * 1.5f, PreviewLimit / Math.Max(size.X, size.Y));
        try
        {
            snapshot = new CanvasRenderTarget(canvas, size.X * sharpness, size.Y * sharpness, 96);
            using var session = snapshot.CreateDrawingSession();
            session.Clear(Microsoft.UI.Colors.Transparent);
            session.Transform = Matrix3x2.CreateScale(sharpness);
            session.DrawImage(recording);
        }
        catch
        {
            snapshot = null;
        }
        return snapshot;
    }

    void DropPreview()
    {
        snapshot?.Dispose();
        snapshot = null;
    }
}
