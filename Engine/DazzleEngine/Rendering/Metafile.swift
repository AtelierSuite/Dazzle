import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
import CoreText
import ImageIO
#endif

public struct Metafile {
    struct Mark {
        var points: [CGPoint]
        var closed: Bool
        var fill: UInt32?
        var stroke: UInt32?
        var width: CGFloat
        var opacity: CGFloat = 1
        var label: Label?
        var bitmap: Bitmap?
        var contours: [[CGPoint]] = []
        var evenOdd = false
        var clip: Int?
    }

    struct Bitmap {
        let width: Int
        let height: Int
        let payload: Data
        let matrix: CGAffineTransform
        var mime: String?
        var crop: CGRect?

        var png: Data { Self.png(width: width, height: height, payload: payload) }

        static func png(width: Int, height: Int, payload: Data) -> Data {
            func big(_ n: UInt32) -> Data {
                withUnsafeBytes(of: n.bigEndian) { Data($0) }
            }
            func chunk(_ name: String, _ data: Data) -> Data {
                let content = Data(name.utf8) + data
                return big(UInt32(data.count)) + content + big(ZipArchive.crc32(content))
            }
            let header = big(UInt32(width)) + big(UInt32(height)) + Data([8, 6, 0, 0, 0])
            var stream = Data([0x78, 0x01])
            var a = 1, b = 0
            for y in 0..<height {
                let row = payload[(y * width * 4)..<((y + 1) * width * 4)]
                let length = UInt16(row.count + 1)
                let lo = UInt8(truncatingIfNeeded: length), hi = UInt8(length >> 8)
                stream.append(contentsOf: [y == height - 1 ? 1 : 0, lo, hi, ~lo, ~hi, 0])
                stream.append(row)
                b = (b + a) % 65521
                for byte in row {
                    a = (a + Int(byte)) % 65521
                    b = (b + a) % 65521
                }
            }
            stream += big(UInt32(b) << 16 | UInt32(a))
            return Data([137, 80, 78, 71, 13, 10, 26, 10]) + chunk("IHDR", header) + chunk("IDAT", stream) + chunk("IEND", Data())
        }
    }

    private mutating func bitmap(_ bytes: [UInt8], header: Range<Int>, bits: Range<Int>?, source: CGRect,
                                 destination: CGRect, alpha: Bool = false, opacity: CGFloat = 1, key: UInt32? = nil) {
        let base = header.lowerBound
        func half(_ i: Int) -> Int { Int(bytes[i]) | Int(bytes[i + 1]) << 8 }
        func word(_ i: Int) -> UInt32 { UInt32(half(i)) | UInt32(half(i + 2)) << 16 }
        func signed(_ i: Int) -> Int { Int(Int32(bitPattern: word(i))) }
        guard header.count >= 40, [40, 52, 56, 108, 124].contains(signed(base)),
              signed(base) <= header.count, half(base + 12) == 1 else { return }
        let w = signed(base + 4), signedHeight = signed(base + 8), depth = half(base + 14), compression = signed(base + 16)
        let encoded = (compression == 1 && depth == 8) || (compression == 2 && depth == 4)
        guard (1...8192).contains(w), (-8192...8192).contains(signedHeight), signedHeight != 0,
              [1, 4, 8, 16, 24, 32].contains(depth),
              compression == 0 || encoded || (compression == 3 && (depth == 16 || depth == 32)) else { return }
        let stride = ((w * depth + 31) / 32) * 4
        let used = signed(base + 32)
        guard (0...256).contains(used) else { return }
        let paletteCount = used == 0 && depth <= 8 ? 1 << depth : used
        let palette = base + max(signed(base), compression == 3 ? 52 : 40)
        let bitmapStart = palette + 4 * paletteCount
        guard bitmapStart <= header.upperBound else { return }
        let rows = bits ?? (bitmapStart..<header.upperBound)
        if encoded {
            guard signedHeight > 0, w * signedHeight <= remainingIndices else { return }
            remainingIndices -= w * signedHeight
            guard let indices = Self.expandRuns(bytes[rows], width: w, height: signedHeight, depth: depth) else { return }
            decodePixels(indices, rows: indices.indices, w: w, signedHeight: signedHeight, depth: 8, stride: w,
                         source: source, destination: destination, alpha: false, opacity: opacity, key: key,
                         palette: palette, paletteCount: paletteCount, colors: bytes)
            return
        }
        let masks: [UInt32] = compression == 3 ? [word(base + 40), word(base + 44), word(base + 48)] : [0x7c00, 0x03e0, 0x001f]
        decodePixels(bytes, rows: rows, w: w, signedHeight: signedHeight, depth: depth, stride: stride,
                     source: source, destination: destination, alpha: alpha, opacity: opacity, key: key,
                     palette: palette, paletteCount: paletteCount, masks: compression == 3 || depth == 16 ? masks : [])
    }

    private struct PlusImage {
        let bytes: [UInt8]
        let width: Int
        let height: Int
        let format: UInt32
        let mime: String?

        init?(_ data: [UInt8]) {
            guard data.count >= 28 else { return nil }
            func half(_ i: Int) -> Int { Int(data[i]) | Int(data[i + 1]) << 8 }
            func word(_ i: Int) -> UInt32 { UInt32(half(i)) | UInt32(half(i + 2)) << 16 }
            guard word(4) == 1 else { return nil }
            format = word(20)
            bytes = Array(data.dropFirst(28))
            switch word(24) {
            case 0:
                guard [0x21808, 0x22009, 0x26200a, 0xe200b].contains(format),
                      (1...8192).contains(word(8)), (1...8192).contains(word(12)) else { return nil }
                width = Int(word(8))
                height = Int(word(12))
                let stride = (width * Int(format >> 8 & 255) + 31) / 32 * 4
                guard word(16) == stride, height * stride <= bytes.count else { return nil }
                mime = nil
            case 1:
                guard let size = Self.dimensions(bytes), (1...8192).contains(size.0), (1...8192).contains(size.1) else { return nil }
                (width, height, mime) = size
            default: return nil
            }
        }

        private static func dimensions(_ data: [UInt8]) -> (Int, Int, String)? {
            func big(_ i: Int) -> Int { Int(data[i]) << 8 | Int(data[i + 1]) }
            func little(_ i: Int) -> Int { Int(data[i]) | Int(data[i + 1]) << 8 }
            if data.count >= 45, data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
               data[8..<16].elementsEqual([0, 0, 0, 13, 73, 72, 68, 82]), big(16) == 0, big(20) == 0 {
                return (big(18), big(22), "image/png")
            }
            if data.count >= 14, data.starts(with: "GIF89a".utf8) || data.starts(with: "GIF87a".utf8) {
                return (little(6), little(8), "image/gif")
            }
            guard data.starts(with: [255, 216]) else { return nil }
            var i = 2
            while i + 4 <= data.count, data[i] == 255 {
                let marker = data[i + 1]
                if marker == 255 { i += 1; continue }
                let length = big(i + 2)
                guard length >= 2, length <= data.count - i - 2, marker != 218, marker != 217 else { return nil }
                if [192, 193, 194].contains(marker), length >= 8 {
                    return (big(i + 7), big(i + 5), "image/jpeg")
                }
                i += length + 2
            }
            return nil
        }
    }

    private mutating func draw(_ image: PlusImage, source: CGRect, destination: CGRect) {
        if let mime = image.mime {
            guard image.width * image.height <= remainingPixels, image.bytes.count <= remainingEncoded,
                  let matrix = placement(source, destination, image.width, image.height) else { return }
            remainingEncoded -= image.bytes.count
            remainingPixels -= image.width * image.height
            let bitmap = Bitmap(width: image.width, height: image.height, payload: Data(image.bytes), matrix: matrix,
                                mime: mime, crop: source.standardized)
            append(Mark(points: [], closed: false, width: 0, bitmap: bitmap))
        } else {
            let depth = Int(image.format >> 8 & 255)
            decodePixels(image.bytes, rows: image.bytes.indices, w: image.width, signedHeight: -image.height,
                         depth: depth, stride: (image.width * depth + 31) / 32 * 4, source: source, destination: destination,
                         alpha: image.format & 0x40000 != 0, straightAlpha: image.format == 0x26200a)
        }
    }

