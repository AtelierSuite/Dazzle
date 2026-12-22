#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// Outlines for DrawingML's preset shapes.
public enum PresetGeometry {
    /// Whether the preset is a line rather than an area, so is never filled.
    public static func isOpen(_ name: String) -> Bool {
        name == "line" || name == "arc" || name.hasSuffix("Connector1") || name.hasSuffix("Connector2")
            || name.hasSuffix("Connector3") || name.hasSuffix("Connector4") || name.hasSuffix("Connector5")
            || name == "leftBracket" || name == "rightBracket" || name == "leftBrace" || name == "rightBrace"
            || name == "bracketPair" || name == "bracePair" || PresetShapeDefinition.named(name)?.isOpen == true
    }

    /// A part of a preset filled darker or lighter than the rest, such as a
    /// cube's sides: filled with the shape's fill, then `tone` over it.
    public struct Shade {
        public enum Tone: Sendable {
            case darken, darkenLess, lighten, lightenLess

            /// The colour laid over the fill: white when lightening, and how opaque.
            public var isLighter: Bool { self == .lighten || self == .lightenLess }
            public var opacity: CGFloat { self == .darken || self == .lighten ? 0.4 : 0.2 }
        }

        public var path: CGPath
        public var tone: Tone
    }

    /// A preset's outline: what is filled, what is stroked (which may hold
    /// lines drawn over the fill, or leave out parts that are only filled),
    /// and its shaded parts.
    public struct Outline {
        public var fill: CGPath
        public var stroke: CGPath
        public var shades: [Shade] = []
    }

    public static func outline(_ name: String, adjustments: [String: Int], in rect: CGRect) -> Outline {
        if ["wedgeRectCallout", "wedgeRoundRectCallout", "wedgeEllipseCallout"].contains(name) {
            let x = CGFloat(adjustments["adj1"] ?? -20833) / 50000
            let y = CGFloat(adjustments["adj2"] ?? 62500) / 50000
            if name == "wedgeEllipseCallout" ? hypot(x, y) <= 1 : max(abs(x), abs(y)) <= 1 {
                let body = name == "wedgeEllipseCallout" ? "ellipse" : name == "wedgeRoundRectCallout" ? "roundRect" : "rect"
                return outline(body, adjustments: ["adj": adjustments["adj3"] ?? 16667], in: rect)
            }
        }
        guard let definition = PresetShapeDefinition.named(name) else {
            let path = CGMutablePath()
            path.addRect(rect)
            return Outline(fill: path, stroke: path)
        }
        let fill = CGMutablePath()
        let stroke = CGMutablePath()
        var shades: [Shade] = []
        for (path, outline) in definition.draw(adjustments: adjustments, in: rect) {
            switch path.fill {
            case .norm: fill.addPath(outline)
            case .none: break
            case .darken: shades.append(Shade(path: outline, tone: .darken))
            case .darkenLess: shades.append(Shade(path: outline, tone: .darkenLess))
            case .lighten: shades.append(Shade(path: outline, tone: .lighten))
            case .lightenLess: shades.append(Shade(path: outline, tone: .lightenLess))
            }
            if path.isStroked { stroke.addPath(outline) }
        }
        #if canImport(CoreGraphics)
        if name == "cloudCallout" {
            let body = fill.normalized(using: .winding)
            let border = CGMutablePath()
            border.addPath(body)
            if let details = detailPath(name, adjustments: adjustments, in: rect) { border.addPath(details) }
            return Outline(fill: body, stroke: border)
        }
        #endif
        // A line has nothing filled; its outline is what is stroked.
        return Outline(fill: definition.isOpen ? stroke : fill, stroke: stroke, shades: shades)
    }

    /// Where connectors meet a preset drawn in `rect`, in the order a
    /// connector counts them, and the angle each is left at, in degrees
    /// clockwise from rightwards. A preset that names none has one in the
    /// middle of each side, as a rectangle does.
    public static func connectionSites(_ name: String?, adjustments: [String: Int], in rect: CGRect) -> [(point: CGPoint, angle: CGFloat)] {
        if let name, let sites = PresetShapeDefinition.named(name)?.connectionSites(adjustments: adjustments, in: rect),
           !sites.isEmpty {
            return sites
        }
        return [
            (CGPoint(x: rect.midX, y: rect.minY), 270), (CGPoint(x: rect.minX, y: rect.midY), 180),
            (CGPoint(x: rect.midX, y: rect.maxY), 90), (CGPoint(x: rect.maxX, y: rect.midY), 0),
        ]
    }

    /// The area the preset fills (for a line, the line itself).
    public static func path(_ name: String, adjustments: [String: Int], in rect: CGRect) -> CGPath {
        outline(name, adjustments: adjustments, in: rect).fill
    }

