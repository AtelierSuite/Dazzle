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

    @Test func binaryUSDCube() throws {
        let crate = try #require(Data(base64Encoded: """
        UFhSLVVTREMACAAAAAAAAD8EAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
        AAAAAAAAAAAAAAEAAAAAAAAAAgAAAAEAAAAAAAAACwAAAAUAAAAAAAAADgAAAA8AAAAQAAAAEQAAABIAAAAGAAAAAAAAAAQAAAAEAAAA
        BAAAAAQAAAAEAAAABAAAABgAAAAAAAAAHgAAAAAAAAAA8AwBAAAAAVRFRUVVAAP///sE/AAE/AAE/AAE/fwAAAAAAAAIAAAAAAAAAAAA
        gL8AAIC/AACAPwAAgD8AAIC/AACAPwAAgD8AAIA/AACAPwAAgL8AAIA/AACAPwAAgL8AAIC/AACAvwAAgD8AAIC/AACAvwAAgD8AAIA/
        AACAvwAAgL8AAIA/AACAvwYAAAAAAAAAAACAPwAAAAAAAAAAAAAAAAAAAAAAAIA/AAAAAAAAgD8AAAAAAAAAAAAAgD8AAAAAAAAAAAAA
        gD8AAAAAAAAAAAAAgD8AAAAAHQAAAAAAAAAPAQAAAAAAAAUBAAAAAAAAAPGBOy0pAGRlZmF1bHRQcmltAFJvb3QAbWV0ZXJzUGVyVW5p
        dAB1cEF4aXMAWQBwcmltQ2hpbGRyZW4AAHNwZWNpZmllcgB0eXBlTmFtZQBYZm9ybQBCb3gATWVzaABwcm9wZXJ0aWVzAGZhY2VWZXJ0
        ZXhDb3VudHMAZmFjZVZlcnRleEluZGljZXMAcG9pbnRzZQD0LXZhcnM6ZGlzcGxheUNvbG9yAHN1YmRpdmlzaW9uU2NoZW1lAGN1c3Rv
        bQBpbnRbXQB2YXJpYWJpbGl0ec4AAlAAYDNmW10AY0MAAQoA8QJpbnRlcnBvbGF0aW9uAHVuabEAsHRva2VuAG5vbmUAAAAAAAAAAAAW
        AAAAAAAAAB4AAAAAAAAAAPAMAQAAAERRVVRVAQICAv0DBAb2DADzDfMNA/AMigAAAAAAAAAAIAIAAQCwC0AAAIA/AAAJQAUPAEEAC0BY
        CAARKQYAUAAAKkAKBwBBAAtAZAgAMSkADAgAMQtAcAgABCgAMQFAFBAAAFAAAAIAMCxAjAcAQgADgKwIACGgFwgAMQtA4AgAMRiAGAgA
        QAtASAEJADAYgBoHAEMAC0AbCAABFwCwACxAHAAAAAAAC0AnAAAAAAAAACoAAAAAAAAAAPAYAQAAAAEFFQUUVFVVVBAA/AX5BQP3CvMK
        AvIKBf0E8AoH+wbtCgrqCAAAAAAAAAAIAAAAAAAAAAkAAAAAAAAAAHABAAAAAQAADAAAAAAAAAAAoP////9VAAf7CecLAAAAAAAAAACQ
        AAAAAEFA/wH+CAAAAAAAAAAJAAAAAAAAAABwAQAAAAEAAAwAAAAAAAAAAKAFAAAAUUAABAQGCwAAAAAAAAAAkAAAAABFAAf/+wYAAAAA
        AAAAVE9LRU5TAAAAAAAAAAAAAJgBAAAAAAAAHQEAAAAAAABTVFJJTkdTAAAAAAAAAAAAtQIAAAAAAAAIAAAAAAAAAEZJRUxEUwAAAAAA
        AAAAAAC9AgAAAAAAAMAAAAAAAAAARklFTERTRVRTAAAAAAAAAH0DAAAAAAAAOgAAAAAAAABQQVRIUwAAAAAAAAAAAAAAtwMAAAAAAABI
        AAAAAAAAAFNQRUNTAAAAAAAAAAAAAAD/AwAAAAAAAEAAAAAAAAAA
        """, options: .ignoreUnknownCharacters))
        let package = try ZipArchive.archive(entries: [("Cube.usdc", crate)], compresses: false)
        for source in [crate, package] {
            let model = try #require(EmbeddedModel(source))
            for (channel, yaw) in [0.0, Double.pi / 2, Double.pi].enumerated() {
                let pixels = model.rgba(yaw: yaw, pitch: 0, size: 64)
                let middle = (32 * 64 + 32) * 4
                #expect(pixels[middle + channel] > 180)
                #expect(pixels[middle + (channel + 1) % 3] == 0)
                #expect(pixels[middle + 3] == 255)
            }
        }
        for count in stride(from: 0, to: crate.count, by: 19) {
            #expect(EmbeddedModel(Data(crate.prefix(count))) == nil)
        }
        var invalid = crate
        invalid.replaceSubrange(16..<24, with: [UInt8](repeating: 255, count: 8))
        #expect(EmbeddedModel(invalid) == nil)
    }

    @Test func indexedUSDColors() throws {
        let layer = """
        #usda 1.0
        def Mesh "Panel" {
            int[] faceVertexCounts = [3, 3]
            int[] faceVertexIndices = [0, 1, 2, 0, 2, 3]
            point3f[] points = [(-1,-1,0), (1,-1,0), (1,1,0), (-1,1,0)]
            color3f[] primvars:displayColor = [(1,0,0), (0,0,1)] (interpolation = "faceVarying")
            int[] primvars:displayColor:indices = [1,1,1,0,0,0]
        }
        """
        let model = try #require(EmbeddedModel(Data(layer.utf8)))
        let pixels = model.rgba(yaw: 0, pitch: 0, size: 64)
        #expect(pixels[4 * (20 * 64 + 20)] > 180)
        #expect(pixels[4 * (44 * 64 + 44) + 2] > 180)
        let invalid = layer.replacingOccurrences(of: "[1,1,1,0,0,0]", with: "[1,1,2,0,0,0]")
        #expect(EmbeddedModel(Data(invalid.utf8)) == nil)
    }

    @Test func usdMesh() throws {
        let layer = """
        #usda 1.0
        (upAxis = "Z")
        def Xform "Scene" {
            def Mesh "Block" {
                int[] faceVertexCounts = [4]
                int[] faceVertexIndices = [0, 1, 2, 3]
                point3f[] points = [(-1,0,-1), (1,0,-1), (1,0,1), (-1,0,1)]
                color3f[] primvars:displayColor = [(0, 1, 0)]
            }
        }
        """
        let data = try ZipArchive.archive(entries: [("Scene.usda", Data(layer.utf8))], compresses: false)
        let model = try #require(EmbeddedModel(data))
        let image = model.rgba(yaw: 0, pitch: 0, size: 64)
        let center = 4 * (32 * 64 + 32)
        #expect(image[center] == 0)
        #expect(image[center + 1] > 150)
        #expect(image[center + 3] == 255)
        #expect(image != model.rgba(yaw: 1, pitch: 0.4, size: 64))
        let invalid = layer.replacingOccurrences(of: "2, 3]", with: "2, 4]")
        #expect(EmbeddedModel(Data(invalid.utf8)) == nil)
        #expect(EmbeddedModel(Data(layer.dropLast().utf8)) == nil)
    }

    @Test func unicodeLabels() throws {
        var data = header
        data += words([24, 12, 255, 22, 12, 30])
        data += words([84, 84, 0, 0, 0, 0, 1, 0, 0, 50, 32, 4, 76, 0, 0, 0, 0, 0, 0])
        data += words([0x00266771, 0x003c4eac])
        let picture = try #require(Metafile(Data(data)))
        let svg = String(decoding: picture.svg, as: UTF8.self)
        #expect(svg.contains("東&amp;京&lt;"))
        #expect(svg.contains("text-anchor=\"middle\""))
        #expect(svg.contains("#ff0000"))
        #if canImport(CoreGraphics)
        let raster = try #require(picture.image(size: 200))
        let bytes = try #require(raster.dataProvider?.data)
        #expect((bytes as Data).contains { $0 > 0 })
        #endif
        #expect(Metafile(Data(data.dropLast())) == nil)
        data.replaceSubrange(160..<164, with: words([0x7fffffff]))
        #expect(Metafile(Data(data)) == nil)
    }

    @Test func plusLabels() throws {
        let font = words([0x06014008, 44, 32, 1, Float(16).bitPattern, 2, 3, 0, 4, 0x00650054, 0x00740073])
        let draw = words([0x8001401c, 44, 32, 0x80336699, 0xffffffff, 2, 0, 0, 0, 0, 0x4eac6771])
        let picture = try #require(Metafile(Data(header + words([70, 104, 92, 0x2b464d45]) + font + draw)))
        let svg = String(decoding: picture.svg, as: UTF8.self)
        #expect(svg.contains("東京"))
        #expect(svg.contains("font-family=\"Test\""))
        #expect(svg.contains("font-weight=\"bold\""))
        #expect(svg.contains("#336699"))
        #expect(picture.marks.first?.opacity == CGFloat(128) / 255)
    }

    @Test func windowsLabels() throws {
        var data: [UInt8] = [1, 0, 9, 0] + Array(repeating: 0, count: 14)
        data += [5, 0, 0, 0, 12, 2, 50, 0, 100, 0]
        data += [8, 0, 0, 0, 33, 5, 3, 0, 65, 38, 66, 0, 10, 0, 20, 0]
        let picture = try #require(Metafile(Data(data)))
        #expect(String(decoding: picture.svg, as: UTF8.self).contains("A&amp;B"))
        #expect(picture.marks.first?.points.first == CGPoint(x: 20, y: 10))
    }

    @Test(arguments: ["MASK", "BLEND", "OPAQUE"]) func vertexMaterials(_ mode: String) throws {
        let front: [Float] = [-1, -1, 0.2, 1, -1, 0.2, 0, 1, 0.2]
        let back: [Float] = [-1, -1, -0.2, 1, -1, -0.2, 0, 1, -0.2]
        let colors: [UInt8] = [255, 0, 0, 128, 255, 0, 0, 128, 255, 0, 0, 128]
        let payload = words((front + back).map(\.bitPattern)) + colors
        var json = """
        {"asset":{"version":"2.0"},"buffers":[{"byteLength":84}],
        "bufferViews":[{"buffer":0,"byteLength":72},{"buffer":0,"byteOffset":72,"byteLength":12}],
        "accessors":[{"bufferView":0,"count":3,"type":"VEC3","componentType":5126},
        {"bufferView":0,"byteOffset":36,"count":3,"type":"VEC3","componentType":5126},
        {"bufferView":1,"count":3,"type":"VEC4","componentType":5121,"normalized":true}],
        "materials":[{"extensions":{"KHR_materials_unlit":{}},"alphaMode":"\(mode)","pbrMetallicRoughness":{"baseColorFactor":[1,1,1,0.5]}},
        {"extensions":{"KHR_materials_unlit":{}},"alphaMode":"BLEND","pbrMetallicRoughness":{"baseColorFactor":[0,0,1,0.5]}}],
        "meshes":[{"primitives":[{"material":0,"attributes":{"POSITION":0,"COLOR_0":2}},{"material":1,"attributes":{"POSITION":1}}]}]}
        """
        while json.utf8.count % 4 != 0 { json += " " }
        let count = UInt32(json.utf8.count)
        let data = words([0x46546c67, 2, count + 112, count, 0x4e4f534a]) + Array(json.utf8) + words([84, 0x004e4942]) + payload
        let model = try #require(EmbeddedModel(Data(data)))
        for yaw in [0.0, 0.4] {
            let image = model.rgba(yaw: yaw, pitch: 0, size: 64)
            let offset = 4 * (32 * 64 + 32)
            let pixel = Array(image[offset..<(offset + 4)])
            switch mode {
            case "MASK": #expect(pixel == [0, 0, 255, 128])
            case "BLEND":
                #expect((100...104).contains(pixel[0]))
                #expect((150...155).contains(pixel[2]))
                #expect(pixel[3] == 160)
            default: #expect(pixel == [255, 0, 0, 255])
            }
        }
    }

    @Test(arguments: [5, 6]) func stripAndFan(_ mode: Int) throws {
        var json = """
        {"asset":{"version":"2.0"},"buffers":[{"byteLength":48}],"bufferViews":[{"buffer":0,"byteLength":48}],
        "accessors":[{"bufferView":0,"count":4,"type":"VEC3","componentType":5126}],"meshes":[{"primitives":[{"mode":\(mode),"attributes":{"POSITION":0}}]}]}
        """
        while json.utf8.count % 4 != 0 { json += " " }
        let count = UInt32(json.utf8.count)
        let sign: Float = mode == 5 ? -1 : 1
        let vertices: [Float] = [-1, -1, 0, 1, -1, 0, sign, 1, 0, -sign, 1, 0]
        var data = Data(words([0x46546c67, 2, count + 76, count, 0x4e4f534a]))
        data += Data(json.utf8)
        data += Data(words([48, 0x004e4942] + vertices.map(\.bitPattern)))
        let model = try #require(EmbeddedModel(data))
        let image = model.rgba(yaw: 0, pitch: 0, size: 64)
        for y in [20, 44] {
            for x in [20, 44] { #expect(image[4 * (y * 64 + x) + 3] == 255) }
        }
    }

    @Test(arguments: [false, true]) func texturedModel(_ rotate: Bool) throws {
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAFElEQVR4nGP4z8DwHwyBNBAwMAAARssH+dQXp8kAAAAASUVORK5CYII="))
        let transform = rotate ? #","extensions":{"KHR_texture_transform":{"offset":[1,1],"scale":[-1,-1]}}"# : ""
        let positions: [Float] = [-1, -1, 0, 1, -1, 0, -1, 1, 0, 1, 1, 0]
        var bin = Data(words(positions.map(\.bitPattern)))
        bin += Data([0, 255, 0, 0, 255, 255, 0, 0, 0, 0, 0, 0, 255, 0, 0, 0])
        bin += png
        while bin.count % 4 != 0 { bin.append(0) }
        var json = """
        {"asset":{"version":"2.0"},"buffers":[{"byteLength":\(bin.count)}],
        "bufferViews":[{"buffer":0,"byteLength":48},{"buffer":0,"byteOffset":48,"byteLength":16,"byteStride":4},
        {"buffer":0,"byteOffset":64,"byteLength":\(png.count)}],
        "accessors":[{"bufferView":0,"count":4,"type":"VEC3","componentType":5126},
        {"bufferView":1,"count":4,"type":"VEC2","componentType":5121,"normalized":true}],
        "images":[{"bufferView":2,"mimeType":"image/png"}],"textures":[{"source":0}],
        "materials":[{"alphaMode":"MASK","pbrMetallicRoughness":{"baseColorTexture":{"index":0\(transform)}}}],
        "meshes":[{"primitives":[{"mode":5,"material":0,"attributes":{"POSITION":0,"TEXCOORD_0":1}}]}]}
        """
        while json.utf8.count % 4 != 0 { json += " " }
        let count = UInt32(json.utf8.count)
        var data = Data(words([0x46546c67, 2, count + 28 + UInt32(bin.count), count, 0x4e4f534a]))
        data += Data(json.utf8)
        data += Data(words([UInt32(bin.count), 0x004e4942]))
        data += bin
        var model = try #require(EmbeddedModel(data))
        #if !canImport(ImageIO)
        #expect(model.encodedImages[0] == png)
        let oversized = model.setImage(0, width: Int.max, height: 2, rgba: png)
        #expect(!oversized)
        let pixels = Data([255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 0, 0])
        let accepted = model.setImage(0, width: 2, height: 2, rgba: pixels)
        #expect(accepted)
        #endif
        #expect(model.encodedImages.isEmpty)
        let image = model.rgba(yaw: 0, pitch: 0, size: 64)
        func pixel(_ x: Int, _ y: Int, _ channel: Int) -> UInt8 {
            image[4 * ((rotate ? 63 - y : y) * 64 + (rotate ? 63 - x : x)) + channel]
        }
        #expect(pixel(20, 20, 0) > 180 && pixel(20, 20, 1) == 0)
        #expect(pixel(44, 20, 1) > 180 && pixel(44, 20, 2) == 0)
        #expect(pixel(20, 44, 2) > 180 && pixel(20, 44, 0) == 0)
        #expect(pixel(44, 44, 3) == 0)
    }

    @Test func embeddedModel() throws {
        var json = """
        {"asset":{"version":"2.0"},"buffers":[{"byteLength":36}],"bufferViews":[{"buffer":0,"byteLength":36}],
        "accessors":[{"bufferView":0,"count":3,"type":"VEC3","componentType":5126}],"meshes":[{"primitives":[{"attributes":{"POSITION":0}}]}]}
        """
        while json.utf8.count % 4 != 0 { json += " " }
        let count = UInt32(json.utf8.count)
        let vertices: [Float] = [-1, -1, 0, 1, -1, 0, 0, 1, 0]
        var data = Data(words([0x46546c67, 2, count + 64, count, 0x4e4f534a]))
        data += Data(json.utf8)
        data += Data(words([36, 0x004e4942] + vertices.map(\.bitPattern)))
        let model = try #require(EmbeddedModel(data))
        let front = model.rgba(yaw: 0, pitch: 0, size: 64)
        #expect(front[4 * (32 * 64 + 32) + 3] == 255)
        #expect(front != model.rgba(yaw: .pi / 2, pitch: 0, size: 64))
        func instances(_ graph: String) -> EmbeddedModel? {
            var scene = String(json.trimmingCharacters(in: .whitespacesAndNewlines).dropLast()) + "," + graph + "}"
            while scene.utf8.count % 4 != 0 { scene += " " }
            let length = UInt32(scene.utf8.count)
            var document = Data(words([0x46546c67, 2, length + 64, length, 0x4e4f534a]))
            document += Data(scene.utf8)
            document += data.suffix(44)
            return EmbeddedModel(document)
        }
        let pair = try #require(instances(#""nodes":[{"children":[1,2]},{"mesh":0,"translation":[-2,0,0]},{"mesh":0,"translation":[2,0,0]}],"scenes":[{"nodes":[0]}]"#))
        let rendered = pair.rgba(yaw: 0, pitch: 0, size: 64)
        #expect(rendered[4 * (32 * 64 + 32) + 3] == 0)
        #expect(rendered[4 * (32 * 64 + 12) + 3] == 255)
        #expect(rendered[4 * (32 * 64 + 51) + 3] == 255)
        #expect(instances(#""nodes":[{"mesh":0,"children":[0]}],"scenes":[{"nodes":[0]}]"#) == nil)
        #expect(EmbeddedModel(data.dropLast()) == nil)
        data.replaceSubrange(12..<16, with: words([UInt32.max]))
        #expect(EmbeddedModel(data) == nil)
    }

    @Test func curvesAndPolygons() throws {
        let start = words([27, 16, 0, 0])
        let curve = words([88, 40, 0, 0, 100, 50, 3, 0x00320000, 0x00320064, 100])
        let line = words([54, 16, 90, 25])
        let paths = words([91, 64, 0, 0, 100, 50, 2, 6, 3, 3, 0, 10, 0x000a000a, 20, 30, 0x000a001e])
        let drawing = try #require(Metafile(Data(header + start + curve + line + paths)))
        try #require(drawing.marks.count == 3)
        #expect(drawing.marks[0].points[8] == CGPoint(x: 50, y: 37.5))
        #expect(drawing.marks[1].points.first == CGPoint(x: 100, y: 0))
        #expect(drawing.marks[2].closed && drawing.marks[2].contours.count == 1)
        #expect(Metafile(Data(header + Array(paths.dropLast()))) == nil)
    }

    @Test(arguments: [false, true])
    func compoundPath(winding: Bool) throws {
        var bytes = header
        bytes += words([19, 12, winding ? 2 : 1, 33, 8, 19, 12, winding ? 1 : 2, 34, 12, UInt32.max])
        bytes += words([59, 8, 43, 24, 0, 0, 50, 50, 43, 24, 10, 10, 40, 40, 60, 8])
        bytes += words([39, 24, 1, 0, 255, 0, 37, 12, 1, 62, 24, 0, 0, 50, 50])
        let drawing = try #require(Metafile(Data(bytes)))
        try #require(drawing.marks.count == 1)
        let mark = drawing.marks[0]
        #expect(mark.fill == 0xff0000)
        #expect(mark.stroke == nil)
        #expect(mark.contours.count == 1)
        #expect(mark.evenOdd == !winding)
        let svg = String(decoding: drawing.svg, as: UTF8.self)
        #expect(svg.contains("<path"))
        #expect(svg.contains(winding ? "nonzero" : "evenodd"))
        var pixels = Data()
        let items = try #require(drawing.drawing(pixels: &pixels)["marks"] as? [[String: Any]])
        #expect((items.first?["contours"] as? [[Double]])?.first?.count == 8)
        #if canImport(CoreGraphics)
        let image = try #require(drawing.image(size: 100))
        let data = try #require(image.dataProvider?.data)
        let pointer = try #require(CFDataGetBytePtr(data))
        #expect(pointer[25 * image.bytesPerRow + 25 * 4 + 3] == (winding ? 255 : 0))
        #endif
    }

    @Test(arguments: [1, 2, 3, 4, 5])
    func selectClipPath(_ mode: UInt32) throws {
        let initial = words([30, 24, 0, 0, 60, 50])
        let path = words([59, 8, 43, 24, 40, 0, 90, 50, 60, 8, 67, 12, mode])
        let box = words([43, 24, 0, 0, 100, 50])
        let drawing = try #require(Metafile(Data(header + initial + path + box)))
        #expect(drawing.marks.count == 1)
        #expect(drawing.marks.first?.clip == 1)
        var bytes = Data()
        let clips = try #require(drawing.drawing(pixels: &bytes)["clips"] as? [[String: Any]])
        try #require(clips.count == 2)
        #expect(clips[1]["parent"] as? Int == (mode == 5 ? -1 : 0))
        #expect(String(decoding: drawing.svg, as: UTF8.self).contains("mask=\"url(#clip1)\""))
        #if canImport(CoreGraphics)
        let image = try #require(drawing.image(size: 100))
        let data = try #require(image.dataProvider?.data)
        let pointer = try #require(CFDataGetBytePtr(data))
        let visible = [20, 50, 75, 95].map { pointer[25 * image.bytesPerRow + $0 * 4 + 3] > 128 }
        let expected = [[false, true, false, false], [true, true, true, false], [true, false, true, false],
                        [true, false, false, false], [false, true, true, false]]
        #expect(visible == expected[Int(mode) - 1])
        #endif
    }

    @Test func restoreClipAndRegion() throws {
        var bytes = header
        bytes += words([30, 24, 0, 0, 50, 50, 33, 8, 29, 24, 10, 10, 40, 40])
        bytes += words([43, 24, 0, 0, 100, 50, 34, 12, UInt32.max, 43, 24, 0, 0, 10, 10])
        bytes += words([75, 64, 48, 5, 32, 1, 1, 16, 70, 0, 90, 50, 70, 0, 90, 50])
        bytes += words([43, 24, 0, 0, 100, 50, 75, 16, 0, 5, 43, 24, 0, 40, 100, 50])
        let drawing = try #require(Metafile(Data(bytes)))
        #expect(drawing.marks.map(\.clip) == [1, 0, 2, nil])
    }

    @Test func clippedWMF() throws {
        var bytes = words([0x9ac6cdd7, 0, 0x00640000, 0x05a00032, 0])
        bytes += [0, 0, 1, 0, 9, 0] + [UInt8](repeating: 0, count: 14)
        bytes += [7, 0, 0, 0, 0x16, 4, 40, 0, 80, 0, 10, 0, 10, 0]
        bytes += [7, 0, 0, 0, 0x15, 4, 35, 0, 60, 0, 15, 0, 20, 0]
        bytes += [7, 0, 0, 0, 0x1b, 4, 50, 0, 100, 0, 0, 0, 0, 0]
        let drawing = try #require(Metafile(Data(bytes)))
        #expect(drawing.marks.first?.clip == 1)
        #expect(String(decoding: drawing.svg, as: UTF8.self).contains("M60.0,35.0"))
    }

    @Test func plusClipState() throws {
        var records = words([0x4032, 28, 16, 0, 0, Float(70).bitPattern, Float(50).bitPattern, 0x4025, 16, 4, 2])
        records += words([0x03024008, 44, 32, 0xdbc01001, 4, 0x4000, 0, 0x00320000, 0x00320064, 100, 0x83030300])
        records += words([0x01024033, 12, 0])
        let rect = words([0xc000400a, 28, 16, 0xff00ff00, 1, 0, 0x00320064])
        records += rect + words([0x4026, 16, 4, 2]) + rect + words([0x4031, 12, 0]) + rect
        let comment = words([70, UInt32(records.count + 16), UInt32(records.count + 4), 0x2b464d45])
        let drawing = try #require(Metafile(Data(header + comment + records)))
        #expect(drawing.marks.map(\.clip) == [1, 0, nil])
    }

    @Test func connectedFigures() throws {
        let discarded = words([59, 8, 43, 24, 0, 0, 100, 50, 68, 8])
        let start = words([59, 8, 27, 16, 5, 6, 54, 16, 15, 6, 54, 16, 15, 16, 61, 8])
        let finish = words([54, 16, 30, 6, 60, 8, 64, 24, 0, 0, 100, 50])
        #expect(Metafile(Data(header + discarded)) == nil)
        let drawing = try #require(Metafile(Data(header + discarded + start + finish)))
        try #require(drawing.marks.count == 2)
        #expect(drawing.marks[0].closed)
        #expect(drawing.marks[0].points.count == 3)
        #expect(drawing.marks[0].fill == nil)
        #expect(!drawing.marks[1].closed)
        #expect(drawing.marks[1].points.first == CGPoint(x: 5, y: 6))
    }

    @Test func connectedArcs() throws {
        let arc = words([57, 12, 2, 55, 40, 0, 0, 100, 50, 100, 25, 50, 50])
        let angle = words([41, 28, 50, 25, 20, 0, Float(90).bitPattern])
        let drawing = try #require(Metafile(Data(header + arc + angle)))
        try #require(drawing.marks.count == 2)
        #expect(drawing.marks[0].points[25].y > 40)
        #expect(drawing.marks[1].points.first == drawing.marks[0].points.last)
        let end = try #require(drawing.marks[1].points.last)
        #expect(abs(end.y - 5) < 0.001)
    }

    @Test func pieSections() throws {
        let pen = words([0x02014008, 44, 32, 0xdbc01001, 0, 0, 2, Float(3).bitPattern, 0xdbc01001, 0, 0xff123456])
        let fill = words([0xc0004010, 32, 20, 0x8000ff00, 0, Float(90).bitPattern, 0x00050037, 0x00280028])
        let outline = words([0x40014011, 28, 16, 0, Float(90).bitPattern, 0x00050037, 0x00280028])
        let arc = words([0x00014012, 36, 24, 0, Float(-90).bitPattern, 0, 0, Float(100).bitPattern, Float(50).bitPattern])
        let records = pen + fill + outline + arc
        let comment = words([70, UInt32(records.count + 16), UInt32(records.count + 4), 0x2b464d45])
        let drawing = try #require(Metafile(Data(header + comment + records)))
        try #require(drawing.marks.count == 3)
        #expect(drawing.marks[0].fill == 0x00ff00)
        #expect(drawing.marks[0].opacity == CGFloat(128) / 255)
        #expect(drawing.marks[0].points.last == CGPoint(x: 75, y: 25))
        #expect(drawing.marks[1].stroke == 0x123456)
        #expect(drawing.marks[1].points == drawing.marks[0].points)
        #expect(!drawing.marks[2].closed)
        let end = try #require(drawing.marks[2].points.last)
        #expect(abs(end.y) < 0.001)
    }

    @Test func transformsAndPens() throws {
        let save = words([33, 8])
        let shift = words([35, 32, Float(1).bitPattern, 0, 0, Float(1).bitPattern, Float(12).bitPattern, 0])
        let restore = words([34, 12, UInt32.max])
        let line = words([54, 16, 25, 25])
        let rounded = words([44, 32, 0, 0, 50, 50, 12, 12])
        let drawing = try #require(Metafile(Data(header + save + shift + line + restore + rounded)))
        #expect(drawing.marks.first?.points.first?.x == 12)
        #expect(drawing.marks.last?.points.count == 36)
        #expect(drawing.marks.last?.points.first?.x == 44)
        let pen = words([0x02014008, 44, 32, 0xdbc01001, 0, 0, 2, Float(3).bitPattern, 0xdbc01001, 0, 0xff123456])
        let stroke = words([0x4001400d, 24, 12, 2, 0, 0x00320064])
        let comment = words([70, 84, 72, 0x2b464d45]) + pen + stroke
        let plus = try #require(Metafile(Data(header + comment)))
        #expect(plus.marks.first?.stroke == 0x123456)
        #expect(plus.marks.first?.width == 3)
    }

    @Test func plusCurvePath() throws {
        let path = words([0x03024008, 44, 32, 0xdbc01001, 4, 0x4000, 0, 0x00320000, 0x00320064, 100, 0x83030300])
        let move = words([0x402d, 20, 8, Float(2).bitPattern, Float(5).bitPattern])
        let fill = words([0x80024014, 16, 4, 0x80123456])
        let comment = words([70, 96, 84, 0x2b464d45]) + path + move + fill
        let drawing = try #require(Metafile(Data(header + comment)))
        let mark = try #require(drawing.marks.first)
        #expect(mark.fill == 0x123456)
        #expect(mark.points.count == 17)
        #expect(mark.points[8] == CGPoint(x: 52, y: 42.5))
        #expect(mark.closed)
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

    private func blit(_ code: UInt32, _ first: UInt32, _ second: UInt32, x: UInt32 = 0) -> [UInt8] {
        let record = words([81, 128, 0, 0, 100, 50, x, 0, 0, 0, 2, 1, 80, 40, 120, 8, 0, code, 100, 50])
        return record + words([40, 2, 1, 0x200001, 0, 8, 0, 0, 0, 0, first, second])
    }

    @Test func rasterSequences() throws {
        let mask = blit(0x8800c6, 0, 0xffffff)
        let paint = blit(0xee0086, 0x123456, 0)
        let xor = blit(0x660046, 0x123456, 0x789abc)
        let expected = Data([0x12, 0x34, 0x56, 255, 0, 0, 0, 0])
        for records in [mask + paint, xor + mask + xor] {
            let drawing = try #require(Metafile(Data(header + records)))
            #expect(drawing.marks.count == 1)
            #expect(drawing.marks.first?.bitmap?.payload == expected)
        }
        let shifted = try #require(Metafile(Data(header + mask + blit(0xee0086, 0x123456, 0, x: 10))))
        #expect(shifted.marks.count == 2)
        let known = blit(0xcc0020, 0xabcd00, 0xabcdef)
        let copied = try #require(Metafile(Data(header + known + mask + paint)))
        #expect(copied.marks.first?.bitmap?.payload == Data([0x12, 0x34, 0x56, 255, 0xab, 0xcd, 0xef, 255]))
        let inverse = try #require(Metafile(Data(header + blit(0x330008, 0x123456, 0xffffff))))
        #expect(inverse.marks.first?.bitmap?.payload == Data([0xed, 0xcb, 0xa9, 255, 0, 0, 0, 255]))
    }

    @Test func maskBlt() throws {
        var record = words([78, 228, 0, 0, 2, 1, 0, 0, 2, 1, 0xaacc0020, 0, 0])
        record += words([Float(1).bitPattern, 0, 0, Float(1).bitPattern, 0, 0, 0, 0, 128, 40, 168, 8])
        record += words([1, 0, 0, 176, 48, 224, 4])
        record += words([40, 2, 1, 0x200001, 0, 8, 0, 0, 0, 0, 0xff0000, 0x00ff00])
        record += words([40, 3, 1, 0x10001, 0, 4, 0, 0, 2, 0, 0xffffff, 0, 0x40])
        let drawing = try #require(Metafile(Data(header + record)))
        #expect(drawing.marks.first?.bitmap?.payload == Data([255, 0, 0, 255, 0, 0, 0, 0]))
        record.replaceSubrange(100..<104, with: words([2]))
        #expect(Metafile(Data(header + record)) == nil)
    }

    @Test func patternWithoutSource() throws {
        let brush = words([39, 24, 1, 0, 0x563412, 0, 37, 12, 1])
        let pattern = words([76, 100, 0, 0, 100, 50, 0, 0, 100, 50, 0xf00021]) + [UInt8](repeating: 0, count: 56)
        let drawing = try #require(Metafile(Data(header + brush + pattern)))
        #expect(drawing.marks.first?.bitmap?.payload == Data([0x12, 0x34, 0x56, 255]))
        var wmf = words([0x9ac6cdd7, 0, 0x00640000, 0x05a00032, 0])
        wmf += [0, 0, 1, 0, 9, 0] + [UInt8](repeating: 0, count: 14)
        wmf += [9, 0, 0, 0, 0x1d, 6] + words([0x42, 0x00640032, 0])
        let black = try #require(Metafile(Data(wmf)))
        #expect(black.marks.first?.bitmap?.payload == Data([0, 0, 0, 255]))
    }

    @Test func embeddedDIB() throws {
        let record = words([81, 136, 0, 0, 100, 50, 0, 0, 0, 0, 2, 2, 80, 40, 120, 16, 0, 0xcc0020, 100, 50])
        let info = words([40, 2, 2, 0x180001, 0, 16, 0, 0, 0, 0])
        let rows: [UInt8] = [255, 0, 0, 255, 255, 255, 0, 0, 0, 0, 255, 0, 255, 0, 0, 0]
        let bytes = header + record + info + rows
        let drawing = try #require(Metafile(Data(bytes)))
        let rgba = Data([255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255])
        var payload = Data()
        let scene = drawing.drawing(pixels: &payload)
        #expect(payload == rgba)
        #expect(scene["w"] as? Double == 100)
        #expect(String(decoding: drawing.svg, as: UTF8.self).contains("data:image/png;base64,iVBOR"))
        #expect(Metafile(Data(bytes.dropLast())) == nil)
        var bad = bytes
        bad.replaceSubrange(144..<148, with: words([0x7fffffff]))
        #expect(Metafile(Data(bad)) == nil)
        #if canImport(CoreGraphics)
        let raster = try #require(drawing.image(size: 100))
        let pixelData = try #require(raster.dataProvider?.data)
        let pixels = pixelData as Data
        let top = 10 * raster.bytesPerRow + 40, bottom = 40 * raster.bytesPerRow + 40
        #expect(Array(pixels[top..<(top + 4)]) == [255, 0, 0, 255])
        #expect(Array(pixels[bottom..<(bottom + 4)]) == [0, 0, 255, 255])
        #endif
    }

    @Test func compressedPaletteDIB() throws {
        func picture(_ depth: UInt32, _ data: [UInt8]) -> Metafile? {
            let length = UInt32(data.count)
            let record = words([81, 132 + length, 0, 0, 100, 50, 0, 0, 0, 0, 5, 2, 80, 52, 132, length, 0, 0xcc0020, 100, 50])
            let info = words([40, 5, 2, depth << 16 | 1, depth == 4 ? 2 : 1, length, 0, 0, 3, 0])
            let palette = words([0, 0xff0000, 0x00ff00])
            return Metafile(Data(header + record + info + palette + data))
        }
        let four: [UInt8] = [5, 0x12, 0, 0, 0, 5, 0x22, 0x11, 0x20, 0, 0, 1]
        let eight: [UInt8] = [0, 5, 1, 2, 1, 2, 1, 0, 0, 0, 2, 2, 2, 1, 1, 2, 0, 1, 0, 0]
        let red: [UInt8] = [255, 0, 0, 255], green: [UInt8] = [0, 255, 0, 255]
        let expected = Data([green, green, red, red, green, red, green, red, green, red].joined())
        #expect(picture(4, four)?.marks.first?.bitmap?.payload == expected)
        #expect(picture(8, eight)?.marks.first?.bitmap?.payload == expected)
        let delta = try #require(picture(8, [0, 2, 4, 1, 1, 2, 0, 1])?.marks.first?.bitmap)
        #expect(Array(delta.payload[16..<20]) == green)
        #expect(picture(4, [6, 0x12, 0, 1]) == nil)
        #expect(picture(8, [0, 2, 6, 0, 0, 1, 0, 0]) == nil)
        #expect(picture(8, [0, 5, 1, 2]) == nil)
        #expect(picture(4, [5, 0x12, 0, 0]) == nil)
    }

    @Test func compressedPlusBitmap() throws {
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAQAAAACCAIAAADwyuo0AAAAFElEQVR4nGNgYGD4D8VQ8B8IgBQAPdwF+yGqX2sAAAAASUVORK5CYII="))
        let body = words([0xdbc01001, 1, 0, 0, 0, 0, 1]) + Array(png)
        let first = words([70, 80, 68, 0x2b464d45, 0x85014008, 64, 52, 105]) + body.prefix(48)
        let last = words([70, 132, 120, 0x2b464d45, 0x05014008, 72, 57]) + body.dropFirst(48) + [0, 0, 0]
        let draw = words([0x4001401a, 44, 32, .max, 2, Float(1).bitPattern, 0, Float(2).bitPattern, Float(2).bitPattern, 0, 0x320064])
        let bytes = header + first + last + draw
        let drawing = try #require(Metafile(Data(bytes)))
        let bitmap = try #require(drawing.marks.first?.bitmap)
        #expect(bitmap.mime == "image/png")
        #expect(bitmap.crop == CGRect(x: 1, y: 0, width: 2, height: 2))
        var payload = Data()
        _ = drawing.drawing(pixels: &payload)
        #expect(payload == png)
        #expect(Metafile(Data(header + last + draw)) == nil)
        var invalid = bytes
        invalid.replaceSubrange(116..<120, with: words([107]))
        #expect(Metafile(Data(invalid)) == nil)
        #if canImport(CoreGraphics)
        let raster = try #require(drawing.image(size: 100))
        let pixelData = try #require(raster.dataProvider?.data)
        let pixels = pixelData as Data
        let red = 5 * raster.bytesPerRow + 10 * 4
        let blue = 37 * raster.bytesPerRow + 25 * 4
        #expect(pixels[red] > 240)
        #expect(pixels[red + 2] < 15)
        #expect(pixels[blue + 2] > 240)
        #endif
    }

    @Test func plusBitmap() throws {
        let image = words([0x05014008, 48, 36, 0xdbc01001, 1, 2, 1, 8, 0x26200a, 0, 0x80ff0000, 0xff00ff00])
        let draw = words([0x4001401a, 44, 32, .max, 2, 0, 0, Float(2).bitPattern, Float(1).bitPattern, 0, 0x320064])
        let comment = words([70, 108, 96, 0x2b464d45]) + image + draw
        let drawing = try #require(Metafile(Data(header + comment)))
        let bitmap = try #require(drawing.marks.first?.bitmap)
        #expect(bitmap.payload == Data([255, 0, 0, 128, 0, 255, 0, 255]))
        #expect(bitmap.matrix.a == 100)
        #expect(bitmap.matrix.d == 50)
    }

    @Test func paletteWMF() throws {
        var bytes = words([0x9ac6cdd7, 0, 0x00640000, 0x05a00032, 0])
        bytes += [0, 0, 1, 0, 9, 0] + [UInt8](repeating: 0, count: 14)
        bytes += [40, 0, 0, 0, 0x43, 0x0f, 0x20, 0, 0xcc, 0, 0, 0]
        bytes += words([0x20001, 0, 0x640032, 0])
        bytes += words([40, 2, 1, 0x10001, 0, 4, 0, 0, 0, 0, 0xff0000, 0x00ff00, 0x40])
        let drawing = try #require(Metafile(Data(bytes)))
        #expect(drawing.marks.first?.bitmap?.payload == Data([255, 0, 0, 255, 0, 255, 0, 255]))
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
