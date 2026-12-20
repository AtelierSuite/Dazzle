@testable import DazzleEngine
@testable import Dazzle
import Foundation
import ImageIO
import Testing

@Suite("Keynote archives written back")
struct KeynoteArchiveWritingTests {
    private let entries: [String: Data]

    init() throws {
        entries = try ZipArchive.entries(in: KeynoteFixture.deck())
    }

    @Test("Files nothing was changed in are written back as they were read")
    func unchanged() throws {
        let archive = try KeynoteArchive(entries: entries)
        #expect(archive.changedFiles.isEmpty)
        for (path, contents) in entries where path.hasSuffix(".iwa") {
            let written = try #require(archive.iwaData(path))
            #expect(try Snappy.iwaStream(written) == Snappy.iwaStream(contents))
        }
    }

    @Test("A changed object reads back changed, and its neighbours don't")
    func changed() throws {
        var archive = try KeynoteArchive(entries: entries)
        let slide = try #require(archive.objects.values.first { $0.type == KeynoteType.slide })
        let others = archive.objects.filter { $0.key != slide.identifier }.mapValues(\.message)
        var fields = try #require(archive.fields(slide.identifier))
        fields.setVarint(9_999, 42)
        try archive.replace(slide.identifier, with: fields)
        let file = try #require(archive.locations[slide.identifier]?.file)
        #expect(archive.changedFiles == [file])

        var written = entries
        written[file] = archive.iwaData(file)
        let reread = try KeynoteArchive(entries: written)
        #expect(reread.objects[slide.identifier]?.message.uint(9_999) == 42)
        #expect(reread.objects[slide.identifier]?.message.reference(17) == slide.message.reference(17))
        for (identifier, message) in others {
            #expect(reread.objects[identifier]?.message.fields.keys.sorted() == message.fields.keys.sorted())
        }
    }
}

@Suite("Stored ZIP archives")
struct StoredArchiveTests {
    @Test("Entries can be stored as they are, and read back in their order")
    func stored() throws {
        let text = Data(String(repeating: "Keynote ", count: 100).utf8)
        let entries = [("b.txt", text), ("a/Ünïcode.txt", Data("x".utf8)), ("c.txt", text)]
        let archive = try ZipArchive.archive(entries: entries, compresses: false)
        // Stored, the text is in the archive as it is.
        #expect(archive.range(of: text) != nil)
        let read = try ZipArchive.orderedEntries(in: archive)
        #expect(read.map(\.path) == entries.map(\.0))
        #expect(read.map(\.data) == entries.map(\.1))
    }
}

@Suite("Keynote documents written back")
struct KeynoteDocumentWritingTests {
    /// The fixture deck with the properties Keynote keeps beside the index.
    static func deck() throws -> Data {
        var entries = try ZipArchive.orderedEntries(in: KeynoteFixture.deck())
        let properties: [String: Any] = [
            "versionUUID": "AAAA", "revision": "0::AAAA", "documentUUID": "DOC", "fileFormatVersion": "14.0.1",
        ]
        entries.append(("Metadata/Properties.plist", try PropertyListSerialization.data(fromPropertyList: properties, format: .binary, options: 0)))
        entries.append(("preview.jpg", Data([0xFF, 0xD8])))
        return try ZipArchive.archive(entries: entries, compresses: false)
    }

    @Test("A deck nothing was changed in keeps every file, stored, with a new version")
    func unchanged() throws {
        let original = try Self.deck()
        let presentation = try KeynoteImporter.presentation(from: original)
        let wrapper = try KeynoteWriter.fileWrapper(for: presentation)
        let written = try #require(wrapper.regularFileContents)
        let before = try ZipArchive.orderedEntries(in: original)
        let after = try ZipArchive.orderedEntries(in: written)
        #expect(after.map(\.path) == before.map(\.path))
        for (old, new) in zip(before, after) where old.path != "Metadata/Properties.plist" {
            #expect(old.data == new.data, "\(old.path)")
        }
        let properties = try #require(
            PropertyListSerialization.propertyList(from: after.first { $0.path == "Metadata/Properties.plist" }!.data, format: nil)
                as? [String: Any]
        )
        let version = try #require(properties["versionUUID"] as? String)
        #expect(version != "AAAA")
        #expect(properties["revision"] as? String == "0::" + version)
        #expect(properties["documentUUID"] as? String == "DOC")
        #expect(try KeynoteImporter.presentation(from: written).slides.count == presentation.slides.count)
    }

    @Test("A package deck is written back as a package")
    func package() throws {
        let entries = try ZipArchive.orderedEntries(in: Self.deck())
        var children: [String: FileWrapper] = [:]
        var index: [String: FileWrapper] = [:]
        for (path, data) in entries {
            if path.hasPrefix("Index/") {
                index[String(path.dropFirst(6))] = FileWrapper(regularFileWithContents: data)
            } else if !path.contains("/") {
                children[path] = FileWrapper(regularFileWithContents: data)
            }
        }
        children["Index"] = FileWrapper(directoryWithFileWrappers: index)
        let presentation = try KeynoteImporter.presentation(from: FileWrapper(directoryWithFileWrappers: children))
        let written = try KeynoteWriter.fileWrapper(for: presentation)
        #expect(written.isDirectory)
        #expect(Set((written.fileWrappers?["Index"]?.fileWrappers ?? [:]).keys) == Set(index.keys))
        #expect(try KeynoteImporter.presentation(from: written).slides.count == presentation.slides.count)
    }
}

