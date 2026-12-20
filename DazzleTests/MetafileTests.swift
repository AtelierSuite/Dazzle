@testable import DazzleEngine
import Foundation
import Testing

struct MetafileTests {
    private func words(_ values: [UInt32]) -> [UInt8] {
        values.flatMap { value in withUnsafeBytes(of: value.littleEndian) { Array($0) } }
    }

    private var header: [UInt8] {
        var header = words([1, 88, 0, 0, 100, 50, 0, 0, 0, 0, 0x464d4520])
        header += [UInt8](repeating: 0, count: 44)
        return header
    }

    @Test func curvesAndPolygons() throws {
        let start = words([27, 16, 0, 0])
        let curve = words([88, 40, 0, 0, 100, 50, 3, 0x00320000, 0x00320064, 100])
        let line = words([54, 16, 90, 25])
        let paths = words([91, 64, 0, 0, 100, 50, 2, 6, 3, 3, 0, 10, 0x000a000a, 20, 30, 0x000a001e])
        let drawing = try #require(Metafile(Data(header + start + curve + line + paths)))
        #expect(drawing.marks.count == 4)
        #expect(drawing.marks[0].points[8] == CGPoint(x: 50, y: 37.5))
        #expect(drawing.marks[1].points.first == CGPoint(x: 100, y: 0))
        #expect(drawing.marks[2].closed && drawing.marks[3].closed)
        #expect(Metafile(Data(header + Array(paths.dropLast()))) == nil)
    }

    @Test func plusBrushAndAlpha() throws {
        let brush = words([0x01034008, 24, 12, 0xdbc01001, 0, 0x80336699])
        let polygon = words([0x4000400c, 32, 20, 3, 3, 0, 100, 0x00320064])
        let plus = words([70, 72, 60, 0x2b464d45]) + brush + polygon
        let drawing = try #require(Metafile(Data(header + plus)))
        #expect(drawing.marks.first?.fill == 0x336699)
        #expect(drawing.marks.first?.opacity == CGFloat(128) / 255)
        #expect(drawing.marks.first?.points.last == CGPoint(x: 100, y: 50))
        #expect(String(decoding: drawing.svg, as: UTF8.self).contains("opacity=\"0.50"))
    }

    @Test func rectangle() throws {
        let emf = header + words([43, 24, 5, 6, 30, 35])
        let drawing = try #require(Metafile(Data(emf)))
        #if canImport(CoreGraphics)
        #expect(drawing.image(size: 100)?.height == 50)
        #endif
        #expect(String(decoding: drawing.svg, as: UTF8.self).contains("<polygon"))
        #expect(Metafile(Data(emf.dropLast())) == nil)
        let plus = header + words([70, 48, 36, 0x2b464d45, 0xc000400a, 28, 16, 0xff336699, 1, 0, 0x00100010, 0])
        let fill = try #require(Metafile(Data(plus)))
        #expect(fill.marks.first?.fill == 0x336699)
    }

    @Test func placeableWMF() throws {
        var bytes = words([0x9ac6cdd7, 0, 0x00640000, 0x05a00032, 0])
        bytes += [0, 0, 1, 0, 9, 0] + [UInt8](repeating: 0, count: 14)
        bytes += [7, 0, 0, 0, 0x18, 4, 40, 0, 80, 0, 10, 0, 10, 0]
        let drawing = try #require(Metafile(Data(bytes)))
        #expect(drawing.marks.first?.points.count == 48)
        #if canImport(CoreGraphics)
        #expect(drawing.image(size: 100)?.width == 100)
        #endif
    }
}
