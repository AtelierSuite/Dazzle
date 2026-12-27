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
    @Test func nativeTableStyles() throws {
        var deck = Presentation.blank
        var table = SlideTable.empty(rows: 3, columns: 2, width: 3810000, height: 1524000)
        table.rows[0].cells[0].text = TextBody(paragraphs: [Paragraph(runs: [TextRun(text: "Heading")])])
        table.rows[2].cells[1].fill = .solid(.rgb(0x18A218))
        deck.slides[0].shapes = [SlideShape(shapeID: 2, name: "Grid", kind: .table(table), frame: EMURect(x: 0, y: 0, width: 3810000, height: 1524000))]
        let data = try #require(try KeynoteWriter.fileWrapper(for: deck).regularFileContents)
        let saved = try KeynoteImporter.presentation(from: data)
        guard case .table(let result) = saved.slides[0].shapes.first?.kind else { Issue.record("Missing table"); return }
        let context = SlideStyleContext(presentation: deck, slide: deck.slides[0])
        let accent = context.color(.scheme("accent1"))
        #expect(result.rows[0].cells[0].fill == .solid(.rgb(accent.hexValue)))
        #expect(result.rows[0].cells[0].borderBottom?.width == 12700)
        #expect(result.rows[0].cells[0].text?.paragraphs.first?.runs.first?.properties.isBold == true)
        #expect(result.rows[1].cells[0].fill == .solid(.rgb(accent.applying(.init(name: "tint", value: 40000)).hexValue)))
        #expect(result.rows[2].cells[0].fill == .solid(.rgb(accent.applying(.init(name: "tint", value: 20000)).hexValue)))
        #expect(result.rows[2].cells[1].fill == table.rows[2].cells[1].fill)
    }

    @Test @MainActor func tableBuildTargetsFollowEdits() throws {
        var deck = Presentation.blank
        let state = EditorState()
        state.selectSlide(deck.slides[0].id)
        state.insertTable(rows: 2, columns: 2, in: &deck)
        let id = try #require(state.addAnimation(.fade, category: .entrance, in: &deck))
        state.splitTableAnimation(id, by: 3, in: &deck)
        let original = deck.slides[0].animations.map(\.id)
        #expect(original.count == 4)
        state.changeTable(.columnLeft, in: &deck)
        #expect(deck.slides[0].animations.compactMap { $0.tableBuild?.index } == [1, 2, 4, 5])
        state.changeTable(.deleteRow, in: &deck)
        #expect(deck.slides[0].animations.map(\.id) == Array(original.suffix(2)))
        #expect(deck.slides[0].animations.compactMap { $0.tableBuild?.index } == [1, 2])
        let saved = try PPTXReader.presentation(from: PPTXWriter.data(from: deck))
        #expect(saved.slides[0].animations.compactMap { $0.tableBuild?.index } == [1, 2])
    }

    @Test @MainActor func tableTileBoundaries() throws {
        var deck = Presentation.blank
        var grid = SlideTable.empty(rows: 256, columns: 3, width: 3810000, height: 256 * 127000)
        grid.rows[254].cells[0].rowSpan = 2
        grid.rows[254].cells[0].text = TextBody(paragraphs: [Paragraph(runs: [TextRun(text: "Merged")])])
        grid.rows[255].cells[0].isVerticalMerge = true
        grid.rows[255].height = 381000
        var run = TextRun(text: "Last row")
        run.properties.isBold = true
        grid.rows[255].cells[1].text = TextBody(paragraphs: [Paragraph(runs: [run])])
        grid.rows[255].cells[2].fill = .solid(.rgb(0x123456))
        deck.slides[0].shapes = [SlideShape(shapeID: 2, name: "Grid", kind: .table(grid),
                                           frame: EMURect(x: 0, y: 0, width: 3810000, height: 258 * 127000))]
        let state = EditorState()
        func check(_ rows: Int, _ columns: Int) throws {
            deck = try reread(deck)
            state.selectSlide(deck.slides[0].id)
            state.selectedShapeID = deck.slides[0].shapes[0].id
            let saved = try #require(state.selectedTable(in: deck))
            try #require(saved.rows.count == rows && saved.columnCount == columns)
            let last = try #require(saved.rows.last)
            #expect(last.height == 381000)
            #expect(last.cells[columns - 2].text?.plainText == "Last row")
            #expect(last.cells[columns - 2].text?.paragraphs.first?.runs.first?.properties.isBold == true)
            #expect(last.cells[columns - 1].fill == .solid(.rgb(0x123456)))
            #expect(saved.rows[254].cells[0].rowSpan == rows - 254)
            #expect(saved.rows[254].cells[0].text?.plainText == "Merged")
            let archive = try #require(deck.keynoteSource?.archive)
            let model = archive.objects.values.first { $0.type == KeynoteType.tableModel }
            let store = try #require(model?.message.message(4))
            let entries = try #require(store.message(3)?.messages(1))
            #expect(entries.count == (rows + 255) / 256)
            #expect(store.message(1)?.references(2).count == entries.count)
            for (index, entry) in entries.enumerated() {
                let tile = try #require(archive[entry.reference(2)]?.message)
                let count = min(256, rows - index * 256)
                #expect(entry.int(1) == index)
                #expect(tile.int(4) == count)
                #expect(tile.messages(5).compactMap { $0.int(1) } == Array(0..<count))
            }
        }
        try check(256, 3)
        state.selectCell(.init(row: 255, column: 1))
        state.changeTable(.rowAbove, in: &deck)
        state.changeTable(.columnLeft, in: &deck)
        state.selectCell(.init(row: 255, column: 1))
        state.setCellText(TextBody(paragraphs: [Paragraph(runs: [TextRun(text: "Inserted")])]), in: &deck)
        try check(257, 4)
        #expect(state.selectedTable(in: deck)?.rows[255].cells[1].text?.plainText == "Inserted")
        state.selectCell(.init(row: 255, column: 1))
        state.changeTable(.deleteColumn, in: &deck)
        state.changeTable(.deleteRow, in: &deck)
        try check(256, 3)
    }

    @Test @MainActor func reshapeSavedTable() throws {
        var deck = Presentation.blank
        var table = SlideTable.empty(rows: 2, columns: 3, width: 3810000, height: 1524000)
        var run = TextRun(text: "First")
        run.properties.isBold = true
        table.rows[0].cells[0].text = TextBody(paragraphs: [Paragraph(runs: [run])])
        table.rows[0].cells[0].columnSpan = 2
        table.rows[0].cells[1].isHorizontalMerge = true
        table.rows[1].cells[2].fill = .solid(.rgb(0x123456))
        deck.slides[0].shapes = [SlideShape(shapeID: 2, name: "Grid", kind: .table(table), frame: EMURect(x: 0, y: 0, width: 3810000, height: 1524000))]
        let state = EditorState()
        func reopen() throws {
            let data = try #require(try KeynoteWriter.fileWrapper(for: deck).regularFileContents)
            deck = try KeynoteImporter.presentation(from: data)
            state.selectSlide(deck.slides[0].id)
            state.selectedShapeID = deck.slides[0].shapes[0].id
        }
        try reopen()
        let id = try #require(state.addAnimation(.fade, category: .entrance, in: &deck))
        state.splitTableAnimation(id, by: 1, in: &deck)
        try reopen()
        state.selectCell(.init(row: 0, column: 0))
        state.changeTable(.rowAbove, in: &deck)
        state.changeTable(.columnRight, in: &deck)
        state.selectCell(.init(row: 0, column: 1))
        state.setCellText(TextBody(paragraphs: [Paragraph(runs: [TextRun(text: "New")])]), in: &deck)
        try reopen()
        let added = try #require(state.selectedTable(in: deck))
        #expect(added.rows.count == 3 && added.columnCount == 4)
        #expect(added.rows[0].cells[1].text?.plainText == "New")
        #expect(added.rows[1].cells[0].columnSpan == 3)
        #expect(added.rows[1].cells[0].text?.paragraphs.first?.runs.first?.properties.isBold == true)
        #expect(added.rows[2].cells[3].fill == .solid(.rgb(0x123456)))
        #expect(deck.slides[0].animations.compactMap { $0.tableBuild?.index } == [1, 2])
        state.selectCell(.init(row: 0, column: 0))
        state.changeTable(.deleteColumn, in: &deck)
        state.changeTable(.deleteRow, in: &deck)
        try reopen()
        let final = try #require(state.selectedTable(in: deck))
        #expect(final.rows.count == 2 && final.columnCount == 3)
        #expect(final.rows[0].cells[0].text?.plainText == "First")
        #expect(final.rows[0].cells[0].columnSpan == 2)
        #expect(final.rows[1].cells[2].fill == .solid(.rgb(0x123456)))
        #expect(deck.slides[0].animations.compactMap { $0.tableBuild?.index } == [0, 1])
    }

    @Test("Table build steps keep independent timing and share their target",
          arguments: [ShapeAnimation.TableBuild.Unit.row, .column, .cell])
    func sharedTableTiming(_ unit: ShapeAnimation.TableBuild.Unit) throws {
        var deck = Presentation.blank
        let grid = SlideTable.empty(rows: 2, columns: 2, width: 3000000, height: 1400000)
        deck.slides[0].shapes = [SlideShape(shapeID: 2, name: "Grid", kind: .table(grid),
                                           frame: EMURect(x: 0, y: 0, width: 3000000, height: 1400000))]
        deck.slides[0].animations = [0, 1].map { index in
            var step = ShapeAnimation(shapeID: 2, category: .entrance, effect: .fade, trigger: .afterPrevious, duration: 1)
            step.tableBuild = .init(unit, index: index)
            return step
        }
        let data = try #require(KeynoteWriter.fileWrapper(for: deck).regularFileContents)
        var entries = try ZipArchive.entries(in: data)
        var archive = try KeynoteArchive(entries: entries)
        let chunks = try #require(archive.objects.values.first { $0.type == KeynoteType.slide && $0.message.references(43).count == 2 }?.message.references(43))
        let build = try #require(archive[chunks[0]]?.message.reference(1))
        let old = try #require(archive[chunks[1]]?.message.reference(1))
        var chunk = try #require(archive.fields(chunks[1]))
        chunk.update(1) { $0.setVarint(1, build) }
        try archive.replace(chunks[1], with: chunk)
        try archive.reference(old, from: chunks[1], removing: true)
        try archive.reference(build, from: chunks[1])
        for file in archive.changedFiles { entries[file] = archive.iwaData(file) }
        var shared = try KeynoteImporter.presentation(from: ZipArchive.archive(entries: entries.map { ($0.key, $0.value) }))
        try #require(shared.slides[0].animations.count == 2)
        shared.slides[0].animations[1].trigger = .withPrevious
        shared.slides[0].animations[1].curveIndex = 3
        shared.slides[0].animations[1].duration = 2
        let saved = try reread(shared)
        let steps = saved.slides[0].animations
        #expect(steps.map(\.tableBuild) == deck.slides[0].animations.map(\.tableBuild))
        #expect(steps.map(\.trigger) == [.afterPrevious, .withPrevious])
        #expect(steps.map(\.curveIndex) == [0, 3])
        #expect(steps.map(\.duration) == [1, 2])
        let copied = try #require(saved.keynoteSource?.archive[chunks[1]]?.message.reference(1))
        #expect(copied != build)
        #expect(saved.keynoteSource?.archive[copied]?.message.reference(1) == archive[build]?.message.reference(1))
    }

    @Test func tableBuilds() throws {
        var deck = Presentation.blank
        let table = SlideTable.empty(rows: 2, columns: 2, width: 3000000, height: 1400000)
        let shape = SlideShape(shapeID: 2, name: "Grid", kind: .table(table), frame: EMURect(x: 0, y: 0, width: 3000000, height: 1400000))
        deck.slides[0].shapes = [shape]
        let targets: [ShapeAnimation.TableBuild] = [.init(.row, index: 1), .init(.row, index: 0), .init(.column, index: 1)]
        deck.slides[0].animations = targets.map { target in
            var animation = ShapeAnimation(shapeID: 2, category: target.unit == .column ? .exit : .entrance, effect: .fade, trigger: .onClick, duration: 1)
            animation.tableBuild = target
            return animation
        }
        let data = try #require(try KeynoteWriter.fileWrapper(for: deck).regularFileContents)
        let saved = try KeynoteImporter.presentation(from: data)
        let pptx = try PPTXReader.presentation(from: PPTXWriter.data(from: saved))
        for item in [saved, pptx] {
            let slide = item.slides[0]
            #expect(slide.animations.compactMap(\.tableBuild) == targets)
            let id = try #require(slide.shapes.first?.shapeID)
            let timeline = AnimationTimeline(animations: slide.animations)
            func frame(_ count: Int, _ time: Double = 2) -> AnimationFrame {
                timeline.frame(begun: count, elapsed: time, shapes: slide.shapes, slideSize: item.slideSize.points)
            }
            #expect(frame(0).shapes.isEmpty)
            #expect(frame(0).cells[id]?.count == 4)
            #expect(frame(1).cells[id]?.count == 2)
            #expect(frame(1).cells[id]?[.init(row: 0, column: 1)] == .hidden)
            #expect(frame(1, 0.5).cells[id]?[.init(row: 1, column: 0)]?.opacity == 0.5)
            #expect(frame(2).cells.isEmpty)
            #expect(frame(3).cells[id]?.count == 2)
            #expect(frame(3).cells[id]?[.init(row: 1, column: 1)] == .hidden)
        }
        var merged = table
        merged.rows[0].cells[0].columnSpan = 2
        merged.rows[0].cells[1].isHorizontalMerge = true
        var grid = shape
        grid.kind = .table(merged)
        var effect = deck.slides[0].animations[0]
        effect.tableBuild = .init(.cell, index: 1)
        let frame = AnimationTimeline(animations: [effect]).frame(begun: 0, elapsed: 0, shapes: [grid], slideSize: deck.slideSize.points)
        #expect(frame.cells[2] == [.init(row: 1, column: 0): .hidden])
    }

    @Test func portableEquationPreview() throws {
        let preview = EquationPreview(MathEquation(linear: #"\frac{\sqrt{x^2+1}}{2}"#))
        let drawing = preview.drawing
        let marks = try #require(drawing["marks"] as? [[String: Any]])
        let bar = try #require(marks.first { $0["t"] == nil && $0["stroke"] == nil })
        let y = try #require(bar["y"] as? Double)
        let twos = marks.filter { $0["t"] as? String == "2" }
        #expect(twos.count == 2)
        #expect(try #require(twos.first?["y"] as? Double) < y)
        #expect(try #require(twos.last?["y"] as? Double) > y)
        #expect(marks.filter { $0["stroke"] != nil }.count == 4)
        let svg = try XMLLite.parse(preview.svg(size: 32))
        #expect(svg.children.filter { $0.name == "path" }.count == 4)
        let label = MathRun(text: "<test & value>", isNormalText: true)
        let escaped = EquationPreview(MathEquation(content: [.run(label)])).svg(size: 24)
        #expect(try XMLLite.parse(escaped).children.first?.text == label.text)
    }

    @Test func portableMatrixPreview() throws {
        let cell = [MathNode.run(MathRun(text: "2"))]
        let matrix = MathNode.matrix(rows: [[cell, cell], [cell, cell]], alignments: [.left, .right], isEquationArray: false)
        let preview = EquationPreview(MathEquation(content: [.run(MathRun(text: "(")), matrix, .run(MathRun(text: ")"))]))
        let marks = try #require(preview.drawing["marks"] as? [[String: Any]])
        let cells = marks.filter { $0["t"] as? String == "2" }
        #expect(cells.count == 4)
        #expect(Set(cells.compactMap { $0["x"] as? Double }).count == 2)
        #expect(Set(cells.compactMap { $0["y"] as? Double }).count == 2)
        #expect(try #require(marks.first?["h"] as? Double) > 2)
    }

    @Test @MainActor func nativeEquations() throws {
        var deck = Presentation.blank
        deck.slides[0].shapes = []
        let state = EditorState()
        state.selectSlide(deck.slides[0].id)
        state.setEquation(#"\frac{\sqrt{x^2}}{\alpha}"#, in: &deck)
        let data = try #require(try KeynoteWriter.fileWrapper(for: deck).regularFileContents)
        var saved = try KeynoteImporter.presentation(from: data)
        state.selectSlide(saved.slides[0].id)
        state.selectedShapeID = saved.slides[0].shapes.first?.id
        #expect(state.selectedEquation(in: saved)?.editingText == "frac(sqrt(x^2),α)")
        state.setEquation("<math><mroot><mi>y</mi><mn>3</mn></mroot></math>", in: &saved)
        let archive = try KeynoteEditor.archive(for: saved)
        #expect(archive.addedMedia.first?.data.starts(with: [137, 80, 78, 71]) == true)
        let updated = try #require(try KeynoteWriter.fileWrapper(for: saved).regularFileContents)
        let copy = try KeynoteImporter.presentation(from: updated)
        state.selectSlide(copy.slides[0].id)
        state.selectedShapeID = copy.slides[0].shapes.first?.id
        #expect(state.selectedEquation(in: copy)?.editingText == "root(3,y)")
    }

    @Test(arguments: [Chart.Kind.column, .pie, .line, .radar, .scatter, .bubble])
    func nativeCharts(_ kind: Chart.Kind) throws {
        var deck = Presentation.blank
        let sample = Chart.sample(kind, path: "ppt/charts/chart1.xml")
        deck.slides[0].shapes = [SlideShape(shapeID: 2, name: "Chart", kind: .chart(sample), frame: EMURect(x: 0, y: 0, width: 1230000, height: 1230000))]
        let data = try #require(try KeynoteWriter.fileWrapper(for: deck).regularFileContents)
        let saved = try KeynoteImporter.presentation(from: data)
        guard case .chart(let chart?) = saved.slides[0].shapes.first?.kind else { Issue.record("Missing chart"); return }
        #expect(chart.kind == kind)
        #expect(chart.allSeries.map(\.values) == sample.allSeries.map(\.values))
        #expect(chart.categories == sample.categories)
        #expect(chart.title == sample.title)
    }

    @Test(arguments: [Chart.Kind.scatter, .bubble])
    func independentCoordinates(_ kind: Chart.Kind) throws {
        var deck = Presentation.blank
        var chart = Chart.sample(kind, path: "ppt/charts/chart1.xml")
        chart.plots[0].series[0].xValues = [0.7, 1.8, 2.6, 3.4]
        chart.plots[0].series[1].xValues = [11.5, 13, nil, 29]
        chart.plots[0].series[2].xValues = [-4, 1, 0, 20]
        chart.minimum = -7
        chart.maximum = 17
        chart.showsGridlines = false
        chart.showsValueLabels = true
        chart.plots[0].series[1].color = .rgb(0xC72832)
        deck.slides[0].shapes = [SlideShape(shapeID: 2, name: "XY", kind: .chart(chart), frame: EMURect(x: 0, y: 0, width: 3810000, height: 1524000))]
        let native = try #require(try KeynoteWriter.fileWrapper(for: deck).regularFileContents)
        let first = try KeynoteImporter.presentation(from: native)
        let pptx = try PPTXReader.presentation(from: PPTXWriter.data(from: first))
        for saved in [first, pptx] {
            guard case .chart(let result?) = saved.slides[0].shapes.first?.kind else { Issue.record("Missing XY chart"); return }
            #expect(result.allSeries.map(\.xValues) == chart.allSeries.map(\.xValues))
            #expect(result.allSeries.map(\.sizes) == chart.allSeries.map(\.sizes))
            #expect(result.allSeries[1].color == .rgb(0xC72832))
            #expect(result.minimum == -7 && result.maximum == 17)
            #expect(!result.showsGridlines && result.showsValueLabels)
            let references = try #require(ChartWriter.references(of: result)?.first)
            #expect(Set(references.map(\.categories.formula)).count == 3)
        }
        var changed = first
        let embedded = try #require(EmbeddedWorkbook(shape: first.slides[0].shapes[0], slide: first.slides[0], presentation: first))
        let address = kind == .bubble ? "H2" : "E2"
        let target = try #require(embedded.cells.first { $0.address == address })
        #expect(embedded.applying([target.id: "777"], to: &changed))
        let edited = try #require(try KeynoteWriter.fileWrapper(for: changed).regularFileContents)
        let reopened = try KeynoteImporter.presentation(from: edited)
        guard case .chart(let result?) = reopened.slides[0].shapes.first?.kind else { Issue.record("Missing edited chart"); return }
        #expect(result.allSeries[1].xValues[0] == 777)
        #expect(result.allSeries[0].xValues[0] == 0.7)
        #expect(result.allSeries[2].xValues[0] == -4)
        let workbook = try #require(ChartWriter.workbook(for: chart))
        let sheet = try #require(try ZipArchive.entries(in: workbook)["xl/worksheets/sheet1.xml"])
        let xml = String(decoding: sheet, as: UTF8.self)
        let letter = kind == .bubble ? "H" : "E"
        #expect(xml.contains("<c r=\"\(letter)2\"><v>11.5</v>"))
        #expect(!xml.contains("<c r=\"\(letter)4\">"))
    }

    @Test @MainActor func mixedNativeChart() throws {
        var deck = Presentation.blank
        var chart = Chart.sample(.column, path: "ppt/charts/chart1.xml")
        let all = chart.allSeries
        chart.plots = [Chart.Kind.column, .line, .area].enumerated().map { Chart.Plot(kind: $1, series: [all[$0]]) }
        chart.plots[1].series[0].color = .rgb(0x009944)
        chart.title = "Season"
        deck.slides[0].shapes = [SlideShape(shapeID: 2, name: "Combo", kind: .chart(chart), frame: EMURect(x: 0, y: 0, width: 3810000, height: 1524000))]
        let first = try #require(try KeynoteWriter.fileWrapper(for: deck).regularFileContents)
        var saved = try KeynoteImporter.presentation(from: first)
        let state = EditorState()
        state.selectSlide(saved.slides[0].id)
        state.selectedShapeID = saved.slides[0].shapes.first?.id
        state.updateChart(in: &saved) {
            $0.plots[1].series[0].values[2] = 91
            $0.plots[0].series[0].color = .rgb(0x2288AA)
            $0.plots[1].series[0].color = .rgb(0xAA7722)
            $0.showsGridlines = false
            $0.showsValueLabels = true
        }
        let second = try #require(try KeynoteWriter.fileWrapper(for: saved).regularFileContents)
        let copy = try KeynoteImporter.presentation(from: second)
        guard case .chart(let result?) = copy.slides[0].shapes.first?.kind else { Issue.record("Missing mixed chart"); return }
        #expect(result.plots.map(\.kind) == [.column, .line, .area])
        #expect(result.title == "Season")
        #expect(result.allSeries[1].values[2] == 91)
        #expect(result.allSeries[1].color == .rgb(0xAA7722))
        #expect(result.allSeries[0].color == .rgb(0x2288AA))
        #expect(!result.showsGridlines && result.showsValueLabels)
    }

    @Test @MainActor func reviseNativeChart() throws {
        var deck = Presentation.blank
        let sample = Chart.sample(.column, path: "ppt/charts/chart1.xml")
        deck.slides[0].shapes = [SlideShape(shapeID: 2, name: "Chart", kind: .chart(sample), frame: EMURect(x: 0, y: 0, width: 1230000, height: 1230000))]
        let data = try #require(try KeynoteWriter.fileWrapper(for: deck).regularFileContents)
        var saved = try KeynoteImporter.presentation(from: data)
        let state = EditorState()
        state.selectSlide(saved.slides[0].id)
        state.selectedShapeID = saved.slides[0].shapes.first?.id
        state.updateChart(in: &saved) {
            $0.title = "Revised & verified"
            $0.hasLegend.toggle()
            $0.plots[0].series[0].values[0] = 42.25
        }
        let updated = try #require(try KeynoteWriter.fileWrapper(for: saved).regularFileContents)
        let copy = try KeynoteImporter.presentation(from: updated)
        guard case .chart(let chart?) = copy.slides[0].shapes.first?.kind else { Issue.record("Missing chart"); return }
        #expect(chart.title == "Revised & verified")
        #expect(chart.hasLegend != sample.hasLegend)
        #expect(chart.plots[0].series[0].values[0] == 42.25)
        state.updateChart(in: &saved) {
            $0.hasLegend = true
            $0.legendPosition = "b"
        }
        #expect(state.selectedChart(in: saved)?.legendPosition == "b")
        #expect(!KeynoteEditor.canSave(saved))
    }

    @Test @MainActor func insertedTextAlignment() throws {
        var deck = Presentation.blank
        let state = EditorState()
        state.selectSlide(deck.slides[0].id)
        state.insertShape("rect", in: &deck)
        state.setText("Label", in: &deck)
        let data = try #require(try KeynoteWriter.fileWrapper(for: deck).regularFileContents)
        let saved = try KeynoteImporter.presentation(from: data)
        #expect(saved.slides[0].shapes.last?.text?.properties.anchor == .center)
    }

    @Test func nativeGroup() throws {
        var deck = Presentation.blank
        let box = SlideShape(shapeID: 5, name: "Box", kind: .shape, frame: EMURect(points: CGRect(x: 30, y: 60, width: 45, height: 15)))
        let space = EMURect(points: CGRect(x: 20, y: 40, width: 100, height: 80))
        let group = SlideShape.ShapeGroup(childFrame: space, children: [box])
        let frame = EMURect(points: CGRect(x: 40, y: 40, width: 200, height: 240))
        deck.slides[0].shapes = [SlideShape(shapeID: 2, name: "Group", kind: .group(group), frame: frame)]
        let data = try #require(try KeynoteWriter.fileWrapper(for: deck).regularFileContents)
        let saved = try KeynoteImporter.presentation(from: data)
        guard case .group(let copy) = saved.slides[0].shapes.first?.kind else { Issue.record("Group missing"); return }
        #expect(copy.children.first?.frame.points == CGRect(x: 20, y: 60, width: 90, height: 45))
    }

    @Test func zippedIndex() throws {
        var inner = try ZipArchive.orderedEntries(in: KeynoteFixture.tablesDeck())
        let extra = Data(repeating: 42, count: 1024)
        inner.append(("Index/Unknown.bin", extra))
        let index = try ZipArchive.archive(entries: inner)
        let original = try ZipArchive.archive(entries: [("Index.zip", index), ("Data/Unknown.bin", extra)])
        for package in [false, true] {
            var deck = try KeynoteImporter.presentation(fromEntries: ZipArchive.orderedEntries(in: original), isPackage: package)
            let unchanged = try KeynoteWriter.fileWrapper(for: deck)
            func contents(_ file: FileWrapper) throws -> [String: Data] {
                if file.isRegularFile, let data = file.regularFileContents { return try ZipArchive.entries(in: data) }
                return (file.fileWrappers ?? [:]).compactMapValues { $0.isRegularFile ? $0.regularFileContents : nil }
            }
            #expect(try contents(unchanged)["Index.zip"] == index)
            guard case .table(var table) = deck.slides[0].shapes.first?.kind else { Issue.record("Missing table"); return }
            table.rows[0].cells[0].text = TextBody(paragraphs: [Paragraph(runs: [TextRun(text: "Nested")])])
            deck.slides[0].shapes[0].kind = .table(table)
            let saved = try KeynoteWriter.fileWrapper(for: deck)
            #expect(saved.isDirectory == package)
            let outer = try contents(saved)
            #expect(outer["Index/Document.iwa"] == nil)
            let edited = try ZipArchive.orderedEntries(in: #require(outer["Index.zip"]))
            #expect(edited.map(\.path) == inner.map(\.path))
            #expect(edited.last?.data == extra)
            let reopened = try KeynoteImporter.presentation(from: saved)
            #expect(reopened.keynoteSource?.archive.hasZippedIndex == true)
            guard case .table(let result) = reopened.slides[0].shapes.first?.kind else { Issue.record("Lost table"); return }
            #expect(result.rows[0].cells[0].text?.plainText == "Nested")
        }
    }

    @Test func olderTableEdits() throws {
        var deck = try KeynoteImporter.presentation(from: KeynoteFixture.tablesDeck())
        guard case .table(var table) = deck.slides[0].shapes.first?.kind else { Issue.record("Missing table"); return }
        let original = try #require(deck.keynoteSource?.archive[104]?.message.messages(5))
        for (r, c, text) in [(0, 0, "Updated"), (0, 1, "-3.25"), (1, 1, "Still red")] {
            let paragraph = try #require(table.rows[r].cells[c].text?.paragraphs.first)
            table.rows[r].cells[c].text?.paragraphs = [paragraph.replacingText(text)]
        }
        deck.slides[0].shapes[0].kind = .table(table)
        let saved = try reread(deck)
        guard case .table(let result) = saved.slides[0].shapes.first?.kind else { Issue.record("Lost table"); return }
        #expect(result.rows.map { $0.cells.map { $0.text?.plainText ?? "" } } == [["Updated", "-3.25"], ["1h 30m", "Still red"]])
        #expect(result.rows[1].cells[1].fill == table.rows[1].cells[1].fill)
        let rows = try #require(saved.keynoteSource?.archive[104]?.message.messages(5))
        for i in rows.indices {
            guard case .bytes(let before)? = original[i].fields[3]?.last, case .bytes(let after)? = rows[i].fields[3]?.last else {
                Issue.record("Lost older row storage")
                return
            }
            #expect(before.count == after.count)
            #expect(rows[i].fields[6] == nil)
            if i == 1 { #expect(before.dropLast(4).elementsEqual(after.dropLast(4))) }
        }
    }

    @Test func segmentedTableStrings() throws {
        var entries = try ZipArchive.entries(in: KeynoteDocumentWritingTests.deck())
        var archive = try KeynoteArchive(entries: entries)
        var list = try #require(archive.fields(65))
        var ids: [UInt64] = []
        for raw in list.all(3) {
            var entry = try ProtoFields(raw)
            entry.setVarint(2, 1)
            let key = try #require(entry.uint(1))
            var segment = ProtoFields()
            segment.setVarint(1, 1)
            segment.update(2) {
                $0.setVarint(1, key)
                $0.setVarint(2, 1)
            }
            segment.setBytes(3, entry.bytes)
            let id = try archive.append(6011, fields: segment, near: 65)
            try archive.reference(id, from: 65)
            ids.append(id)
        }
        list.setRepeatedBytes(3, [])
        list.setRepeatedBytes(4, ids.map { id in
            var reference = ProtoFields()
            reference.setVarint(1, id)
            return reference.bytes
        })
        try archive.replace(65, with: list)
        for path in archive.changedFiles { entries[path] = archive.iwaData(path) }
        let data = try ZipArchive.archive(entries: entries.map { ($0.key, $0.value) }, compresses: false)
        var deck = try KeynoteImporter.presentation(from: data)
        let i = try index(deck.slides[1]) { if case .table = $0.kind { true } else { false } }
        guard case .table(var table) = deck.slides[1].shapes[i].kind else { Issue.record("Missing table"); return }
        #expect(table.rows[1].cells[0].text?.plainText == "Apples")
        table.rows[0].cells[0].text = TextBody(paragraphs: [Paragraph(runs: [TextRun(text: "Produce")])])
        table.rows[1].cells[2].text = TextBody(paragraphs: [Paragraph(runs: [TextRun(text: "Fresh")])])
        deck.slides[1].shapes[i].kind = .table(table)
        let saved = try reread(deck)
        let result = try #require(saved.keynoteSource?.archive)
        #expect(result[65]?.message.references(4) == ids)
        #expect(result[65]?.message.messages(3).isEmpty == true)
        #expect(result[ids[0]]?.message.messages(3).first?.int(2) == 0)
        #expect(result[ids[1]]?.message.message(2)?.int(2) == 3)
        #expect(result[ids[1]]?.message.messages(3).compactMap { $0.string(3) } == ["Apples", "Produce", "Fresh"])
        guard case .table(let updated) = saved.slides[1].shapes[i].kind else { Issue.record("Lost table"); return }
        #expect(updated.rows[0].cells[0].text?.plainText == "Produce")
        #expect(updated.rows[1].cells[0].text?.plainText == "Apples")
        #expect(updated.rows[1].cells[2].text?.plainText == "Fresh")
    }

    @Test func hiddenTableHeaders() throws {
        var entries = try ZipArchive.entries(in: KeynoteDocumentWritingTests.deck())
        var archive = try KeynoteArchive(entries: entries)
        func hide(_ bucket: UInt64, index: UInt64) throws {
            var fields = try #require(archive.fields(bucket))
            var header = ProtoFields()
            header.setVarint(1, index)
            header.setFloat(2, 75)
            header.setVarint(3, 1)
            fields.setRepeatedBytes(2, [header.bytes] + fields.all(2))
            try archive.replace(bucket, with: fields)
        }
        try hide(63, index: 0)
        func read(_ archive: KeynoteArchive) throws -> Presentation {
            for path in archive.changedFiles { entries[path] = archive.iwaData(path) }
            let data = try ZipArchive.archive(entries: entries.map { ($0.key, $0.value) }, compresses: false)
            return try KeynoteImporter.presentation(from: data)
        }
        var deck = try read(archive)
        let i = try index(deck.slides[1]) { if case .table = $0.kind { true } else { false } }
        guard case .table(var table) = deck.slides[1].shapes[i].kind else { Issue.record("Missing table"); return }
        #expect(table.columnWidths == [100, 150].map { $0 * 12700 })
        #expect(table.rows[0].cells[0].text?.plainText == "Fruit")
        #expect(table.rows[1].cells[0].text?.plainText == "7.5")
        table.rows[0].cells[0].text = TextBody(paragraphs: [Paragraph(runs: [TextRun(text: "Produce")])])
        table.rows[1].cells[0].text = TextBody(paragraphs: [Paragraph(runs: [TextRun(text: "8.25")])])
        deck.slides[1].shapes[i].kind = .table(table)
        deck.slides[1].shapes[i].frame.width *= 2
        deck.slides[1].shapes[i].fitTableToFrame()
        let written = try #require(KeynoteWriter.fileWrapper(for: deck).regularFileContents)
        entries = try ZipArchive.entries(in: written)
        let saved = try KeynoteImporter.presentation(from: written)
        guard case .table(let changed) = saved.slides[1].shapes[i].kind else { Issue.record("Lost table"); return }
        #expect(changed.columnWidths == [200, 300].map { $0 * 12700 })
        #expect(changed.rows[0].cells[0].text?.plainText == "Produce")
        #expect(changed.rows[1].cells[0].text?.plainText == "8.25")
        archive = try #require(saved.keynoteSource?.archive)
        var columns = try #require(archive.fields(63))
        var first = try ProtoFields(try #require(columns.all(2).first))
        #expect(first.uint(3) == 1)
        first.setVarint(3, 0)
        columns.setRepeatedBytes(2, [first.bytes] + columns.all(2).dropFirst())
        try archive.replace(63, with: columns)
        let restored = try read(archive)
        guard case .table(let expanded) = restored.slides[1].shapes[i].kind else { Issue.record("Lost table"); return }
        #expect(expanded.columnWidths == [75, 200, 300].map { $0 * 12700 })
        #expect(expanded.rows[0].cells[0].text?.plainText == "Produce")
        #expect(expanded.rows[0].cells[0].columnSpan == 2)
        #expect(expanded.rows[1].cells[0].text?.plainText == "Apples")
        try hide(62, index: 0)
        var filtered = try read(archive)
        guard case .table(var bottom) = filtered.slides[1].shapes[i].kind else { Issue.record("Lost table"); return }
        #expect(bottom.rows.count == 1)
        bottom.rows[0].cells[2].text = TextBody(paragraphs: [Paragraph(runs: [TextRun(text: "Last")])])
        filtered.slides[1].shapes[i].kind = .table(bottom)
        filtered.slides[1].shapes[i].frame.height *= 2
        filtered.slides[1].shapes[i].fitTableToFrame()
        let edited = try reread(filtered)
        guard case .table(let final) = edited.slides[1].shapes[i].kind else { Issue.record("Lost table"); return }
        #expect(final.rows[0].height == 100 * 12700)
        #expect(final.rows[0].cells[2].text?.plainText == "Last")
        #expect(final.rows[0].cells[1].text?.plainText == "8.25")
    }

    @Test func missingTableTiles() throws {
        var entries = try ZipArchive.entries(in: KeynoteDocumentWritingTests.deck())
        var archive = try KeynoteArchive(entries: entries)
        var model = try #require(archive.fields(61))
        model.update(4) { store in
            store.setRepeatedBytes(4, [])
            store.update(3) {
                $0.setRepeatedBytes(1, [])
                $0.setVarint(2, 1)
            }
        }
        try archive.replace(61, with: model)
        for path in archive.changedFiles { entries[path] = archive.iwaData(path) }
        let data = try ZipArchive.archive(entries: entries.map { ($0.key, $0.value) }, compresses: false)
        var deck = try KeynoteImporter.presentation(from: data)
        let i = try index(deck.slides[1]) { if case .table = $0.kind { true } else { false } }
        for row in [1, 0] {
            guard case .table(var table) = deck.slides[1].shapes[i].kind else { Issue.record("Missing table"); return }
            table.rows[row].cells[2].text = TextBody(paragraphs: [Paragraph(runs: [TextRun(text: "Tile \(row)")])])
            deck.slides[1].shapes[i].kind = .table(table)
            deck = try reread(deck)
        }
        guard case .table(let result) = deck.slides[1].shapes[i].kind else { Issue.record("Lost table"); return }
        #expect(result.rows.map { $0.cells[2].text?.plainText } == ["Tile 0", "Tile 1"])
        let store = try #require(deck.keynoteSource?.archive[61]?.message.message(4))
        #expect(store.message(3)?.messages(1).compactMap { $0.int(1) } == [0, 1])
        #expect(store.reference(4) != nil)
    }

    @Test func sparseTableRows() throws {
        var entries = try ZipArchive.entries(in: KeynoteDocumentWritingTests.deck())
        var archive = try KeynoteArchive(entries: entries)
        var tile = try #require(archive.fields(64))
        var first = try ProtoFields(try #require(tile.all(5).first))
        first.setBytes(7, [0, 0])
        tile.setRepeatedBytes(5, [first.bytes])
        tile.setVarint(6, 5)
        tile.setVarint(3, 1)
        try archive.replace(64, with: tile)
        for path in archive.changedFiles { entries[path] = archive.iwaData(path) }
        let data = try ZipArchive.archive(entries: entries.map { ($0.key, $0.value) }, compresses: false)
        var deck = try KeynoteImporter.presentation(from: data)
        let i = try index(deck.slides[1]) { if case .table = $0.kind { true } else { false } }
        guard case .table(var table) = deck.slides[1].shapes[i].kind else { return }
        for r in 0...1 {
            table.rows[r].cells[2].text = TextBody(paragraphs: [Paragraph(runs: [TextRun(text: "Row \(r)")])])
        }
        deck.slides[1].shapes[i].kind = .table(table)
        let saved = try reread(deck)
        guard case .table(let result) = saved.slides[1].shapes[i].kind else { Issue.record("Lost table"); return }
        #expect(result.rows.map { $0.cells[2].text?.plainText } == ["Row 0", "Row 1"])
        #expect(result.rows[0].cells[0].text?.plainText == "Fruit")
        #expect(saved.keynoteSource?.archive[64]?.message.int(3) == 3)
    }

    @Test func reshapeWithHiddenRow() throws {
        var deck = Presentation.blank
        var table = SlideTable.empty(rows: 3, columns: 2, width: 3810000, height: 1524000)
        for r in 0..<3 {
            table.rows[r].cells[0].text = TextBody(paragraphs: [Paragraph(runs: [TextRun(text: "Line \(r)")])])
        }
        deck.slides[0].shapes = [SlideShape(shapeID: 2, name: "Grid", kind: .table(table), frame: EMURect(x: 0, y: 0, width: 3810000, height: 1524000))]
        func toggle(_ input: Presentation, hidden: Bool) throws -> Presentation {
            let data = try #require(try KeynoteWriter.fileWrapper(for: input).regularFileContents)
            var entries = try ZipArchive.entries(in: data)
            var archive = try KeynoteArchive(entries: entries)
            let model = try #require(archive.objects.values.first { $0.type == KeynoteType.tableModel })
            let bucket = try #require(model.message.message(4)?.message(1)?.reference(2))
            var headers = try #require(archive.fields(bucket))
            var items = try headers.all(2).map { try ProtoFields($0) }
            let row = try #require(items.firstIndex { $0.uint(1) == 1 })
            items[row].setBool(3, hidden)
            headers.setRepeatedBytes(2, items.map(\.bytes))
            try archive.replace(bucket, with: headers)
            for path in archive.changedFiles { entries[path] = archive.iwaData(path) }
            return try KeynoteImporter.presentation(from: ZipArchive.archive(entries: entries.map { ($0.key, $0.value) }, compresses: false))
        }
        deck = try toggle(deck, hidden: true)
        guard case .table(var visible) = deck.slides[0].shapes[0].kind else { Issue.record("Missing table"); return }
        #expect(visible.rows.count == 2)
        visible.insertRow(at: 2, copying: 1)
        visible.insertColumn(at: 0, copying: 0)
        deck.slides[0].shapes[0].kind = .table(visible)
        let restored = try toggle(deck, hidden: false)
        guard case .table(let result) = restored.slides[0].shapes[0].kind else { Issue.record("Missing table"); return }
        #expect(result.rows.count == 4)
        #expect(result.rows.map { $0.cells[1].text?.plainText ?? "" } == ["Line 0", "Line 1", "Line 2", ""])
    }

    @Test func reshapeNumericTable() throws {
        var deck = presentation
        let index = try index(deck.slides[1]) { if case .table = $0.kind { true } else { false } }
        guard case .table(var table) = deck.slides[1].shapes[index].kind else { return }
        table.insertColumn(at: 1, copying: 0)
        table.insertRow(at: 1, copying: 0)
        deck.slides[1].shapes[index].kind = .table(table)
        let saved = try reread(deck)
        guard case .table(let result) = saved.slides[1].shapes[index].kind else { Issue.record("Missing table"); return }
        #expect(result.rows[0].cells[0].columnSpan == 3)
        #expect(result.rows[2].cells[2].text?.plainText == "7.5")
        let row = try #require(saved.keynoteSource?.archive[64]?.message.messages(5).last)
        guard case .bytes(let buffer)? = row.fields[6]?.last else { Issue.record("No storage"); return }
        guard case .bytes(let offsets)? = row.fields[7]?.last else { Issue.record("No offsets"); return }
        let offset = (Int(offsets[offsets.startIndex + 4]) | Int(offsets[offsets.startIndex + 5]) << 8) * (row.bool(8) == true ? 4 : 1)
        #expect(Array(buffer.dropFirst(offset).prefix(2)) == [5, 2])
    }

    @Test func resizeNativeTable() throws {
        var deck = presentation
        let i = try index(deck.slides[1]) { if case .table = $0.kind { true } else { false } }
        deck.slides[1].shapes[i].frame.x += 127000
        deck.slides[1].shapes[i].frame.width *= 2
        deck.slides[1].shapes[i].frame.height *= 3
        deck.slides[1].shapes[i].fitTableToFrame()
        let saved = try reread(deck)
        let shape = saved.slides[1].shapes[i]
        #expect(shape.frame == deck.slides[1].shapes[i].frame)
        guard case .table(let table) = shape.kind else { Issue.record("Lost resized table"); return }
        #expect(table.columnWidths == [200, 200, 300].map { $0 * 12700 })
        #expect(table.rows.map(\.height) == [90, 150].map { $0 * 12700 })
        #expect(table.rows[0].cells[0].columnSpan == 2)
        #expect(table.rows[1].cells[1].text?.plainText == "7.5")
    }

    private func formulaDeck(_ nodes: [ProtoFields], shared: Bool = false) throws -> Presentation {
        var entries = try ZipArchive.entries(in: KeynoteDocumentWritingTests.deck())
        var archive = try KeynoteArchive(entries: entries)
        var tile = try #require(archive.fields(64))
        var rows = try tile.all(5).map { try ProtoFields($0) }
        var bytes = try #require(rows[1].all(6).first)
        bytes[16 + 9] |= 2
        bytes += [1, 0, 0, 0]
        if shared {
            let offset = UInt8(bytes.count)
            bytes += Array(bytes.dropFirst(16))
            rows[1].setBytes(7, [0, 0, 16, 0, offset, 0])
        }
        rows[1].setBytes(6, bytes)
        tile.setRepeatedBytes(5, rows.map(\.bytes))
        try archive.replace(64, with: tile)
        if !nodes.isEmpty {
            var list = ProtoFields(), model = try #require(archive.fields(61))
            list.setVarint(1, 3)
            list.setVarint(2, 2)
            list.update(3) { entry in
                entry.setVarint(1, 1)
                entry.setVarint(2, shared ? 2 : 1)
                entry.update(5) { formula in
                    formula.update(1) { $0.setRepeatedBytes(1, nodes.map(\.bytes)) }
                    if !shared {
                        formula.setVarint(2, 1)
                        formula.setVarint(3, 1)
                    }
                }
            }
            let id = try archive.append(6005, fields: list, near: 61)
            model.update(4) { $0.update(6) { $0.setVarint(1, id) } }
            try archive.replace(61, with: model)
            try archive.reference(id, from: 61)
        }
        for path in archive.changedFiles { entries[path] = archive.iwaData(path) }
        let data = try ZipArchive.archive(entries: entries.map { ($0.key, $0.value) }, compresses: false)
        return try KeynoteImporter.presentation(from: data)
    }

    @Test func moveFormulaReferences() throws {
        var node = ProtoFields()
        node.setVarint(1, 36)
        node.update(26) { $0.setVarint(1, 1) }
        node.update(27) { $0.setVarint(1, 2); $0.setBool(2, true) }
        var deck = try formulaDeck([node])
        let i = try index(deck.slides[1]) { if case .table = $0.kind { true } else { false } }
        guard case .table(var table) = deck.slides[1].shapes[i].kind else { Issue.record("Missing table"); return }
        var deleted = table
        deleted.deleteColumn(at: 0)
        deck.slides[1].shapes[i].kind = .table(deleted)
        let broken = try reread(deck)
        guard case .table(let result) = broken.slides[1].shapes[i].kind else { Issue.record("Lost table"); return }
        #expect(result.rows[1].cells[0].text?.plainText == "#REF!")
        let brokenArchive = try #require(broken.keynoteSource?.archive)
        let list = try #require(brokenArchive.fields(61)?.nested(4)?.nested(6)?.uint(1))
        let error = try #require(brokenArchive.fields(list)?.nested(3)?.nested(5))
        #expect(error.uint(2) == 0)
        #expect(error.nested(1)?.nested(1)?.uint(1) == 30)
        table.insertColumn(at: 1, copying: 0)
        table.insertRow(at: 1, copying: 0)
        deck.slides[1].shapes[i].kind = .table(table)
        let saved = try reread(deck)
        let archive = try #require(saved.keynoteSource?.archive)
        let id = try #require(archive.fields(61)?.nested(4)?.nested(6)?.uint(1))
        let formula = try #require(archive.fields(id)?.nested(3)?.nested(5))
        #expect(formula.uint(2) == 2)
        #expect(formula.uint(3) == 2)
        let moved = try #require(formula.nested(1)?.nested(1))
        #expect(moved.nested(26)?.uint(1) == 3)
        #expect(moved.nested(27)?.uint(1) == 4)
        #expect(moved.nested(27)?.uint(2) == 1)
    }

    @Test func shrinkFormulaRanges() throws {
        func rewritten(_ nodes: [ProtoFields]) throws -> [ProtoFields] {
            var deck = try formulaDeck(nodes)
            let i = try index(deck.slides[1]) { if case .table = $0.kind { true } else { false } }
            guard case .table(var table) = deck.slides[1].shapes[i].kind else { throw KeynoteSaveError.unsupportedChange }
            table.deleteColumn(at: 0)
            deck.slides[1].shapes[i].kind = .table(table)
            let archive = try #require(reread(deck).keynoteSource?.archive)
            let id = try #require(archive.fields(61)?.nested(4)?.nested(6)?.uint(1))
            let array = try #require(archive.fields(id)?.nested(3)?.nested(5)?.nested(1))
            return try array.all(1).map { try ProtoFields($0) }
        }
        var start = ProtoFields(), end = ProtoFields(), colon = ProtoFields()
        start.setVarint(1, 36)
        start.update(26) { $0.setVarint(1, 0); $0.setBool(2, true) }
        start.update(27) { $0.setVarint(1, 1) }
        end.setVarint(1, 36)
        end.update(26) { $0.setVarint(1, 2) }
        end.update(27) { $0.setVarint(1, 1) }
        colon.setVarint(1, 29)
        let forward = try rewritten([start, end, colon])
        #expect(forward.map { $0.uint(1) } == [36, 36, 29])
        #expect(forward.first?.nested(26)?.uint(1) == 0)
        #expect(forward.first?.nested(26)?.uint(2) == 1)
        #expect(forward.dropFirst().first?.nested(26)?.uint(1) == 2)
        let reverse = try rewritten([end, start, colon])
        #expect(reverse.map { $0.nested(26)?.uint(1) } == [2, 0, nil])
        let gone = try rewritten([start, start, colon])
        #expect(gone.map { $0.uint(1) } == [30])

        var tract = ProtoFields()
        tract.setVarint(1, 67)
        tract.update(40) { $0.update(1) { $0.setVarint(1, UInt64.max) } }
        #expect(try rewritten([tract]).first?.uint(1) == 30)
        tract.update(40) { $0.update(3) { $0.setVarint(1, 2) } }
        let surviving = try #require(rewritten([tract]).first?.nested(40))
        #expect(!surviving.has(1))
        #expect(surviving.nested(3)?.uint(1) == 1)
    }

    @Test func deleteOneSharedReference() throws {
        var node = ProtoFields()
        node.setVarint(1, 36)
        node.update(26) { $0.setVarint(1, 1) }
        node.update(27) { $0.setVarint(1, 2); $0.setBool(2, true) }
        var deck = try formulaDeck([node], shared: true)
        let i = try index(deck.slides[1]) { if case .table = $0.kind { true } else { false } }
        guard case .table(var table) = deck.slides[1].shapes[i].kind else { Issue.record("Missing table"); return }
        table.deleteColumn(at: 0)
        deck.slides[1].shapes[i].kind = .table(table)
        deck = try reread(deck)
        guard case .table(var saved) = deck.slides[1].shapes[i].kind else { Issue.record("Lost table"); return }
        #expect(saved.rows[1].cells[0].text?.plainText == "#REF!")
        #expect(saved.rows[1].cells[1].text?.plainText == "7.5")
        saved.insertRow(at: 0, copying: 0)
        deck.slides[1].shapes[i].kind = .table(saved)
        let archive = try #require(reread(deck).keynoteSource?.archive)
        let id = try #require(archive.fields(61)?.nested(4)?.nested(6)?.uint(1))
        let list = try #require(archive.fields(id))
        let records = try list.all(3).map { try ProtoFields($0) }
        #expect(records.count == 2)
        let nodes = records.compactMap { $0.nested(5)?.nested(1)?.nested(1) }
        #expect(nodes.compactMap { $0.uint(1) }.sorted() == [30, 36])
        #expect(nodes.compactMap { $0.nested(27)?.uint(1) } == [4])
    }

    @Test func sharedFormulaRanges() throws {
        var node = ProtoFields()
        node.setVarint(1, 67)
        node.update(40) { tract in
            tract.update(1) { $0.setVarint(1, UInt64.max) }
            tract.update(4) { $0.setVarint(1, 0); $0.setVarint(2, 1) }
        }
        var deck = try formulaDeck([node], shared: true)
        let i = try index(deck.slides[1]) { if case .table = $0.kind { true } else { false } }
        guard case .table(var table) = deck.slides[1].shapes[i].kind else { Issue.record("Missing table"); return }
        table.insertColumn(at: 1, copying: 0)
        table.insertRow(at: 1, copying: 0)
        deck.slides[1].shapes[i].kind = .table(table)
        let saved = try reread(deck)
        let archive = try #require(saved.keynoteSource?.archive)
        let id = try #require(archive.fields(61)?.nested(4)?.nested(6)?.uint(1))
        let list = try #require(archive.fields(id))
        let records = try list.all(3).map { try ProtoFields($0) }
        #expect(records.count == 2)
        for record in records {
            #expect(record.uint(2) == 1)
            let tract = try #require(record.nested(5)?.nested(1)?.nested(1)?.nested(40))
            #expect(tract.nested(4)?.uint(2) == 2)
            let expected = record.uint(1) == 1 ? UInt64.max : UInt64.max - 1
            #expect(tract.nested(1)?.uint(1) == expected)
        }
    }

    @Test func guardedFormulaCells() throws {
        var deck = try formulaDeck([])
        let bytes = try #require(deck.keynoteSource?.archive.fields(64)?.all(5).last.flatMap { try ProtoFields($0).all(6).first })
        let i = try index(deck.slides[1]) { if case .table = $0.kind { true } else { false } }
        guard case .table(var table) = deck.slides[1].shapes[i].kind else { return }
        table.rows[1].cells[0].text = TextBody(paragraphs: [Paragraph(runs: [TextRun(text: "Pear")])])
        deck.slides[1].shapes[i].kind = .table(table)
        let saved = try reread(deck)
        let row = try #require(saved.keynoteSource?.archive[64]?.message.messages(5).last)
        guard case .bytes(let stored)? = row.fields[6]?.last else { Issue.record("Lost row"); return }
        #expect(Array(stored.dropFirst(16)) == Array(bytes.dropFirst(16)))
        var resized = table
        resized.insertRow(at: 0, copying: 0)
        deck.slides[1].shapes[i].kind = .table(resized)
        #expect(!KeynoteEditor.canSave(deck))
        table.rows[1].cells[1].text = TextBody(paragraphs: [Paragraph(runs: [TextRun(text: "88")])])
        deck.slides[1].shapes[i].kind = .table(table)
        #expect(!KeynoteEditor.canSave(deck))
    }

    @Test func nativeCellValues() throws {
        var deck = presentation
        let i = try index(deck.slides[1]) { if case .table = $0.kind { true } else { false } }
        guard case .table(var table) = deck.slides[1].shapes[i].kind else { return }
        var label = TextRun(text: "Pink")
        label.properties.isBold = true
        label.properties.size = 2100
        var suffix = TextRun(text: " Lady")
        suffix.properties.isItalic = true
        table.rows[1].cells[0].text = TextBody(paragraphs: [Paragraph(runs: [label, suffix])])
        table.rows[1].cells[1].text = TextBody(paragraphs: [Paragraph(runs: [TextRun(text: "-12.375")])])
        table.rows[1].cells[1].fill = .solid(.rgb(0x009944))
        deck.slides[1].shapes[i].kind = .table(table)
        var saved = try reread(deck)
        guard case .table(var result) = saved.slides[1].shapes[i].kind else { Issue.record("Lost table"); return }
        let body = try #require(result.rows[1].cells[0].text)
        #expect(body.plainText == "Pink Lady")
        #expect(body.paragraphs.first?.runs.first?.properties.isBold == true)
        #expect(body.paragraphs.first?.runs.first?.properties.size == 2100)
        #expect(body.paragraphs.first?.runs.last?.properties.isItalic == true)
        #expect(result.rows[1].cells[1].text?.plainText == "-12.375")
        #expect(result.rows[1].cells[1].fill == .solid(.rgb(0x009944)))
        #expect(result.rows[0].cells[0].columnSpan == 2)
        let row = try #require(saved.keynoteSource?.archive[64]?.message.messages(5).last)
        guard case .bytes(let cells)? = row.fields[6]?.last else { Issue.record("Missing cell bytes"); return }
        #expect(Array(cells.prefix(2)) == [5, 9])
        #expect(Array(cells.dropFirst(16).prefix(2)) == [5, 2])
        result.rows[1].cells[0].text?.paragraphs[0].runs[0].text = "Red"
        result.rows[1].cells[1].fill = .solid(.rgb(0x123456))
        saved.slides[1].shapes[i].kind = .table(result)
        let again = try reread(saved)
        guard case .table(let edited) = again.slides[1].shapes[i].kind else { Issue.record("Lost table"); return }
        #expect(edited.rows[1].cells[0].text?.plainText == "Red Lady")
        #expect(edited.rows[1].cells[1].fill == .solid(.rgb(0x123456)))
        #expect(edited.rows[1].cells[0].text?.paragraphs.first?.runs.last?.properties.isItalic == true)
    }

    @Test @MainActor func nativeTable() throws {
        var deck = Presentation.blank
        var table = SlideTable.empty(rows: 2, columns: 3, width: 3810000, height: 762000)
        table.rows[0].cells[0].columnSpan = 2
        table.rows[0].cells[0].rowSpan = 2
        table.rows[0].cells[1].isHorizontalMerge = true
        table.rows[1].cells[0].isVerticalMerge = true
        table.rows[1].cells[1].isHorizontalMerge = true
        table.rows[1].cells[1].isVerticalMerge = true
        table.rows[1].cells[2].text = TextBody(properties: BodyProperties(), paragraphs: [Paragraph(runs: [TextRun(text: "Fruit & 茶")])])
        deck.slides[0].shapes = [SlideShape(shapeID: 2, name: "Table", kind: .table(table), frame: EMURect(x: 0, y: 0, width: 3810000, height: 762000))]
        let data = try #require(try KeynoteWriter.fileWrapper(for: deck).regularFileContents)
        let saved = try KeynoteImporter.presentation(from: data)
        guard case .table(let copy) = saved.slides[0].shapes.first?.kind else { Issue.record("Missing table"); return }
        let archive = try #require(saved.keynoteSource?.archive)
        let headers = archive.objects.values.filter { $0.type == 6006 }.flatMap { $0.message.messages(2) }
        #expect(headers.count == 5)
        #expect(headers.allSatisfy { $0.int(3) == 0 })
        #expect(copy.rows.count == 2)
        #expect(copy.columnWidths == table.columnWidths)
        #expect(copy.rows[0].cells[0].columnSpan == 2)
        #expect(copy.rows[0].cells[0].rowSpan == 2)
        #expect(copy.rows[1].cells[1].isHorizontalMerge && copy.rows[1].cells[1].isVerticalMerge)
        #expect(copy.rows[1].cells[2].text?.plainText == "Fruit & 茶")
        var edited = saved
        let state = EditorState()
        state.selectSlide(saved.slides[0].id)
        state.selectedShapeID = saved.slides[0].shapes[0].id
        for (row, value) in ["Heading", "New & 茶"].enumerated() {
            state.selectCell(TableCellPosition(row: row, column: 2))
            state.setCellText(TextBody(properties: BodyProperties(), paragraphs: [Paragraph(runs: [TextRun(text: value)])]), in: &edited)
        }
        let second = try #require(try KeynoteWriter.fileWrapper(for: edited).regularFileContents)
        let updated = try KeynoteImporter.presentation(from: second)
        guard case .table(let result) = updated.slides[0].shapes.first?.kind else { Issue.record("Table lost"); return }
        #expect(result.rows[0].cells[2].text?.plainText == "Heading")
        #expect(result.rows[1].cells[2].text?.plainText == "New & 茶")
        #expect(result.rows[0].cells[0].columnSpan == 2)
        var doubled = updated
        state.duplicateSlide(updated.slides[0].id, in: &doubled)
        let third = try #require(try KeynoteWriter.fileWrapper(for: doubled).regularFileContents)
        var two = try KeynoteImporter.presentation(from: third)
        try #require(two.slides.count == 2)
        state.selectSlide(two.slides[1].id)
        state.selectedShapeID = two.slides[1].shapes.first?.id
        state.selectCell(TableCellPosition(row: 1, column: 2))
        state.setCellText(TextBody(properties: BodyProperties(), paragraphs: [Paragraph(runs: [TextRun(text: "Only copy")])]), in: &two)
        let last = try #require(try KeynoteWriter.fileWrapper(for: two).regularFileContents)
        let both = try KeynoteImporter.presentation(from: last)
        let labels = both.slides.compactMap { slide -> String? in
            guard case .table(let table) = slide.shapes.first?.kind else { return nil }
            return table.rows[1].cells[2].text?.plainText
        }
        #expect(labels == ["New & 茶", "Only copy"])
    }

    @Test func repeatedBlink() throws {
        var deck = Presentation.blank
        deck.slides[0].shapes = [SlideShape(shapeID: 2, name: "Box", kind: .shape,
            frame: EMURect(x: 0, y: 0, width: 500000, height: 500000))]
        var blink = ShapeAnimation(shapeID: 2, category: .emphasis, effect: .blink, duration: 0.8)
        blink.cycleIndex = 2
        deck.slides[0].animations = [
            ShapeAnimation(shapeID: 2, category: .emphasis, effect: .transparency),
            ShapeAnimation(shapeID: 2, category: .emphasis, effect: .growShrink), blink,
        ]
        var native = try reread(deck)
        native.slides[0].animations[2].duration = 0.5
        let updated = try reread(native)
        let data = try PPTXWriter.data(from: updated)
        let xml = String(decoding: try #require(try ZipArchive.entries(in: data)["ppt/slides/slide1.xml"]), as: UTF8.self)
        #expect(xml.contains("presetID=\"35\""))
        #expect(xml.contains("style.visibility"))
        #expect(xml.contains("calcmode=\"discrete\""))
        let converted = try PPTXReader.presentation(from: data)
        for file in [updated, converted, try reread(converted)] {
            let slide = file.slides[0]
            let action = try #require(slide.animations.last)
            #expect(action.effect == .blink)
            #expect(action.cycleIndex == 2)
            #expect(action.activeDuration == 1.5)
            for (elapsed, opacity) in [(0.0, 0.0), (0.24, 0), (0.25, 0.5), (0.5, 0), (1.1, 0), (1.25, 0.5), (1.5, 0.5)] {
                let frame = slide.animationTimeline.frame(begun: 3, elapsed: elapsed, shapes: slide.shapes, slideSize: .zero)
                let pose = try #require(frame.shapes[slide.shapes[0].shapeID])
                #expect(pose.opacity == opacity)
                #expect(pose.scale == 1)
                #expect(pose.axisScale == CGSize(width: 1.5, height: 1.5))
            }
        }
    }

    @Test func repeatedActions() throws {
        var deck = Presentation.blank
        deck.slides[0].shapes = [SlideShape(shapeID: 2, name: "Box", kind: .shape,
            frame: EMURect(x: 0, y: 0, width: 500000, height: 500000))]
        var pulse = ShapeAnimation(shapeID: 2, category: .emphasis, effect: .pulse, duration: 0.8)
        pulse.cycleIndex = 2
        var jiggle = ShapeAnimation(shapeID: 2, category: .emphasis, effect: .teeter, duration: 1)
        jiggle.cycleIndex = 1
        deck.slides[0].animations = [pulse, jiggle]
        let data = try #require(try KeynoteWriter.fileWrapper(for: deck).regularFileContents)
        var native = try KeynoteImporter.presentation(from: data)
        let converted = try PPTXReader.presentation(from: PPTXWriter.data(from: native))
        for file in [native, converted] {
            let slide = file.slides[0]
            try #require(slide.animations.count == 2)
            #expect(slide.animations[0].cycleIndex == 2)
            #expect(slide.animations[1].cycleIndex == 1)
            #expect(abs(slide.animations[0].activeDuration - 2.4) < 0.001)
            #expect(abs(slide.animations[1].activeDuration - 2) < 0.001)
            func angle(_ elapsed: Double) -> Double {
                slide.animationTimeline.frame(begun: 2, elapsed: elapsed, shapes: slide.shapes, slideSize: .zero)
                    .shapes[slide.shapes[0].shapeID]?.rotation ?? 0
            }
            #expect(abs(angle(0.1) - 4) < 0.001)
            #expect(abs(angle(1.3) + 4) < 0.001)
            #expect(abs(angle(2)) < 0.001)
            func scale(_ elapsed: Double) -> Double {
                slide.animationTimeline.frame(begun: 1, elapsed: elapsed, shapes: slide.shapes, slideSize: .zero)
                    .shapes[slide.shapes[0].shapeID]?.scale ?? 1
            }
            for i in 0..<3 {
                #expect(abs(scale(Double(i) * 0.8 + 0.4) - 1.05) < 0.001)
                #expect(abs(scale(Double(i + 1) * 0.8) - 1) < 0.001)
            }
        }
        native.slides[0].animations[0].duration = 1.5
        native.slides[0].animations[1].cycleIndex = 0
        let saved = try #require(try KeynoteWriter.fileWrapper(for: native).regularFileContents)
        let edited = try KeynoteImporter.presentation(from: saved)
        #expect(edited.slides[0].animations[0].activeDuration == 4.5)
        #expect(edited.slides[0].animations[1].repetition == nil)
        var changed = converted
        changed.slides[0].animations[0].cycleIndex = 0
        changed.slides[0].areAnimationsModified = true
        changed.slides[0].isModified = true
        let single = try PPTXReader.presentation(from: PPTXWriter.data(from: changed))
        let step = try #require(single.slides[0].animations.first)
        #expect(step.duration == 0.8)
        #expect(step.repetition == nil)
        #expect(step.scaling == nil)
    }

    @Test @MainActor func editableActions() throws {
        var deck = Presentation.blank
        deck.slides[0].shapes = [SlideShape(shapeID: 2, name: "Box", kind: .shape, frame: EMURect(x: 0, y: 0, width: 500000, height: 500000))]
        let state = EditorState()
        state.selectSlide(deck.slides[0].id)
        state.selectedShapeID = deck.slides[0].shapes[0].id
        for effect in [ShapeAnimation.Effect.spin, .growShrink, .transparency] {
            _ = state.addAnimation(effect, category: .emphasis, in: &deck)
        }
        #expect(deck.slides[0].animations.compactMap(\.actionAmount) == [360, 150, 50])
        for (index, amounts) in [[-90.5, 225, 25], [270, 75, 0], [-45, 200, 80]].enumerated() {
            state.selectSlide(deck.slides[0].id)
            for (animation, amount) in zip(deck.slides[0].animations, amounts) {
                state.updateAnimation(animation.id, in: &deck) { $0.actionAmount = amount }
            }
            if index < 2 { deck = try reread(deck) }
            let bytes = try PPTXWriter.data(from: deck)
            deck = try PPTXReader.presentation(from: bytes)
            #expect(deck.slides[0].animations.compactMap(\.actionAmount) == amounts)
            let slide = deck.slides[0]
            let frame = slide.animationTimeline.frame(begun: 3, elapsed: 5, shapes: slide.shapes, slideSize: deck.slideSize.points)
            let end = try #require(frame.shapes[slide.shapes[0].shapeID])
            #expect(end.rotation == amounts[0])
            #expect(Double(end.axisScale.width) == amounts[1] / 100)
            #expect(Double(end.axisScale.height) == amounts[1] / 100)
            #expect(abs(end.opacity - amounts[2] / 100) < 0.0001)
        }
    }

    @Test func protectComplexActions() {
        var scale = ShapeAnimation(shapeID: 2, category: .emphasis, effect: .growShrink,
                                   scaling: AnimationScale(to: CGSize(width: 3, height: 0.5)))
        let original = scale
        #expect(scale.actionAmount == nil)
        scale.actionAmount = 240
        #expect(scale == original)
        var spin = ShapeAnimation(shapeID: 2, category: .emphasis, effect: .spin)
        for value in [Double.nan, .infinity, -40_000] { spin.actionAmount = value }
        #expect(spin.actionAmount == 360)
    }

    @Test func actionSettings() throws {
        var deck = Presentation.blank
        let shape = SlideShape(shapeID: 2, name: "Box", kind: .shape, frame: EMURect(x: 0, y: 0, width: 500000, height: 500000))
        deck.slides[0].shapes = [shape]
        var spin = ShapeAnimation(shapeID: 2, category: .emphasis, effect: .spin, rotationBehavior: AnimationScalar(by: -90))
        spin.curveIndex = 3
        let scale = AnimationScale(to: CGSize(width: 2.25, height: 2.25))
        deck.slides[0].animations = [spin,
            ShapeAnimation(shapeID: 2, category: .emphasis, effect: .growShrink, scaling: scale),
            ShapeAnimation(shapeID: 2, category: .emphasis, effect: .preset(id: 9, subtype: 0), opacity: AnimationScalar(to: 0.25))]
        let data = try #require(try KeynoteWriter.fileWrapper(for: deck).regularFileContents)
        var native = try KeynoteImporter.presentation(from: data)
        let converted = try PPTXReader.presentation(from: PPTXWriter.data(from: native))
        for file in [native, converted] {
            let steps = file.slides[0].animations
            try #require(steps.count == 3)
            #expect(steps[0].rotationBehavior?.by == -90)
            #expect(steps[0].curveIndex == 3)
            #expect(steps[1].scaling == scale)
            #expect(steps[2].opacity?.to == 0.25)
        }
        native.slides[0].animations[0].curveIndex = 1
        let saved = try #require(try KeynoteWriter.fileWrapper(for: native).regularFileContents)
        let edited = try KeynoteImporter.presentation(from: saved)
        #expect(edited.slides[0].animations.first?.curveIndex == 1)
        #expect(edited.slides[0].animations.first?.rotationBehavior?.by == -90)
    }

    @Test func alignedPath() throws {
        var deck = Presentation.blank
        deck.slides[0].shapes = [SlideShape(shapeID: 2, name: "Arrow", kind: .shape, frame: EMURect(x: 500000, y: 500000, width: 600000, height: 400000))]
        let path = MotionPath(path: "M 0 0 C 0 0.4 0.6 0.4 0.6 0 E", alignsToPath: true)
        deck.slides[0].animations = [ShapeAnimation(shapeID: 2, category: .motionPath, effect: .path(path), duration: 2)]
        let native = try reread(deck)
        let data = try PPTXWriter.data(from: native)
        let xml = String(decoding: try #require(try ZipArchive.entries(in: data)["ppt/slides/slide1.xml"]), as: UTF8.self)
        #expect(xml.contains("alignToPath"))
        #expect(xml.contains("<p:animRot by=\"5400000\""))
        let pptx = try PPTXReader.presentation(from: data)
        for saved in [native, pptx, try reread(pptx)] {
            let animation = try #require(saved.slides[0].animations.first)
            guard case .path(let curve) = animation.effect else { Issue.record("Missing path"); return }
            #expect(curve.alignsToPath)
            #expect(animation.rotationBehavior == nil)
            #expect(animation.duration == 2)
            #expect(saved.slides[0].animations.count == 1)
        }
    }

    @Test func nativeMotionCurves() throws {
        var deck = Presentation.blank
        deck.slides[0].shapes = [SlideShape(shapeID: 2, name: "Curve", kind: .shape, frame: EMURect(x: 800000, y: 500000, width: 600000, height: 400000))]
        let path = MotionPath(path: "M 0 0 C 0.1 0.4 0.3 -0.25 0.55 0.125 L 0.5 0 Z E")
        deck.slides[0].animations = [ShapeAnimation(shapeID: 2, category: .motionPath, effect: .path(path), duration: 3)]
        var first = try reread(deck)
        guard case .path(var imported) = first.slides[0].animations.first?.effect else { Issue.record("Missing path"); return }
        #expect(imported.nodes.map(\.kind) == ["M", "1", "2", "C", "L"])
        #expect(imported.nodes.last?.closes == true)
        var nodes = imported.nodes
        nodes[1].point.y = 0.25
        imported.edit(nodes)
        first.slides[0].animations[0].effect = .path(imported)
        first.slides[0].areAnimationsModified = true
        let edited = try reread(first)
        let pptx = try PPTXReader.presentation(from: PPTXWriter.data(from: edited))
        for saved in [edited, pptx] {
            guard case .path(let curve) = saved.slides[0].animations.first?.effect else { Issue.record("Missing edited path"); return }
            #expect(curve.nodes.count == 5)
            #expect(curve.nodes.last?.closes == true)
            #expect(abs(curve.nodes[1].point.y - 0.25) < 0.0001)
            #expect(abs(curve.nodes[2].point.y + 0.25) < 0.0001)
            #expect(saved.slides[0].animations.first?.duration == 3)
        }
    }

    @Test func createNative() throws {
        var deck = Presentation.blank
        deck.slides[0].notes = "Opening"
        deck.slides[0].shapes = [SlideShape(shapeID: 2, name: "Box", kind: .shape, frame: EMURect(x: 0, y: 0, width: 123000, height: 123000))]
        deck.slides[0].shapes[0].fill = .solid(.rgb(0xFF0000))
        deck.slides[0].animations = [ShapeAnimation(shapeID: 2, category: .entrance, effect: .fade)]
        deck.slides[0].animations.append(ShapeAnimation(shapeID: 2, category: .motionPath, effect: .path(.line), trigger: .withPrevious))
        deck.slides.append(Slide(layoutPath: deck.slides[0].layoutPath))
        let data = try #require(try KeynoteWriter.fileWrapper(for: deck).regularFileContents)
        var saved = try KeynoteImporter.presentation(from: data)
        #expect(saved.slides.count == 2)
        let archive = try #require(saved.keynoteSource?.archive)
        let show = try #require(archive[2])
        #expect(archive[show.message.reference(2)]?.type == 10)
        #expect(archive[5]?.message.message(4)?.message(2) != nil)
        #expect(saved.slides[0].notes == "Opening")
        #expect(saved.slides[0].animations.first?.effect == .fade)
        #expect(saved.slides[0].shapes.first?.frame.width == 123000)
        #expect(saved.slides[0].animations.last?.trigger == .withPrevious)
        guard case .path(let path) = saved.slides[0].animations.last?.effect else { Issue.record("Missing motion path"); return }
        #expect(abs((path.points.last?.x ?? 0) - 0.2) < 0.0001)
        saved.slides[1].notes = "Closing"
        let edited = try #require(try KeynoteWriter.fileWrapper(for: saved).regularFileContents)
        let read = try KeynoteImporter.presentation(from: edited)
        #expect(read.slides[1].notes == "Closing")
    }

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

    @Test("Moving a member and stretching the refitted group keep its slide coordinates")
    func refittedGroup() throws {
        var deck = presentation
        let slide = deck.slides[1]
        let i = try index(slide) { if case .group = $0.kind { true } else { false } }
        let id = slide.shapes[i].id
        var opened = try #require(slide.opening(id))
        opened.shapes[i].frame.x -= 80 * 12_700
        opened.shapes[i].frame.y += 40 * 12_700
        var edited = slide.closing(id, from: opened)
        edited.shapes[i].frame.width *= 2
        deck.slides[1] = edited
        let target = try #require(edited.opening(id))
        let saved = try reread(deck).slides[1]
        let result = try #require(saved.opening(saved.shapes[i].id))
        #expect(saved.shapes[i].frame == edited.shapes[i].frame)
        #expect(result.shapes.map(\.frame) == target.shapes.map(\.frame))
    }

    @Test("Moving pictures and resizing groups retain their native geometry")
    func transformLimits() throws {
        var moved = presentation
        let picture = try index(moved.slides[0], \.isPicture)
        moved.slides[0].shapes[picture].frame.x += 12_700 * 20
        #expect(try reread(moved).slides[0].shapes.first(where: \.isPicture)?.frame == moved.slides[0].shapes[picture].frame)

        var sized = presentation
        let group = try index(sized.slides[1]) { if case .group = $0.kind { true } else { false } }
        sized.slides[1].shapes[group].frame.width *= 2
        let result = try reread(sized).slides[1].shapes[group]
        #expect(result.frame == sized.slides[1].shapes[group].frame)
        guard case .group(let restored) = result.kind else {
            Issue.record("Expected a group")
            return
        }
        let child = try #require(restored.children.first)
        #expect(child.frame.x == 20 * 12_700)
        #expect(child.frame.y == 20 * 12_700)
        #expect(child.frame.width == 560 * 12_700)
    }

    @Test("Cropping and resetting a native picture retain its original bounds", arguments: [false, true])
    @MainActor func editCrop(masked: Bool) throws {
        var deck = try KeynoteImporter.presentation(from: KeynoteFixture.deck(masked: masked))
        let i = try index(deck.slides[0], \.isPicture)
        let state = EditorState()
        state.selectSlide(deck.slides[0].id)
        let frame = CGRect(x: 640, y: 315, width: 100, height: 90)
        state.setCrop(frame: frame, left: 0.25, top: 0.125, right: 0.125, bottom: 0.125,
                      of: deck.slides[0].shapes[i].id, in: &deck)
        let expected = deck.slides[0].shapes[i]
        var saved = try reread(deck)
        let shape = saved.slides[0].shapes[i]
        #expect(shape.kind == expected.kind)
        #expect(shape.frame.points == frame)
        state.selectSlide(saved.slides[0].id)
        state.select((shape, []))
        state.resetCrop(in: &saved)
        let reset = try reread(saved).slides[0].shapes[i]
        #expect(reset.frame.points == CGRect(x: 600, y: 300, width: 160, height: 120))
        guard case .picture(let picture) = reset.kind else { Issue.record("Missing picture"); return }
        #expect([picture.cropLeft, picture.cropTop, picture.cropRight, picture.cropBottom] == [0, 0, 0, 0])
    }

    @Test("Replacing and restacking a shared image keeps the original bytes and edits only the chosen picture")
    @MainActor func replaceSharedPicture() throws {
        var deck = try KeynoteImporter.presentation(from: KeynoteFixture.deck(masked: true))
        let state = EditorState()
        let original = try #require(deck.slides[0].shapes.filter(\.isPicture).first)
        state.selectSlide(deck.slides[0].id)
        state.select((original, []))
        state.setAltText("Original", in: &deck)
        state.duplicateSelectedShape(in: &deck)
        deck = try reread(deck)
        let shared = deck.slides[0].shapes.filter(\.isPicture)
        #expect(shared.count == 2)
        #expect(shared.first?.kind == shared.last?.kind)
        let selected = try #require(shared.last)
        state.selectSlide(deck.slides[0].id)
        state.select((selected, []))
        let bytes = Metafile.Bitmap.png(width: 2, height: 1, payload: Data([255, 0, 0, 255, 0, 0, 255, 255]))
        state.replacePicture(with: PreparedMedia(png: bytes, size: CGSize(width: 2, height: 1)), in: &deck)
        state.setAltText("図 & <photo>", in: &deck)
        state.arrangeSelectedShape(.back, in: &deck)
        let expected = try #require(state.selectedShape(in: deck))
        var saved = try reread(deck)
        let first = try #require(saved.slides[0].shapes.first)
        let last = try #require(saved.slides[0].shapes.filter(\.isPicture).last)
        #expect(first.altText == "図 & <photo>")
        #expect(last.altText == "Original")
        #expect(abs(first.frame.x - expected.frame.x) <= 1)
        #expect(abs(first.frame.y - expected.frame.y) <= 1)
        #expect(first.frame.height == first.frame.width / 2)
        #expect(last.frame == original.frame)
        guard case .picture(let replacement) = first.kind, case .picture(let prior) = last.kind else {
            Issue.record("Missing images")
            return
        }
        #expect(replacement.cropLeft == 0 && replacement.cropRight == 0)
        #expect(prior.cropLeft == 0.125 && prior.cropRight == 0.375)
        #expect(saved.data(at: replacement.imagePath ?? "") == bytes)
        #expect(saved.data(at: prior.imagePath ?? "") == KeynoteFixture.png)
        state.selectSlide(saved.slides[0].id)
        state.select((first, []))
        state.setAltText("", in: &saved)
        state.arrangeSelectedShape(.front, in: &saved)
        let reopened = try reread(saved)
        #expect(reopened.slides[0].shapes.last?.altText == nil)
        #expect(reopened.slides[0].shapes.last?.frame == first.frame)
    }

    @Test("A duplicate can change its mask independently of the original")
    @MainActor func duplicateMask() throws {
        var deck = try KeynoteImporter.presentation(from: KeynoteFixture.deck(masked: true))
        let i = try index(deck.slides[0], \.isPicture)
        let original = deck.slides[0].shapes[i]
        let state = EditorState()
        state.selectSlide(deck.slides[0].id)
        state.select((original, []))
        state.duplicateSelectedShape(in: &deck)
        let duplicate = try #require(state.selectedShape(in: deck))
        #expect(duplicate.id != original.id)
        state.setCrop(frame: CGRect(x: 80, y: 100, width: 90, height: 60), left: 0.25, top: 0, right: 0, bottom: 0,
                      of: duplicate.id, in: &deck)
        let copy = try #require(state.selectedShape(in: deck))
        let saved = try reread(deck).slides[0].shapes.filter(\.isPicture)
        #expect(saved.count == 2)
        #expect(saved.first?.frame == original.frame)
        #expect(saved.first?.kind == original.kind)
        #expect(saved.last?.frame == copy.frame)
        #expect(saved.last?.kind == copy.kind)
    }

    @Test("A masked picture retains its crop when resized and moved")
    func resizeCrop() throws {
        var deck = try KeynoteImporter.presentation(from: KeynoteFixture.deck(masked: true))
        let i = try index(deck.slides[0], \.isPicture)
        let old = deck.slides[0].shapes[i]
        #expect(old.frame.width == 80 * 12_700)
        deck.slides[0].shapes[i].frame.width *= 2
        deck.slides[0].shapes[i].frame.height *= 3
        deck.slides[0].shapes[i].frame.x += 12_700
        let result = try reread(deck).slides[0].shapes[i]
        #expect(result.frame == deck.slides[0].shapes[i].frame)
        #expect(result.kind == old.kind)
    }

    @Test("Slide backgrounds and transitions are local to the edited Keynote slide")
    func slideAppearance() throws {
        var deck = presentation
        let fill = Fill.solid(.rgb(0x345678))
        deck.slides[0].background = .fill(fill)
        deck.slides[0].isBackgroundModified = true
        deck.slides[0].transition = SlideTransition(effect: .push(.right), duration: 1.25)
        deck.slides[0].autoAdvanceAfter = 4.75
        deck.slides[0].isTransitionModified = true
        deck.slides[0].isTransitionEffectModified = true
        var saved = try reread(deck)
        #expect(saved.slides[0].background == .fill(fill))
        #expect(saved.slides[1].background == presentation.slides[1].background)
        #expect(saved.slides[0].transition?.effect == .push(.right))
        #expect(saved.slides[0].transition?.duration == 1.25)
        #expect(saved.slides[0].autoAdvanceAfter == 4.75)
        saved.slides[0].transition = nil
        saved.slides[0].background = nil
        saved.slides[0].advancesOnClick = true
        saved.slides[0].autoAdvanceAfter = nil
        let reset = try reread(saved)
        #expect(reset.slides[0].background == nil)
        #expect(reset.slides[0].transition == nil)
        #expect(reset.slides[0].autoAdvanceAfter == nil)
        #expect(reset.slides[0].advancesOnClick)
    }

    @Test("Native build edits retain the unrecognized motion effect and its position")
    func editBuilds() throws {
        var deck = presentation
        let first = try #require(deck.slides[0].animations.first)
        deck.slides[0].animations[0].duration = 1.75
        deck.slides[0].animations[0].delay = 0.5
        deck.slides[0].animations[0].trigger = .afterPrevious
        deck.slides[0].animations.append(ShapeAnimation(shapeID: first.shapeID, category: .exit, effect: .wipe(.top)))
        deck.slides[0].areAnimationsModified = true
        var reopened = try reread(deck)
        let edits = reopened.slides[0].animations
        try #require(edits.count == 3)
        #expect(edits[0].duration == 1.75)
        #expect(edits[0].delay == 0.5)
        #expect(edits[0].trigger == .afterPrevious)
        #expect(edits[2].effect == .wipe(.top))
        let raw = reopened.keynoteSource?.archive[83]?.message.message(4)?.message(18)?.string(2)
        #expect(raw == "apple:action-motion-path")
        reopened.slides[0].animations.remove(at: 1)
        reopened.slides[0].animations.reverse()
        let saved = try reread(reopened)
        #expect(saved.slides[0].animations.map(\.effect) == [.wipe(.top), .fade])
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

    @Test("A copied Keynote slide can add and copy shapes before the first save")
    @MainActor func insertOnDuplicate() throws {
        var deck = presentation
        let state = EditorState()
        state.duplicateSlide(deck.slides[0].id, in: &deck)
        let turned = try index(deck.slides[1], Self.isTurned)
        state.selectedShapeID = deck.slides[1].shapes[turned].id
        state.duplicateSelectedShape(in: &deck)
        state.insertShape("rect", in: &deck)
        let saved = try reread(deck)
        #expect(saved.slides[0].shapes.count == presentation.slides[0].shapes.count)
        #expect(saved.slides[1].shapes.count == presentation.slides[0].shapes.count + 2)
        #expect(saved.slides[1].shapes.filter(Self.isTurned).count == 2)
    }

    @Test("A duplicate keeps independent slide settings, notes and native animation records")
    @MainActor func duplicateSlideSettings() throws {
        var deck = presentation
        let state = EditorState()
        state.duplicateSlide(deck.slides[0].id, in: &deck)
        deck.slides[1].notes = "Copy only"
        deck.slides[1].transition = SlideTransition(effect: .push(.right), duration: 1.25)
        deck.slides[1].autoAdvanceAfter = 4.75
        deck.slides[1].advancesOnClick = false
        deck.slides[1].background = .fill(.solid(.rgb(0x345678)))
        deck.slides[1].animations[0].duration = 1.75
        deck.slides[1].animations.reverse()
        state.duplicateSlide(deck.slides[1].id, in: &deck)
        deck.slides[2].notes = "Third slide"
        deck.slides[2].animations.removeLast()
        let saved = try reread(deck)
        #expect(saved.slides.map(\.notes) == ["Speaker notes", "Copy only", "Third slide", ""])
        #expect(saved.slides[0].background == presentation.slides[0].background)
        #expect(saved.slides[0].transition == presentation.slides[0].transition)
        #expect(saved.slides[0].animations.first?.duration == presentation.slides[0].animations.first?.duration)
        for copy in saved.slides[1...2] {
            #expect(copy.background == .fill(.solid(.rgb(0x345678))))
            #expect(copy.autoAdvanceAfter == 4.75)
            #expect(copy.transition?.effect == .push(.right))
            #expect(copy.transition?.duration == 1.25)
        }
        #expect(saved.slides[1].animations.last?.duration == 1.75)
        #expect(saved.slides[2].animations.count == 1)
        #expect(saved.slides[2].animations.first?.effect == presentation.slides[0].animations.last?.effect)
    }

    @Test("Stretching a group on a copied slide leaves the original members untouched")
    @MainActor func duplicatedGroup() throws {
        var deck = presentation
        let i = try index(deck.slides[1]) { if case .group = $0.kind { true } else { false } }
        EditorState().duplicateSlide(deck.slides[1].id, in: &deck)
        deck.slides[2].shapes[i].frame.width *= 2
        let saved = try reread(deck)
        guard case .group(let original) = saved.slides[1].shapes[i].kind,
              case .group(let copy) = saved.slides[2].shapes[i].kind else {
            Issue.record("Missing copied group")
            return
        }
        let first = try #require(original.children.first)
        let second = try #require(copy.children.first)
        #expect(first.frame.width == 280 * 12_700)
        #expect(second.frame.width == 560 * 12_700)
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

    @Test(arguments: [ShapeAnimation.Direction.topLeft, .topRight, .bottomLeft, .bottomRight])
    func cornerFlights(_ direction: ShapeAnimation.Direction) throws {
        var deck = Presentation.blank
        var shape = SlideShape(shapeID: 2, name: "Fly", kind: .shape, frame: EMURect(x: 920_000, y: 850_000, width: 800_000, height: 450_000))
        shape.geometry = .preset("rect", adjustments: [:])
        deck.slides[0].shapes = [shape]
        deck.slides[0].animations = [
            ShapeAnimation(shapeID: 2, category: .entrance, effect: .fly(direction), trigger: .onClick, duration: 1),
            ShapeAnimation(shapeID: 2, category: .exit, effect: .fly(direction.opposite), trigger: .onClick, duration: 1),
        ]
        deck.slides[0].isModified = true
        deck.slides[0].areAnimationsModified = true
        let data = try #require(KeynoteWriter.fileWrapper(for: deck).regularFileContents)
        let native = try KeynoteImporter.presentation(from: data)
        let converted = try PPTXReader.presentation(from: PPTXWriter.data(from: native))
        for slide in [native.slides[0], converted.slides[0]] {
            #expect(slide.animations.map(\.effect) == [.fly(direction), .fly(direction.opposite)])
            for step in 1...2 {
                let frame = slide.animationTimeline.frame(begun: step, elapsed: 0.5, shapes: slide.shapes, slideSize: CGSize(width: 960, height: 540))
                let offset = try #require(frame.shapes[slide.shapes[0].shapeID]?.offset)
                let corner = step == 1 ? direction : direction.opposite
                #expect([.topLeft, .bottomLeft].contains(corner) ? offset.width < 0 : offset.width > 0)
                #expect([.topLeft, .topRight].contains(corner) ? offset.height < 0 : offset.height > 0)
            }
        }
    }

    @Test func textBuilds() throws {
        var deck = Presentation.blank
        var shape = SlideShape(shapeID: 2, name: "Body", kind: .shape, frame: EMURect(x: 0, y: 0, width: 3_800_000, height: 2_900_000))
        shape.geometry = .preset("rect", adjustments: [:])
        shape.text = TextBody(paragraphs: ["A👩‍💻", "e\u{301}Z"].map { Paragraph(runs: [TextRun(text: $0)]) })
        deck.slides[0].shapes = [shape]
        var animation = ShapeAnimation(shapeID: 2, category: .entrance, effect: .appear, duration: 2)
        animation.textDelivery = .init(.character)
        deck.slides[0].animations = [animation]
        deck.slides[0].isModified = true
        deck.slides[0].areAnimationsModified = true
        func frame(_ slide: Slide, _ time: Double) -> [Int: AnimatedAppearance]? {
            slide.animationTimeline.frame(begun: 1, elapsed: time, shapes: slide.shapes, slideSize: .zero).paragraphs[slide.shapes[0].shapeID]
        }
        let data = try #require(KeynoteWriter.fileWrapper(for: deck).regularFileContents)
        let native = try KeynoteImporter.presentation(from: data)
        let converted = try PPTXReader.presentation(from: PPTXWriter.data(from: native))
        for slide in [native.slides[0], converted.slides[0]] {
            #expect(slide.animations.first?.textDelivery?.unit == .character)
            #expect(frame(slide, 0.5)?[0]?.hiddenText == 1..<6)
            #expect(frame(slide, 0.5)?[1]?.opacity == 0)
            #expect(frame(slide, 1)?[0] == nil)
            #expect(frame(slide, 1.5)?[1]?.hiddenText == 2..<3)
            #expect(frame(slide, 2) == nil)
        }
        deck.slides[0].shapes[0].text = TextBody(paragraphs: [Paragraph(runs: [TextRun(text: "First  second")])])
        deck.slides[0].animations[0].textDelivery = .init(.word, backwards: true)
        let words = try PPTXReader.presentation(from: PPTXWriter.data(from: deck)).slides[0]
        #expect(frame(words, 1)?[0]?.hiddenText == 0..<7)
        let nativeWords = try #require(KeynoteWriter.fileWrapper(for: deck).regularFileContents)
        let readWords = try KeynoteImporter.presentation(from: nativeWords)
        #expect(frame(readWords.slides[0], 1)?[0]?.hiddenText == 0..<7)
        deck.slides[0].animations[0].category = .exit
        #expect(frame(deck.slides[0], 1)?[0]?.hiddenText == 7..<13)
    }

    @Test func mirroredPageFlipAndFall() throws {
        for kind in [SlideTransition.Preset.Kind.pageCurlSingle, .fallOver] {
            for (x, y, code) in [(false, false, 12), (true, false, 11), (false, true, 22), (true, true, 21)] {
                var deck = presentation
                let effect = SlideTransition.Effect.preset(.init(kind, isReversed: x, isMirroredVertically: y))
                deck.slides[1].transition = SlideTransition(effect: effect, duration: 1.25)
                let saved = try reread(deck)
                let source = try #require(saved.keynoteSource)
                let id = try #require(source.slides[saved.slides[1].id]?.slide)
                let attributes = try #require(source.archive[id]?.message.message(4)?.message(2)?.message(8))
                #expect(attributes.int(4) == code)
                #expect(saved.slides[1].transition?.effect == effect)
                let converted = try PPTXReader.presentation(from: PPTXWriter.data(from: saved))
                #expect(converted.slides[1].transition?.effect == effect)
                #expect(converted.slides[1].transition?.duration == 1.25)
            }
        }
    }

    @Test(arguments: [SlideTransition.Direction.left, .right, .up, .down])
    func cubeTransition(_ direction: SlideTransition.Direction) throws {
        var deck = presentation
        let effect = SlideTransition.Effect.preset(.init(.prism, direction: direction))
        deck.slides[1].transition = SlideTransition(effect: effect, duration: 1.75)
        let saved = try reread(deck)
        #expect(saved.slides[1].transition?.effect == effect)
        #expect(saved.slides[1].transition?.duration == 1.75)
        #expect(try PPTXReader.presentation(from: PPTXWriter.data(from: saved)).slides[1].transition?.effect == effect)
    }

    @Test("Changing a paragraph's timing leaves the other paragraphs in the build untouched")
    func independentParagraphTiming() throws {
        var deck = presentation
        let before = deck.slides[1].animations
        try #require(before.count == 2)
        deck.slides[1].animations[0].duration = 2.25
        deck.slides[1].animations[0].trigger = .withPrevious
        deck.slides[1].animations[0].delay = 0.125
        deck.slides[1].animations[0].curveIndex = 2
        deck.slides[1].animations.reverse()
        var saved = try reread(deck)
        let steps = saved.slides[1].animations
        try #require(steps.count == 2)
        #expect(steps.map(\.paragraphs) == [1...1, 0...0])
        #expect(steps.map(\.trigger) == [before[1].trigger, .withPrevious])
        #expect(steps.map(\.duration) == [before[1].duration, 2.25])
        #expect(steps.map(\.delay) == [before[1].delay, 0.125])
        #expect(steps.map(\.timingCurve) == [before[1].timingCurve, deck.slides[1].animations[1].timingCurve])
        let archive = try #require(saved.keynoteSource?.archive)
        let build = try #require(archive[84]?.message.reference(1))
        #expect(build != 86)
        #expect(archive[85]?.message.reference(1) == 86)
        #expect(archive[build]?.message.reference(1) == 22)
        #expect(archive[build]?.message.message(4)?.message(18)?.string(2) == "apple:appear")
        saved.slides[1].animations[0].duration = 3.5
        let again = try reread(saved)
        #expect(again.slides[1].animations.map(\.duration) == [3.5, 2.25])
        #expect(again.keynoteSource?.archive[84]?.message.reference(1) == build)
    }

    @Test(arguments: [SlideTransition.Direction.left, .right, .up, .down])
    func flipTransition(_ direction: SlideTransition.Direction) throws {
        var deck = presentation
        let effect = SlideTransition.Effect.preset(.init(.flip, direction: direction))
        deck.slides[1].transition = SlideTransition(effect: effect, duration: 1.25)
        let saved = try reread(deck)
        #expect(saved.slides[1].transition?.effect == effect)
        let data = try PPTXWriter.data(from: saved)
        #expect(try PPTXReader.presentation(from: data).slides[1].transition?.effect == effect)
        let entries = try ZipArchive.entries(in: data)
        let xml = String(decoding: try #require(entries["ppt/slides/slide2.xml"]), as: UTF8.self)
        #expect(!xml.contains("p14:flip dir=\"u\"") && !xml.contains("p14:flip dir=\"d\""))
    }

    @Test func paragraphOrderAndEffects() throws {
        var deck = presentation
        let iris = try #require(AnimationFilter("circle(out)"))
        deck.slides[1].animations.reverse()
        deck.slides[1].animations[0].effect = .filter(iris, id: 6, subtype: 32)
        deck.slides[1].areAnimationsModified = true
        for effect in ["circle(out)", "blinds(horizontal)", "blinds(vertical)"] {
            let filter = try #require(AnimationFilter(effect))
            deck.slides[1].transition = SlideTransition(effect: .pattern(filter), duration: 1)
            let saved = try reread(deck)
            #expect(saved.slides[1].transition?.effect == .pattern(filter))
            #expect(saved.slides[1].animations.map(\.paragraphs) == [1...1, 0...0])
            #expect(saved.slides[1].animations.first?.effect == .filter(iris, id: 6, subtype: 32))
        }
    }

    @Test func themeColors() throws {
        var deck = presentation
        let i = try index(deck.slides[0], Self.isTurned)
        let context = SlideStyleContext(presentation: deck, slide: deck.slides[0])
        deck.slides[0].shapes[i].fill = .solid(.scheme("accent2"))
        deck.slides[0].background = .fill(.solid(.scheme("accent1")))
        let saved = try reread(deck)
        #expect(saved.slides[0].background == .fill(.solid(.rgb(context.color(.scheme("accent1")).hexValue))))
        #expect(saved.slides[0].shapes[i].fill == .solid(.rgb(context.color(.scheme("accent2")).hexValue)))
    }

    @Test func pictureBackgrounds() throws {
        var deck = presentation
        let index = try index(deck.slides[0], \.isPicture)
        guard case .picture(let picture) = deck.slides[0].shapes[index].kind else { return }
        let path = try #require(picture.imagePath)
        let original = try #require(deck.data(at: path))
        deck.slides[0].background = .fill(.picture(path: path))
        let saved = try reread(deck)
        guard case .fill(.picture(let savedPath, _))? = saved.slides[0].background else {
            Issue.record("Missing picture background")
            return
        }
        #expect(saved.data(at: savedPath) == original)
        #expect(saved.slides[1].background == presentation.slides[1].background)
        deck.slides[0].background = .fill(.tiledPicture(path: path))
        let tiled = try reread(deck)
        guard case .fill(.tiledPicture(let tilePath, _, _))? = tiled.slides[0].background else {
            Issue.record("Missing tiled background")
            return
        }
        #expect(tiled.data(at: tilePath) == original)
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