@Suite("Keynote edits written back")
struct KeynoteEditWritingTests {
    private let presentation: Presentation

    init() throws {
        presentation = try KeynoteImporter.presentation(from: KeynoteDocumentWritingTests.deck())
    }

    @Test("A shape moved, sized and turned is moved, sized and turned in Keynote")
    func transform() throws {
        var edited = presentation
        let shape = try index(edited.slides[0], Self.isTurned)
        let old = edited.slides[0].shapes[shape].frame
        edited.slides[0].shapes[shape].frame = EMURect(
            x: old.x + 12_700 * 10, y: old.y - 12_700 * 5, width: old.width + 12_700 * 100, height: old.height
        )
        edited.slides[0].shapes[shape].rotation = 45
        edited.slides[0].shapes[shape].edits.insert(.transform)
        edited.slides[0].isModified = true
        let reread = try reread(edited)
        let turned = try #require(reread.slides[0].shapes.first(where: Self.isTurned))
        #expect(turned.frame == edited.slides[0].shapes[shape].frame)
        #expect(abs(turned.rotation - 45) < 0.001)
    }

    @Test("A picture can be moved, but not a group sized")
    func transformLimits() throws {
        var moved = presentation
        let picture = try index(moved.slides[0], \.isPicture)
        moved.slides[0].shapes[picture].frame.x += 12_700 * 20
        #expect(try reread(moved).slides[0].shapes.first(where: \.isPicture)?.frame == moved.slides[0].shapes[picture].frame)

        var sized = presentation
        let group = try index(sized.slides[1]) { if case .group = $0.kind { true } else { false } }
        sized.slides[1].shapes[group].frame.width += 12_700
        #expect(!KeynoteEditor.canSave(sized))
    }

    @Test("Text typed in a shape is written to its storage, keeping its style")
    func text() throws {
        var edited = presentation
        let title = try index(edited.slides[0], Self.isTitle)
        var body = try #require(edited.slides[0].shapes[title].text)
        body.paragraphs[0] = body.paragraphs[0].replacingText("Hello, Keynote!")
        edited.slides[0].shapes[title].text = body
        let reread = try reread(edited)
        let shape = try #require(reread.slides[0].shapes.first { $0.text?.plainText == "Hello, Keynote!" })
        #expect(shape.text?.paragraphs[0].runs.first?.properties == presentation.slides[0].shapes[title].text?.paragraphs[0].runs.first?.properties)
    }

    @Test("A paragraph added to a list takes the formatting of the one it was broken from")
    func paragraph() throws {
        var edited = presentation
        let list = try index(edited.slides[1]) { $0.text?.plainText == "First\nSecond" }
        var body = try #require(edited.slides[1].shapes[list].text)
        body.paragraphs.append(body.paragraphs[1].replacingText("Third"))
        body.paragraphs[0] = body.paragraphs[0].replacingText("Firsts")
        edited.slides[1].shapes[list].text = body
        let reread = try reread(edited)
        let shape = try #require(reread.slides[1].shapes.first { $0.text?.plainText == "Firsts\nSecond\nThird" })
        let paragraphs = try #require(shape.text?.paragraphs)
        #expect(paragraphs[2].properties == paragraphs[1].properties)
    }

