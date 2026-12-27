@testable import Dazzle
@testable import DazzleEngine
import Foundation
import Testing

@Suite("Keynote containers")
struct KeynoteContainerTests {
    @Test func invalidLengths() {
        for length in [UInt64.max, UInt64(Int.max)] {
            let bytes = [UInt8(10)] + ProtoFields.varint(length)
            #expect(throws: ProtoMessage.DecodingError.self) { try ProtoMessage(bytes) }
            #expect(throws: ProtoMessage.DecodingError.self) { try ProtoFields(bytes) }
        }
    }

    @Test("Snappy literals and overlapping copies expand")
    func snappy() throws {
        // "abcd", then copy 8 bytes from 4 back: the copy reads what it writes.
        let block: [UInt8] = [12, 3 << 2, 0x61, 0x62, 0x63, 0x64, 0x01 | (4 << 2), 4]
        var output: [UInt8] = []
        try Snappy.decompress(block[...], into: &output)
        #expect(String(decoding: output, as: UTF8.self) == "abcdabcdabcd")
    }

    @Test("Compressed streams expand back to themselves, over several chunks")
    func snappyRoundTrip() throws {
        var stream: [UInt8] = []
        for index in 0..<200_000 { stream.append(UInt8(truncatingIfNeeded: index % 251 < 100 ? index / 7 : index * 31)) }
        stream += Array(repeating: 0x41, count: 70_000)
        let file = Snappy.iwaFile(stream)
        #expect(file.count < stream.count)
        #expect(try Snappy.iwaStream(file) == stream)
        #expect(try Snappy.iwaStream(Snappy.iwaFile([])) == [])
        #expect(try Snappy.iwaStream(Snappy.iwaFile(Array("abc".utf8))) == Array("abc".utf8))
    }

    @Test("Chunks that claim more than they hold are rejected")
    func snappyTruncated() {
        #expect(throws: (any Error).self) {
            _ = try Snappy.iwaStream(Data([0, 10, 0, 0, 1]))
        }
    }

    @Test("Repeated numbers read whether packed or not")
    func packedFields() throws {
        var writer = ProtoWriter()
        writer.varint(1, 7)
        writer.varint(1, 8)
        writer.data(2, [1, 2, 0x96, 0x01])
        let message = try ProtoMessage(writer.bytes)
        #expect(message.uints(1) == [7, 8])
        #expect(message.uints(2) == [1, 2, 150])
    }

    @Test("Fields read and written again come out byte for byte")
    func fieldsRoundTrip() throws {
        var writer = ProtoWriter()
        writer.varint(3, 1)
        writer.string(9, "kept")
        writer.float(2, 1.5)
        writer.varint(3, 2)
        writer.message(7) { $0.varint(1, 300) }
        let fields = try ProtoFields(writer.bytes)
        #expect(fields.bytes == writer.bytes)
    }

    @Test("Changed fields stay where they were, among fields left alone")
    func fieldsChange() throws {
        var writer = ProtoWriter()
        writer.varint(1, 5)
        writer.message(2) { $0.float(1, 10) }
        writer.string(3, "x")
        var fields = try ProtoFields(writer.bytes)
        fields.update(2) { $0.setFloat(1, 20) }
        fields.update(4) { $0.setVarint(1, 9) }
        fields.setVarint(1, 6)
        let message = fields.message
        #expect(message.uint(1) == 6)
        #expect(message.message(2)?.float(1) == 20)
        #expect(message.string(3) == "x")
        #expect(message.message(4)?.uint(1) == 9)
        #expect(fields.fields.map(\.number) == [1, 2, 3, 4])
        fields.setRepeatedBytes(3, [Array("a".utf8), Array("b".utf8)])
        #expect(fields.message.strings(3) == ["a", "b"])
        #expect(fields.fields.map(\.number) == [1, 2, 3, 3, 4])
    }

    @Test("A ZIP without an index is not a Keynote file")
    func rejectsOtherArchives() throws {
        let archive = try ZipArchive.archive(entries: [("readme.txt", Data("hello".utf8))])
        #expect(throws: (any Error).self) {
            _ = try KeynoteImporter.presentation(from: archive)
        }
    }

    #if canImport(SwiftUI)
    @Test("Keynote files open and are saved as Keynote, while new documents are PowerPoint")
    func documentTypes() {
        #expect(DazzleDocument.readableContentTypes.contains(.keynote))
        #expect(DazzleDocument.readableContentTypes.contains(.keynotePackage))
        #expect(DazzleDocument.writableContentTypes.contains(.keynote))
        #expect(DazzleDocument.writableContentTypes.contains(.keynotePackage))
        #expect(DazzleDocument.writableContentTypes.first == .openXMLPresentation)
    }
    #endif
}

@Suite("Keynote conversion")
struct KeynoteConversionTests {
    @Test("Editable and flipped Keynote motion paths preserve handles and subpath closure")
    func editableMotion() throws {
        var writer = ProtoWriter()
        writer.message(22) { source in
            source.varint(1, 1)
            source.message(8) { path in
                path.message(2) { $0.size(400, 200) }
                path.message(1) { part in
                    part.message(1) { node in
                        node.message(2) { $0.size(0, 0) }
                        node.message(3) { $0.size(25, 50) }
                    }
                    part.message(1) { node in
                        node.message(1) { $0.size(75, -50) }
                        node.message(2) { $0.size(100, 0) }
                    }
                    part.varint(2, 1)
                }
            }
        }
        let path = try #require(KeynoteBuilds.motionPath(try ProtoMessage(writer.bytes)))
        #expect(path.nodes.map(\.kind) == ["M", "1", "2", "C", "L"])
        #expect(path.nodes[1].point == CGPoint(x: -0.0625, y: 0.25))
        #expect(path.nodes[2].point == CGPoint(x: -0.1875, y: -0.25))
        #expect(path.nodes.last?.closes == true)
        #expect(path.offset(at: 1) == .zero)
    }

    @Test("Keynote names and direction codes map to playable transitions")
    func transitionNames() {
        #expect(KeynoteImporter.transitionEffect("apple:push", direction: 11) == .push(.right))
        #expect(KeynoteImporter.transitionEffect("apple:slide", direction: 13) == .cover(.down))
        #expect(KeynoteImporter.transitionEffect("apple:reveal", direction: 14) == .uncover(.up))
        #expect(KeynoteImporter.transitionEffect("apple:magic-move-implied-motion-path", direction: 0) == .morph)
        #expect(KeynoteImporter.transitionEffect("apple:pageflip", direction: 12) == .preset(.init(.pageCurlSingle, direction: .left)))
    }

    private let presentation: Presentation

    init() throws {
        presentation = try KeynoteImporter.presentation(from: KeynoteFixture.deck())
    }

    @Test("Slides keep their size, order and visibility")
    func slides() {
        #expect(presentation.slideSize == EMUSize(width: 1_024 * 12_700, height: 768 * 12_700))
        #expect(presentation.slides.count == 2)
        #expect(presentation.slides[0].isHidden == false)
        #expect(presentation.slides[1].isHidden)
    }

    @Test("The slide style's fill becomes the background")
    func background() throws {
        let background = try #require(presentation.slides[0].background)
        guard case .fill(.solid(let color)) = background else {
            Issue.record("Expected a solid background, got \(background)")
            return
        }
        #expect(color.base == .rgb(0x336699))
    }

    @Test("Placeholder text keeps its paragraph style")
    func title() throws {
        let title = try #require(presentation.slides[0].shapes.first { $0.text?.plainText == "Hello Keynote" })
        #expect(title.frame == EMURect(x: 50 * 12_700, y: 40 * 12_700, width: 900 * 12_700, height: 120 * 12_700))
        let paragraph = try #require(title.text?.paragraphs.first)
        #expect(paragraph.properties.alignment == .center)
        let run = try #require(paragraph.runs.first)
        #expect(run.properties.size == 5_400)
        #expect(run.properties.isBold == true)
        #expect(run.properties.latinFont == "Helvetica")
    }

    @Test("Templates become layouts, which slides are on and draw behind them")
    func layouts() throws {
        let layout = try #require(presentation.resources.layouts[presentation.slides[0].layoutPath])
        #expect(layout.name == "Title Only")
        #expect(presentation.resources.orderedLayouts.contains { $0.name == "Title Only" })
        // The band is the layout's, not copied onto the slide.
        #expect(layout.shapes.contains { if case .solid(let color)? = $0.fill { color.base == .rgb(0x808080) } else { false } })
        #expect(!presentation.slides[0].shapes.contains { $0.frame.width == 1_024 * 12_700 })
        #expect(layout.shapes.contains { $0.placeholder?.isTitle == true })
        // The slide's title is the layout's title placeholder.
        #expect(presentation.slides[0].title == "Hello Keynote")
        // A slide without a template stays on the blank layout.
        #expect(presentation.resources.layouts[presentation.slides[1].layoutPath]?.name == "Blank")
    }