    public static func detailPath(_ name: String, adjustments: [String: Int], in rect: CGRect) -> CGPath? {
        guard ["ellipseRibbon", "cloud", "cloudCallout"].contains(name),
              var definition = PresetShapeDefinition.named(name),
              var details = definition.paths.last, details.fill == .none else { return nil }
        if let end = details.commands.lastIndex(where: { if case .close = $0 { return true }; return false }) {
            details.commands.removeFirst(end + 1)
        }
        definition.paths = [details]
        return definition.draw(adjustments: adjustments, in: rect).first?.outline
    }

    public static func textRect(_ name: String, adjustments: [String: Int], in rect: CGRect) -> CGRect {
        PresetShapeDefinition.named(name)?.textRect(adjustments: adjustments, in: rect) ?? rect
    }

    /// DrawingML's `arcTo`, in a path space `scale` maps to points. Its
    /// angles (60000ths of a degree) are where the radius points, not the
    /// ellipse's parameter, so they are converted before drawing.
    @discardableResult
    static func arcTo(
        _ path: CGMutablePath, from current: CGPoint, wR: CGFloat, hR: CGFloat, start: CGFloat, sweep: CGFloat, scale: CGSize
    ) -> CGPoint {
        let fullTurn = 2 * CGFloat.pi
        let startAngle = start / 60_000 * .pi / 180
        let sweepAngle = sweep / 60_000 * .pi / 180
        func parameter(_ angle: CGFloat) -> CGFloat { atan2(wR * sin(angle), hR * cos(angle)) }
        let turns = (abs(sweepAngle) / fullTurn).rounded(.down)
        let rest = abs(sweepAngle) - turns * fullTurn
        var delta: CGFloat = 0
        if rest > 0.000_001 {
            delta = parameter(startAngle + (sweepAngle < 0 ? -rest : rest)) - parameter(startAngle)
            delta = delta.truncatingRemainder(dividingBy: fullTurn)
            if sweepAngle > 0, delta < 0 { delta += fullTurn }
            if sweepAngle < 0, delta > 0 { delta -= fullTurn }
        }
        delta += (sweepAngle < 0 ? -turns : turns) * fullTurn
        let t0 = parameter(startAngle)
        let t1 = t0 + delta
        let rx = max(wR * scale.width, 0.001)
        let ry = max(hR * scale.height, 0.001)
        let centre = CGPoint(x: current.x - rx * cos(t0), y: current.y - ry * sin(t0))
        let transform = CGAffineTransform(translationX: centre.x, y: centre.y).scaledBy(x: rx, y: ry)
        path.addArc(center: .zero, radius: 1, startAngle: t0, endAngle: t1, clockwise: delta < 0, transform: transform)
        return CGPoint(x: centre.x + rx * cos(t1), y: centre.y + ry * sin(t1))
    }

    /// A freeform outline, scaled from its own coordinate space to `rect`.
    public static func path(_ paths: [ShapeGeometry.CustomPath], in rect: CGRect) -> (fill: CGPath, stroke: CGPath) {
        let fill = CGMutablePath()
        let stroke = CGMutablePath()
        for custom in paths {
            let scaleX = custom.width > 0 ? rect.width / custom.width : 1
            let scaleY = custom.height > 0 ? rect.height / custom.height : 1
            let path = CGMutablePath()
            var current = CGPoint.zero
            func map(_ px: Double, _ py: Double) -> CGPoint {
                CGPoint(x: rect.minX + px * scaleX, y: rect.minY + py * scaleY)
            }
            for command in custom.commands {
                switch command {
                case .move(let px, let py):
                    current = map(px, py)
                    path.move(to: current)
                case .line(let px, let py):
                    current = map(px, py)
                    path.addLine(to: current)
                case .cubic(let x1, let y1, let x2, let y2, let x3, let y3):
                    current = map(x3, y3)
                    path.addCurve(to: current, control1: map(x1, y1), control2: map(x2, y2))
                case .quadratic(let x1, let y1, let x2, let y2):
                    current = map(x2, y2)
                    path.addQuadCurve(to: current, control: map(x1, y1))
                case .arc(let widthRadius, let heightRadius, let start, let sweep):
                    let rx = widthRadius * scaleX
                    let ry = heightRadius * scaleY
                    let startRadians = start * .pi / 180
                    let endRadians = (start + sweep) * .pi / 180
                    let center = CGPoint(x: current.x - rx * cos(startRadians), y: current.y - ry * sin(startRadians))
                    let transform = CGAffineTransform(translationX: center.x, y: center.y).scaledBy(x: max(rx, 0.001), y: max(ry, 0.001))
                    if path.isEmpty { path.move(to: current) }
                    path.addArc(
                        center: .zero, radius: 1, startAngle: startRadians, endAngle: endRadians,
                        clockwise: sweep < 0, transform: transform
                    )
                    current = CGPoint(x: center.x + rx * cos(endRadians), y: center.y + ry * sin(endRadians))
                case .close:
                    path.closeSubpath()
                }
            }
            if custom.isFilled { fill.addPath(path) }
            if custom.isStroked { stroke.addPath(path) }
        }
        return (fill, stroke)
    }
}
