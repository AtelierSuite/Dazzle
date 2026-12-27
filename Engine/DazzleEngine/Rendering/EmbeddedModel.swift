import Foundation
#if canImport(ImageIO)
import ImageIO
import CoreGraphics
#endif

extension Presentation {
    public func modelData(for shape: SlideShape, on slide: Slide) -> Data? {
        if let source = keynoteSource, let drawable = source.slides[slide.id]?.drawables[shape.shapeID],
           let key = source.archive[drawable]?.message.message(200)?.reference(1) {
            return source.archive.data[key]?.contents
        }
        if case .picture(let picture) = shape.kind, let path = picture.usdzPath, let original = data(at: path) {
            return original
        }
        guard let source = shape.source, let root = XMLLite.fragment(source, namespaces: OOXML.namespaces) else { return nil }
        func find(_ node: XMLElement) -> String? {
            if node.name.lowercased() == "model3d", let id = node.attribute("embed") { return id }
            for child in node.children { if let id = find(child) { return id } }
            return nil
        }
        guard let id = find(root), let link = slide.relationships.first(where: { $0.id == id && !$0.isExternal }) else { return nil }
        return data(at: PackagePath.resolve(link.target, from: slide.partName ?? "ppt/slides/slide1.xml"))
    }
}

public struct EmbeddedModel: Sendable {
    private typealias Point = SIMD3<Float>
    private struct Triangle: Sendable {
        var a: Int
        var b: Int
        var c: Int
        var color: Point
        var texture: Int?
        var tintIndices: SIMD3<Int32>?
        var unlit = false
        var blend = false
        var opacity: Float = 1
        var cutoff: Float?
    }
    private typealias UV = SIMD2<Float>
    private struct Texture: Sendable {
        var image: Int
        var wrapS: Int
        var wrapT: Int
    }
    private struct Bitmap: Sendable {
        var width: Int
        var height: Int
        var bytes: [UInt8]

        func sample(_ uv: UV, _ texture: Texture) -> SIMD4<Float> {
            func index(_ value: Float, _ mode: Int, _ size: Int) -> Int {
                let t: Float
                switch mode {
                case 33071: t = min(1, max(0, value))
                case 33648: t = 1 - abs(abs(value.truncatingRemainder(dividingBy: 2)) - 1)
                default: t = value - floor(value)
                }
                return min(size - 1, Int(t * Float(size)))
            }
            let offset = 4 * (index(uv.y, texture.wrapT, height) * width + index(uv.x, texture.wrapS, width))
            return SIMD4(Float(bytes[offset]), Float(bytes[offset + 1]), Float(bytes[offset + 2]), Float(bytes[offset + 3])) / 255
        }
    }
    private var colors: [SIMD4<Float>] = []
    private var coordinates: [UV] = []
    private var textures: [Texture] = []
    private var bitmaps: [Int: Bitmap] = [:]
    public private(set) var encodedImages: [Int: Data] = [:]
    private var decodedBytes = 0

    @discardableResult
    public mutating func setImage(_ id: Int, width: Int, height: Int, rgba: Data) -> Bool {
        guard encodedImages[id] != nil, (1...2048).contains(width), (1...2048).contains(height),
              rgba.count == width * height * 4, decodedBytes + rgba.count <= 64 * 1024 * 1024 else { return false }
        bitmaps[id] = Bitmap(width: width, height: height, bytes: Array(rgba))
        encodedImages[id] = nil
        decodedBytes += rgba.count
        return true
    }