    @Test("Shapes keep their fill and turn the same way")
    func shape() throws {
        let shape = try #require(presentation.slides[0].shapes.first { $0.fill != nil && $0.text == nil })
        guard case .solid(let color)? = shape.fill else {
            Issue.record("Expected a solid fill")
            return
        }
        #expect(color.base == .rgb(0xFF0000))
        #expect(shape.line?.head == nil)
        #expect(shape.line?.tail == "arrow")
        // Thirty degrees anticlockwise in Keynote.
        #expect(abs(shape.rotation - 330) < 0.01)
        #expect(shape.frame == EMURect(x: 100 * 12_700, y: 400 * 12_700, width: 200 * 12_700, height: 100 * 12_700))
    }

    @Test("Pictures carry their image into the package")
    func picture() throws {
        let picture = try #require(presentation.slides[0].shapes.first { $0.isPicture })
        guard case .picture(let details) = picture.kind, let path = details.imagePath else {
            Issue.record("Expected an embedded picture")
            return
        }
        #expect(presentation.package.parts[path] == KeynoteFixture.png)
    }

    @Test("Speaker notes come across and are saved")
    func notes() throws {
        #expect(presentation.slides[0].notes == "Speaker notes")
        let reread = try PPTXReader.presentation(from: PPTXWriter.data(from: presentation))
        #expect(reread.slides[0].notes == "Speaker notes")
        #expect(reread.slides[1].isHidden)
    }

    @Test("Lists keep their bullets and indents, measured in ems")
    func bullets() throws {
        let box = try #require(presentation.slides[1].shapes.first)
        let paragraphs = try #require(box.text?.paragraphs)
        #expect(paragraphs.map { $0.runs.map(\.text).joined() } == ["First", "Second"])
        for paragraph in paragraphs {
            #expect(paragraph.properties.bullet == .character("•"))
            #expect(paragraph.properties.marginLeft == 20 * 12_700)
            #expect(paragraph.properties.indent == -20 * 12_700)
        }
    }

    @Test("Tables keep their sizes, merges, values and fills")
    func table() throws {
        let shape = try #require(presentation.slides[1].shapes.first { if case .table = $0.kind { true } else { false } })
        guard case .table(let table) = shape.kind else { return }
        #expect(shape.frame == EMURect(x: 20 * 12_700, y: 600 * 12_700, width: 350 * 12_700, height: 80 * 12_700))
        #expect(table.columnWidths == [100, 100, 150].map { $0 * 12_700 })
        #expect(table.rows.map(\.height) == [30, 50].map { $0 * 12_700 })
        let header = table.rows[0].cells
        #expect(header[0].text?.plainText == "Fruit")
        #expect(header[0].columnSpan == 2)
        #expect(header[1].isHorizontalMerge)
        guard case .solid(let color)? = header[2].fill else {
            Issue.record("Expected the header row's fill")
            return
        }
        #expect(color.base == .rgb(0x0000FF))
        #expect(table.rows[1].cells.map { $0.text?.plainText ?? "" } == ["Apples", "7.5", ""])
    }

    @Test("Charts keep their kind, data and series colours")
    func chart() throws {
        let shape = try #require(presentation.slides[1].shapes.first { if case .chart = $0.kind { true } else { false } })
        guard case .chart(let chart?) = shape.kind else {
            Issue.record("Expected a chart Dazzle can read")
            return
        }
        #expect(chart.kind == .column)
        #expect(chart.categories == ["2025", "2026"])
        #expect(chart.allSeries.map(\.name) == ["Apples", "Pears"])
        #expect(chart.allSeries.map(\.values) == [[12, 30], [7, 18]])
        #expect(chart.allSeries.map(\.color) == [.rgb(0x0000FF), .rgb(0x00FF00)])
        #expect(!chart.hasLegend)
    }

    @Test("What could not be brought across is reported")
    func omissions() {
        #expect(presentation.unsupportedFeatures.omissions == [.approximatedBuilds, .objectStandIns])
    }

    @Test("Builds become animations on the shapes they build")
    func builds() throws {
        let shape = try #require(presentation.slides[0].shapes.first { $0.fill != nil && $0.text == nil })
        let dissolve = try #require(presentation.slides[0].animations.first)
        #expect(presentation.slides[0].animations.count == 2)
        #expect(dissolve.shapeID == shape.shapeID)
        #expect(dissolve.category == .entrance)
        #expect(dissolve.effect == .fade)
        #expect(dissolve.trigger == .onClick)
        #expect(dissolve.duration == 0.75)
        // A motion path, which Keynote keeps in a form Dazzle doesn't read,
        // plays as the nearest emphasis rather than being dropped.
        let motion = presentation.slides[0].animations[1]
        #expect(motion.shapeID == shape.shapeID)
        #expect(motion.category == .emphasis)
        #expect(motion.effect == .pulse)

        let box = try #require(presentation.slides[1].shapes.first)
        let paragraphs = presentation.slides[1].animations
        #expect(paragraphs.map(\.shapeID) == [box.shapeID, box.shapeID])
        #expect(paragraphs.map(\.paragraphs) == [0...0, 1...1])
        #expect(paragraphs.allSatisfy { $0.effect == .appear && $0.trigger == .afterPrevious && $0.delay == 0.5 })

        let reread = try PPTXReader.presentation(from: PPTXWriter.data(from: presentation))
        #expect(reread.slides[1].animations.map(\.paragraphs) == [0...0, 1...1])
    }

    @Test("Keynote's build effects become the nearest of Dazzle's")
    func buildEffects() throws {
        func effect(_ type: String, _ name: String) -> ShapeAnimation.Effect? { KeynoteBuilds.effect(type: type, name: name)?.1 }
        #expect(effect("In", "apple:dissolve") == .fade)
        #expect(effect("In", "apple:move-in") == .fly(.bottom))
        #expect(effect("In", "apple:drop") == .fly(.top))
        #expect(effect("Out", "apple:fall") == .fly(.bottom))
        #expect(effect("In", "apple:drift") == .float)
        #expect(effect("In", "apple:typewriter") == .appear)
        #expect(effect("In", "apple:twirl") == .twirl)
        #expect(effect("Out", "apple:compress") == .compress)
        #expect(effect("In", "apple:pop") == .pop)
        let blinds = try #require(AnimationFilter("blinds(horizontal)"))
        #expect(effect("In", "apple:blinds") == .filter(blinds, id: 3, subtype: 10))
        let circle = try #require(AnimationFilter("circle(out)"))
        #expect(effect("Out", "apple:wipe-iris") == .filter(circle, id: 6, subtype: 32))
        let dissolve = try #require(AnimationFilter("dissolve"))
        #expect(effect("In", "apple:sparkle") == .filter(dissolve, id: 9, subtype: 0))
        #expect(KeynoteBuilds.effect(type: "Out", name: "apple:shimmer")?.0 == .exit)

        #expect(KeynoteBuilds.effect(type: "Action", name: "apple:action-flip")?.0 == .emphasis)
        #expect(effect("Action", "apple:action-flip") == .flip)
        #expect(effect("Action", "apple:action-blink") == .blink)
        #expect(effect("Action", "apple:action-swing") == .swing)
        #expect(effect("Action", "apple:action-shake") == .shake)
        #expect(effect("Action", "apple:action-jiggle") == .teeter)
        #expect(effect("Action", "apple:action-scale") == .growShrink)

        // Effects with no counterpart are left to the nearest.
        #expect(effect("In", "apple:made-up") == nil)
        #expect(effect("Action", "apple:action-motion-path") == nil)
        #expect(KeynoteBuilds.nearestEffect(type: "In") == (.entrance, .fade))
        #expect(KeynoteBuilds.nearestEffect(type: "Out") == (.exit, .fade))
        #expect(KeynoteBuilds.nearestEffect(type: "Action") == (.emphasis, .pulse))
        #expect(KeynoteBuilds.nearestEffect(type: nil) == (.entrance, .fade))
    }

    @Test("Transitions are kept as PowerPoint's nearest and played, and automatic ones move on by themselves")
    func transitions() {
        #expect(presentation.unsupportedFeatures.features.isEmpty)
        #expect(presentation.slides[0].transition?.isAnimated == true)
        #expect(presentation.slides[0].autoAdvanceAfter == 2)
        #expect(!presentation.slides[0].advancesOnClick)
        #expect(presentation.slides[1].autoAdvanceAfter == nil)
    }

    @Test("Text that sets its own height is measured")
    func growingText() throws {
        let box = try #require(presentation.slides[1].shapes.first)
        #expect(box.frame.height > 0)
        #expect(box.text?.properties.autofit == .shape)
    }

    @Test("Groups place their children in their own space, growing text included")
    func groups() throws {
        let shape = try #require(presentation.slides[1].shapes.first { if case .group = $0.kind { true } else { false } })
        guard case .group(let group) = shape.kind, let child = group.children.first else {
            Issue.record("Expected a group with a child")
            return
        }
        #expect(group.childFrame == EMURect(x: 0, y: 0, width: 300 * 12_700, height: 200 * 12_700))
        #expect(child.frame.x == 10 * 12_700)
        #expect(child.frame.y == 20 * 12_700)
        #expect(child.frame.height > 0)
    }
}