    private func placement(_ source: CGRect, _ destination: CGRect, _ w: Int, _ h: Int) -> CGAffineTransform? {
        guard source.origin.x.isFinite, source.origin.y.isFinite, source.size.width.isFinite, source.size.height.isFinite,
              source.minX >= 0, source.minY >= 0,
              source.maxX <= CGFloat(w), source.maxY <= CGFloat(h), source.width > 0, source.height > 0,
              destination.width > 0, destination.height > 0 else { return nil }
        let sx = destination.size.width * (source.size.width < 0 ? -1 : 1)
        let sy = destination.size.height * (source.size.height < 0 ? -1 : 1)
        let matrix = CGAffineTransform(a: sx, b: 0, c: 0, d: sy,
                                       tx: sx < 0 ? destination.maxX : destination.minX,
                                       ty: sy < 0 ? destination.maxY : destination.minY).concatenating(transform)
        guard [matrix.a, matrix.b, matrix.c, matrix.d, matrix.tx, matrix.ty].allSatisfy({ abs($0) < 1e10 }) else { return nil }
        return matrix
    }

    private var remainingIndices = 8_000_000
    private var pendingRaster: (index: Int, colors: [UInt64])?

    private struct RasterOp {
        let table: [UInt64]
        let sourceRequired: Bool
        let patternRequired: Bool

        init(_ byte: UInt32) {
            let code = byte & 255
            sourceRequired = (code ^ (code >> 2)) & 0x33 != 0
            patternRequired = (code & 15) != code >> 4
            table = (0..<8).map { code & (1 << $0) == 0 ? 0 : UInt64.max }
        }

        func apply(pattern: UInt64, source: UInt64, destination: UInt64) -> UInt64 {
            func choose(_ x: UInt64, _ a: UInt64, _ b: UInt64) -> UInt64 { (~x & a) | (x & b) }
            let low = choose(source, choose(destination, table[0], table[1]), choose(destination, table[2], table[3]))
            let high = choose(source, choose(destination, table[4], table[5]), choose(destination, table[6], table[7]))
            return choose(pattern, low, high) & 0x00ffffff00ffffff
        }
    }

    private mutating func paintRaster(_ code: UInt32, source: Bitmap?, destination: CGRect,
                                      mask: (pixels: [UInt8], width: Int)? = nil) {
        if code >> 16 & 255 == 0xaa && mask == nil { return }
        let foreground = RasterOp(code >> 16)
        let background = mask == nil ? foreground : RasterOp(code >> 24)
        guard source != nil || !(foreground.sourceRequired || background.sourceRequired),
              brush != nil || !(foreground.patternRequired || background.patternRequired) else { return }
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        guard let matrix = source?.matrix ?? placement(unit, destination, 1, 1) else { return }
        let last = marks.last
        let prior = last?.bitmap
        let aligned = last?.clip == activeClip && last?.opacity == 1 && prior?.mime == nil && prior?.matrix == matrix
        let w = source?.width ?? mask?.width ?? (aligned ? prior?.width : nil) ?? 1
        let h = source?.height ?? mask.map { $0.pixels.count / $0.width } ?? (aligned ? prior?.height : nil) ?? 1
        if source == nil {
            guard w * h <= remainingPixels else { return }
            remainingPixels -= w * h
        }
        guard mask == nil || (mask?.width == w && mask?.pixels.count == w * h) else { return }
        var previous = aligned && prior?.width == w && prior?.height == h ? prior : nil
        if let image = previous, stride(from: 3, to: image.payload.count, by: 4).contains(where: {
            image.payload[$0] != 0 && image.payload[$0] != 255
        }) { previous = nil }
        let pending = previous != nil && pendingRaster?.index == marks.count - 1 ? pendingRaster?.colors : nil
        pendingRaster = nil
        func both(_ rgb: UInt64) -> UInt64 { rgb | (rgb << 32) }
        func color(_ data: Data, _ i: Int) -> UInt64 {
            both(UInt64(data[i]) << 16 | UInt64(data[i + 1]) << 8 | UInt64(data[i + 2]))
        }
        let pattern = both(UInt64(brush ?? 0))
        var output = Data(count: w * h * 4)
        var unresolved: [UInt64]?
        for index in 0..<(w * h) {
            let i = index * 4
            let op = mask?.pixels[index] == 0 ? background : foreground
            let input = source.map { color($0.payload, i) } ?? 0
            // Evaluate against both black and white to distinguish opaque pixels from retained background bits.
            let destination: UInt64
            if let pending, pending[index] != UInt64.max { destination = pending[index] }
            else if let previous, previous.payload[i + 3] == 255 { destination = color(previous.payload, i) }
            else { destination = 0x00ffffff00000000 }
            let result = op.apply(pattern: pattern, source: input, destination: destination)
            if result & 0xffffff == result >> 32 {
                output[i] = UInt8(truncatingIfNeeded: result >> 16)
                output[i + 1] = UInt8(truncatingIfNeeded: result >> 8)
                output[i + 2] = UInt8(truncatingIfNeeded: result)
                output[i + 3] = 255
            } else if result != 0x00ffffff00000000 {
                if unresolved == nil { unresolved = Array(repeating: UInt64.max, count: w * h) }
                unresolved?[index] = result
            }
        }
        if previous != nil { marks.removeLast() }
        if let unresolved { pendingRaster = (marks.count, unresolved) }
        let bitmap = Bitmap(width: w, height: h, payload: output, matrix: matrix)
        append(Mark(points: [], closed: false, width: 0, bitmap: bitmap))
    }

    private static func expandRuns(_ bytes: ArraySlice<UInt8>, width: Int, height: Int, depth: Int) -> [UInt8]? {
        var indices = [UInt8](repeating: 0, count: width * height)
        var x = 0, y = 0, i = bytes.startIndex
        while i + 2 <= bytes.endIndex {
            let run = Int(bytes[i]), value = Int(bytes[i + 1])
            i += 2
            if run == 0 {
                switch value {
                case 0:
                    x = 0
                    y += 1
                    guard y <= height else { return nil }
                    continue
                case 1: return indices
                case 2:
                    guard i + 2 <= bytes.endIndex else { return nil }
                    x += Int(bytes[i])
                    y += Int(bytes[i + 1])
                    guard x <= width, y < height else { return nil }
                    i += 2
                    continue
                default: break
                }
            }
            let count = run == 0 ? value : run
            let literal = run == 0 ? (count * depth + 7) / 8 : 0
            let padded = literal + literal % 2
            guard y < height, x + count <= width, i + padded <= bytes.endIndex else { return nil }
            for j in 0..<count {
                let byte = run == 0 ? bytes[i + j * depth / 8] : UInt8(value)
                indices[y * width + x + j] = depth == 8 ? byte : (j % 2 == 0 ? byte >> 4 : byte & 15)
            }
            x += count
            i += padded
        }
        return nil
    }