    @Test("Character and paragraph edits use local styles")
    func restyledText() throws {
        var edited = presentation
        let title = try index(edited.slides[0], Self.isTitle)
        edited.slides[0].shapes[title].text?.paragraphs[0].runs[0].properties.isItalic = true
        edited.slides[0].shapes[title].text?.paragraphs[0].properties.alignment = .right
        let saved = try reread(edited)
        let paragraph = saved.slides[0].shapes[title].text?.paragraphs.first
        #expect(paragraph?.runs.first?.properties.isItalic == true)
        #expect(paragraph?.properties.alignment == .right)
    }

    @Test("Changing a solid fill, stroke and shadow leaves other styles alone")
    func appearance() throws {
        var edited = presentation
        let i = try index(edited.slides[0], Self.isTurned)
        edited.slides[0].shapes[i].fill = .solid(.rgb(0x123456))
        edited.slides[0].shapes[i].line = LineStyle(fill: .solid(.rgb(0xabcdef)), width: 25400)
        edited.slides[0].shapes[i].shadow = Shadow(blur: 12700, distance: 25400, direction: 45, color: .rgb(0x456789))
        let saved = try reread(edited)
        let shape = saved.slides[0].shapes[i]
        #expect(shape.fill == .solid(.rgb(0x123456)))
        #expect(shape.line?.width == 25400)
        #expect(shape.shadow?.direction == 45)
    }

    @Test("Duplicating a slide gives the copy independent text storage")
    @MainActor func duplicateSlide() throws {
        var edited = presentation
        let state = EditorState()
        state.duplicateSlide(edited.slides[0].id, in: &edited)
        let title = try index(edited.slides[1], Self.isTitle)
        edited.slides[1].shapes[title].text?.paragraphs[0].runs[0].text = "New"
        let saved = try reread(edited)
        #expect(saved.slides.count == 3)
        #expect(saved.slides[0].shapes[title].text?.plainText == "Hello Keynote")
        #expect(saved.slides[1].shapes[title].text?.plainText.hasPrefix("New") == true)
    }

    @Test("Keynote keeps an inserted text box, rectangle and copied drawing")
    @MainActor func newObjects() throws {
        var edited = presentation
        let state = EditorState()
        state.selectSlide(edited.slides[0].id)
        let turned = try index(edited.slides[0], Self.isTurned)
        state.selectedShapeID = edited.slides[0].shapes[turned].id
        state.duplicateSelectedShape(in: &edited)
        state.insertShape("rect", in: &edited)
        state.insertTextBox(in: &edited)
        edited.slides[0].shapes[edited.slides[0].shapes.count - 1].text?.paragraphs[0].runs = [TextRun(text: "Sample")]
        let saved = try reread(edited)
        #expect(saved.slides[0].shapes.count == presentation.slides[0].shapes.count + 3)
        #expect(saved.slides[0].shapes.last?.text?.plainText == "Sample")
    }

    @Test("Inserted preset outlines survive as native Keynote paths")
    @MainActor func presetOutlines() throws {
        var edited = presentation
        let state = EditorState()
        state.selectSlide(edited.slides[0].id)
        let names = ["ellipse", "triangle", "diamond", "star5", "rightArrow", "wedgeRoundRectCallout"]
        for name in names { state.insertShape(name, in: &edited) }
        let saved = try reread(edited)
        #expect(saved.slides[0].shapes.count == presentation.slides[0].shapes.count + names.count)
        for shape in saved.slides[0].shapes.suffix(names.count) {
            guard case .custom(let paths) = shape.geometry else {
                Issue.record("Expected custom path, got \(shape.geometry)")
                continue
            }
            #expect(!paths.isEmpty)
        }
    }