/// Builds a small Keynote document object by object, so what each test
/// expects can be read here rather than dug out of a binary file.
enum KeynoteFixture {
    /// A one-pixel PNG.
    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

    static func deck(masked: Bool = false) throws -> Data {
        var objects: [(id: UInt64, type: UInt32, message: ProtoWriter)] = []
        func add(_ id: UInt64, _ type: UInt32, _ build: (inout ProtoWriter) -> Void) {
            var writer = ProtoWriter()
            build(&writer)
            objects.append((id, type, writer))
        }

        // In `en_US`, so numbers are written the way the tests expect.
        add(1, KeynoteType.document) { document in
            document.reference(2, 2)
            document.message(3) { $0.message(1) { $0.string(4, "en_US") } }
        }
        add(2, KeynoteType.show) { show in
            show.message(3) { tree in
                tree.reference(2, 10)
                tree.reference(2, 20)
            }
            show.message(4) { $0.size(1_024, 768) }
        }

        // Slide one: a title, a turned red shape and a picture.
        add(10, KeynoteType.slideNode) { node in
            node.reference(2, 11)
            node.varint(4, 0)
        }
        add(11, KeynoteType.slide) { slide in
            slide.reference(1, 12)
            slide.reference(17, 90)
            slide.reference(5, 13)
            slide.reference(27, 16)
            for drawable: UInt64 in [13, 14, 15, 17] { slide.reference(42, drawable) }
            // The red shape dissolves in on a tap; a motion path has no match.
            slide.reference(43, 80)
            slide.reference(43, 82)
            slide.message(4) { $0.message(2) { $0.message(8) { attributes in
                attributes.string(2, "apple:dissolve")
                attributes.double(3, 1.5)
                attributes.double(5, 2)
                attributes.varint(6, 1)
            } } }
        }
        add(80, 153) { chunk in
            chunk.reference(1, 81)
            chunk.double(4, 0.75)
        }
        add(81, 8) { build in
            build.reference(1, 14)
            build.string(2, "All at Once")
            build.message(4) { $0.message(18) { $0.string(1, "In"); $0.string(2, "apple:dissolve") } }
        }
        add(82, 153) { $0.reference(1, 83) }
        add(83, 8) { build in
            build.reference(1, 14)
            build.string(2, "All at Once")
            build.message(4) { $0.message(18) { $0.string(1, "Action"); $0.string(2, "apple:action-motion-path") } }
        }
        // The slide's template: a grey band behind everything, and a title
        // placeholder whose sample text sets the title's size.
        add(90, KeynoteType.templateSlide) { template in
            template.reference(1, 91)
            template.string(10, "Title Only")
            template.reference(42, 92)
            template.reference(42, 93)
        }
        add(91, KeynoteType.slideStyle) { style in
            style.message(11) { $0.message(1) { $0.message(1) { $0.color(1, 1, 1) } } }
        }
        add(92, KeynoteType.shape) { shape in
            shape.message(1) { $0.message(1) { $0.geometry(x: 0, y: 0, width: 1_024, height: 30) } }
            shape.reference(2, 94)
        }
        add(94, KeynoteType.shapeStyle) { style in
            style.message(11) { $0.message(1) { $0.message(1) { $0.color(0.5, 0.5, 0.5) } } }
        }
        add(93, KeynoteType.placeholder) { placeholder in
            placeholder.message(1) { info in
                info.message(1) { $0.message(1) { $0.message(1) { $0.geometry(x: 50, y: 40, width: 900, height: 120) } } }
                info.reference(4, 95)
            }
            placeholder.varint(2, 2)
        }
        add(95, KeynoteType.storage) { storage in
            storage.string(3, "Title")
            storage.message(5) { $0.message(1) { entry in
                entry.varint(1, 0)
                entry.reference(2, 40)
            } }
        }
        // An object of a kind Dazzle doesn't know, which keeps its place as a stand-in.
        add(17, 2015) { equation in
            equation.message(1) { $0.message(1) { $0.message(1) { $0.geometry(x: 0, y: 0, width: 10, height: 10) } } }
        }
        add(12, KeynoteType.slideStyle) { style in
            style.message(11) { $0.message(1) { $0.message(1) { $0.color(0.2, 0.4, 0.6) } } }
        }
        add(13, KeynoteType.placeholder) { placeholder in
            placeholder.message(1) { info in
                info.message(1) { $0.message(1) { $0.message(1) { $0.geometry(x: 50, y: 40, width: 900, height: 120) } } }
                info.reference(4, 30)
            }
            placeholder.varint(2, 2)
        }
        add(30, KeynoteType.storage) { storage in
            storage.string(3, "Hello Keynote")
            storage.message(5) { $0.message(1) { entry in
                entry.varint(1, 0)
                entry.reference(2, 40)
            } }
        }
        add(40, KeynoteType.paragraphStyle) { style in
            style.message(1) { $0.string(1, "Title") }
            style.message(11) { characters in
                characters.varint(1, 1)
                characters.float(3, 54)
                characters.string(5, "Helvetica")
            }
            style.message(12) { $0.varint(1, 2) }
        }
        add(14, KeynoteType.shape) { shape in
            shape.message(1) { $0.message(1) { $0.geometry(x: 100, y: 400, width: 200, height: 100, angle: 30) } }
            shape.reference(2, 41)
        }
        add(41, KeynoteType.shapeStyle) { style in
            style.message(11) { properties in
                properties.message(1) { $0.message(1) { $0.color(1, 0, 0) } }
                properties.message(2) { stroke in
                    stroke.message(1) { $0.color(0, 0, 0) }
                    stroke.float(2, 2)
                }
                // An arrowhead at Keynote's head: where the path ends.
                properties.message(6) { $0.string(5, "simple arrow") }
            }
        }
        add(15, KeynoteType.image) { image in
            image.message(1) { $0.message(1) { $0.geometry(x: 600, y: 300, width: 160, height: 120) } }
            image.reference(11, 900)
            if masked { image.reference(5, 9999) }
        }
        if masked {
            add(9999, KeynoteType.shape) { mask in
                mask.message(1) { $0.message(1) { $0.geometry(x: 20, y: 30, width: 80, height: 60) } }
            }
        }
        add(16, KeynoteType.note) { $0.reference(1, 31) }
        add(31, KeynoteType.storage) { $0.string(3, "Speaker notes") }

        // Slide two, skipped: a bulleted text box whose height follows its text.
        add(20, KeynoteType.slideNode) { node in
            node.reference(2, 21)
            node.varint(4, 1)
        }
        add(21, KeynoteType.slide) { slide in
            slide.reference(1, 12)
            slide.reference(42, 22)
            slide.reference(42, 23)
            slide.reference(42, 60)
            slide.reference(42, 70)
            // The bulleted text builds in a paragraph at a time, by itself.
            slide.reference(43, 84)
            slide.reference(43, 85)
        }
        for chunk: UInt64 in [84, 85] {
            add(chunk, 153) { chunk in
                chunk.reference(1, 86)
                chunk.varint(5, 1)
                chunk.double(3, 0.5)
            }
        }
        add(86, 8) { build in
            build.reference(1, 22)
            build.string(2, "By Paragraph")
            build.message(4) { $0.message(18) { $0.string(1, "In"); $0.string(2, "apple:appear") } }
        }
        // A column chart of two series, one per column, the second in green.
        add(70, KeynoteType.chart) { chart in
            chart.message(1) { $0.message(1) { $0.geometry(x: 500, y: 100, width: 400, height: 300) } }
            chart.message(10_000) { info in
                info.varint(1, 1)
                info.varint(5, 2)
                info.message(7) { grid in
                    grid.string(1, "2025")
                    grid.string(1, "2026")
                    grid.string(2, "Apples")
                    grid.string(2, "Pears")
                    for row in [[12.0, 7], [30, 18]] {
                        grid.message(3) { gridRow in
                            for value in row { gridRow.message(1) { $0.double(1, value) } }
                        }
                    }
                }
                info.reference(17, 71)
                info.reference(17, 72)
            }
        }
        add(71, 5028) { style in
            style.message(10_000) { $0.message(13) { $0.message(1) { $0.color(0, 0, 1) } } }
        }
        add(72, 5028) { style in
            style.message(10_000) { $0.message(13) { $0.message(1) { $0.color(0, 1, 0) } } }
        }
        addTable(add)
        add(23, KeynoteType.group) { group in
            group.message(1) { $0.message(1) { $0.geometry(x: 500, y: 500, width: 300, height: 200) } }
            group.reference(2, 24)
        }
        add(24, KeynoteType.shapeInfo) { info in
            info.message(1) { $0.message(1) { $0.message(1) { $0.geometry(x: 10, y: 20, width: 280, height: 0, flags: 1) } } }
            info.reference(4, 33)
            info.varint(6, 1)
        }
        add(33, KeynoteType.storage) { $0.string(3, "Grouped") }
        add(22, KeynoteType.shapeInfo) { info in
            info.message(1) { $0.message(1) { $0.message(1) { $0.geometry(x: 100, y: 200, width: 400, height: 0, flags: 1) } } }
            info.reference(4, 32)
            info.varint(6, 1)
        }
        add(32, KeynoteType.storage) { storage in
            storage.string(3, "First\nSecond")
            storage.message(5) { $0.message(1) { entry in
                entry.varint(1, 0)
                entry.reference(2, 43)
            } }
            storage.message(7) { $0.message(1) { entry in
                entry.varint(1, 0)
                entry.reference(2, 42)
            } }
        }
        add(42, KeynoteType.listStyle) { list in
            list.varint(11, 2)
            list.string(16, "•")
            list.float(12, 1)
            list.float(13, 0)
        }
        add(43, KeynoteType.paragraphStyle) { $0.message(11) { $0.float(3, 20) } }

        add(50, KeynoteType.packageMetadata) { metadata in
            metadata.varint(1, 900)
            metadata.message(4) { data in
                data.varint(1, 900)
                data.data(2, [0])
                data.string(3, "pixel.png")
                data.string(4, "pixel-900.png")
            }
        }

        return try ZipArchive.archive(entries: [
            ("Index/Document.iwa", iwa(objects.filter { $0.id != 50 })),
            ("Index/Metadata.iwa", iwa(objects.filter { $0.id == 50 })),
            ("Data/pixel-900.png", png),
        ])
    }

