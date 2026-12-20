import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

public struct Metafile {
    struct Mark {
        var points: [CGPoint]
        var closed: Bool
        var fill: UInt32?
        var stroke: UInt32?
        var width: CGFloat
        var opacity: CGFloat = 1
    }

    private enum Tool {
        case brush(UInt32?)
        case pen(UInt32?, CGFloat)
    }

    private(set) var marks: [Mark] = []
    private var bounds = CGRect.zero
    private var brush: UInt32? = 0xffffff
    private var pen: UInt32? = 0
    private var width: CGFloat = 1
    private var current = CGPoint.zero
    private var tools: [Int: Tool] = [:]
    private var remaining = 200_000

    public init?(_ data: Data) {
        guard (18...32_000_000).contains(data.count) else { return nil }
        let bytes = [UInt8](data)
        func u16(_ i: Int) -> Int { Int(bytes[i]) | Int(bytes[i + 1]) << 8 }
        func s16(_ i: Int) -> Int { Int(Int16(bitPattern: UInt16(u16(i)))) }
        func word(_ i: Int) -> UInt32 { UInt32(u16(i)) | UInt32(u16(i + 2)) << 16 }
        func s32(_ i: Int) -> Int { Int(Int32(bitPattern: word(i))) }
        func color(_ i: Int) -> UInt32 { UInt32(bytes[i]) << 16 | UInt32(bytes[i + 1]) << 8 | UInt32(bytes[i + 2]) }
        let emf = bytes.count >= 88 && word(0) == 1 && word(40) == 0x464d4520
        let placeable = word(0) == 0x9ac6cdd7
        var offset = placeable ? 22 : 0
        if emf {
            bounds = CGRect(x: CGFloat(s32(8)), y: CGFloat(s32(12)), width: CGFloat(s32(16)) - CGFloat(s32(8)), height: CGFloat(s32(20)) - CGFloat(s32(12)))
        } else {
            guard bytes.count >= offset + 18, [1, 2].contains(u16(offset)), u16(offset + 2) == 9 else { return nil }
            if placeable { bounds = CGRect(x: s16(6), y: s16(8), width: s16(10) - s16(6), height: s16(12) - s16(8)) }
            offset += 18
        }
        var plusBrushes: [Int: UInt32] = [:]
        var next = 0
        var records = 0
        let header = emf ? 8 : 6
        while offset <= bytes.count - header && records < 100_000 && remaining > 0 {
            records += 1
            let count = s32(offset + (emf ? 4 : 0))
            guard count > 0, count <= bytes.count - offset else { return nil }
            let length = count * (emf ? 1 : 2)
            guard length >= header, length <= bytes.count - offset else { return nil }
            let kind = emf ? s32(offset) : u16(offset + 4)
            let p = offset + header
            offset += length
            let n = offset - p
            if kind == (emf ? 14 : 0) { break }
            let unit = emf ? 4 : 2
            func coordinate(_ i: Int) -> CGFloat { CGFloat(emf ? s32(p + i * unit) : s16(p + i * unit)) }
            func point(_ i: Int) -> CGPoint { CGPoint(x: coordinate(emf ? i : i + 1), y: coordinate(emf ? i + 1 : i)) }
            switch (emf, kind) {
            case (true, 10), (false, 0x020b):
                if n >= 2 * unit { bounds.origin = point(0) }
            case (true, 9), (false, 0x020c):
                if n >= 2 * unit {
                    let extent = point(0)
                    bounds.size = CGSize(width: extent.x, height: extent.y)
                }
            case (true, 27), (false, 0x0214):
                if n >= 2 * unit { current = point(0) }
            case (true, 54), (false, 0x0213):
                if n >= 2 * unit { add([current, point(0)], closed: false); current = point(0) }
            case (true, 42), (true, 43), (false, 0x0418), (false, 0x041b):
                guard n >= unit * 4 else { continue }
                shape(point(0), point(2), ellipse: kind == 42 || kind == 0x0418)
            case (true, 7), (true, 8), (true, 90), (true, 91), (false, 0x0538):
                let skip = emf ? 24 : 2
                guard n >= skip else { continue }
                let runs = emf ? s32(p + 16) : u16(p)
                guard runs > 0, runs <= (n - skip) / unit, runs <= remaining / 2 else { continue }
                let small = !emf || kind >= 90
                let step = small ? 4 : 8
                var cursor = p + skip + unit * runs
                for run in 0..<runs {
                    let i = p + skip + run * unit
                    let total = emf ? s32(i) : u16(i)
                    guard total >= 2, total <= remaining, total <= (offset - cursor) / step else { break }
                    let points = (0..<total).map { j -> CGPoint in
                        let a = cursor + j * step
                        return small ? CGPoint(x: s16(a), y: s16(a + 2)) : CGPoint(x: s32(a), y: s32(a + 4))
                    }
                    add(points, closed: kind != 7 && kind != 90)
                    cursor += total * step
                }
            case (true, 2...6), (true, 85...89), (false, 0x0324), (false, 0x0325):
                let skip = emf ? 20 : 2
                guard n >= skip else { continue }
                let total = emf ? s32(p + 16) : u16(p)
                let small = !emf || kind >= 85
                let step = small ? 4 : 8
                let relativeToCurrent = [5, 6, 88, 89].contains(kind)
                guard total >= (relativeToCurrent ? 1 : 2), total <= remaining, total <= (n - skip) / step else { continue }
                var points = (0..<total).map { index -> CGPoint in
                    let i = p + skip + index * step
                    return small ? CGPoint(x: s16(i), y: s16(i + 2)) : CGPoint(x: s32(i), y: s32(i + 4))
                }
                if relativeToCurrent { points.insert(current, at: 0) }
                if [2, 5, 85, 88].contains(kind) {
                    guard points.count % 3 == 1, points.count / 3 <= (remaining - 1) / 16 else { continue }
                    add(Self.cubicCurve(points), closed: false)
                } else {
                    add(points, closed: [3, 86, 0x0324].contains(kind))
                }
                if relativeToCurrent, let end = points.last { current = end }
            case (true, 38), (false, 0x02fa), (true, 39), (false, 0x02fc):
                let isPen = kind == 38 || kind == 0x02fa
                let start = p + (emf ? 4 : 0)
                let rgb = start + (isPen ? unit * 3 : unit)
                guard rgb + 4 <= offset else { continue }
                let id = emf ? s32(p) : next
                let style = u16(start)
                tools[id] = isPen ? .pen(style == 5 ? nil : color(rgb), max(1, abs(CGFloat(emf ? s32(start + 4) : s16(start + 2)))))
                    : .brush(style == 1 ? nil : color(rgb))
                if !emf { while tools[next] != nil { next += 1 } }
            case (true, 37), (false, 0x012d):
                guard n >= unit else { continue }
                let id = emf ? s32(p) : u16(p)
                if id < 0 || (!emf && id & 0x8000 != 0) {
                    switch id & 255 {
                    case 0: brush = 0xffffff
                    case 1: brush = 0xc0c0c0
                    case 2: brush = 0x808080
                    case 3: brush = 0x404040
                    case 4: brush = 0
                    case 5: brush = nil
                    case 6: pen = 0xffffff; width = 1
                    case 7: pen = 0; width = 1
                    case 8: pen = nil
                    default: break
                    }
                } else if let tool = tools[id] {
                    switch tool {
                    case .pen(let rgb, let w): pen = rgb; width = w
                    case .brush(let rgb): brush = rgb
                    }
                }
            case (true, 40), (false, 0x01f0):
                guard n >= unit else { continue }
                let id = emf ? s32(p) : u16(p)
                tools[id] = nil
                if !emf { next = min(next, id) }
            case (true, 70):
                guard n >= 8, word(p + 4) == 0x2b464d45 else { continue }
                var i = p + 8
                while i + 12 <= offset && remaining > 0 {
                    let type = u16(i), flags = u16(i + 2), size = s32(i + 4)
                    guard size >= 12, size <= offset - i else { break }
                    defer { i += size }
                    if type == 0x4008 {
                        let id = flags & 0xff
                        plusBrushes[id] = nil
                        if flags >> 8 == 1, size >= 24, word(i + 16) == 0 {
                            plusBrushes[id] = word(i + 20)
                        }
                        continue
                    }
                    guard [0x400a, 0x400c, 0x400e].contains(type), size >= 20 else { continue }
                    let value = word(i + 12)
                    guard let argb = flags & 0x8000 != 0 ? value : plusBrushes[s32(i + 12)] else { continue }
                    let small = flags & 0x4000 != 0
                    let stride = small ? 2 : 4
                    let polygon = type == 0x400c
                    let total = type == 0x400e ? 1 : s32(i + 16)
                    let start = i + (type == 0x400e ? 16 : 20)
                    guard total > 0, total <= remaining, total <= (i + size - start) / ((polygon ? 2 : 4) * stride) else { continue }
                    func coordinate(_ k: Int) -> CGFloat {
                        let j = start + k * stride
                        return small ? CGFloat(s16(j)) : CGFloat(Float(bitPattern: word(j)))
                    }
                    let oldBrush = brush, oldPen = pen, first = marks.count
                    brush = argb & 0xffffff
                    pen = nil
                    if polygon {
                        if total >= 3, flags & 0x0800 == 0 {
                            add((0..<total).map { CGPoint(x: coordinate(2 * $0), y: coordinate(2 * $0 + 1)) }, closed: true)
                        }
                    } else {
                        for index in 0..<total where remaining > 0 {
                            let a = CGPoint(x: coordinate(index * 4), y: coordinate(index * 4 + 1))
                            shape(a, CGPoint(x: a.x + coordinate(index * 4 + 2), y: a.y + coordinate(index * 4 + 3)), ellipse: type == 0x400e)
                        }
                    }
                    for index in first..<marks.count { marks[index].opacity = CGFloat(argb >> 24) / 255 }
                    brush = oldBrush
                    pen = oldPen
                }
            default: break
            }
        }
        guard !marks.isEmpty, bounds.size.width > 0, bounds.size.height > 0 else { return nil }
    }