    @Test("Keynote gradient edits preserve colour, position and direction")
    func gradients() throws {
        let stops: [Fill.Gradient.Stop] = [.init(position: 0, color: .rgb(0x123456)),
                                           .init(position: 0.75, color: .rgb(0xabcdef))]
        for path: Fill.Gradient.Path? in [nil, .circle] {
            var edited = presentation
            let i = try index(edited.slides[0], Self.isTurned)
            edited.slides[0].shapes[i].fill = .gradient(.init(stops: stops, angle: 45, path: path))
            let saved = try reread(edited)
            guard case .gradient(let gradient)? = saved.slides[0].shapes[i].fill else {
                Issue.record("Missing gradient")
                continue
            }
            #expect(gradient.path == path)
            #expect(gradient.stops == stops)
            if path == nil { #expect(abs(gradient.angle - 45) < 0.001) }
        }
    }

    @Test("A new Keynote slide keeps the selected layout")
    @MainActor func newSlide() throws {
        var edited = presentation
        let state = EditorState()
        state.selectSlide(edited.slides[0].id)
        let layout = try #require(edited.layout(for: edited.slides[0]))
        state.addSlide(using: layout, in: &edited)
        let saved = try reread(edited)
        #expect(saved.slides.count == 3)
        #expect(saved.slides[1].layoutPath == saved.slides[0].layoutPath)
    }

    @Test("An inserted picture is stored in the Keynote package")
    @MainActor func newPicture() throws {
        var edited = presentation
        let state = EditorState()
        state.selectSlide(edited.slides[0].id)
        let bytes = try #require(edited.keynoteSource?.archive.data.values.first?.contents)
        state.insertPicture(PreparedMedia(png: bytes, size: CGSize(width: 32, height: 32)), in: &edited)
        let saved = try reread(edited)
        #expect(saved.slides[0].shapes.count == presentation.slides[0].shapes.count + 1)
        #expect(saved.slides[0].shapes.last?.isPicture == true)
    }

    @Test("Speaker notes are written to the notes' storage")
    func notes() throws {
        var edited = presentation
        edited.slides[0].notes = "Say hello, then move on."
        #expect(try reread(edited).slides[0].notes == "Say hello, then move on.")
    }

    @Test("Slides hidden, shown and reordered stay so")
    func slides() throws {
        var edited = presentation
        edited.slides[1].isHidden = false
        edited.slides[0].isHidden = true
        edited.slides.swapAt(0, 1)
        edited.isStructureModified = true
        let reread = try reread(edited)
        #expect(reread.slides.map(\.isHidden) == [false, true])
        #expect(reread.slides.map(\.notes) == ["", "Speaker notes"])
    }

    @Test("Changes Keynote's objects can't be given can't be saved")
    func unsupported() throws {
        #expect(KeynoteEditor.canSave(presentation))
        var removed = presentation
        removed.slides.remove(at: 1)
        removed.isStructureModified = true
        #expect(try reread(removed).slides.count == 1)
        let old = removed.slides[0].shapes.count
        let indexToDelete = try index(removed.slides[0], Self.isTurned)
        removed.slides[0].shapes.remove(at: indexToDelete)
        #expect(try reread(removed).slides[0].shapes.count == old - 1)

        var filled = presentation
        let shape = try index(filled.slides[0], Self.isTurned)
        filled.slides[0].shapes[shape].fill = nil
        filled.slides[0].shapes[shape].edits.insert(.fill)
        #expect(!KeynoteEditor.canSave(filled))
        #expect(throws: KeynoteSaveError.self) { try KeynoteWriter.fileWrapper(for: filled) }
    }

    @Test("A changed deck's previews are drawn again, at the size they were")
    func previews() throws {
        var entries = try ZipArchive.orderedEntries(in: KeynoteDocumentWritingTests.deck())
        let preview = try #require(SlideExporter.image(of: presentation.slides[0], in: presentation, width: 64, format: .jpeg))
        let index = try #require(entries.firstIndex { $0.path == "preview.jpg" })
        entries[index].data = preview
        var edited = try KeynoteImporter.presentation(from: ZipArchive.archive(entries: entries, compresses: false))
        let unchanged = try #require(KeynoteWriter.fileWrapper(for: edited).regularFileContents)
        #expect(try ZipArchive.entries(in: unchanged)["preview.jpg"] == preview)

        // The second slide is shown first now.
        edited.slides[0].isHidden = true
        edited.slides[1].isHidden = false
        let written = try #require(KeynoteWriter.fileWrapper(for: edited).regularFileContents)
        let redrawn = try #require(ZipArchive.entries(in: written)["preview.jpg"])
        #expect(redrawn != preview)
        let image = try #require(CGImageSourceCreateWithData(redrawn as CFData, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any])
        #expect(properties[kCGImagePropertyPixelWidth] as? Int == 64)
        #expect(properties[kCGImagePropertyPixelHeight] as? Int == 48)
    }

    /// The presentation written to Keynote and read back again.
    private func reread(_ edited: Presentation) throws -> Presentation {
        let written = try #require(KeynoteWriter.fileWrapper(for: edited).regularFileContents)
        return try KeynoteImporter.presentation(from: written)
    }

    private func index(_ slide: Slide, _ matches: (SlideShape) -> Bool) throws -> Int {
        let found = slide.shapes.firstIndex(where: matches)
        return try #require(found)
    }

    private static func isTurned(_ shape: SlideShape) -> Bool { shape.rotation != 0 }
    private static func isTitle(_ shape: SlideShape) -> Bool { shape.text?.plainText == "Hello Keynote" }
}