    /// A 2 × 3 table: a header row whose first two cells are merged, then
    /// a text cell, a number and an empty cell.
    private static func addTable(_ add: (UInt64, UInt32, (inout ProtoWriter) -> Void) -> Void) {
        add(60, KeynoteType.table) { info in
            info.message(1) { $0.message(1) { $0.geometry(x: 20, y: 600, width: 1, height: 1) } }
            info.reference(2, 61)
        }
        add(61, KeynoteType.tableModel) { model in
            model.message(4) { store in
                store.message(1) { $0.reference(2, 62) }
                store.reference(2, 63)
                store.message(3) { tiles in
                    tiles.message(1) { tile in
                        tile.varint(1, 0)
                        tile.reference(2, 64)
                    }
                }
                store.reference(4, 65)
            }
            model.varint(6, 2)
            model.varint(7, 3)
            model.varint(9, 1)
            model.double(16, 30)
            model.double(17, 100)
            model.reference(19, 66)
            // Merge A1:B1, as a formula naming the range.
            model.message(47) { $0.message(2) { $0.message(3) { pair in
                pair.message(2) { $0.message(1) { $0.message(1) { node in
                    node.varint(1, 67)
                    node.message(40) { tract in
                        tract.message(3) { $0.varint(1, 0); $0.varint(2, 1) }
                        tract.message(4) { $0.varint(1, 0) }
                    }
                } } }
            } } }
        }
        add(62, 6006) { bucket in
            bucket.message(2) { header in
                header.varint(1, 1)
                header.float(2, 50)
            }
        }
        add(63, 6006) { bucket in
            bucket.message(2) { header in
                header.varint(1, 2)
                header.float(2, 150)
            }
        }
        add(64, 6002) { tile in
            tile.message(5) { row in
                row.varint(1, 0)
                row.data(6, cell(type: 3, flags: 0x8, keys: [1]))
                row.data(7, offsets([0]))
            }
            tile.message(5) { row in
                row.varint(1, 1)
                let text = cell(type: 3, flags: 0x8, keys: [2])
                // 7.5: a coefficient of 75 and an exponent of -1.
                var number = cell(type: 2, flags: 0x1, keys: [])
                var decimal = [UInt8](repeating: 0, count: 16)
                decimal[0] = 75
                let exponent = 0x1820 - 1
                decimal[14] = UInt8((exponent << 1) & 0xFF)
                decimal[15] = UInt8(exponent >> 7)
                number += decimal
                row.data(6, text + number)
                row.data(7, offsets([0, text.count]))
            }
        }
        add(65, 6005) { list in
            list.message(3) { $0.varint(1, 1); $0.string(3, "Fruit") }
            list.message(3) { $0.varint(1, 2); $0.string(3, "Apples") }
        }
        add(66, KeynoteType.cellStyle) { style in
            style.message(11) { $0.message(1) { $0.message(1) { $0.color(0, 0, 1) } } }
        }
    }

    /// A packed table cell: its header, then four-byte keys after any value.
    private static func cell(type: UInt8, flags: UInt32, keys: [UInt32]) -> [UInt8] {
        var bytes: [UInt8] = [5, type, 0, 0, 0, 0, 0, 0]
        withUnsafeBytes(of: flags.littleEndian) { bytes += $0 }
        for key in keys { withUnsafeBytes(of: key.littleEndian) { bytes += $0 } }
        return bytes
    }

    /// A row's offsets: one per column, 0xFFFF for an empty cell.
    private static func offsets(_ values: [Int]) -> [UInt8] {
        var bytes: [UInt8] = []
        for column in 0..<256 {
            let value = column < values.count ? UInt16(values[column]) : 0xFFFF
            bytes += [UInt8(value & 0xFF), UInt8(value >> 8)]
        }
        return bytes
    }

    /// Objects as an `.iwa`: each behind its `TSP.ArchiveInfo`, the lot
    /// compressed as Snappy literals.
    static func iwa(_ objects: [(id: UInt64, type: UInt32, message: ProtoWriter)]) -> Data {
        var stream: [UInt8] = []
        for object in objects {
            var info = ProtoWriter()
            info.varint(1, object.id)
            info.message(2) { messageInfo in
                messageInfo.varint(1, UInt64(object.type))
                messageInfo.varint(3, UInt64(object.message.bytes.count))
            }
            stream += ProtoWriter.varint(UInt64(info.bytes.count)) + info.bytes + object.message.bytes
        }
        var block = ProtoWriter.varint(UInt64(stream.count))
        var offset = 0
        while offset < stream.count {
            let length = min(65_536, stream.count - offset)
            block += [61 << 2, UInt8((length - 1) & 0xFF), UInt8((length - 1) >> 8)]
            block += stream[offset..<offset + length]
            offset += length
        }
        let size = block.count
        return Data([0, UInt8(size & 0xFF), UInt8((size >> 8) & 0xFF), UInt8(size >> 16)] + block)
    }
}

/// Writes protocol buffer fields, for building fixtures.
struct ProtoWriter {
    private(set) var bytes: [UInt8] = []

    static func varint(_ value: UInt64) -> [UInt8] {
        var value = value
        var result: [UInt8] = []
        repeat {
            var byte = UInt8(value & 0x7F)
            value >>= 7
            if value != 0 { byte |= 0x80 }
            result.append(byte)
        } while value != 0
        return result
    }

    mutating func varint(_ field: Int, _ value: UInt64) {
        bytes += Self.varint(UInt64(field << 3)) + Self.varint(value)
    }

    mutating func double(_ field: Int, _ value: Double) {
        bytes += Self.varint(UInt64(field << 3 | 1))
        withUnsafeBytes(of: value.bitPattern.littleEndian) { bytes += $0 }
    }

    mutating func float(_ field: Int, _ value: Float) {
        bytes += Self.varint(UInt64(field << 3 | 5))
        withUnsafeBytes(of: value.bitPattern.littleEndian) { bytes += $0 }
    }

    mutating func data(_ field: Int, _ value: [UInt8]) {
        bytes += Self.varint(UInt64(field << 3 | 2)) + Self.varint(UInt64(value.count)) + value
    }

    mutating func string(_ field: Int, _ value: String) { data(field, Array(value.utf8)) }

    mutating func message(_ field: Int, _ build: (inout ProtoWriter) -> Void) {
        var nested = ProtoWriter()
        build(&nested)
        data(field, nested.bytes)
    }

    mutating func reference(_ field: Int, _ identifier: UInt64) {
        message(field) { $0.varint(1, identifier) }
    }

    mutating func size(_ width: Float, _ height: Float) {
        float(1, width)
        float(2, height)
    }

    mutating func color(_ red: Float, _ green: Float, _ blue: Float) {
        varint(1, 1)
        float(3, red)
        float(4, green)
        float(5, blue)
        float(6, 1)
    }

    /// A `TSD.GeometryArchive`.
    mutating func geometry(x: Float, y: Float, width: Float, height: Float, angle: Float = 0, flags: UInt64 = 3) {
        message(1) { $0.size(x, y) }
        message(2) { $0.size(width, height) }
        varint(3, flags)
        float(4, angle)
    }
}

@Suite("Keynote details from real documents")
struct KeynoteDetailTests {
    private let presentation: Presentation

    init() throws {
        presentation = try KeynoteImporter.presentation(from: KeynoteFixture.olderDeck())
    }