    private static func cubicCurve(_ points: [CGPoint]) -> [CGPoint] {
        var result = [points[0]]
        for i in stride(from: 0, to: points.count - 1, by: 3) {
            for step in 1...16 {
                let t = CGFloat(step) / 16
                let u = 1 - t
                func component(_ key: KeyPath<CGPoint, CGFloat>) -> CGFloat {
                    let start = u * u * u * points[i][keyPath: key] + 3 * u * u * t * points[i + 1][keyPath: key]
                    let end = 3 * u * t * t * points[i + 2][keyPath: key] + t * t * t * points[i + 3][keyPath: key]
                    return start + end
                }
                result.append(CGPoint(x: component(\.x), y: component(\.y)))
            }
        }
        return result
    }

    private mutating func shape(_ a: CGPoint, _ b: CGPoint, ellipse: Bool) {
        if ellipse {
            let points = (0..<48).map { i -> CGPoint in
                let t = CGFloat(i) * .pi / 24
                return CGPoint(x: (a.x + b.x + cos(t) * (b.x - a.x)) / 2, y: (a.y + b.y + sin(t) * (b.y - a.y)) / 2)
            }
            add(points, closed: true)
        } else { add([a, CGPoint(x: b.x, y: a.y), b, CGPoint(x: a.x, y: b.y)], closed: true) }
    }