    private mutating func decodePixels(_ bytes: [UInt8], rows: Range<Int>, w: Int, signedHeight: Int, depth: Int,
                                       stride: Int, source: CGRect, destination: CGRect, alpha: Bool,
                                       straightAlpha: Bool = false, opacity: CGFloat = 1, key: UInt32? = nil,
                                       palette: Int = 0, paletteCount: Int = 0, masks: [UInt32] = [], colors: [UInt8]? = nil) {
        func half(_ i: Int) -> Int { Int(bytes[i]) | Int(bytes[i + 1]) << 8 }
        func word(_ i: Int) -> UInt32 { UInt32(half(i)) | UInt32(half(i + 2)) << 16 }
        let table = colors ?? bytes
        let h = abs(signedHeight)
        guard h * stride <= rows.count, let matrix = placement(source, destination, w, h) else { return }
        let width = Int(source.maxX) - Int(source.minX), height = Int(source.maxY) - Int(source.minY)
        guard width > 0, height > 0 else { return }
        guard width * height <= remainingPixels else { return }
        func channel(_ pixel: UInt32, _ mask: UInt32) -> UInt8 {
            guard mask != 0 else { return 0 }
            return UInt8(UInt64(pixel & mask) * 255 / UInt64(mask))
        }
        remainingPixels -= width * height
        var pixels = Data()
        pixels.reserveCapacity(width * height * 4)
        for y in 0..<height {
            let logical = Int(source.minY) + y
            let row = rows.lowerBound + (signedHeight > 0 ? h - 1 - logical : logical) * stride
            for x in Int(source.minX)..<Int(source.maxX) {
                var r: UInt8, g: UInt8, b: UInt8, a: UInt8 = 255
                let i = row + x * depth / 8
                if depth <= 8 {
                    let shift = 8 - depth - (x * depth % 8)
                    let index = (Int(bytes[i]) >> shift) & ((1 << depth) - 1)
                    guard index < paletteCount else { return }
                    let offset = palette + index * 4
                    b = table[offset]; g = table[offset + 1]; r = table[offset + 2]
                } else if !masks.isEmpty {
                    let pixel = depth == 16 ? UInt32(half(i)) : word(i)
                    r = channel(pixel, masks[0]); g = channel(pixel, masks[1]); b = channel(pixel, masks[2])
                } else {
                    b = bytes[i]; g = bytes[i + 1]; r = bytes[i + 2]
                }
                if depth == 32 && alpha {
                    a = bytes[i + 3]
                    if !straightAlpha && a > 0 && a < 255 {
                        r = UInt8(clamping: Int(r) * 255 / Int(a))
                        g = UInt8(clamping: Int(g) * 255 / Int(a))
                        b = UInt8(clamping: Int(b) * 255 / Int(a))
                    }
                }
                if let key, UInt32(r) << 16 | UInt32(g) << 8 | UInt32(b) == key { a = 0 }
                pixels.append(r); pixels.append(g); pixels.append(b); pixels.append(a)
            }
        }
        let image = Bitmap(width: width, height: height, payload: pixels, matrix: matrix)
        append(Mark(points: [], closed: false, width: 0, opacity: opacity, bitmap: image))
    }

    struct Label {
        var text: String
        var font: Font
        var alignment: Int
    }

    struct Font {
        var name = "Arial"
        var size: CGFloat = 12
        var bold = false
        var italic = false
        var angle: CGFloat = 0
    }

    private struct TextState {
        var font = Font()
        var color: UInt32 = 0
        var alignment = 0
    }

    private enum Tool {
        case reserved
        case font(Font)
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
    private var remainingEncoded = 32_000_000
    private var remainingPixels = 8_000_000
    private var transform = CGAffineTransform.identity
    private var evenOdd = true
    private var clockwise = false
    private enum Combine: Int {
        case replace, intersect, union, xor, exclude, complement

        init?(gdi: Int) {
            guard (1...5).contains(gdi) else { return nil }
            self.init(rawValue: gdi == 5 ? 0 : gdi)
        }
    }

    private struct Clip {
        let contours: [[CGPoint]]
        let evenOdd: Bool
        let mode: Combine
        let parent: Int?
        let depth: Int
    }

    private var clips: [Clip] = []
    private var activeClip: Int?

    private mutating func append(_ mark: Mark) {
        var item = mark
        item.clip = activeClip
        marks.append(item)
    }

    private mutating func clip(_ contours: [[CGPoint]], mode: Combine, evenOdd: Bool = false) {
        guard contours.allSatisfy({ $0.allSatisfy { abs($0.x) < 1e10 && abs($0.y) < 1e10 } }) else { return }
        let parent = mode == .replace ? nil : activeClip
        let depth = parent.map { clips[$0].depth + 1 } ?? 1
        guard depth <= 64, clips.count < 4096 else { return }
        activeClip = clips.count
        clips.append(Clip(contours: contours, evenOdd: evenOdd, mode: mode, parent: parent, depth: depth))
    }

    private func corners(_ a: CGPoint, _ b: CGPoint) -> [CGPoint] {
        [a, CGPoint(x: b.x, y: a.y), b, CGPoint(x: a.x, y: b.y)].map { $0.applying(transform) }
    }