    #if canImport(ImageIO)
    private mutating func decodeImages() {
        for id in encodedImages.keys.sorted() {
            guard let data = encodedImages[id],
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 2048
                  ] as CFDictionary) else { continue }
            let w = image.width, h = image.height
            guard (1...2048).contains(w), (1...2048).contains(h), decodedBytes + w * h * 4 <= 64 * 1024 * 1024,
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let buffer = context.data else { continue }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            let bytes = buffer.assumingMemoryBound(to: UInt8.self)
            for i in stride(from: 0, to: w * h * 4, by: 4) where bytes[i + 3] > 0 && bytes[i + 3] < 255 {
                for c in i...i+2 { bytes[c] = UInt8(clamping: Int(bytes[c]) * 255 / Int(bytes[i + 3])) }
            }
            setImage(id, width: w, height: h, rgba: Data(bytes: buffer, count: w * h * 4))
        }
    }
    #endif
    private var vertices: [Point] = []
    private var triangles: [Triangle] = []

    private struct Transform {
        var x = Point(1, 0, 0), y = Point(0, 1, 0), z = Point(0, 0, 1), origin = Point.zero

        func vector(_ p: Point) -> Point { x * p.x + y * p.y + z * p.z }
        func apply(_ p: Point) -> Point { vector(p) + origin }

        func child(_ node: [String: Any]) -> Transform? {
            if let m = (node["matrix"] as? [NSNumber])?.map(\.floatValue) {
                guard m.count == 16 else { return nil }
                func column(_ i: Int) -> Point { Point(m[i], m[i + 1], m[i + 2]) }
                return Transform(x: vector(column(0)), y: vector(column(4)), z: vector(column(8)), origin: apply(column(12)))
            }
            let t = (node["translation"] as? [NSNumber])?.map(\.floatValue) ?? [0, 0, 0]
            let s = (node["scale"] as? [NSNumber])?.map(\.floatValue) ?? [1, 1, 1]
            let q = (node["rotation"] as? [NSNumber])?.map(\.floatValue) ?? [0, 0, 0, 1]
            guard t.count == 3, s.count == 3, q.count == 4 else { return nil }
            let a = q[0], b = q[1], c = q[2], d = q[3]
            let u = Point(1 - 2 * (b*b + c*c), 2 * (a*b + c*d), 2 * (a*c - b*d))
            let v = Point(2 * (a*b - c*d), 1 - 2 * (a*a + c*c), 2 * (b*c + a*d))
            let w = Point(2 * (a*c + b*d), 2 * (b*c - a*d), 1 - 2 * (a*a + b*b))
            return Transform(x: vector(u * s[0]), y: vector(v * s[1]), z: vector(w * s[2]), origin: apply(Point(t[0], t[1], t[2])))
        }
    }

    public init?(_ data: Data) {
        typealias Fields = [String: Any]
        guard (28...128_000_000).contains(data.count) else { return nil }
        if data.starts(with: [0x50, 0x4b, 3, 4]) {
            guard let layer = try? ZipArchive.storedEntries(in: data).first,
                  layer.entry.method == 0, layer.entry.uncompressedSize <= 16_000_000,
                  let source = try? layer.entry.contents(), readUSD(source), normalize() else { return nil }
            return
        }
        if data.starts(with: "#usda".utf8) || data.starts(with: "PXR-USDC".utf8) {
            guard readUSD(data), normalize() else { return nil }
            return
        }
        let bytes = Array(data)
        func word(_ i: Int) -> UInt32 {
            UInt32(bytes[i]) | UInt32(bytes[i + 1]) << 8 | UInt32(bytes[i + 2]) << 16 | UInt32(bytes[i + 3]) << 24
        }
        guard word(0) == 0x46546c67, word(4) == 2, word(8) == bytes.count, word(12) <= bytes.count - 28, word(16) == 0x4e4f534a else { return nil }
        let end = 20 + Int(word(12)), bin = end + 8
        guard bin <= bytes.count, word(end + 4) == 0x004e4942, word(end) <= bytes.count - bin,
              let doc = try? JSONSerialization.jsonObject(with: Data(bytes[20..<end])) as? Fields,
              let views = doc["bufferViews"] as? [Fields], let accessors = doc["accessors"] as? [Fields],
              let meshes = doc["meshes"] as? [Fields] else { return nil }
        let materials = doc["materials"] as? [Fields] ?? []
        func read(_ index: Int, components: Int, color: Bool = false) -> (start: Int, stride: Int, count: Int, type: Int)? {
            guard accessors.indices.contains(index) else { return nil }
            let accessor = accessors[index]
            guard let viewID = accessor["bufferView"] as? Int, views.indices.contains(viewID),
                  let count = accessor["count"] as? Int, (1...900_000).contains(count),
                  let type = accessor["componentType"] as? Int, accessor["sparse"] == nil,
                  accessor["type"] as? String == (components == 1 ? "SCALAR" : "VEC\(components)") else { return nil }
            switch components {
            case 1: guard [5121, 5123, 5125].contains(type) else { return nil }
            default:
                guard type == 5126 || ((components == 2 || color) && [5121, 5123].contains(type)
                    && accessor["normalized"] as? Bool == true) else { return nil }
            }
            let view = views[viewID]
            let base = view["byteOffset"] as? Int ?? 0, offset = accessor["byteOffset"] as? Int ?? 0
            let length = components * (type == 5121 ? 1 : type == 5123 ? 2 : 4)
            let stride = view["byteStride"] as? Int ?? length
            guard view["buffer"] as? Int == 0, let size = view["byteLength"] as? Int, size >= length,
                  base >= 0, size <= Int(word(end)) - base, offset >= 0, offset <= size - length,
                  stride >= length, stride <= 252, count - 1 <= (size - offset - length) / stride else { return nil }
            return (bin + base + offset, stride, count, type)
        }
        let images = doc["images"] as? [Fields] ?? []
        let textureList = doc["textures"] as? [Fields] ?? []
        let samplers = doc["samplers"] as? [Fields] ?? []
        var imageBytes = 0
        func texture(_ pbr: Fields, _ item: Fields, count: Int) -> (Texture, [UV])? {
            guard let info = pbr["baseColorTexture"] as? Fields, let id = info["index"] as? Int, textureList.indices.contains(id),
                  let image = textureList[id]["source"] as? Int, images.indices.contains(image),
                  let view = images[image]["bufferView"] as? Int, views.indices.contains(view),
                  views[view]["buffer"] as? Int == 0, let length = views[view]["byteLength"] as? Int,
                  (8...16_777_216).contains(length) else { return nil }
            let base = views[view]["byteOffset"] as? Int ?? 0
            guard base >= 0, base <= Int(word(end)) - length else { return nil }
            let start = bin + base
            guard bytes[start..<(start + 8)].starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) ||
                  bytes[start..<(start + 3)].starts(with: [255, 216, 255]) else { return nil }
            let mapping = (info["extensions"] as? Fields)?["KHR_texture_transform"] as? Fields
            let set = mapping?["texCoord"] as? Int ?? info["texCoord"] as? Int ?? 0
            guard let accessor = (item["attributes"] as? Fields)?["TEXCOORD_\(set)"] as? Int,
                  let uv = read(accessor, components: 2), uv.count == count else { return nil }
            let scale = mapping?["scale"] as? [Double] ?? [1, 1]
            let offset = mapping?["offset"] as? [Double] ?? [0, 0]
            let angle = mapping?["rotation"] as? Double ?? 0
            guard scale.count == 2, offset.count == 2 else { return nil }
            let cosine = cos(angle), sine = sin(angle)
            func component(_ i: Int) -> Double {
                switch uv.type {
                case 5121: return Double(bytes[i]) / 255
                case 5123: return Double(Int(bytes[i]) | Int(bytes[i + 1]) << 8) / 65535
                default: return Double(Float(bitPattern: word(i)))
                }
            }
            var values: [UV] = []
            for n in 0..<count {
                let i = uv.start + n * uv.stride
                let x = component(i) * scale[0], y = component(i + (uv.type == 5121 ? 1 : uv.type == 5123 ? 2 : 4)) * scale[1]
                let u = offset[0] + cosine * x - sine * y, v = offset[1] + sine * x + cosine * y
                guard abs(u) < 1e10, abs(v) < 1e10 else { return nil }
                values.append(UV(Float(u), Float(v)))
            }
            let sampler = (textureList[id]["sampler"] as? Int).flatMap { samplers.indices.contains($0) ? samplers[$0] : nil }
            return (Texture(image: image, wrapS: sampler?["wrapS"] as? Int ?? 10497,
                            wrapT: sampler?["wrapT"] as? Int ?? 10497), values)
        }
        var instances: [(Int, Transform)] = []
        if let nodes = doc["nodes"] as? [Fields] {
            let scenes = doc["scenes"] as? [Fields] ?? []
            let scene = doc["scene"] as? Int ?? 0
            let roots: [Int]
            if scenes.indices.contains(scene) {
                roots = scenes[scene]["nodes"] as? [Int] ?? []
            } else {
                let children = Set(nodes.flatMap { $0["children"] as? [Int] ?? [] })
                roots = nodes.indices.filter { !children.contains($0) }
            }
            var seen = Set<Int>()
            func visit(_ index: Int, _ parent: Transform, _ depth: Int) -> Bool {
                guard depth < 128, nodes.indices.contains(index), seen.insert(index).inserted,
                      let transform = parent.child(nodes[index]) else { return false }
                if let mesh = nodes[index]["mesh"] as? Int {
                    guard meshes.indices.contains(mesh) else { return false }
                    instances.append((mesh, transform))
                }
                for child in nodes[index]["children"] as? [Int] ?? [] {
                    if !visit(child, transform, depth + 1) { return false }
                }
                return true
            }
            for root in roots where !visit(root, Transform(), 0) { return nil }
        } else {
            instances = meshes.indices.map { ($0, Transform()) }
        }
        for (index, transform) in instances {
            let mesh = meshes[index]
            for item in mesh["primitives"] as? [Fields] ?? [] {
                let mode = item["mode"] as? Int ?? 4
                guard (4...6).contains(mode) else { continue }
                guard let position = (item["attributes"] as? Fields)?["POSITION"] as? Int,
                      let points = read(position, components: 3), vertices.count + points.count <= 500_000 else { return nil }
                let first = vertices.count
                for index in 0..<points.count {
                    let i = points.start + index * points.stride
                    let v = transform.apply(Point(Float(bitPattern: word(i)), Float(bitPattern: word(i + 4)), Float(bitPattern: word(i + 8))))
                    guard v.x.isFinite, v.y.isFinite, v.z.isFinite, abs(v.x) < 1e15, abs(v.y) < 1e15, abs(v.z) < 1e15 else { return nil }
                    vertices.append(v)
                }
                let attribute = (item["attributes"] as? Fields)?["COLOR_0"] as? Int
                if let attribute {
                    guard accessors.indices.contains(attribute) else { return nil }
                    let channels = accessors[attribute]["type"] as? String == "VEC4" ? 4 : 3
                    guard let values = read(attribute, components: channels, color: true), values.count == points.count else { return nil }
                    colors += repeatElement(SIMD4<Float>(repeating: 1), count: first - colors.count)
                    let step = values.type == 5121 ? 1 : values.type == 5123 ? 2 : 4
                    for index in 0..<points.count {
                        var value = SIMD4<Float>(repeating: 1)
                        for channel in 0..<channels {
                            let offset = values.start + index * values.stride + channel * step
                            switch values.type {
                            case 5121: value[channel] = Float(bytes[offset]) / 255
                            case 5123: value[channel] = Float(Int(bytes[offset]) | Int(bytes[offset + 1]) << 8) / 65535
                            default: value[channel] = Float(bitPattern: word(offset))
                            }
                            guard (0...1).contains(value[channel]) else { return nil }
                        }
                        colors.append(value)
                    }
                }
                let material = (item["material"] as? Int).flatMap { materials.indices.contains($0) ? materials[$0] : nil }
                let unlit = (material?["extensions"] as? Fields)?["KHR_materials_unlit"] != nil
                let alphaMode = material?["alphaMode"] as? String
                let cutoff = alphaMode == "MASK" ? Float(material?["alphaCutoff"] as? Double ?? 0.5) : nil
                var opacity: Float = 1
                var color = attribute != nil || material != nil ? Point(repeating: 1) : Point(0.5, 0.7, 0.95)
                if let index = item["material"] as? Int, materials.indices.contains(index),
                   let pbr = materials[index]["pbrMetallicRoughness"] as? Fields, let rgb = pbr["baseColorFactor"] as? [Double],
                   rgb.count == 4, rgb.allSatisfy({ (0...1).contains($0) }) {
                    opacity = Float(rgb[3])
                    color = Point(Float(sqrt(rgb[0])), Float(sqrt(rgb[1])), Float(sqrt(rgb[2])))
                }
                var slot: Int?
                if let id = item["material"] as? Int, materials.indices.contains(id),
                   let pbr = materials[id]["pbrMetallicRoughness"] as? Fields,
                   let (map, values) = texture(pbr, item, count: points.count),
                   let view = images[map.image]["bufferView"] as? Int, let length = views[view]["byteLength"] as? Int,
                   encodedImages[map.image] != nil || (encodedImages.count < 32 && imageBytes + length <= 32 * 1024 * 1024) {
                    if encodedImages[map.image] == nil {
                        let start = bin + (views[view]["byteOffset"] as? Int ?? 0)
                        encodedImages[map.image] = Data(bytes[start..<(start + length)])
                        imageBytes += length
                    }
                    if pbr["baseColorFactor"] == nil { color = Point(repeating: 1) }
                    slot = textures.count
                    textures.append(map)
                    coordinates += values
                } else {
                    coordinates += repeatElement(.zero, count: points.count)
                }
                let indices = (item["indices"] as? Int).flatMap { read($0, components: 1) }
                if item["indices"] != nil && indices == nil { return nil }
                func vertex(_ position: Int) -> Int {
                    guard let indices else { return position }
                    let i = indices.start + indices.stride * position
                    if indices.type == 5125 { return Int(clamping: word(i)) }
                    if indices.type == 5123 { return Int(bytes[i]) | Int(bytes[i + 1]) << 8 }
                    return Int(bytes[i])
                }
                let total = indices?.count ?? points.count
                let faces = mode == 4 ? total / 3 : total - 2
                guard total >= 3, mode != 4 || total % 3 == 0, triangles.count + faces <= 300_000 else { return nil }
                for face in 0..<faces {
                    let i = mode == 4 ? face * 3 : face
                    let reverse = mode == 5 && face % 2 == 1
                    let a = vertex(mode == 6 ? 0 : (reverse ? i + 1 : i))
                    let b = vertex(reverse ? i : i + 1), c = vertex(i + 2)
                    guard max(a, b, c) < points.count else { return nil }
                    triangles.append(Triangle(a: first + a, b: first + b, c: first + c, color: color, texture: slot,
                                              tintIndices: attribute == nil ? nil : SIMD3(Int32(first + a), Int32(first + b), Int32(first + c)),
                                              unlit: unlit, blend: alphaMode == "BLEND",
                                              opacity: opacity, cutoff: cutoff))
                }
            }
        }
        guard normalize() else { return nil }
    }

    func glbForKeynoteMesh() -> Data? {
        let count = triangles.count * 3
        guard count > 0, count <= 500_000 else { return nil }
        var buffer = [Float]()
        buffer.reserveCapacity(count * 9)
        var low = Point(repeating: .infinity), high = Point(repeating: -.infinity)
        for face in triangles {
            let u = vertices[face.b] - vertices[face.a], v = vertices[face.c] - vertices[face.a]
            let n = Point(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
            let length = sqrt(n.x * n.x + n.y * n.y + n.z * n.z)
            let normal = length > 0 ? n / length : Point(0, 0, 1)
            for (corner, index) in [face.a, face.b, face.c].enumerated() {
                let point = vertices[index]
                let tint = face.tintIndices.map { colors[Int($0[corner])] } ?? SIMD4<Float>(repeating: 1)
                for i in 0..<3 {
                    low[i] = min(low[i], point[i])
                    high[i] = max(high[i], point[i])
                    buffer.append(point[i])
                }
                for i in 0..<3 { buffer.append(normal[i]) }
                for i in 0..<3 { buffer.append(min(1, max(0, face.color[i] * tint[i]))) }
            }
        }
        let length = count * 36
        var attributes: [[String: Any]] = [0, 12, 24].map { offset in
            ["bufferView": 0, "byteOffset": offset, "componentType": 5126, "count": count, "type": "VEC3"]
        }
        attributes[0]["min"] = [low.x, low.y, low.z]
        attributes[0]["max"] = [high.x, high.y, high.z]
        let material: [String: Any] = ["doubleSided": true, "pbrMetallicRoughness": ["metallicFactor": 0, "roughnessFactor": 1]]
        let primitive: [String: Any] = ["attributes": ["POSITION": 0, "NORMAL": 1, "COLOR_0": 2], "material": 0]
        let document: [String: Any] = [
            "asset": ["version": "2.0"], "scene": 0, "scenes": [["nodes": [0]]], "nodes": [["mesh": 0]],
            "meshes": [["primitives": [primitive]]], "materials": [material], "accessors": attributes,
            "bufferViews": [["buffer": 0, "byteLength": length, "byteStride": 36, "target": 34962]],
            "buffers": [["byteLength": length]],
        ]
        guard var json = try? JSONSerialization.data(withJSONObject: document, options: [.sortedKeys]) else { return nil }
        while !json.count.isMultiple(of: 4) { json.append(32) }
        var glb = Data()
        func write(_ n: UInt32) {
            withUnsafeBytes(of: n.littleEndian) { glb.append(contentsOf: $0) }
        }
        write(0x46546c67)
        write(2)
        write(UInt32(28 + json.count + length))
        write(UInt32(json.count))
        write(0x4e4f534a)
        glb.append(json)
        write(UInt32(length))
        write(0x004e4942)
        buffer.withUnsafeBytes { glb.append(contentsOf: $0) }
        return glb
    }

    private mutating func normalize() -> Bool {
        guard !triangles.isEmpty, var low = vertices.first else { return false }
        #if canImport(ImageIO)
        decodeImages()
        #endif
        var high = low
        for vertex in vertices {
            for j in 0..<3 { low[j] = min(low[j], vertex[j]); high[j] = max(high[j], vertex[j]) }
        }
        let center = (low + high) / 2
        let size = high - low
        let diagonal = sqrt(size.x * size.x + size.y * size.y + size.z * size.z)
        guard diagonal.isFinite, diagonal > 1e-15 else { return false }
        for index in vertices.indices { vertices[index] = (vertices[index] - center) / diagonal }
        return true
    }

    private mutating func addMesh(points: [Point], colors: [Point], colorIndices: [Int], counts: [Int], indices: [Int],
                                  scale: Point, shift: Point, zUp: Bool) -> Bool {
        guard !points.isEmpty, !counts.isEmpty, vertices.count + points.count <= 500_000 else { return false }
        let first = vertices.count
        for p in points {
            let v = p * scale + shift
            guard abs(v.x) < 1e15, abs(v.y) < 1e15, abs(v.z) < 1e15 else { return false }
            vertices.append(zUp ? Point(v.x, v.z, -v.y) : v)
            coordinates.append(.zero)
        }
        let offset = self.colors.count
        let total = colorIndices.isEmpty ? colors.count : colorIndices.count
        guard colorIndices.allSatisfy({ colors.indices.contains($0) }), total <= 900_000 else { return false }
        let uniform = total == counts.count
        let varying = !uniform && (total == points.count || total == indices.count)
        if varying {
            guard offset + colors.count <= 900_000 else { return false }
            self.colors.append(contentsOf: colors.map { SIMD4($0.x, $0.y, $0.z, 1) })
        }
        func palette(_ index: Int) -> Int { colorIndices.isEmpty ? index : colorIndices[index] }
        func tint(_ corner: Int) -> Int32 {
            Int32(offset + palette(total == points.count ? indices[corner] : corner))
        }
        var start = 0
        for (face, count) in counts.enumerated() {
            guard count >= 3, start + count <= indices.count, triangles.count + count - 2 <= 300_000 else { return false }
            let color = varying ? Point(repeating: 1) : colors.isEmpty ? Point(repeating: 0.8) : colors[palette(uniform ? face : 0)]
            for j in 2..<count {
                let a = indices[start], b = indices[start + j - 1], c = indices[start + j]
                guard max(a, b, c) < points.count else { return false }
                let tints = varying ? SIMD3(tint(start), tint(start + j - 1), tint(start + j)) : nil
                triangles.append(Triangle(a: first + a, b: first + b, c: first + c, color: color, tintIndices: tints))
            }
            start += count
        }
        guard start == indices.count else { return false }
        return true
    }

    private mutating func readUSD(_ data: Data) -> Bool {
        if data.starts(with: "PXR-USDC".utf8) {
            guard let layer = try? CrateLayer(data) else { return false }
            for mesh in layer.meshes {
                guard addMesh(points: mesh.points, colors: mesh.colors, colorIndices: mesh.colorIndices, counts: mesh.counts, indices: mesh.indices,
                              scale: mesh.scale, shift: mesh.shift, zUp: layer.zUp) else { return false }
            }
            return !triangles.isEmpty
        }
        guard data.count <= 16_000_000, data.starts(with: "#usda".utf8) else { return false }
        let bytes = Array(data)
        var cursor = 0
        func token() -> String? {
            while cursor < bytes.count {
                let c = bytes[cursor]
                if c == 35 {
                    while cursor < bytes.count && bytes[cursor] != 10 { cursor += 1 }
                } else if c <= 32 || c == 44 || c == 59 { cursor += 1 }
                else { break }
            }
            guard cursor < bytes.count else { return nil }
            let start = cursor, first = bytes[start]
            cursor += 1
            if first == 34 || first == 64 || first == 60 {
                let delimiter: UInt8 = first == 60 ? 62 : first
                while cursor < bytes.count && bytes[cursor] != delimiter {
                    if bytes[cursor] == 92 && cursor + 1 < bytes.count { cursor += 1 }
                    cursor += 1
                }
                guard cursor < bytes.count else { return nil }
                cursor += 1
            } else if ![40, 41, 61, 91, 93, 123, 125].contains(first) {
                while cursor < bytes.count && bytes[cursor] > 32 &&
                    ![34, 35, 40, 41, 44, 59, 61, 91, 93, 123, 125].contains(bytes[cursor]) { cursor += 1 }
            }
            return String(decoding: bytes[start..<cursor], as: UTF8.self)
        }
        func point() -> Point? {
            guard let x = token().flatMap(Float.init), let y = token().flatMap(Float.init),
                  let z = token().flatMap(Float.init), token() == ")",
                  abs(x) < 1e12, abs(y) < 1e12, abs(z) < 1e12 else { return nil }
            return Point(x, y, z)
        }
        func integers() -> [Int]? {
            guard token() == "=", token() == "[" else { return nil }
            var numbers: [Int] = []
            while let value = token() {
                if value == "]" { return numbers }
                guard let n = Int(value), (0...900_000).contains(n), numbers.count < 900_000 else { return nil }
                numbers.append(n)
            }
            return nil
        }
        var zUp = false, depth = 0, meshDepth = 0, pending = false
        var points: [Point] = [], colors: [Point] = [], colorIndices: [Int] = [], counts: [Int] = [], indices: [Int] = []
        var scale = Point(repeating: 1), shift = Point.zero
        while let word = token() {
            switch word {
            case "upAxis":
                if token() == "=" { zUp = token() == "\"Z\"" }
            case "def":
                pending = token() == "Mesh"
            case "{":
                depth += 1
                if pending {
                    guard meshDepth == 0 else { return false }
                    pending = false
                    meshDepth = depth
                    points = []; colors = []; colorIndices = []; counts = []; indices = []
                    scale = Point(repeating: 1); shift = .zero
                }
            case "}":
                guard depth > 0 else { return false }
                defer { depth -= 1 }
                guard meshDepth == depth else { continue }
                meshDepth = 0
                guard addMesh(points: points, colors: colors, colorIndices: colorIndices, counts: counts, indices: indices,
                              scale: scale, shift: shift, zUp: zUp) else { return false }
            default:
                guard meshDepth > 0, meshDepth == depth else { continue }
                switch word {
                case "points", "primvars:displayColor":
                    guard token() == "=", token() == "[" else { return false }
                    while let next = token() {
                        if next == "]" { break }
                        guard next == "(", let value = point(), points.count + colors.count < 800_000 else { return false }
                        if word == "points" { points.append(value) }
                        else { colors.append(Point(min(1, max(0, value.x)), min(1, max(0, value.y)), min(1, max(0, value.z)))) }
                    }
                case "primvars:displayColor:indices":
                    guard let values = integers() else { return false }
                    colorIndices = values
                case "faceVertexCounts":
                    guard let values = integers() else { return false }
                    counts = values
                case "faceVertexIndices":
                    guard let values = integers() else { return false }
                    indices = values
                case "xformOp:translate", "xformOp:scale":
                    guard token() == "=", token() == "(", let v = point() else { return false }
                    if word == "xformOp:translate" { shift = v } else { scale = v }
                default: break
                }
            }
        }
        return depth == 0 && !pending && !triangles.isEmpty
    }

    public func rgba(yaw: Double, pitch: Double, size: Int = 400) -> Data {
        guard (32...1024).contains(size), yaw.isFinite, pitch.isFinite else { return Data() }
        let cy = Float(cos(yaw)), sy = Float(sin(yaw)), cx = Float(cos(pitch)), sx = Float(sin(pitch))
        let scale = Float(size) * 0.96, center = Float(size) / 2
        let screen = vertices.map { v -> Point in
            let x = v.x * cy + v.z * sy, z = v.z * cy - v.x * sy
            return Point(center + scale * x, center - scale * (v.y * cx - z * sx), scale * (v.y * sx + z * cx))
        }
        var pixels = [UInt8](repeating: 0, count: 4 * size * size)
        var depth = [Float](repeating: -.infinity, count: size * size)
        var remaining = 40_000_000
        var order = triangles.indices.map { $0 }
        if triangles.contains(where: \.blend) {
            func centerDepth(_ face: Triangle) -> Float { screen[face.a].z + screen[face.b].z + screen[face.c].z }
            order.sort {
                let a = triangles[$0], b = triangles[$1]
                if a.blend != b.blend { return b.blend }
                return a.blend && centerDepth(a) < centerDepth(b)
            }
        }
        for index in order {
            let face = triangles[index]
            let a = screen[face.a], b = screen[face.b], c = screen[face.c]
            let u = b - a, v = c - a
            let area = u.x * v.y - u.y * v.x
            guard abs(area) > 0.0001 else { continue }
            let x0 = max(0, Int(min(a.x, b.x, c.x))), x1 = min(size - 1, Int(max(a.x, b.x, c.x)))
            let y0 = max(0, Int(min(a.y, b.y, c.y))), y1 = min(size - 1, Int(max(a.y, b.y, c.y)))
            guard x0 <= x1, y0 <= y1 else { continue }
            remaining -= (x1 - x0 + 1) * (y1 - y0 + 1)
            if remaining < 0 { break }
            let nx = u.y * v.z - u.z * v.y, ny = u.z * v.x - u.x * v.z
            let light = min(1, 0.25 + 0.75 * abs(0.4 * nx + 0.5 * ny + 0.76 * area) / sqrt(nx * nx + ny * ny + area * area))
            let shaded = face.color * (face.unlit ? 255 : light * 255)
            let tint = face.tintIndices.map { colors[Int($0.x)] } ?? SIMD4<Float>(repeating: 1)
            let dt = face.tintIndices.map { colors[Int($0.y)] - tint } ?? .zero
            let ds = face.tintIndices.map { colors[Int($0.z)] - tint } ?? .zero
            let texture = face.texture.map { textures[$0] }
            let bitmap = texture.flatMap { bitmaps[$0.image] }
            let uv = coordinates[face.a], du = coordinates[face.b] - uv, dv = coordinates[face.c] - uv
            for y in y0...y1 {
                for x in x0...x1 {
                    let dx = Float(x) + 0.5 - a.x, dy = Float(y) + 0.5 - a.y
                    let p = (dx * v.y - dy * v.x) / area, q = (u.x * dy - u.y * dx) / area
                    guard p >= 0, q >= 0, p + q <= 1 else { continue }
                    let z = a.z + p * u.z + q * v.z
                    let i = y * size + x
                    guard z > depth[i] else { continue }
                    var color = shaded
                    var alpha = face.opacity
                    if face.tintIndices != nil {
                        let value = tint + dt * p + ds * q
                        color *= Point(sqrt(max(0, value.x)), sqrt(max(0, value.y)), sqrt(max(0, value.z)))
                        alpha *= value.w
                    }
                    if let texture, let bitmap {
                        let texel = bitmap.sample(uv + du * p + dv * q, texture)
                        color *= Point(texel.x, texel.y, texel.z)
                        alpha *= texel.w
                    }
                    if let cutoff = face.cutoff, alpha < cutoff { continue }
                    if face.blend {
                        guard alpha > 0 else { continue }
                        let behind = Float(pixels[4 * i + 3]) / 255 * (1 - alpha)
                        let prior = Point(Float(pixels[4 * i]), Float(pixels[4 * i + 1]), Float(pixels[4 * i + 2]))
                        color = (color * alpha + prior * behind) / (alpha + behind)
                        pixels[4 * i + 3] = UInt8(clamping: Int(((alpha + behind) * 255).rounded()))
                    } else {
                        pixels[4 * i + 3] = 255
                    }
                    depth[i] = z
                    pixels[4 * i] = UInt8(clamping: Int(color.x))
                    pixels[4 * i + 1] = UInt8(clamping: Int(color.y))
                    pixels[4 * i + 2] = UInt8(clamping: Int(color.z))
                }
            }
        }
        return Data(pixels)
    }
}