    @Test("A file that isn't an archive is not a Keynote file")
    func rejectsOtherData() {
        #expect(throws: KeynoteReadError.notKeynote) {
            _ = try KeynoteImporter.presentation(from: Data(count: 64))
        }
    }

    @Test("Keynote 6 slides are read from their tree, indented slides included")
    func slideTree() {
        #expect(presentation.slides.count == 2)
    }

    @Test("A placeholder with no frame or text field of its own takes its template's")
    func inheritedPlaceholder() throws {
        let title = try #require(presentation.slides[0].shapes.first { $0.text?.plainText == "Inherited title" })
        #expect(title.frame == EMURect(x: 50 * 12_700, y: 40 * 12_700, width: 900 * 12_700, height: 120 * 12_700))
        #expect(title.fill == .solid(.rgb(0xFF0000)))
    }

    @Test("Text with no size grows from its point, without wrapping, past trailing spaces")
    func zeroSizeText() throws {
        let box = try #require(presentation.slides[0].shapes.first { $0.text?.plainText == "Centred " })
        #expect(box.text?.properties.wraps == false)
        #expect(box.frame.width > 0)
        #expect(abs(box.frame.x + box.frame.width / 2 - 512 * 12_700) <= 12_700)
        // One line of 30-point text, not two.
        #expect(box.frame.height < 60 * 12_700)
    }

    @Test("Colour comes from a parent style when the nearer one leaves it unset")
    func inheritedColor() throws {
        let box = try #require(presentation.slides[0].shapes.first { $0.text?.plainText == "Centred " })
        let run = try #require(box.text?.paragraphs.first?.runs.first)
        #expect(run.properties.color == .rgb(0xFFFFFF))
        #expect(run.properties.isBold != true)
    }

    @Test("Spacing of at least less than a single line leaves lines single")
    func minimumLineSpacing() throws {
        let box = try #require(presentation.slides[0].shapes.first { $0.text?.plainText == "Centred " })
        #expect(box.text?.paragraphs.first?.properties.lineSpacing == nil)
    }

    @Test("A drawable flagged as flipped is mirrored")
    func flippedGroup() throws {
        let group = try #require(presentation.slides[0].shapes.first { if case .group = $0.kind { true } else { false } })
        #expect(group.flipsHorizontally)
    }

    @Test("A texture the file doesn't carry falls back to its tint")
    func missingTexture() throws {
        let shape = try #require(presentation.slides[1].shapes.first)
        #expect(shape.fill == .solid(.rgb(0x0000FF)))
    }
}

extension KeynoteFixture {
    /// A document laid out as Keynote 6 saved them: slides in a tree under a
    /// root node, and a title placeholder that leaves its frame, style and
    /// text field to the template.
    static func olderDeck() throws -> Data {
        var objects: [(id: UInt64, type: UInt32, message: ProtoWriter)] = []
        func add(_ id: UInt64, _ type: UInt32, _ build: (inout ProtoWriter) -> Void) {
            var writer = ProtoWriter()
            build(&writer)
            objects.append((id, type, writer))
        }

        add(1, KeynoteType.document) { $0.reference(2, 2) }
        add(2, KeynoteType.show) { show in
            show.message(3) { $0.reference(1, 3) }
            show.message(4) { $0.size(1_024, 768) }
        }
        add(3, KeynoteType.slideNode) { $0.reference(1, 10) }
        add(10, KeynoteType.slideNode) { node in
            node.reference(1, 20)
            node.reference(2, 11)
        }
        add(20, KeynoteType.slideNode) { $0.reference(2, 21) }

        add(90, KeynoteType.templateSlide) { template in
            template.reference(5, 93)
            template.reference(42, 93)
        }
        add(93, KeynoteType.placeholder) { placeholder in
            placeholder.message(1) { info in
                info.message(1) { shape in
                    shape.message(1) { $0.message(1) { $0.geometry(x: 50, y: 40, width: 900, height: 120) } }
                    shape.reference(2, 94)
                }
                info.reference(4, 95)
            }
            placeholder.varint(2, 2)
        }
        add(94, KeynoteType.shapeStyle) { style in
            style.message(11) { $0.message(1) { $0.message(1) { $0.color(1, 0, 0) } } }
        }
        add(95, KeynoteType.storage) { $0.string(3, "Sample title") }

        add(11, KeynoteType.slide) { slide in
            slide.reference(17, 90)
            for drawable: UInt64 in [13, 14, 15] { slide.reference(42, drawable) }
        }
        add(13, KeynoteType.placeholder) { placeholder in
            placeholder.message(1) { info in
                info.message(1) { $0.message(1) { _ in } }
                info.reference(2, 30)
            }
            placeholder.varint(2, 2)
        }
        add(30, KeynoteType.storage) { $0.string(3, "Inherited title") }

        // Centred text with no size: its position is its middle.
        add(14, KeynoteType.shapeInfo) { info in
            info.message(1) { $0.message(1) { $0.message(1) { $0.geometry(x: 512, y: 100, width: 0, height: 0, flags: 0) } } }
            info.reference(4, 31)
            info.varint(6, 1)
        }
        add(31, KeynoteType.storage) { storage in
            storage.string(3, "Centred ")
            storage.message(5) { $0.message(1) { entry in
                entry.varint(1, 0)
                entry.reference(2, 41)
            } }
        }
        add(40, KeynoteType.paragraphStyle) { style in
            style.message(11) { characters in
                characters.varint(1, 1)
                characters.message(7) { $0.color(1, 1, 1) }
            }
        }
        add(41, KeynoteType.paragraphStyle) { style in
            style.message(1) { $0.reference(3, 40) }
            style.message(11) { characters in
                characters.varint(1, 0)
                characters.float(3, 30)
            }
            style.message(12) { paragraph in
                paragraph.varint(1, 2)
                paragraph.message(13) { spacing in
                    spacing.varint(1, 1)
                    spacing.float(2, 10)
                }
            }
        }

        add(15, KeynoteType.group) { group in
            group.message(1) { $0.message(1) { $0.geometry(x: 100, y: 500, width: 100, height: 100, flags: 7) } }
            group.reference(2, 16)
        }
        add(16, KeynoteType.shape) { shape in
            shape.message(1) { $0.message(1) { $0.geometry(x: 0, y: 0, width: 50, height: 50) } }
        }

        add(21, KeynoteType.slide) { $0.reference(42, 22) }
        add(22, KeynoteType.shape) { shape in
            shape.message(1) { $0.message(1) { $0.geometry(x: 0, y: 0, width: 100, height: 100) } }
            shape.reference(2, 23)
        }
        add(23, KeynoteType.shapeStyle) { style in
            style.message(11) { $0.message(1) { $0.message(3) { texture in
                texture.varint(2, 2)
                texture.message(3) { $0.color(0, 0, 1) }
                texture.reference(6, 999)
            } } }
        }

        return try ZipArchive.archive(entries: [("Index/Document.iwa", iwa(objects))])
    }
}

@Suite("Keynote text effects and font names")
struct KeynoteTextEffectTests {
    private let slide: Slide

    init() throws {
        slide = try #require(KeynoteImporter.presentation(from: KeynoteFixture.effectsDeck()).slides.first)
    }

    private func shape(_ text: String) throws -> SlideShape {
        try #require(slide.shapes.first { $0.text?.plainText == text })
    }

    @Test("An outline colour with no width strokes the text 3% of its size wide")
    func legacyOutline() throws {
        let run = try #require(shape("Outlined").text?.paragraphs.first?.runs.first)
        #expect(run.properties.outline == .line(width: 15_240, color: .rgb(0xFF0000)))
    }

    @Test("Newer documents' text strokes become outlines")
    func strokeOutline() throws {
        let run = try #require(shape("Stroked").text?.paragraphs.first?.runs.first)
        #expect(run.properties.outline == .line(width: 25_400, color: .rgb(0x0000FF)))
    }

    @Test("Text shadows carry over")
    func textShadow() throws {
        let run = try #require(shape("Outlined").text?.paragraphs.first?.runs.first)
        #expect(run.properties.shadow == .shadow(Shadow(blur: 25_400, distance: 50_800, direction: 45, color: Shadow.black(opacity: 0.5))))
        #expect(try shape("Stroked").text?.paragraphs.first?.runs.first?.properties.shadow == nil)
    }

    @Test("A style's reflection fades out halfway down; an empty one is none")
    func reflection() throws {
        #expect(try shape("Outlined").reflection == Reflection(startOpacity: 0.4, endPosition: 0.5, rotatesWithShape: false))
        #expect(try shape("Stroked").reflection == nil)
    }

    @Test("A font this device lacks is named by the family its PostScript name gives")
    func missingFontFamily() throws {
        #expect(KeynoteText.family(of: "OpenSans-SemiboldItalic") == ("Open Sans Semibold", false, true))
        #expect(KeynoteText.family(of: "SourceCodePro-Bold") == ("Source Code Pro", true, false))
        #expect(KeynoteText.family(of: "Lato-Regular") == ("Lato", false, false))
        let run = try #require(shape("Stroked").text?.paragraphs.first?.runs.first)
        #expect(run.properties.latinFont == "Open Sans Light")
    }
}

