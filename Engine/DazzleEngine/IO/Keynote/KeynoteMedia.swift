#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
#if canImport(ImageIO)
import ImageIO
#endif
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

/// The pictures, movies and sounds a converted presentation carries, each
/// written once however many slides use it.
///
/// PNG, JPEG and GIF go in as they are. Other formats Keynote accepts —
/// PDF, TIFF, HEIC — are drawn into PNG, since PowerPoint readers cannot be
/// relied on to show them.
public final class KeynoteMedia {
    private let archive: KeynoteArchive
    private var paths: [UInt64: String] = [:]
    private var failed: Set<UInt64> = []
    private var mediaPaths: [UInt64: String] = [:]
    public private(set) var parts: [String: Data] = [:]
    /// Content types for parts their extension does not settle, such as charts.
    public private(set) var contentTypes: [String: String] = [:]

    public init(archive: KeynoteArchive) {
        self.archive = archive
    }

    public var extensions: Set<String> {
        Set(parts.keys.map { ($0 as NSString).pathExtension.lowercased() })
    }

    /// Adds a chart part, returning where it went.
    public func addChart(_ data: Data, workbook: Data? = nil) -> String {
        let path = nextChartPath
        if let workbook {
            let name = PackagePath.unused(prefix: "ppt/embeddings/Microsoft_Excel_Worksheet", suffix: ".xlsx", taken: Set(parts.keys))
            parts[name] = workbook
            contentTypes[name] = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
            parts[PackagePath.relationships(of: path)] = Relationship.xml([
                Relationship(id: "rId1", type: OOXML.RelationshipType.package, target: PackagePath.relativeTarget(to: name, from: path)),
            ])
        }
        chartCount += 1
        parts[path] = data
        contentTypes[path] = ChartWriter.contentType
        return path
    }

    struct ModelParts {
        let original: String
        let glb: String?
        let poster: String
    }

    private var models: [UInt64: ModelParts] = [:]

    func modelParts(_ id: UInt64) -> ModelParts? {
        if let saved = models[id] { return saved }
        guard let file = archive.data[id], file.contents.starts(with: [80, 75, 3, 4]),
              file.name.lowercased().hasSuffix(".usdz") else { return nil }
        let base = "ppt/media/model3d\(models.count + 1)"
        let original = base + ".usdz"
        parts[original] = file.contents
        contentTypes[original] = "model/vnd.usdz+zip"
        var glb: String?
        let poster = base + ".png"
        if let model = EmbeddedModel(file.contents) {
            if let data = model.glbForKeynoteMesh() {
                glb = base + ".glb"
                parts[base + ".glb"] = data
                contentTypes[base + ".glb"] = "model/gltf-binary"
            }
            let pixels = model.rgba(yaw: 0, pitch: 0)
            parts[poster] = Metafile.Bitmap.png(width: 400, height: 400, payload: pixels)
        } else {
            parts[poster] = Self.modelIcon
        }
        let result = ModelParts(original: original, glb: glb, poster: poster)
        models[id] = result
        return result
    }

    private static let modelIcon: Data = {
        var pixels = Data(count: 128 * 128 * 4)
        for y in 0..<128 {
            for x in 12..<116 {
                let slope = abs(2 * x - 127) / 4
                guard y >= 8 + slope, y < 120 - slope else { continue }
                let offset = 4 * (128 * y + x)
                let shade: UInt8 = y < 60 - slope ? 170 : x < 64 ? 114 : 72
                pixels[offset] = shade
                pixels[offset + 1] = shade + 23
                pixels[offset + 2] = shade + 46
                pixels[offset + 3] = 255
            }
        }
        return Metafile.Bitmap.png(width: 128, height: 128, payload: pixels)
    }()

    private var chartCount = 0

    /// The next chart's path, for a chart model that must name its part.
    public var nextChartPath: String { "ppt/charts/chart\(chartCount + 1).xml" }

    public func path(for identifier: UInt64) -> String? {
        if let path = paths[identifier] { return path }
        guard !failed.contains(identifier), let file = archive.data[identifier],
              let (contents, ext) = Self.portable(file.contents) else {
            failed.insert(identifier)
            return nil
        }
        let path = "ppt/media/image\(paths.count + 1).\(ext)"
        paths[identifier] = path
        parts[path] = contents
        return path
    }

    /// A movie or sound, copied as it is under the extension Keynote gave it.
    public func mediaPath(for identifier: UInt64) -> String? {
        if let path = mediaPaths[identifier] { return path }
        guard let file = archive.data[identifier], !file.contents.isEmpty else { return nil }
        let ext = (file.name as NSString).pathExtension.lowercased()
        let path = "ppt/media/media\(mediaPaths.count + 1).\(ext.isEmpty ? "mov" : ext)"
        mediaPaths[identifier] = path
        parts[path] = file.contents
        return path
    }

    public static func portable(_ data: Data) -> (Data, String)? {
        let bytes = [UInt8](data.prefix(8))
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return (data, "png") }
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return (data, "jpeg") }
        if bytes.starts(with: [0x47, 0x49, 0x46, 0x38]) { return (data, "gif") }
        #if canImport(ImageIO)
        if bytes.starts(with: [0x25, 0x50, 0x44, 0x46]) { return pdfToPNG(data).map { ($0, "png") } }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return png(image).map { ($0, "png") }
        #else
        // TIFF, HEIC and PDF pictures need an image decoder this platform lacks.
        return nil
        #endif
    }

    #if canImport(ImageIO)

    private static func png(_ image: CGImage) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    /// The first page. Icons are often drawn on tiny pages and shown much
    /// larger, so the long side is drawn at no fewer than 2,048 pixels.
    private static func pdfToPNG(_ data: Data) -> Data? {
        guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider),
              let page = document.page(at: 1) else { return nil }
        let box = page.getBoxRect(.cropBox)
        let longest = max(box.width, box.height, 1)
        let scale = min(max(2, 2_048 / longest), 4_096 / longest)
        let width = max(Int((box.width * scale).rounded()), 1)
        let height = max(Int((box.height * scale).rounded()), 1)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -box.minX, y: -box.minY)
        context.drawPDFPage(page)
        return context.makeImage().flatMap(png)
    }
    #endif
}