    private mutating func add(_ points: [CGPoint], closed: Bool) {
        remaining -= points.count
        guard points.allSatisfy({ abs($0.x) < 1e10 && abs($0.y) < 1e10 }) else { return }
        marks.append(Mark(points: points, closed: closed, fill: closed ? brush : nil, stroke: pen, width: width))
    }

    public var svg: Data {
        func color(_ value: UInt32?) -> String {
            guard let value else { return "none" }
            let hex = String(value, radix: 16)
            return "#" + String(repeating: "0", count: 6 - hex.count) + hex
        }
        var xml = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"\(bounds.minX) \(bounds.minY) \(bounds.width) \(bounds.height)\">"
        for mark in marks {
            let tag = mark.closed ? "polygon" : "polyline"
            let points = mark.points.map { "\($0.x),\($0.y)" }.joined(separator: " ")
            xml += "<\(tag) points=\"\(points)\" opacity=\"\(mark.opacity)\" stroke=\"\(color(mark.stroke))\" stroke-width=\"\(mark.width)\" fill=\"\(color(mark.fill))\"/>"
        }
        return Data((xml + "</svg>").utf8)
    }

    #if canImport(CoreGraphics)
    func image(size: Int) -> CGImage? {
        let scale = CGFloat(min(size, 4096)) / max(bounds.width, bounds.height)
        guard let cg = CGContext(data: nil, width: max(1, Int(bounds.width * scale)), height: max(1, Int(bounds.height * scale)),
                                 bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        cg.scaleBy(x: scale, y: -scale)
        cg.translateBy(x: -bounds.minX, y: -bounds.maxY)
        func color(_ rgb: UInt32) -> CGColor {
            CGColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
        for mark in marks {
            guard mark.stroke != nil || mark.fill != nil else { continue }
            cg.setAlpha(mark.opacity)
            cg.addLines(between: mark.points)
            if mark.closed { cg.closePath() }
            if let fill = mark.fill { cg.setFillColor(color(fill)) }
            if let stroke = mark.stroke { cg.setStrokeColor(color(stroke)); cg.setLineWidth(mark.width) }
            cg.drawPath(using: mark.fill == nil ? .stroke : mark.stroke == nil ? .fill : .fillStroke)
        }
        return cg.makeImage()
    }
    #endif
}