extension KeynoteFixture {
    /// A slide of two text boxes: one outlined the older way, casting a
    /// shadow and a reflection; one stroked the newer way, in a font the
    /// device lacks, with a style that keeps an empty reflection.
    static func effectsDeck() throws -> Data {
        var objects: [(id: UInt64, type: UInt32, message: ProtoWriter)] = []
        func add(_ id: UInt64, _ type: UInt32, _ build: (inout ProtoWriter) -> Void) {
            var writer = ProtoWriter()
            build(&writer)
            objects.append((id, type, writer))
        }

        add(1, KeynoteType.document) { $0.reference(2, 2) }
        add(2, KeynoteType.show) { show in
            show.message(3) { $0.reference(1, 3) }
            show.message(4) { $0.size(1_024, 768) }
        }
        add(3, KeynoteType.slideNode) { $0.reference(1, 10) }
        add(10, KeynoteType.slideNode) { $0.reference(2, 11) }
        add(11, KeynoteType.slide) { slide in
            slide.reference(42, 12)
            slide.reference(42, 13)
        }

        func textBox(_ id: UInt64, y: Float, style: UInt64, storage: UInt64) {
            add(id, KeynoteType.shapeInfo) { info in
                info.message(1) { shape in
                    shape.message(1) { $0.message(1) { $0.geometry(x: 100, y: y, width: 600, height: 100) } }
                    shape.reference(2, style)
                }
                info.reference(4, storage)
            }
        }
        textBox(12, y: 100, style: 20, storage: 30)
        textBox(13, y: 400, style: 21, storage: 31)

        add(20, KeynoteType.textShapeStyle) { style in
            style.message(1) { $0.message(11) { $0.message(5) { $0.float(1, 0.4) } } }
        }
        add(21, KeynoteType.textShapeStyle) { style in
            style.message(1) { $0.message(11) { $0.message(5) { _ in } } }
        }

        func storage(_ id: UInt64, _ text: String, style: UInt64) {
            add(id, KeynoteType.storage) { storage in
                storage.string(3, text)
                storage.message(5) { $0.message(1) { entry in
                    entry.varint(1, 0)
                    entry.reference(2, style)
                } }
            }
        }
        storage(30, "Outlined", style: 40)
        storage(31, "Stroked", style: 41)

        add(40, KeynoteType.paragraphStyle) { style in
            style.message(11) { characters in
                characters.float(3, 40)
                characters.message(18) { $0.color(1, 0, 0) }
                characters.message(21) { shadow in
                    shadow.message(1) { $0.color(0, 0, 0) }
                    shadow.float(2, 315)
                    shadow.float(3, 4)
                    shadow.varint(4, 2)
                    shadow.float(5, 0.5)
                    shadow.varint(6, 1)
                }
            }
        }
        add(41, KeynoteType.paragraphStyle) { style in
            style.message(11) { characters in
                characters.float(3, 20)
                characters.string(5, "OpenSans-Light")
                characters.message(44) { stroke in
                    stroke.message(1) { $0.color(0, 0, 1) }
                    stroke.float(2, 2)
                }
            }
        }

        return try ZipArchive.archive(entries: [("Index/Document.iwa", iwa(objects))])
    }
}

extension KeynoteFixture {
    /// The chart kinds the main deck leaves out, one slide each: a 3D pie,
    /// a mixed chart of columns and a line, a two-axis chart, bubbles,
    /// scatter points sharing their x values, a radar chart, a chart of a
    /// kind Keynote may add later and one with no data.
    static let chartTypes: [UInt64] = [16, 10, 11, 22, 9, 27, 99, 0]

    static func chartsDeck() throws -> Data {
        var objects: [(id: UInt64, type: UInt32, message: ProtoWriter)] = []
        func add(_ id: UInt64, _ type: UInt32, _ build: (inout ProtoWriter) -> Void) {
            var writer = ProtoWriter()
            build(&writer)
            objects.append((id, type, writer))
        }

        add(1, KeynoteType.document) { $0.reference(2, 2) }
        add(2, KeynoteType.show) { show in
            show.message(3) { tree in
                for index in chartTypes.indices { tree.reference(2, 100 + UInt64(index) * 10) }
            }
            show.message(4) { $0.size(1_024, 768) }
        }
        // Mixed and two-axis series say what they are drawn as: 3, a line.
        add(50, 5030) { $0.message(10_000) { $0.varint(26, 1) } }
        add(51, 5030) { $0.message(10_000) { $0.varint(26, 3) } }

        for (index, type) in chartTypes.enumerated() {
            let node = 100 + UInt64(index) * 10
            add(node, KeynoteType.slideNode) { $0.reference(2, node + 1) }
            add(node + 1, KeynoteType.slide) { $0.reference(42, node + 2) }
            add(node + 2, KeynoteType.chart) { chart in
                chart.message(1) { $0.message(1) { $0.geometry(x: 100, y: 100, width: 600, height: 400) } }
                chart.message(10_000) { info in
                    info.varint(1, type)
                    info.varint(5, type == 99 ? 1 : 2)
                    // Shared x values for the scatter chart.
                    if type == 9 { info.varint(2, 2) }
                    // The chart with no data has no grid.
                    if index != chartTypes.count - 1 {
                        info.message(7) { grid in
                            grid.string(1, "One")
                            grid.string(1, "Two")
                            for name in ["A", "B", "C"] { grid.string(2, name) }
                            for row in [[1.0, 2, 3], [4, 5, 6]] {
                                grid.message(3) { gridRow in
                                    for value in row {
                                        gridRow.message(1) { cell in
                                            cell.double(type == 99 && value == 5 ? 2 : 1, value)
                                            if type == 99 { cell.string(90, "Metadata") }
                                        }
                                    }
                                    if type == 99 { gridRow.varint(88, 55) }
                                }
                            }
                        }
                    }
                    if type == 10 || type == 11 {
                        info.message(19) { array in
                            for (series, style) in [(0, 50), (1, 51), (2, 51)] as [(UInt64, UInt64)] {
                                array.message(2) { entry in
                                    entry.varint(1, series)
                                    entry.reference(2, style)
                                }
                            }
                        }
                    }
                }
            }
        }
        return try ZipArchive.archive(entries: [("Index/Document.iwa", iwa(objects))])
    }
}

@Suite("Keynote charts of every kind")
struct KeynoteChartKindTests {
    private let presentation: Presentation

    init() throws {
        presentation = try KeynoteImporter.presentation(from: KeynoteFixture.chartsDeck())
    }