    private var recording = false
    private var figures: [(points: [CGPoint], closed: Bool)] = []
    private var figureStart: CGPoint?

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
        var plusImages: [Int: PlusImage] = [:]
        var partialImages: [Int: [UInt8]] = [:]
        var expectedSize: [Int: Int] = [:]
        var plusFonts: [Int: Font] = [:]
        var plusPens: [Int: (UInt32, CGFloat)] = [:]
        var textState = TextState()
        var stack: [(CGRect, UInt32?, UInt32?, CGFloat, CGPoint, CGAffineTransform, TextState, Bool, Bool, Int?)] = []
        func string(_ start: Int, _ count: Int, wide: Bool) -> String {
            if wide {
                return String(decoding: (0..<count).map { UInt16(u16(start + $0 * 2)) }, as: UTF16.self)
            }
            let special = Array("€�‚ƒ„…†‡ˆ‰Š‹Œ�Ž��‘’“”•–—˜™š›œ�žŸ".utf16)
            return String(decoding: bytes[start..<(start + count)].map {
                (128..<160).contains($0) ? special[Int($0) - 128] : UInt16($0)
            }, as: UTF16.self)
        }
        var plusPaths: [Int: (Int, Int)] = [:]
        var plusTransform = CGAffineTransform.identity
        var plusClip: Int?
        var plusStack: [(id: UInt32, matrix: CGAffineTransform, clip: Int?)] = []
        func real(_ index: Int) -> CGFloat { CGFloat(Float(bitPattern: word(index))) }
        func matrix(_ index: Int) -> CGAffineTransform {
            CGAffineTransform(a: real(index), b: real(index + 4), c: real(index + 8), d: real(index + 12),
                              tx: real(index + 16), ty: real(index + 20))
        }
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
            case (true, 76), (true, 77), (true, 78), (true, 80), (true, 81), (true, 114), (true, 116):
                let dib = kind == 80 || kind == 81
                let minimum = dib ? (kind == 80 ? 68 : 72) : (kind == 76 ? 92 : kind == 78 ? 120 : 100)
                guard n >= minimum else { continue }
                func block(_ field: Int) -> Range<Int>? {
                    let start = s32(p + field), size = s32(p + field + 4)
                    guard start >= minimum + header, start <= length, size > 0, size <= length - start else { return nil }
                    let index = offset - length + start
                    return index..<(index + size)
                }
                let blend = kind == 114
                let code = blend || kind == 80 || kind == 116 ? 0xcc0020 : word(p + (dib ? 60 : 32))
                let size = point(dib ? 8 : kind == 76 || kind == 78 ? 6 : 23)
                let dest = kind == 80 ? size : point(dib ? 16 : 6)
                let src = CGRect(origin: point(dib ? 6 : 9), size: CGSize(width: size.x, height: size.y))
                let rect = CGRect(origin: point(4), size: CGSize(width: dest.x, height: dest.y))
                var mask: (pixels: [UInt8], width: Int)?
                if kind == 78, word(p + 108) != 0 || word(p + 116) != 0 {
                    guard let info = block(104), let bits = block(112), info.count >= 40, s32(info.lowerBound) >= 40,
                          u16(info.lowerBound + 12) == 1, u16(info.lowerBound + 14) == 1,
                          word(info.lowerBound + 16) == 0 else { continue }
                    let w = s32(info.lowerBound + 4), h = s32(info.lowerBound + 8)
                    let x = s32(p + 92), y = s32(p + 96)
                    let columns = s32(p + 24), rows = s32(p + 28)
                    guard (1...8192).contains(w), (-8192...8192).contains(h), columns > 0, rows > 0,
                          x >= 0, y >= 0, columns <= w - x, rows <= abs(h) - y, columns * rows <= remainingIndices else { continue }
                    let stride = (w + 31) / 32 * 4
                    guard stride * abs(h) <= bits.count else { continue }
                    remainingIndices -= columns * rows
                    var values: [UInt8] = []
                    values.reserveCapacity(columns * rows)
                    for row in y..<(y + rows) {
                        let start = bits.lowerBound + (h > 0 ? h - 1 - row : row) * stride
                        for column in x..<(x + columns) { values.append((bytes[start + column / 8] >> (7 - column % 8)) & 1) }
                    }
                    mask = (values, columns)
                }
                guard let info = block(dib ? 40 : 76), let data = block(dib ? 48 : 84) else {
                    paintRaster(code, source: nil, destination: rect, mask: mask)
                    continue
                }
                guard word(p + (dib ? 56 : 72)) == 0 else { continue }
                let first = marks.count
                bitmap(bytes, header: info, bits: data, source: src, destination: rect,
                       alpha: blend && bytes[p + 35] & 1 != 0,
                       opacity: blend ? CGFloat(bytes[p + 34]) / 255 : 1, key: kind == 116 ? color(p + 32) : nil)
                if (code >> 16 & 255 != 0xcc || mask != nil), marks.count > first {
                    let image = marks.removeLast().bitmap
                    paintRaster(code, source: image, destination: rect, mask: mask)
                }
            case (false, 0x061d):
                guard n >= 12 else { continue }
                let rect = CGRect(x: s16(p + 10), y: s16(p + 8), width: s16(p + 6), height: s16(p + 4))
                paintRaster(word(p), source: nil, destination: rect)
            case (false, 0x0f43), (false, 0x0b41), (false, 0x0940):
                let extra = kind == 0x0f43 ? 2 : 0
                let start = p + 4 + extra
                let short = kind == 0x0940
                let image = start + (short ? 12 : 16)
                guard offset >= image, extra == 0 || u16(p + 4) == 0 else { continue }
                let a = start + (short ? 0 : 4)
                let size = CGSize(width: s16(a + 6), height: s16(a + 4))
                let src = CGRect(origin: CGPoint(x: s16(a + 2), y: s16(a)), size: short ? size : CGSize(width: s16(start + 2), height: s16(start)))
                let rect = CGRect(origin: CGPoint(x: s16(a + 10), y: s16(a + 8)), size: size)
                let code = word(p)
                if offset == image {
                    paintRaster(code, source: nil, destination: rect)
                    continue
                }
                let first = marks.count
                bitmap(bytes, header: image..<offset, bits: nil, source: src, destination: rect)
                if code >> 16 & 255 != 0xcc, marks.count > first {
                    let decoded = marks.removeLast().bitmap
                    paintRaster(code, source: decoded, destination: rect)
                }
            case (true, 33), (false, 0x001e):
                guard stack.count < 1024 else { return nil }
                stack.append((bounds, brush, pen, width, current, transform, textState, evenOdd, clockwise, activeClip))
            case (true, 34), (false, 0x0127):
                guard n >= unit else { continue }
                let saved = emf ? s32(p) : s16(p)
                let index = saved < 0 ? stack.count + saved : saved - 1
                guard stack.indices.contains(index) else { continue }
                (bounds, brush, pen, width, current, transform, textState, evenOdd, clockwise, activeClip) = stack[index]
                stack.removeSubrange(index...)
            case (true, 19), (false, 0x0106):
                if n >= unit { evenOdd = u16(p) != 2 }
            case (true, 57):
                if n >= 4 { clockwise = s32(p) == 2 }
            case (true, 59), (true, 68):
                figures.removeAll()
                recording = kind == 59
                figureStart = nil
            case (true, 60):
                recording = false
                figureStart = nil
            case (true, 61):
                if recording, let start = figureStart, !figures.isEmpty {
                    figures[figures.count - 1].closed = true
                    current = start
                    figureStart = nil
                }
            case (true, 62...64):
                guard !recording, !figures.isEmpty else { continue }
                if kind == 64 {
                    if let pen {
                        for figure in figures {
                            append(Mark(points: figure.points, closed: figure.closed, stroke: pen, width: width))
                        }
                    }
                } else {
                    let stroke = kind == 63 ? pen : nil
                    if stroke != nil || brush != nil {
                        append(Mark(points: figures[0].points, closed: true, fill: brush, stroke: stroke, width: width,
                                          contours: figures.dropFirst().map(\.points), evenOdd: evenOdd))
                    }
                }
                figures.removeAll()
            case (true, 29), (true, 30), (false, 0x0415), (false, 0x0416):
                guard n >= unit * 4 else { continue }
                let exclude = kind == 29 || kind == 0x0415
                clip([corners(point(0), point(2))], mode: exclude ? .exclude : .intersect)
                remaining -= 4
            case (true, 75):
                guard n >= 8, let mode = Combine(gdi: s32(p + 4)) else { continue }
                let size = s32(p)
                if size == 0 && mode == .replace { activeClip = nil; continue }
                guard size >= 32, size <= n - 8, word(p + 8) == 32, word(p + 12) == 1 else { continue }
                let count = s32(p + 16)
                guard count >= 0, count <= (size - 32) / 16, count <= remaining / 4 else { continue }
                var rectangles: [[CGPoint]] = []
                for index in 0..<count {
                    let j = 10 + index * 4
                    rectangles.append(corners(point(j), point(j + 2)))
                }
                remaining -= count * 4
                clip(rectangles, mode: mode)
            case (true, 67):
                if !recording, n >= 4, let mode = Combine(gdi: s32(p)) {
                    clip(figures.map(\.points), mode: mode, evenOdd: evenOdd)
                }
                figures.removeAll()
                figureStart = nil
                recording = false
            case (true, 24), (false, 0x0209):
                if n >= 4 { textState.color = color(p) }
            case (true, 22), (false, 0x012e):
                if n >= unit { textState.alignment = u16(p) }
            case (true, 82), (false, 0x02fb):
                let base = p + (emf ? 4 : 0)
                let face = base + 5 * unit + 8
                guard face <= offset else { continue }
                let name = string(face, min(32, (offset - face) / (emf ? 2 : 1)), wide: emf).prefix { $0 != "\0" }
                let h = abs(coordinate(emf ? 1 : 0))
                let font = Font(name: name.isEmpty ? "Arial" : String(name), size: h > 0 ? min(h, 65536) : 12,
                                bold: coordinate(emf ? 5 : 4) >= 600, italic: bytes[face - 8] != 0,
                                angle: -coordinate(emf ? 3 : 2) / 10)
                tools[emf ? s32(p) : next] = .font(font)
                if !emf { while tools[next] != nil { next += 1 } }
            case (true, 83), (true, 84), (false, 0x0521), (false, 0x0a32):
                let origin: CGPoint, start: Int, chars: Int
                if emf {
                    guard n >= 48, u16(p + 44) & 16 == 0, s32(p + 40) >= 56, s32(p + 40) <= length else { continue }
                    origin = point(7)
                    chars = s32(p + 36)
                    start = p + (s32(p + 40) - header)
                } else if kind == 0x0521 {
                    guard n >= 6 else { continue }
                    chars = u16(p)
                    start = p + 2
                    let end = start + chars + chars % 2
                    guard end <= offset - 4 else { continue }
                    origin = CGPoint(x: s16(end + 2), y: s16(end))
                } else {
                    guard n >= 8 else { continue }
                    origin = point(0)
                    chars = u16(p + 4)
                    start = p + (u16(p + 6) & 6 == 0 ? 8 : 16)
                }
                let wide = kind == 84
                guard chars > 0, chars <= remaining, chars <= (offset - start) / (wide ? 2 : 1) else { continue }
                addLabel(string(start, chars, wide: wide), at: origin, state: textState)
            case (true, 35), (true, 36):
                guard n >= (kind == 35 ? 24 : 28) else { continue }
                let value = matrix(p)
                switch kind == 35 ? 4 : s32(p + 24) {
                case 1: transform = .identity
                case 2: transform = value.concatenating(transform)
                case 3: transform = transform.concatenating(value)
                case 4: transform = value
                default: break
                }
            case (true, 44), (false, 0x061c):
                guard n >= unit * 6 else { continue }
                let a = point(emf ? 0 : 2), b = point(emf ? 2 : 4), radius = point(emf ? 4 : 0)
                let rx = min(abs(radius.x), abs(a.x - b.x)) / 2, ry = min(abs(radius.y), abs(a.y - b.y)) / 2
                let left = min(a.x, b.x) + rx, right = max(a.x, b.x) - rx
                let top = min(a.y, b.y) + ry, bottom = max(a.y, b.y) - ry
                var points: [CGPoint] = []
                for (index, center) in [(right, top), (right, bottom), (left, bottom), (left, top)].enumerated() {
                    for j in 0...8 {
                        let angle = CGFloat(index * 8 + j - 8) * .pi / 16
                        points.append(CGPoint(x: center.0 + rx * cos(angle), y: center.1 + ry * sin(angle)))
                    }
                }
                add(points, closed: true)
            case (true, 41):
                guard n >= 20 else { continue }
                let center = point(0), radius = CGFloat(word(p + 8))
                let start = real(p + 12), sweep = real(p + 16)
                guard start.isFinite, sweep.isFinite, abs(sweep) <= 36000 else { continue }
                let count = max(1, Int(ceil(abs(sweep) / 5)))
                guard count + 2 <= remaining else { continue }
                var points = [current]
                for i in 0...count {
                    let angle = (start + sweep * CGFloat(i) / CGFloat(count)) * .pi / 180
                    points.append(CGPoint(x: center.x + radius * cos(angle), y: center.y - radius * sin(angle)))
                }
                add(points, closed: false, continuing: true)
                current = points[count + 1]
            case (true, 45...47), (true, 55), (false, 0x0817), (false, 0x0830), (false, 0x081a):
                guard n >= unit * 8 else { continue }
                let a = point(emf ? 0 : 6), b = point(emf ? 2 : 4)
                let center = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                let rx = abs(b.x - a.x) / 2, ry = abs(b.y - a.y) / 2
                guard rx > 0, ry > 0 else { continue }
                func angle(_ pt: CGPoint) -> CGFloat { atan2((pt.y - center.y) / ry, (pt.x - center.x) / rx) }
                let start = angle(point(emf ? 4 : 2))
                var end = angle(point(emf ? 6 : 0))
                if clockwise {
                    if end <= start { end += 2 * .pi }
                } else if end >= start { end -= 2 * .pi }
                var points = (0...48).map { step -> CGPoint in
                    let t = start + (end - start) * CGFloat(step) / 48
                    return CGPoint(x: center.x + rx * cos(t), y: center.y + ry * sin(t))
                }
                if kind == 47 || kind == 0x081a { points.append(center) }
                if kind == 55 {
                    add([current] + points, closed: false, continuing: true)
                    if let end = points.last { current = end }
                } else { add(points, closed: kind != 45 && kind != 0x0817) }
            case (true, 10), (false, 0x020b):
                if n >= 2 * unit { bounds.origin = point(0) }
            case (true, 9), (false, 0x020c):
                if n >= 2 * unit {
                    let extent = point(0)
                    bounds.size = CGSize(width: extent.x, height: extent.y)
                }
            case (true, 27), (false, 0x0214):
                if n >= 2 * unit { current = point(0); figureStart = nil }
            case (true, 54), (false, 0x0213):
                if n >= 2 * unit { add([current, point(0)], closed: false, continuing: true); current = point(0) }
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
                let first = marks.count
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
                if kind != 7 && kind != 90 { combineContours(from: first) }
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
                    add(Self.cubicCurve(points), closed: false, continuing: relativeToCurrent)
                } else {
                    add(points, closed: [3, 86, 0x0324].contains(kind), continuing: relativeToCurrent)
                }
                if relativeToCurrent, let end = points.last { current = end }
            case (false, 0x00f7), (false, 0x0142), (false, 0x01f9), (false, 0x06ff):
                tools[next] = .reserved
                while tools[next] != nil { next += 1 }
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
                    case .font(let font): textState.font = font
                    case .reserved: break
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
                    if type == 0x4025, size >= 16, plusStack.count < 1024 {
                        plusStack.append((word(i + 12), plusTransform, plusClip))
                        continue
                    }
                    if type == 0x4026, size >= 16, let index = plusStack.lastIndex(where: { $0.id == word(i + 12) }) {
                        plusTransform = plusStack[index].matrix
                        plusClip = plusStack[index].clip
                        plusStack.removeSubrange(index...)
                        continue
                    }
                    if type == 0x4031 { plusClip = nil; continue }
                    if type == 0x402a && size >= 36 { plusTransform = matrix(i + 12); continue }
                    if type == 0x402b { plusTransform = .identity; continue }
                    if type == 0x402c && size >= 36 {
                        let value = matrix(i + 12)
                        plusTransform = flags & 0x2000 != 0 ? plusTransform.concatenating(value) : value.concatenating(plusTransform)
                        continue
                    }
                    if (0x402d...0x402f).contains(type), size >= (type == 0x402f ? 16 : 20) {
                        let value: CGAffineTransform
                        switch type {
                        case 0x402d: value = CGAffineTransform(translationX: real(i + 12), y: real(i + 16))
                        case 0x402e: value = CGAffineTransform(scaleX: real(i + 12), y: real(i + 16))
                        default: value = CGAffineTransform(rotationAngle: real(i + 12) * .pi / 180)
                        }
                        plusTransform = flags & 0x2000 != 0 ? plusTransform.concatenating(value) : value.concatenating(plusTransform)
                        continue
                    }
                    if type == 0x4008 {
                        let id = flags & 0xff
                        plusBrushes[id] = nil
                        plusPens[id] = nil
                        plusFonts[id] = nil
                        plusImages[id] = nil
                        plusPaths[id] = nil
                        if (flags >> 8) & 127 == 5 {
                            let more = flags & 0x8000 != 0
                            let count = s32(i + 8)
                            guard count >= (more ? 5 : 1), count <= size - 12 else {
                                partialImages[id] = nil
                                expectedSize[id] = nil
                                continue
                            }
                            if more {
                                let total = s32(i + 12)
                                guard (28...bytes.count).contains(total), expectedSize[id] == nil || expectedSize[id] == total,
                                      (partialImages[id]?.count ?? 0) <= total - (count - 4) else {
                                    partialImages[id] = nil
                                    expectedSize[id] = nil
                                    continue
                                }
                                expectedSize[id] = total
                                partialImages[id, default: []].append(contentsOf: bytes[(i + 16)..<(i + 12 + count)])
                            } else {
                                var data = partialImages.removeValue(forKey: id) ?? []
                                let expected = expectedSize.removeValue(forKey: id) ?? count
                                guard data.count + count >= expected, data.count + count <= expected + 3 else { continue }
                                data.append(contentsOf: bytes[(i + 12)..<(i + 12 + expected - data.count)])
                                plusImages[id] = PlusImage(data)
                            }
                            continue
                        }
                        partialImages[id] = nil
                        expectedSize[id] = nil
                        if flags >> 8 == 6, size >= 36 {
                            let count = s32(i + 32), height = real(i + 16), style = u16(i + 24)
                            guard count > 0, count <= min(256, (size - 36) / 2), height > 0, height <= 65536 else { continue }
                            let name = string(i + 36, count, wide: true).prefix { $0 != "\0" }
                            plusFonts[id] = Font(name: String(name), size: height, bold: style & 1 != 0, italic: style & 2 != 0)
                        }
                        if flags >> 8 == 3, size >= 24 { plusPaths[id] = (i + 24, size - 24) }
                        if flags >> 8 == 2, size >= 44, word(i + 20) == 0, word(i + 36) == 0 {
                            let thickness = real(i + 28)
                            if thickness.isFinite, thickness >= 0, thickness <= 100_000 {
                                plusPens[id] = (word(i + 40), max(1, thickness))
                            }
                        }
                        if flags >> 8 == 1, size >= 24, word(i + 16) == 0 {
                            plusBrushes[id] = word(i + 20)
                        }
                        continue
                    }
                    let previous = transform, previousClip = activeClip
                    transform = plusTransform
                    activeClip = plusClip
                    defer {
                        transform = previous
                        plusClip = activeClip
                        activeClip = previousClip
                    }
                    if type == 0x4032, size >= 28, let mode = Combine(rawValue: (flags >> 8) & 15) {
                        let a = CGPoint(x: real(i + 12), y: real(i + 16))
                        clip([corners(a, CGPoint(x: a.x + real(i + 20), y: a.y + real(i + 24)))], mode: mode)
                        remaining -= 4
                        continue
                    }
                    if (0x4010...0x4012).contains(type) {
                        let fill = type == 0x4010
                        let base = i + (fill ? 16 : 12)
                        let stride = flags & 0x4000 != 0 ? 2 : 4
                        guard base + 8 + 4 * stride <= i + size else { continue }
                        let start = real(base), sweep = real(base + 4)
                        guard start.isFinite, sweep.isFinite, sweep != 0 else { continue }
                        func coordinate(_ k: Int) -> CGFloat {
                            let j = base + 8 + k * stride
                            return stride == 2 ? CGFloat(s16(j)) : real(j)
                        }
                        let rx = coordinate(2) / 2, ry = coordinate(3) / 2
                        guard rx > 0, ry > 0 else { continue }
                        let center = CGPoint(x: coordinate(0) + rx, y: coordinate(1) + ry)
                        let saved = (pen, brush, width)
                        defer { (pen, brush, width) = saved }
                        let argb: UInt32
                        if fill {
                            guard let color = flags & 0x8000 != 0 ? word(i + 12) : plusBrushes[s32(i + 12)] else { continue }
                            argb = color
                            brush = color & 0xffffff
                            pen = nil
                        } else {
                            guard let (color, thickness) = plusPens[flags & 255] else { continue }
                            argb = color
                            width = thickness
                            pen = color & 0xffffff
                            brush = nil
                        }
                        let full = abs(sweep) >= 360
                        let extent = min(360, max(-360, sweep))
                        let count = max(2, Int(ceil(abs(extent) / 5)))
                        var points = (0...count).map { j -> CGPoint in
                            let angle = (start.truncatingRemainder(dividingBy: 360) + extent * CGFloat(j) / CGFloat(count)) * .pi / 180
                            let t = atan2(rx * sin(angle), ry * cos(angle))
                            return CGPoint(x: center.x + rx * cos(t), y: center.y + ry * sin(t))
                        }
                        if !full && type != 0x4012 { points.append(center) }
                        let first = marks.count
                        add(points, closed: full || type != 0x4012)
                        if first < marks.count { marks[first].opacity = CGFloat(argb >> 24) / 255 }
                        continue
                    }
                    if type == 0x401a || type == 0x401b {
                        let small = flags & 0x4000 != 0, step = small ? 2 : 4
                        guard let image = plusImages[flags & 255], size >= 36 + 4 * step else { continue }
                        let src = CGRect(x: real(i + 20), y: real(i + 24), width: real(i + 28), height: real(i + 32))
                        let first = i + (type == 0x401a ? 36 : 40)
                        func coord(_ index: Int) -> CGFloat {
                            let position = first + index * step
                            return small ? CGFloat(s16(position)) : real(position)
                        }
                        let rect: CGRect
                        if type == 0x401b {
                            guard flags & 0x800 == 0, size >= 40 + 6 * step, word(i + 36) == 3 else { continue }
                            let map = CGAffineTransform(a: coord(2) - coord(0), b: coord(3) - coord(1),
                                                        c: coord(4) - coord(0), d: coord(5) - coord(1), tx: coord(0), ty: coord(1))
                            transform = map.concatenating(plusTransform)
                            rect = CGRect(x: 0, y: 0, width: 1, height: 1)
                        } else {
                            rect = CGRect(x: coord(0), y: coord(1), width: coord(2), height: coord(3))
                        }
                        draw(image, source: src, destination: rect)
                        continue
                    }
                    if type == 0x401c, size >= 40 {
                        let count = s32(i + 20)
                        guard count > 0, count <= remaining, count <= (size - 40) / 2,
                              let argb = flags & 0x8000 != 0 ? word(i + 12) : plusBrushes[s32(i + 12)] else { continue }
                        let state = TextState(font: plusFonts[flags & 255] ?? Font(), color: argb & 0xffffff)
                        addLabel(string(i + 40, count, wide: true), at: CGPoint(x: real(i + 24), y: real(i + 28)),
                                 state: state, opacity: CGFloat(argb >> 24) / 255)
                        continue
                    }
                    if type == 0x4014 || type == 0x4015 || type == 0x4033 {
                        let clipping = type == 0x4033
                        guard clipping || size >= 16, let (start, length) = plusPaths[flags & 255] else { continue }
                        let count = s32(start - 8), options = u16(start - 4)
                        let small = options & 0x4000 != 0, step = small ? 4 : 8
                        guard options & 0x1800 == 0, count >= 2, count <= remaining, count <= length / (step + 1) else { continue }
                        let filling = type == 0x4014 || clipping
                        let tool = clipping ? 0 : s32(i + 12)
                        let saved = (pen, brush, width)
                        defer { (pen, brush, width) = saved }
                        let argb: UInt32
                        if clipping {
                            argb = 0
                            pen = nil
                            brush = 0
                        } else if filling {
                            guard let color = flags & 0x8000 != 0 ? word(i + 12) : plusBrushes[tool] else { continue }
                            argb = color
                            brush = color & 0xffffff
                            pen = nil
                        } else {
                            guard let (color, thickness) = plusPens[tool] else { continue }
                            argb = color
                            pen = color & 0xffffff
                            brush = nil
                            width = thickness
                        }
                        let types = start + step * count
                        func point(_ index: Int) -> CGPoint {
                            let j = start + index * step
                            return small ? CGPoint(x: s16(j), y: s16(j + 2)) : CGPoint(x: real(j), y: real(j + 4))
                        }
                        var points: [CGPoint] = []
                        var index = 0
                        let first = marks.count, budget = remaining
                        while index < count, remaining > 0 {
                            let kind = bytes[types + index] & 15
                            if kind == 0 {
                                if points.count > 1 { add(points, closed: filling) }
                                points = [point(index)]
                            } else if kind == 1, !points.isEmpty {
                                points.append(point(index))
                            } else if kind == 3, let last = points.last, index + 2 < count,
                                      bytes[types + index + 1] & 15 == 3, bytes[types + index + 2] & 15 == 3 {
                                points += Self.cubicCurve([last, point(index), point(index + 1), point(index + 2)]).dropFirst()
                                index += 2
                            } else { break }
                            if points.count > remaining { break }
                            if bytes[types + index] & 128 != 0 || index + 1 == count {
                                if points.count > 1 { add(points, closed: filling || bytes[types + index] & 128 != 0) }
                                points = []
                            }
                            index += 1
                        }
                        remaining = min(remaining, budget - count)
                        if clipping {
                            let contours = marks[first...].map(\.points)
                            marks.removeSubrange(first...)
                            if index == count, let mode = Combine(rawValue: (flags >> 8) & 15) {
                                clip(contours, mode: mode, evenOdd: true)
                            }
                            continue
                        }
                        if filling { combineContours(from: first) }
                        for j in first..<marks.count { marks[j].opacity = CGFloat(argb >> 24) / 255 }
                        continue
                    }
                    if [0x400b, 0x400d, 0x400f, 0x4019].contains(type), size >= 16,
                       let (argb, thickness) = plusPens[flags & 255], flags & 0x0800 == 0 {
                        let small = flags & 0x4000 != 0
                        let step = small ? 4 : 8
                        let start = i + (type == 0x400f ? 12 : 16)
                        let total = type == 0x400f ? 1 : s32(i + 12)
                        let lines = type == 0x400d || type == 0x4019
                        guard total > 0, total <= remaining, total <= (i + size - start) / (lines ? step : 2 * step) else { continue }
                        func pt(_ index: Int) -> CGPoint {
                            let j = start + index * step
                            return small ? CGPoint(x: s16(j), y: s16(j + 2)) : CGPoint(x: real(j), y: real(j + 4))
                        }
                        let saved = (pen, brush, width), first = marks.count
                        pen = argb & 0xffffff
                        width = thickness
                        brush = nil
                        if lines {
                            let path = (0..<total).map(pt)
                            if type == 0x400d { add(path, closed: flags & 0x2000 != 0) }
                            else if total >= 4, total % 3 == 1, total / 3 <= (remaining - 1) / 16 { add(Self.cubicCurve(path), closed: false) }
                        } else {
                            for index in 0..<total where remaining > 0 {
                                let a = pt(index * 2), delta = pt(index * 2 + 1)
                                shape(a, CGPoint(x: a.x + delta.x, y: a.y + delta.y), ellipse: type == 0x400f)
                            }
                        }
                        for index in first..<marks.count { marks[index].opacity = CGFloat(argb >> 24) / 255 }
                        (pen, brush, width) = saved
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
        pendingRaster = nil
        guard !marks.isEmpty, bounds.size.width > 0, bounds.size.height > 0 else { return nil }
    }