private struct CrateReader {
    enum Failure: Error { case invalid }

    let bytes: [UInt8]
    var offset: Int
    let end: Int

    init(_ bytes: [UInt8], at offset: Int = 0, end: Int? = nil) {
        self.bytes = bytes
        self.offset = offset
        self.end = end ?? bytes.count
    }

    mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
        guard count >= 0, offset >= 0, count <= end - offset else { throw Failure.invalid }
        defer { offset += count }
        return bytes[offset..<(offset + count)]
    }

    mutating func word(_ width: Int = 8) throws -> UInt64 {
        var result: UInt64 = 0
        for byte in try take(width).reversed() { result = result << 8 | UInt64(byte) }
        return result
    }

    mutating func size(_ maximum: Int) throws -> Int {
        let value = try word()
        guard value <= UInt64(maximum) else { throw Failure.invalid }
        return Int(value)
    }

    mutating func block(limit: Int) throws -> CrateReader {
        let count = try size(end - offset)
        let input = try take(count)
        guard input.first == 0 else { throw Failure.invalid }
        var stream = CrateReader(bytes, at: input.startIndex + 1, end: input.endIndex)
        var output: [UInt8] = []
        func length(_ nibble: Int) throws -> Int {
            var length = nibble
            if length == 15 {
                while true {
                    let extra = Int(try stream.word(1))
                    length += extra
                    guard length <= limit else { throw Failure.invalid }
                    if extra != 255 { break }
                }
            }
            return length
        }
        while stream.offset < stream.end {
            let tag = Int(try stream.word(1))
            let literals = try length(tag >> 4)
            guard literals <= limit - output.count else { throw Failure.invalid }
            output += try stream.take(literals)
            if stream.offset == stream.end { break }
            let distance = Int(try stream.word(2))
            let repeatCount = try length(tag & 15) + 4
            guard distance > 0, distance <= output.count, repeatCount <= limit - output.count else { throw Failure.invalid }
            for _ in 0..<repeatCount { output.append(output[output.count - distance]) }
        }
        return CrateReader(output)
    }

    mutating func integers(_ count: Int) throws -> [Int] {
        var input = try block(limit: 4 + (count + 3) / 4 + count * 4)
        let common = Int32(truncatingIfNeeded: try input.word(4))
        let codes = try input.take((count + 3) / 4)
        var last: Int32 = 0
        var result: [Int] = []
        result.reserveCapacity(count)
        for i in 0..<count {
            switch (codes[codes.startIndex + i / 4] >> ((i % 4) * 2)) & 3 {
            case 0: last &+= common
            case 1: last &+= Int32(Int8(truncatingIfNeeded: try input.word(1)))
            case 2: last &+= Int32(Int16(truncatingIfNeeded: try input.word(2)))
            default: last &+= Int32(truncatingIfNeeded: try input.word(4))
            }
            result.append(Int(last))
        }
        return result
    }
}