    @Test(arguments: [false, true])
    @MainActor func editOlderGrid(_ shared: Bool) throws {
        var objects: [(id: UInt64, type: UInt32, message: ProtoWriter)] = []
        func add(_ id: UInt64, _ type: UInt32, _ body: (inout ProtoWriter) -> Void) {
            var fields = ProtoWriter()
            body(&fields)
            objects.append((id, type, fields))
        }
        add(1, KeynoteType.document) { $0.reference(2, 2) }
        add(2, KeynoteType.show) { show in
            show.message(3) { $0.reference(2, 3) }
            show.message(4) { $0.size(1024, 768) }
        }
        add(3, KeynoteType.slideNode) { $0.reference(2, 4) }
        add(4, KeynoteType.slide) { $0.reference(42, 5); $0.reference(42, 6) }
        var grid = ProtoWriter()
        grid.varint(1, 1)
        grid.string(2, "Sales")
        grid.string(3, "Jan")
        grid.string(3, "Feb")
        grid.message(4) { row in
            if shared {
                row.data(1, [8.5, 12.0].flatMap { value in withUnsafeBytes(of: value.bitPattern.littleEndian) { Array($0) } })
            } else {
                row.double(1, 8.5)
                row.double(1, 12)
            }
            row.string(80, "keep")
        }
        if shared { objects.append((7, 5001, grid)) }
        for id in [UInt64(5), 6] {
            add(id, KeynoteType.olderChart) { chart in
                chart.message(1) { $0.message(1) { $0.geometry(x: id == 5 ? 0 : 500, y: 100, width: 450, height: 300) } }
                chart.varint(4, 3)
                chart.message(2) { model in
                    if shared { model.reference(2, 7) } else { model.data(5, grid.bytes) }
                }
            }
        }
        let file = try ZipArchive.archive(entries: [("Index/Document.iwa", KeynoteFixture.iwa(objects))])
        var deck = try KeynoteImporter.presentation(from: file)
        let state = EditorState()
        state.selectedSlideID = deck.slides[0].id
        state.selectedShapeID = deck.slides[0].shapes.first?.id
        state.updateChart(in: &deck) {
            $0.categories[0] = "January"
            $0.plots[0].series[0].name = "Total"
            $0.plots[0].series[0].values = [nil, -7.5]
        }
        let saved = try #require(KeynoteWriter.fileWrapper(for: deck).regularFileContents)
        let result = try KeynoteImporter.presentation(from: saved)
        let archive = try #require(result.keynoteSource?.archive)
        let model = try #require(archive[5]?.message.message(2))
        let data = try #require(model.message(5) ?? archive[model.reference(2)]?.message)
        #expect(data.message(4)?.string(80) == "keep")
        if shared { #expect(model.reference(2) != 7) }
        let charts = result.slides[0].shapes.compactMap { shape -> Chart? in
            if case .chart(let chart) = shape.kind { return chart }
            return nil
        }
        #expect(charts.map(\.categories) == [["January", "Feb"], ["Jan", "Feb"]])
        #expect(charts.flatMap(\.allSeries).map(\.name) == ["Total", "Sales"])
        #expect(charts.flatMap(\.allSeries).map(\.values) == [[nil, -7.5], [8.5, 12]])
    }

    @Test func olderGrid() throws {
        var writer = ProtoWriter()
        writer.varint(4, 3)
        writer.message(2) { model in
            model.message(5) { grid in
                grid.varint(1, 2)
                grid.string(2, "One")
                grid.string(2, "Two")
                grid.string(3, "Revenue")
                grid.message(4) { $0.double(1, 8.5) }
                grid.message(4) { row in
                    row.data(1, withUnsafeBytes(of: Double(12).bitPattern.littleEndian) { Array($0) })
                }
            }
        }
        let archive = try #require(presentation.keynoteSource?.archive)
        let reader = KeynoteChart(archive: archive, styles: KeynoteStyles(archive: archive))
        let chart = try #require(reader.chart(try ProtoMessage(writer.bytes), path: "test.xml"))
        #expect(chart.kind == .line)
        #expect(chart.categories == ["One", "Two"])
        #expect(chart.allSeries.first?.name == "Revenue")
        #expect(chart.allSeries.first?.values == [8.5, 12])
    }

    private func chart(_ slide: Int) throws -> Chart? {
        let shape = try #require(presentation.slides[slide].shapes.first)
        #expect(shape.frame == EMURect(x: 100 * 12_700, y: 100 * 12_700, width: 600 * 12_700, height: 400 * 12_700))
        guard case .chart(let chart) = shape.kind else {
            Issue.record("Expected a chart, got \(shape.kind)")
            return nil
        }
        return chart
    }

    @Test("3D charts are drawn in 3D")
    func threeD() throws {
        let chart = try #require(try chart(0))
        #expect(chart.kind == .pie)
        #expect(chart.plots.map(\.isThreeD) == [true])
        #expect(chart.allSeries.map(\.values) == [[1, 4], [2, 5], [3, 6]])
    }

    @Test("Mixed and two-axis charts keep each series' kind")
    func mixed() throws {
        for slide in [1, 2] {
            let chart = try #require(try chart(slide))
            #expect(chart.plots.map(\.kind) == [.column, .line])
            #expect(chart.plots.map { $0.series.map(\.name) } == [["A"], ["B", "C"]])
            #expect(chart.categories == ["One", "Two"])
        }
    }

    @Test("Bubbles and scatter points are read as points, x then y, and a bubble's size")
    func scatter() throws {
        let bubbles = try #require(try chart(3))
        #expect(bubbles.kind == .bubble)
        // x, y and a bubble's size: one series.
        #expect(bubbles.allSeries.map(\.name) == ["B"])
        #expect(bubbles.allSeries.map(\.values) == [[2, 5]])
        #expect(bubbles.allSeries.map(\.xValues) == [[1, 4]])
        #expect(bubbles.allSeries.map(\.sizes) == [[3, 6]])

        let shared = try #require(try chart(4))
        #expect(shared.allSeries.map(\.name) == ["B", "C"])
        #expect(shared.allSeries.map(\.values) == [[2, 5], [3, 6]])
        #expect(shared.allSeries.map(\.xValues) == [[1, 4], [1, 4]])
    }

    @Test("Radar charts are read as radar charts")
    func radar() throws {
        let chart = try #require(try chart(5))
        #expect(chart.kind == .radar)
        #expect(chart.allSeries.count == 3)
    }

    @Test("Editing a recovered chart keeps its original Keynote type, orientation and cell metadata")
    @MainActor func recoveredChart() throws {
        var deck = presentation
        let imported = try #require(try chart(6))
        #expect(imported.categories == ["A", "B", "C"])
        #expect(imported.allSeries.map(\.values) == [[1, 2, 3], [4, 5, 6]])
        let state = EditorState()
        state.selectedSlideID = deck.slides[6].id
        state.selectedShapeID = deck.slides[6].shapes[0].id
        state.updateChart(in: &deck) {
            $0.categories[2] = "New"
            $0.plots[0].series[1].name = "Second"
            $0.plots[0].series[1].values[1] = 12.5
            $0.plots[0].series[0].values[0] = nil
        }
        let data = try #require(KeynoteWriter.fileWrapper(for: deck).regularFileContents)
        let saved = try KeynoteImporter.presentation(from: data)
        let info = try #require(saved.keynoteSource?.archive[162]?.message.message(10_000))
        #expect(info.int(1) == 99)
        #expect(info.int(5) == 1)
        let grid = try #require(info.message(7))
        #expect(grid.strings(1) == ["One", "Second"])
        #expect(grid.strings(2) == ["A", "B", "New"])
        let row = grid.messages(3)[1]
        #expect(row.int(88) == 55)
        let cell = row.messages(1)[1]
        #expect(cell.float(2) == 12.5)
        #expect(cell.string(90) == "Metadata")
        let converted = try PPTXReader.presentation(from: PPTXWriter.data(from: saved))
        for slide in [saved.slides[6], converted.slides[6]] {
            guard case .chart(let chart?) = slide.shapes.first?.kind else { Issue.record("Lost recovered chart"); return }
            #expect(chart.allSeries.map(\.values) == [[nil, 2, 3], [4, 12.5, 6]])
        }
    }

    @Test("Only a missing grid requires a stand-in")
    func standIns() throws {
        #expect(try chart(6)?.kind == .column)
        #expect(try chart(7) == nil)
        #expect(presentation.unsupportedFeatures.omissions == [.chartStandIns, .approximatedCharts])
        #expect(presentation.unsupportedFeatures.features.isEmpty)
    }

    @Test("Stand-ins are saved back to Keynote and to PowerPoint")
    func saving() throws {
        let keynote = try #require(KeynoteWriter.fileWrapper(for: presentation).regularFileContents)
        let reread = try KeynoteImporter.presentation(from: keynote)
        #expect(reread.slides.count == KeynoteFixture.chartTypes.count)
        #expect(reread.slides.map(\.shapes.count) == presentation.slides.map(\.shapes.count))

        let pptx = try PPTXWriter.data(from: presentation)
        let opened = try PPTXReader.presentation(from: pptx)
        #expect(opened.slides.count == KeynoteFixture.chartTypes.count)
        for (slide, original) in zip(opened.slides, presentation.slides) {
            guard case .chart(let chart) = slide.shapes.first?.kind, case .chart(let before) = original.shapes.first?.kind else {
                Issue.record("Expected a chart")
                continue
            }
            #expect(chart?.plots.map(\.kind) == before?.plots.map(\.kind))
            #expect(chart?.plots.map(\.isThreeD) == before?.plots.map(\.isThreeD))
            #expect(chart?.allSeries.map(\.values) == before?.allSeries.map(\.values))
            #expect(chart?.allSeries.map(\.sizes) == before?.allSeries.map(\.sizes))
        }
    }
}

extension KeynoteFixture {
    /// Tables the main deck leaves out, one slide each: one saved before
    /// 2019, one with merges across a hidden column, one with no data
    /// store, one too big for a slide and one whose model is missing.
    static func tablesDeck() throws -> Data {
        var objects: [(id: UInt64, type: UInt32, message: ProtoWriter)] = []
        func add(_ id: UInt64, _ type: UInt32, _ build: (inout ProtoWriter) -> Void) {
            var writer = ProtoWriter()
            build(&writer)
            objects.append((id, type, writer))
        }
        let slideCount = 5
        add(1, KeynoteType.document) { $0.reference(2, 2) }
        add(2, KeynoteType.show) { show in
            show.message(3) { tree in
                for index in 0..<slideCount { tree.reference(2, 100 + UInt64(index) * 20) }
            }
            show.message(4) { $0.size(1_024, 768) }
        }
        func table(_ index: Int, model: (inout ProtoWriter) -> Void) {
            let node = 100 + UInt64(index) * 20
            add(node, KeynoteType.slideNode) { $0.reference(2, node + 1) }
            add(node + 1, KeynoteType.slide) { $0.reference(42, node + 2) }
            add(node + 2, KeynoteType.table) { info in
                info.message(1) { $0.message(1) { $0.geometry(x: 50, y: 60, width: 400, height: 300) } }
                info.reference(2, node + 3)
            }
            add(node + 3, KeynoteType.tableModel, model)
        }
        func strings(_ id: UInt64, _ values: [String]) {
            add(id, 6005) { list in
                for (key, value) in values.enumerated() {
                    list.message(3) { $0.varint(1, UInt64(key + 1)); $0.string(3, value) }
                }
            }
        }

        // Before 2019: cells of versions 2 to 4, in the rows' older fields.
        table(0) { model in
            model.message(4) { store in
                store.message(3) { $0.message(1) { tile in
                    tile.varint(1, 0)
                    tile.reference(2, 104)
                } }
                store.reference(4, 105)
                store.reference(5, 106)
            }
            model.varint(6, 2)
            model.varint(7, 2)
        }
        add(104, 6002) { tile in
            tile.message(5) { row in
                row.varint(1, 0)
                let text = olderCell(version: 4, type: 3, flags: 0x10, keys: [1])
                // Version 3 keeps its type a byte later.
                let number = olderCell(version: 3, type: 2, flags: 0x20, keys: [], double: 2.5)
                row.data(3, text + number)
                row.data(4, offsets([0, text.count]))
            }
            tile.message(5) { row in
                row.varint(1, 1)
                let duration = olderCell(version: 4, type: 7, flags: 0x20, keys: [], double: 5_400)
                // A cell style, then the string.
                let styled = olderCell(version: 2, type: 3, flags: 0x12, keys: [1, 2])
                row.data(3, duration + styled)
                row.data(4, offsets([0, duration.count]))
            }
        }
        strings(105, ["Older", "Styled"])
        add(106, 6005) { list in
            list.message(3) { $0.varint(1, 1); $0.reference(4, 107) }
        }
        add(107, KeynoteType.cellStyle) { style in
            style.message(11) { $0.message(1) { $0.message(1) { $0.color(1, 0, 0) } } }
        }

        // Three rows of four columns, the second hidden. A1:C2 is merged,
        // and so is B3:D3, which starts in the hidden column. B2:C2
        // overlaps A1:C2, and D3 merged down five rows runs off the table.
        table(1) { model in
            model.message(4) { store in
                store.reference(2, 124)
                store.message(3) { $0.message(1) { tile in
                    tile.varint(1, 0)
                    tile.reference(2, 125)
                } }
                store.reference(4, 126)
                store.reference(13, 127)
            }
            model.varint(6, 3)
            model.varint(7, 4)
        }
        add(124, 6006) { bucket in
            bucket.message(2) { header in
                header.varint(1, 1)
                header.varint(3, 1)
            }
        }
        add(125, 6002) { tile in
            tile.message(5) { row in
                row.varint(1, 0)
                row.data(6, cell(type: 3, flags: 0x8, keys: [1]))
                row.data(7, offsets([0]))
            }
            tile.message(5) { row in
                row.varint(1, 2)
                row.data(6, cell(type: 3, flags: 0x8, keys: [2]))
                row.data(7, offsets([0xFFFF, 0]))
            }
        }
        strings(126, ["Merged", "Hidden start"])
        add(127, 6010) { map in
            for (row, column, columns, rows) in [(0, 0, 3, 2), (2, 1, 3, 1), (1, 1, 2, 1), (2, 3, 1, 5)] as [(UInt64, UInt64, UInt64, UInt64)] {
                map.message(1) { range in
                    range.message(1) { $0.varint(1, row << 16 | column) }
                    range.message(2) { $0.varint(1, columns << 16 | rows) }
                }
            }
        }

        // Rows and columns but nothing to read them from.
        table(2) { model in
            model.varint(6, 2)
            model.varint(7, 3)
            model.double(16, 25)
            model.double(17, 80)
        }
        // More cells than any slide shows.
        table(3) { model in
            model.message(4) { $0.message(3) { _ in } }
            model.varint(6, 300)
            model.varint(7, 100)
        }
        // A model that isn't there.
        let node = 100 + 4 * 20
        add(UInt64(node), KeynoteType.slideNode) { $0.reference(2, UInt64(node) + 1) }
        add(UInt64(node) + 1, KeynoteType.slide) { $0.reference(42, UInt64(node) + 2) }
        add(UInt64(node) + 2, KeynoteType.table) { info in
            info.message(1) { $0.message(1) { $0.geometry(x: 50, y: 60, width: 400, height: 300) } }
            info.reference(2, 999)
        }
        return try ZipArchive.archive(entries: [("Index/Document.iwa", iwa(objects))])
    }

