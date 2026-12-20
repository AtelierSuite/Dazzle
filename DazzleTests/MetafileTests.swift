@testable import DazzleEngine
import Foundation
import Testing

struct MetafileTests {
    private func words(_ values: [UInt32]) -> [UInt8] {
        values.flatMap { value in withUnsafeBytes(of: value.littleEndian) { Array($0) } }
    }

    @Test func rectangle() throws {
        var header = words([1, 88, 0, 0, 100, 50, 0, 0, 0, 0, 0x464d4520])
        header += [UInt8](repeating: 0, count: 44)
        let emf = header + words([43, 24, 5, 6, 30, 35])
        let drawing = try #require(Metafile(Data(emf)))
        #expect(drawing.image(size: 100)?.height == 50)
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
        #expect(drawing.image(size: 100)?.width == 100)
    }
}