private struct CrateLayer {
    typealias Point = SIMD3<Float>
    struct Mesh {
        var points: [Point] = []
        var colors: [Point] = []
        var colorIndices: [Int] = []
        var counts: [Int] = []
        var indices: [Int] = []
        var shift = Point.zero
        var scale = Point(repeating: 1)
    }
    var meshes: [Mesh] = []
    var zUp = false

    init(_ data: Data) throws {
        let bad = CrateReader.Failure.invalid
        let bytes = Array(data)
        guard bytes.count >= 88, bytes.starts(with: "PXR-USDC".utf8), bytes[8] == 0, bytes[9] >= 7 else { throw bad }
        var directory = CrateReader(bytes, at: 16)
        let table = try directory.size(bytes.count)
        directory.offset = table
        var sections: [String: CrateReader] = [:]
        var payloadEnd = table
        for _ in 0..<(try directory.size(64)) {
            let name = String(decoding: try directory.take(16).prefix { $0 != 0 }, as: UTF8.self)
            let start = try directory.size(table)
            let length = try directory.size(table - start)
            guard start >= 88, sections[name] == nil else { throw bad }
            sections[name] = CrateReader(bytes, at: start, end: start + length)
            payloadEnd = min(payloadEnd, start)
        }
        guard var tokens = sections["TOKENS"], var fields = sections["FIELDS"],
              var sets = sections["FIELDSETS"], var paths = sections["PATHS"], var specs = sections["SPECS"] else { throw bad }
        let tokenCount = try tokens.size(200_000)
        let tokenSize = try tokens.size(8_000_000)
        let names = try tokens.block(limit: tokenSize).bytes
        guard names.count == tokenSize else { throw bad }
        var strings: [String] = []
        var start = 0
        for i in names.indices where names[i] == 0 {
            guard strings.count < tokenCount else { throw bad }
            strings.append(String(decoding: names[start..<i], as: UTF8.self))
            start = i + 1
        }
        guard strings.count == tokenCount else { throw bad }
        let fieldCount = try fields.size(300_000)
        let keys = try fields.integers(fieldCount)
        var values = try fields.block(limit: fieldCount * 8)
        var reps: [UInt64] = []
        for _ in keys { reps.append(try values.word()) }
        let members = try sets.integers(sets.size(1_000_000))
        let pathCount = try paths.size(300_000)
        let encoded = try paths.size(pathCount)
        let ids = try paths.integers(encoded)
        let elements = try paths.integers(encoded)
        let jumps = try paths.integers(encoded)
        var parents = [Int](repeating: -1, count: pathCount)
        var namesByID = [Int](repeating: -1, count: pathCount)
        var siblings: [Int: Int] = [:]
        var parent = -1
        for i in ids.indices {
            let id = ids[i]
            guard parents.indices.contains(id), elements[i] != Int.min else { throw bad }
            if let sibling = siblings.removeValue(forKey: i) { parent = sibling }
            parents[id] = parent
            namesByID[id] = abs(elements[i])
            if jumps[i] > 0 {
                guard jumps[i] < encoded - i else { throw bad }
                siblings[i + jumps[i]] = parent
            }
            if jumps[i] == -1 || jumps[i] > 0 { parent = id }
        }
        let total = try specs.size(pathCount)
        let specIDs = try specs.integers(total)
        let offsets = try specs.integers(total)
        let types = try specs.integers(total)
        var budget = 2_000_000
        var properties: [Int: [String: UInt64]] = [:]
        var meshIDs: [Int] = []
        for i in specIDs.indices {
            let id = specIDs[i]
            guard parents.indices.contains(id), strings.indices.contains(namesByID[id]) else { throw bad }
            var index = offsets[i]
            while members.indices.contains(index), members[index] != -1 {
                let slot = members[index]
                budget -= 1
                guard budget >= 0, keys.indices.contains(slot), strings.indices.contains(keys[slot]) else { throw bad }
                index += 1
                let key = strings[keys[slot]], rep = reps[slot]
                if key == "default", types[i] == 1 {
                    let name = strings[namesByID[id]]
                    if ["points", "faceVertexCounts", "faceVertexIndices", "primvars:displayColor", "primvars:displayColor:indices", "xformOp:translate", "xformOp:scale"].contains(name) {
                        properties[parents[id], default: [:]][name] = rep
                    }
                } else if (key == "typeName" || key == "upAxis"), rep >> 48 == 0x400b {
                    let token = rep & 0xffff_ffff_ffff
                    guard token < UInt64(strings.count) else { throw bad }
                    let text = strings[Int(token)]
                    if key == "typeName", text == "Mesh" { meshIDs.append(id) }
                    if key == "upAxis" { zUp = text == "Z" }
                }
            }
        }
        func reader(_ rep: UInt64) throws -> CrateReader {
            let offset = rep & 0xffff_ffff_ffff
            guard offset >= 88, offset < UInt64(payloadEnd) else { throw bad }
            return CrateReader(bytes, at: Int(offset), end: payloadEnd)
        }
        func ints(_ rep: UInt64) throws -> [Int] {
            guard rep >> 48 == 0x8003 || rep >> 48 == 0xa003 else { throw bad }
            var input = try reader(rep)
            let count = try input.size(900_000)
            budget -= count
            guard budget >= 0 else { throw bad }
            let result: [Int]
            if rep >> 48 == 0xa003 && count >= 16 {
                result = try input.integers(count)
            } else {
                result = try (0..<count).map { _ in Int(Int32(truncatingIfNeeded: try input.word(4))) }
            }
            guard result.allSatisfy({ $0 >= 0 }) else { throw bad }
            return result
        }
        func vectors(_ rep: UInt64, array: Bool) throws -> [Point] {
            let type = (rep >> 48) & 255
            guard type == 24 || type == 23 else { throw bad }
            if !array, rep >> 56 == 0x40 {
                func component(_ n: Int) -> Float { Float(Int8(truncatingIfNeeded: rep >> (n * 8))) }
                return [Point(component(0), component(1), component(2))]
            }
            guard rep >> 56 == (array ? 128 : 0) else { throw bad }
            var input = try reader(rep)
            let count = array ? try input.size(500_000) : 1
            budget -= count
            guard budget >= 0 else { throw bad }
            func component() throws -> Float {
                let x = type == 24 ? Float(bitPattern: UInt32(try input.word(4))) : Float(Double(bitPattern: try input.word()))
                guard abs(x) < 1e12 else { throw bad }
                return x
            }
            return try (0..<count).map { _ in try Point(component(), component(), component()) }
        }
        for id in meshIDs {
            guard let attrs = properties[id], let points = attrs["points"], let counts = attrs["faceVertexCounts"],
                  let indices = attrs["faceVertexIndices"] else { continue }
            var mesh = Mesh()
            mesh.points = try vectors(points, array: true)
            mesh.counts = try ints(counts)
            mesh.indices = try ints(indices)
            if let indices = attrs["primvars:displayColor:indices"] { mesh.colorIndices = try ints(indices) }
            if let color = attrs["primvars:displayColor"] {
                mesh.colors = try vectors(color, array: true).map {
                    Point(min(1, max(0, $0.x)), min(1, max(0, $0.y)), min(1, max(0, $0.z)))
                }
            }
            var node = id
            for _ in 0..<64 where node >= 0 {
                if let attrs = properties[node] {
                    if let scale = attrs["xformOp:scale"] {
                        let factor = try vectors(scale, array: false)[0]
                        mesh.scale *= factor
                        mesh.shift *= factor
                    }
                    if let shift = attrs["xformOp:translate"] { mesh.shift += try vectors(shift, array: false)[0] }
                }
                node = parents[node]
            }
            guard node == -1 else { throw bad }
            meshes.append(mesh)
        }
    }
}