    private mutating func addLabel(_ value: String, at origin: CGPoint, state textState: TextState, opacity: CGFloat = 1) {
        remaining -= value.utf16.count
        let text = value.filter { !$0.isNewline && !$0.unicodeScalars.contains { $0.value < 32 } }
        let anchor = (textState.alignment & 1 == 0 ? origin : current).applying(transform)
        var font = textState.font
        font.size *= hypot(transform.c, transform.d)
        font.angle += atan2(transform.b, transform.a) * 180 / .pi
        guard !text.isEmpty, abs(anchor.x) < 1e10, abs(anchor.y) < 1e10,
              font.angle.isFinite, font.size > 0, font.size <= 65536 else { return }
        append(Mark(points: [anchor], closed: false, fill: textState.color, width: 0, opacity: opacity,
                          label: Label(text: text, font: font, alignment: textState.alignment)))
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

    private mutating func combineContours(from first: Int) {
        guard marks.count > first + 1 else { return }
        let contours = marks[(first + 1)...].map(\.points)
        marks.removeSubrange((first + 1)...)
        marks[first].contours = contours
    }

    private mutating func add(_ points: [CGPoint], closed: Bool, continuing: Bool = false) {
        remaining -= points.count
        let points = points.map { $0.applying(transform) }
        guard points.allSatisfy({ abs($0.x) < 1e10 && abs($0.y) < 1e10 }) else { return }
        if recording {
            if continuing, figureStart != nil, let last = figures.indices.last, figures[last].points.last == points.first {
                figures[last].points.append(contentsOf: points.dropFirst())
            } else {
                figures.append((points, closed))
                figureStart = continuing ? current : nil
            }
        } else if pen != nil || (closed && brush != nil) {
            append(Mark(points: points, closed: closed, fill: closed ? brush : nil, stroke: pen, width: width, evenOdd: evenOdd))
        }
    }

    public func drawing(pixels: inout Data) -> [String: Any] {
        var items = [[String: Any]]()
        for mark in marks {
            var item: [String: Any] = ["opacity": Double(mark.opacity)]
            if let id = mark.clip { item["clip"] = id }
            if let image = mark.bitmap {
                let m = image.matrix
                item["offset"] = pixels.count
                item["w"] = image.width
                item["h"] = image.height
                item["matrix"] = [m.a, m.b, m.c, m.d, m.tx, m.ty].map { Double($0) }
                if let crop = image.crop {
                    item["length"] = image.payload.count
                    item["crop"] = [crop.minX, crop.minY, crop.width, crop.height].map { Double($0) }
                }
                pixels.append(image.payload)
            } else {
                item["points"] = mark.points.flatMap { [Double($0.x), Double($0.y)] }
                item["closed"] = mark.closed
                if mark.evenOdd { item["evenOdd"] = true }
                if !mark.contours.isEmpty {
                    item["contours"] = mark.contours.map { contour in contour.flatMap { [Double($0.x), Double($0.y)] } }
                }
                item["width"] = Double(mark.width)
                item["fill"] = mark.fill.map { Int($0) }
                item["stroke"] = mark.stroke.map { Int($0) }
                if let label = mark.label {
                    item["text"] = label.text
                    item["alignment"] = label.alignment
                    item["font"] = label.font.name
                    item["size"] = Double(label.font.size)
                    item["bold"] = label.font.bold
                    item["italic"] = label.font.italic
                    item["angle"] = Double(label.font.angle)
                }
            }
            items.append(item)
        }
        let regions: [[String: Any]] = clips.map { region in
            let contours = region.contours.map { points in points.flatMap { [Double($0.x), Double($0.y)] } }
            return ["contours": contours, "evenOdd": region.evenOdd, "parent": region.parent ?? -1, "mode": region.mode.rawValue]
        }
        return ["marks": items, "clips": regions, "x": Double(bounds.minX), "y": Double(bounds.minY),
                "w": Double(bounds.width), "h": Double(bounds.height)]
    }

    public var svg: Data {
        func color(_ value: UInt32?) -> String {
            guard let value else { return "none" }
            let hex = String(value, radix: 16)
            return "#" + String(repeating: "0", count: 6 - hex.count) + hex
        }
        var xml = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"\(bounds.minX) \(bounds.minY) \(bounds.width) \(bounds.height)\">"
        if !clips.isEmpty {
            let frame = "x=\"\(bounds.minX)\" y=\"\(bounds.minY)\" width=\"\(bounds.width)\" height=\"\(bounds.height)\""
            xml += "<defs>"
            for (id, region) in clips.enumerated() {
                let d = region.contours.map { contour in
                    "M" + contour.map { "\($0.x),\($0.y)" }.joined(separator: " ") + "Z"
                }.joined()
                let shape = "d=\"\(d)\" fill-rule=\"\(region.evenOdd ? "evenodd" : "nonzero")\""
                let parent = region.parent.map { " mask=\"url(#clip\($0))\"" } ?? ""
                let background = "<rect \(frame) fill=\"white\"\(parent)/>"
                let white = "<path \(shape) fill=\"white\"/>"
                xml += "<mask id=\"clip\(id)\" maskUnits=\"userSpaceOnUse\" \(frame)>"
                switch region.mode {
                case .replace: xml += white
                case .intersect: xml += "<path \(shape) fill=\"white\"\(parent)/>"
                case .union: xml += background + white
                case .exclude: xml += background + "<path \(shape) fill=\"black\"/>"
                case .complement: xml += white + "<rect \(frame) fill=\"black\"\(parent)/>"
                case .xor:
                    xml += "<rect \(frame) fill=\"black\"/>" + background + "<path \(shape) fill=\"white\" style=\"mix-blend-mode:difference\"/>"
                }
                xml += "</mask>"
            }
            xml += "</defs>"
        }
        var mask: Int?
        for mark in marks {
            if mask != mark.clip {
                if mask != nil { xml += "</g>" }
                mask = mark.clip
                if let mask { xml += "<g mask=\"url(#clip\(mask))\">" }
            }
            if let image = mark.bitmap {
                let m = image.matrix
                let src = image.crop ?? CGRect(x: 0, y: 0, width: image.width, height: image.height)
                let content = image.mime == nil ? image.png : image.payload
                xml += """
                <g transform="matrix(\(m.a) \(m.b) \(m.c) \(m.d) \(m.tx) \(m.ty))" opacity="\(mark.opacity)">\
                <svg width="1" height="1" viewBox="\(src.minX) \(src.minY) \(src.width) \(src.height)" preserveAspectRatio="none" overflow="hidden">\
                <image style="image-rendering:pixelated" width="\(image.width)" height="\(image.height)" preserveAspectRatio="none" \
                href="data:\(image.mime ?? "image/png");base64,\(content.base64EncodedString())"/></svg></g>
                """
                continue
            }
            if let label = mark.label, let pt = mark.points.first {
                let font = label.font
                let horizontal = label.alignment & 6, vertical = label.alignment & 24
                let anchor = horizontal == 6 ? "middle" : horizontal == 2 ? "end" : "start"
                let baseline = vertical == 24 ? "alphabetic" : vertical == 8 ? "text-after-edge" : "text-before-edge"
                xml += """
                <text xml:space="preserve" opacity="\(mark.opacity)" transform="translate(\(pt.x) \(pt.y)) rotate(\(font.angle))" fill="\(color(mark.fill))" \
                font-family="\(XMLLite.escape(font.name))" font-size="\(font.size)" font-weight="\(font.bold ? "bold" : "normal")" \
                font-style="\(font.italic ? "italic" : "normal")" text-anchor="\(anchor)" dominant-baseline="\(baseline)">\(XMLLite.escape(label.text))</text>
                """
                continue
            }
            func coordinates(_ points: [CGPoint]) -> String {
                points.map { "\($0.x),\($0.y)" }.joined(separator: " ")
            }
            let style = "opacity=\"\(mark.opacity)\" stroke=\"\(color(mark.stroke))\" stroke-width=\"\(mark.width)\" fill=\"\(color(mark.fill))\" fill-rule=\"\(mark.evenOdd ? "evenodd" : "nonzero")\""
            if mark.contours.isEmpty {
                let tag = mark.closed ? "polygon" : "polyline"
                xml += "<\(tag) points=\"\(coordinates(mark.points))\" \(style)/>"
            } else {
                let path = ([mark.points] + mark.contours).map { "M" + coordinates($0) + "Z" }.joined()
                xml += "<path d=\"\(path)\" \(style)/>"
            }
        }
        if mask != nil { xml += "</g>" }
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
        let frame = CGPath(rect: bounds, transform: nil)
        var regions: [CGPath] = []
        for clip in clips {
            let path = CGMutablePath()
            for contour in clip.contours {
                path.addLines(between: contour)
                path.closeSubpath()
            }
            let area = path.normalized(using: clip.evenOdd ? .evenOdd : .winding)
            let parent = clip.parent.map { regions[$0] } ?? frame
            let result: CGPath = switch clip.mode {
            case .replace: area
            case .intersect: parent.intersection(area)
            case .union: parent.union(area)
            case .xor: parent.symmetricDifference(area)
            case .exclude: parent.subtracting(area)
            case .complement: area.subtracting(parent)
            }
            regions.append(result)
        }
        for mark in marks {
            if let index = mark.clip {
                guard !regions[index].isEmpty else { continue }
                cg.saveGState()
                cg.addPath(regions[index])
                cg.clip()
            }
            defer { if mark.clip != nil { cg.restoreGState() } }
            if let image = mark.bitmap {
                let raster: CGImage
                if image.mime != nil {
                    guard let source = CGImageSourceCreateWithData(image.payload as CFData, nil),
                          let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil),
                          decoded.width == image.width, decoded.height == image.height else { continue }
                    raster = decoded
                } else {
                    guard let provider = CGDataProvider(data: image.payload as CFData),
                          let decoded = CGImage(width: image.width, height: image.height, bitsPerComponent: 8, bitsPerPixel: 32,
                                                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: provider,
                                                decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { continue }
                    raster = decoded
                }
                cg.saveGState()
                cg.setAlpha(mark.opacity)
                cg.concatenate(image.matrix)
                if let crop = image.crop {
                    cg.interpolationQuality = .none
                    cg.clip(to: CGRect(x: 0, y: 0, width: 1, height: 1))
                    cg.translateBy(x: -crop.minX / crop.width, y: -crop.minY / crop.height)
                    cg.scaleBy(x: CGFloat(image.width) / crop.width, y: CGFloat(image.height) / crop.height)
                }
                cg.translateBy(x: 0, y: 1)
                cg.scaleBy(x: 1, y: -1)
                cg.draw(raster, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                cg.restoreGState()
                continue
            }
            guard mark.stroke != nil || mark.fill != nil else { continue }
            cg.setAlpha(mark.opacity)
            if let label = mark.label, let pt = mark.points.first {
                let font = label.font
                let base = CTFontCreateWithName(font.name as CFString, font.size, nil)
                var traits: CTFontSymbolicTraits = []
                if font.bold { traits.insert(.traitBold) }
                if font.italic { traits.insert(.traitItalic) }
                let face = CTFontCreateCopyWithSymbolicTraits(base, 0, nil, traits, [.traitBold, .traitItalic]) ?? base
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: label.text, attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): face,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): color(mark.fill ?? 0)
                ]))
                var ascent: CGFloat = 0, descent: CGFloat = 0
                let length = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
                let horizontal = label.alignment & 6, vertical = label.alignment & 24
                cg.saveGState()
                cg.translateBy(x: pt.x, y: pt.y)
                cg.rotate(by: font.angle * .pi / 180)
                cg.scaleBy(x: 1, y: -1)
                cg.textMatrix = .identity
                cg.textPosition = CGPoint(x: horizontal == 6 ? -length / 2 : horizontal == 2 ? -length : 0,
                                          y: vertical == 24 ? 0 : vertical == 8 ? descent : -ascent)
                CTLineDraw(line, cg)
                cg.restoreGState()
                continue
            }
            for contour in [mark.points] + mark.contours {
                cg.addLines(between: contour)
                if mark.closed { cg.closePath() }
            }
            if let fill = mark.fill { cg.setFillColor(color(fill)) }
            if let stroke = mark.stroke { cg.setStrokeColor(color(stroke)); cg.setLineWidth(mark.width) }
            if mark.fill == nil { cg.drawPath(using: .stroke) }
            else if mark.stroke == nil { cg.drawPath(using: mark.evenOdd ? .eoFill : .fill) }
            else { cg.drawPath(using: mark.evenOdd ? .eoFillStroke : .fillStroke) }
        }
        return cg.makeImage()
    }
    #endif
}