    /// A packed cell as Keynote kept them before 2019: its flags at byte 4,
    /// its type at byte 1 from version 4 and at byte 2 before, then its
    /// keys and last its value.
    private static func olderCell(version: UInt8, type: UInt8, flags: UInt32, keys: [UInt32], double: Double? = nil) -> [UInt8] {
        var bytes: [UInt8] = version >= 4 ? [version, type, 0, 0] : [version, 0, type, 0]
        withUnsafeBytes(of: flags.littleEndian) { bytes += $0 }
        bytes += [0, 0, 0, 0]
        for key in keys { withUnsafeBytes(of: key.littleEndian) { bytes += $0 } }
        if let double { withUnsafeBytes(of: double.bitPattern.littleEndian) { bytes += $0 } }
        return bytes
    }
}

@Suite("Keynote tables of every structure")
struct KeynoteTableStructureTests {
    private let presentation: Presentation

    init() throws {
        #if os(WASI)
        try loadWebTestStrings()
        #endif
        presentation = try KeynoteImporter.presentation(from: KeynoteFixture.tablesDeck())
    }

    private func table(_ slide: Int) throws -> SlideTable {
        let shape = try #require(presentation.slides[slide].shapes.first)
        guard case .table(let table) = shape.kind else {
            Issue.record("Expected a table, got \(shape.kind)")
            throw CancellationError()
        }
        return table
    }

    @Test("Tables saved before 2019 keep their values and styles")
    func older() throws {
        let table = try table(0)
        #expect(table.rows.map { $0.cells.map { $0.text?.plainText ?? "" } } == [["Older", "2.5"], ["1h 30m", "Styled"]])
        guard case .solid(let color)? = table.rows[1].cells[1].fill else {
            Issue.record("Expected the cell style's fill")
            return
        }
        #expect(color.base == .rgb(0xFF0000))
    }

    @Test("Merges span only the rows and columns shown and stay within the table")
    func merges() throws {
        let table = try table(1)
        #expect(table.columnWidths.count == 3)
        let rows = table.rows.map(\.cells)
        #expect(rows.map(\.count) == [3, 3, 3])
        #expect(rows[0][0].text?.plainText == "Merged")
        #expect(rows[0][0].columnSpan == 2)
        #expect(rows[0][0].rowSpan == 2)
        #expect(rows[0][1].isHorizontalMerge && !rows[0][1].isVerticalMerge)
        #expect(!rows[0][2].isMerged)
        #expect(rows[1][0].isVerticalMerge && !rows[1][0].isHorizontalMerge)
        #expect(rows[1][1].isHorizontalMerge && rows[1][1].isVerticalMerge)
        #expect(!rows[1][2].isMerged)
        // B3:D3 starts in the hidden column: C3 takes its place and its value.
        #expect(!rows[2][0].isMerged)
        #expect(rows[2][1].text?.plainText == "Hidden start")
        #expect(rows[2][1].columnSpan == 2)
        #expect(rows[2][1].rowSpan == 1)
        #expect(rows[2][2].isHorizontalMerge)
    }

    @Test("Tables Dazzle can't read keep their place as stand-ins")
    func standIns() throws {
        let label = String(localized: "Object.Table", bundle: .engine)
        let frames = [
            // Sized by its rows and columns.
            EMURect(x: 50 * 12_700, y: 60 * 12_700, width: 240 * 12_700, height: 50 * 12_700),
            // Too big to size that way: the drawable's frame.
            EMURect(x: 50 * 12_700, y: 60 * 12_700, width: 400 * 12_700, height: 300 * 12_700),
            EMURect(x: 50 * 12_700, y: 60 * 12_700, width: 400 * 12_700, height: 300 * 12_700),
        ]
        for (slide, frame) in zip(2..., frames) {
            let shape = try #require(presentation.slides[slide].shapes.first)
            #expect(shape.kind == .unsupported(label))
            #expect(shape.frame == frame)
        }
        #expect(presentation.unsupportedFeatures.omissions == [.tableStandIns])
        #expect(presentation.unsupportedFeatures.features.isEmpty)
    }

    @Test("Tables and stand-ins are saved back to Keynote and to PowerPoint")
    func saving() throws {
        let keynote = try #require(KeynoteWriter.fileWrapper(for: presentation).regularFileContents)
        let reread = try KeynoteImporter.presentation(from: keynote)
        #expect(reread.slides.map { $0.shapes.map(\.kind) } == presentation.slides.map { $0.shapes.map(\.kind) })

        let pptx = try PPTXWriter.data(from: presentation)
        let opened = try PPTXReader.presentation(from: pptx)
        #expect(opened.slides.map { $0.shapes.map(\.kind) } == presentation.slides.map { $0.shapes.map(\.kind) })
        #expect(opened.slides.map { $0.shapes.map(\.frame) } == presentation.slides.map { $0.shapes.map(\.frame) })
    }
}
