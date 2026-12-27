@testable import Dazzle
@testable import DazzleEngine
import Foundation
import Testing

@Suite("Chart workbooks")
@MainActor
struct ChartWorkbookTests {
    @Test func longRunningTotals() throws {
        let book = WorkbookCalculation(writes: [.init(sheet: "Sheet", column: 1, row: 151, value: .number(1))])
        let rows = (1...150).map { "<row><c r=\"A\($0)\"><f>A\($0 + 1)+1</f></c></row>" }.joined()
        let data = try XMLLite.parse(Data("<sheetData>\(rows)<row><c r=\"A151\"><v>1</v></c></row></sheetData>".utf8))
        book.add(sheet: "Sheet", data: data)
        let updates = book.updates()
        #expect(updates.count == 150)
        #expect(updates.first?.2.scalar == 151)
    }

    @Test func invalidCacheIndices() throws {
        let xml = #"<val><numLit><ptCount val="-1"/><pt idx="-1"/><pt idx="2000000000"/><pt idx="0"><v>3</v></pt></numLit></val>"#
        let root = try XMLLite.parse(Data(xml.utf8))
        #expect(Chart.numbers(in: root) == [3])
    }

    @Test func independentChartCopies() throws {
        var deck = Presentation.blank
        let state = EditorState()
        state.selectedSlideID = deck.slides[0].id
        state.insertChart(.column, in: &deck)
        deck = try reread(deck)
        state.selectedSlideID = deck.slides[0].id
        state.selectedShapeID = deck.slides[0].shapes.last?.id
        state.duplicateSelectedShape(in: &deck)
        state.updateChart(in: &deck) { $0.plots[0].series[0].values[0] = 987 }
        let saved = try reread(deck)
        let charts = saved.slides[0].shapes.compactMap { shape -> Chart? in
            if case .chart(let chart) = shape.kind { return chart }
            return nil
        }
        try #require(charts.count == 2)
        #expect(charts[0].path != charts[1].path)
        #expect(charts[0].allSeries[0].values[0] != 987)
        #expect(charts[1].allSeries[0].values[0] == 987)
    }

    @Test(arguments: ["docx", "pptx"])
    func editEmbeddedText(_ ext: String) throws {
        var deck = Presentation.blank
        let part = ext == "docx" ? "word/document.xml" : "ppt/slides/slide1.xml"
        let path = "ppt/embeddings/file.\(ext)"
        let xml = #"<root><r><t>First</t></r><r><t>Second</t></r></root>"#
        deck.addedParts[path] = try ZipArchive.archive(entries: [(part, Data(xml.utf8)), ("extra", Data([42]))])
        var shape = SlideShape(shapeID: 7, name: "Document", kind: .unsupported("Document"), frame: .zero)
        shape.source = #"<p:graphicFrame><a:graphic><a:graphicData><p:oleObj r:id="rId9"/></a:graphicData></a:graphic></p:graphicFrame>"#
        deck.slides[0].relationships.append(Relationship(id: "rId9", type: relationshipBase + "/package", target: "../embeddings/file.\(ext)"))
        func open(_ deck: Presentation) throws -> EmbeddedWorkbook {
            try #require(EmbeddedWorkbook(shape: shape, slide: deck.slides[0], presentation: deck))
        }
        let book = try open(deck)
        #expect(book.applying([1: " A & B "], to: &deck))
        #expect(!book.applying([0: "Stale"], to: &deck))
        let updated = try open(deck)
        #expect(updated.cells.map(\.value) == ["First", " A & B "])
        let saved = try #require(deck.data(at: path))
        #expect(try ZipArchive.orderedEntries(in: saved).last?.data == Data([42]))
    }

    @Test(arguments: ["word/header1.xml", "word/footer2.xml", "word/footnotes.xml", "word/endnotes.xml", "ppt/notesSlides/notesSlide2.xml"])
    func embeddedSections(_ part: String) throws {
        var deck = Presentation.blank
        let word = part.hasPrefix("word/")
        let path = word ? "ppt/embeddings/item.docx" : "ppt/embeddings/item.pptx"
        let xml = #"<root><r><t>Label</t></r></root>"#
        let entries = [(part, Data(xml.utf8)), ("word/header1.xml.rels", Data(xml.utf8))]
        deck.addedParts[path] = try ZipArchive.archive(entries: entries)
        var shape = SlideShape(shapeID: 7, name: "Document", kind: .unsupported("Document"), frame: .zero)
        shape.source = #"<p:graphicFrame><a:graphic><a:graphicData><p:oleObj r:id="rId9"/></a:graphicData></a:graphic></p:graphicFrame>"#
        deck.slides[0].relationships.append(Relationship(id: "rId9", type: relationshipBase + "/package", target: "/" + path))
        let book = try #require(EmbeddedWorkbook(shape: shape, slide: deck.slides[0], presentation: deck))
        #expect(book.cells.map(\.sheet) == [part])
        #expect(book.applying([0: " New "], to: &deck))
        let reopened = try #require(EmbeddedWorkbook(shape: shape, slide: deck.slides[0], presentation: deck))
        #expect(reopened.cells.first?.value == " New ")
    }

    @Test func embeddedCompoundPackage() throws {
        let text = #"<root><r><t>Report</t></r></root>"#
        let package = try ZipArchive.archive(entries: [("word/document.xml", Data(text.utf8))])
        let info = Data([42, 17, 8])
        var wrapper = try CompoundDocument.encryptedPackage(package, info: info)
        let name = try #require(wrapper.range(of: Data("EncryptedPackage".utf16.flatMap { [UInt8($0), 0] }), options: .backwards))
        wrapper.replaceSubrange(name, with: Data("Package".utf16.flatMap { [UInt8($0), 0] }) + Data(count: 18))
        wrapper[name.lowerBound + 64] = 16
        let path = "ppt/embeddings/oleObject1.bin"
        var deck = Presentation.blank
        deck.addedParts[path] = wrapper
        var shape = SlideShape(shapeID: 7, name: "Document", kind: .unsupported("Document"), frame: .zero)
        shape.source = #"<p:graphicFrame><a:graphic><a:graphicData><p:oleObj r:id="rId9"/></a:graphicData></a:graphic></p:graphicFrame>"#
        deck.slides[0].relationships.append(Relationship(id: "rId9", type: relationshipBase + "/oleObject", target: "../embeddings/oleObject1.bin"))
        let before = try CompoundDocument(wrapper, readingAllStreams: true)
        var seed: UInt64 = 111
        let large = String((0..<20000).map { _ -> Character in
            seed = seed &* 6364136223846793005 &+ 1
            return Character(UnicodeScalar(65 + Int(seed >> 59) % 26)!)
        })
        for value in [large, "Updated"] {
            let book = try #require(EmbeddedWorkbook(shape: shape, slide: deck.slides[0], presentation: deck))
            #expect(book.applying([0: value], to: &deck))
            let edited = try #require(deck.data(at: path))
            let result = try CompoundDocument(edited, readingAllStreams: true)
            #expect(result.streams.filter { $0.key != "Package" } == before.streams.filter { $0.key != "Package" })
            #expect(((result.streams["Package"]?.count ?? 0) >= 4096) == (value == large))
            let reopened = try #require(EmbeddedWorkbook(shape: shape, slide: deck.slides[0], presentation: deck))
            #expect(reopened.cells.first?.value == value)
        }
    }

    @Test(arguments: ["docx", "xlsx", "pptx"])
    func objectPreview(_ type: String) throws {
        var deck = Presentation.blank
        let path = "ppt/embeddings/document.\(type)"
        let imagePath = "ppt/media/old.png"
        let previous = Data([17, 18, 19])
        deck.addedParts[imagePath] = previous
        deck.addedContentTypes[imagePath] = "image/png"
        switch type {
        case "xlsx":
            let (sample, book) = try presentation(sharedStrings: true)
            deck.addedParts[path] = sample.data(at: book)
        case "pptx":
            var nested = Presentation.blank
            var title = SlideShape(shapeID: 77, name: "Label", kind: .shape, frame: EMURect(points: CGRect(x: 10, y: 10, width: 300, height: 60)))
            title.text = TextBody(paragraphs: [Paragraph(runs: [TextRun(text: "Original")])])
            nested.slides[0].shapes = [title]
            nested.slides[0].isModified = true
            deck.addedParts[path] = try PPTXWriter.data(from: nested)
        default:
            let doc = "<document><body><p><r><t>Original</t></r></p></body></document>"
            deck.addedParts[path] = try ZipArchive.archive(entries: [("word/document.xml", Data(doc.utf8))])
        }
        deck.addedContentTypes[path] = "application/octet-stream"
        deck.slides[0].relationships += [
            Relationship(id: "rId70", type: relationshipBase + "/package", target: "../embeddings/document.\(type)"),
            Relationship(id: "rId71", type: relationshipBase + "/image", target: "../media/old.png")
        ]
        func object(_ id: Int, icon: Bool) -> SlideShape {
            var shape = SlideShape(shapeID: id, name: "Document", kind: .picture(.init(imagePath: imagePath)),
                                   frame: EMURect(points: CGRect(x: 0, y: 0, width: 400, height: 300)))
            shape.source = """
            <p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id="\(id)" name="Document"/><p:cNvGraphicFramePr/><p:nvPr/></p:nvGraphicFramePr>\
            <p:xfrm><a:off x="0" y="0"/><a:ext cx="5080000" cy="3810000"/></p:xfrm>\
            <a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/presentationml/2006/ole">\
            <p:oleObj r:id="rId70" showAsIcon="\(icon ? 1 : 0)"><p:embed/><p:pic><p:nvPicPr><p:cNvPr id="\(id + 10)" name="Preview"/>\
            <p:cNvPicPr/><p:nvPr/></p:nvPicPr><p:blipFill><a:blip r:embed="rId71"/><a:stretch><a:fillRect/></a:stretch></p:blipFill>\
            <p:spPr/></p:pic></p:oleObj></a:graphicData></a:graphic></p:graphicFrame>
            """
            return shape
        }
        deck.slides[0].shapes = [object(51, icon: false), object(52, icon: true)]
        let book = try #require(EmbeddedWorkbook(shape: deck.slides[0].shapes[0], slide: deck.slides[0], presentation: deck))
        let target = try #require(book.cells.first { type != "xlsx" || $0.address == "F1" })
        var changes = [target.id: "North & West"]
        if type == "xlsx" {
            let amount = try #require(book.cells.first { $0.address == "F2" })
            changes[amount.id] = "38"
        }
        let scene = try #require(book.preview(after: changes, in: deck))
        #expect(scene.slides[0].shapes.contains { $0.text?.plainText.contains("North & West") == true })
        if type == "xlsx" {
            #expect(scene.slides[0].shapes.contains { $0.text?.plainText == "380" })
            #expect(!scene.slides[0].shapes.contains { $0.text?.plainText == "=F2*10" })
        }
        #if canImport(CoreText)
        let png: Data? = nil
        #else
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=")
        #endif
        #expect(book.applying(changes, to: &deck, preview: png))
        let saved = try reread(deck)
        let slide = saved.slides[0]
        guard case .picture(let picture) = slide.shapes.first?.kind, case .picture(let icon) = slide.shapes.last?.kind else {
            Issue.record("Preview missing")
            return
        }
        let newPath = try #require(picture.imagePath)
        #expect(newPath != imagePath)
        #expect(saved.data(at: newPath)?.starts(with: [137, 80, 78, 71]) == true)
        #expect(icon.imagePath == imagePath)
        #expect(saved.data(at: imagePath) == previous)
        let reopened = try #require(EmbeddedWorkbook(shape: slide.shapes[0], slide: slide, presentation: saved))
        #expect(reopened.cells[target.id].value == "North & West")
    }

    private let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    private let relationshipBase = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

    private func reread(_ presentation: Presentation) throws -> Presentation {
        try PPTXReader.presentation(from: PPTXWriter.data(from: presentation))
    }

    private func chart(in presentation: Presentation) throws -> Chart {
        guard case .chart(let chart?) = try #require(presentation.slides[0].shapes.last).kind else {
            throw Failure("Expected a chart")
        }
        return chart
    }

    struct Failure: Error {
        var message: String
        init(_ message: String) { self.message = message }
    }

    /// A workbook as PowerPoint might keep one: the first series in column F
    /// with a formula in one of its cells, a helper column of formulas in B, a
    /// table over the data, a calculation chain and a second sheet.
    private func workbook(for chart: Chart, sharedStrings: Bool) throws -> Data {
        var strings: [String] = []
        func text(_ reference: String, _ value: String) -> String {
            guard sharedStrings else { return "<c r=\"\(reference)\" t=\"inlineStr\"><is><t>\(XMLLite.escape(value))</t></is></c>" }
            strings.append(value)
            return "<c r=\"\(reference)\" t=\"s\"><v>\(strings.count - 1)</v></c>"
        }
        let series = chart.allSeries
        var rows = ["<row r=\"1\" spans=\"1:6\">" + text("A1", " ") + text("B1", "Helper") + text("C1", series[1].name)
            + text("D1", series[2].name) + text("F1", series[0].name) + "</row>"]
        for (index, category) in chart.categories.enumerated() {
            let row = index + 2
            let first = series[0].values[index] ?? 0
            let value = row == 3 ? "<c r=\"F3\" s=\"1\"><f>1+1.5</f><v>\(Chart.number(first))</v></c>"
                : "<c r=\"F\(row)\" s=\"1\"><v>\(Chart.number(first))</v></c>"
            rows.append("<row r=\"\(row)\">" + text("A\(row)", category) + "<c r=\"B\(row)\"><f>F\(row)*10</f><v>\(Chart.number(first * 10))</v></c>"
                + "<c r=\"C\(row)\"><v>\(Chart.number(series[1].values[index] ?? 0))</v></c>"
                + "<c r=\"D\(row)\"><v>\(Chart.number(series[2].values[index] ?? 0))</v></c>" + value + "</row>")
        }
        let last = chart.categories.count + 1
        let sharedStringsXML = "<sst xmlns=\"\(main)\" count=\"\(strings.count)\" uniqueCount=\"\(strings.count)\">"
            + strings.map { "<si><t>\(XMLLite.escape($0))</t></si>" }.joined() + "</sst>"
        let chain = "<calcChain xmlns=\"\(main)\">" + (2...last).map { "<c r=\"B\($0)\" i=\"1\"/>" }.joined() + "<c r=\"F3\"/></calcChain>"
        var parts: [(path: String, data: String)] = [
            ("[Content_Types].xml", """
                <Types xmlns="\(OOXML.contentTypesNS)"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>\
                <Default Extension="xml" ContentType="application/xml"/>\
                <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>\
                <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>\
                <Override PartName="/xl/worksheets/sheet2.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>\
                <Override PartName="/xl/tables/table1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.table+xml"/>\
                <Override PartName="/xl/calcChain.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.calcChain+xml"/>\
                <Override PartName="/xl/sharedStrings.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml"/></Types>
                """),
            ("_rels/.rels", """
                <Relationships xmlns="\(OOXML.packageRelationships)"><Relationship Id="rId1" \
                Type="\(OOXML.RelationshipType.officeDocument)" Target="xl/workbook.xml"/></Relationships>
                """),
            ("xl/workbook.xml", """
                <workbook xmlns="\(main)" xmlns:r="\(OOXML.relationshipsNS)"><sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/>\
                <sheet name="Notes" sheetId="2" r:id="rId2"/></sheets><calcPr calcId="191029"/></workbook>
                """),
            ("xl/_rels/workbook.xml.rels", """
                <Relationships xmlns="\(OOXML.packageRelationships)">\
                <Relationship Id="rId1" Type="\(relationshipBase)/worksheet" Target="worksheets/sheet1.xml"/>\
                <Relationship Id="rId2" Type="\(relationshipBase)/worksheet" Target="worksheets/sheet2.xml"/>\
                <Relationship Id="rId3" Type="\(relationshipBase)/calcChain" Target="calcChain.xml"/>\
                \(sharedStrings ? "<Relationship Id=\"rId4\" Type=\"\(relationshipBase)/sharedStrings\" Target=\"sharedStrings.xml\"/>" : "")\
                </Relationships>
                """),
            ("xl/worksheets/sheet1.xml", """
                <worksheet xmlns="\(main)" xmlns:r="\(OOXML.relationshipsNS)"><dimension ref="A1:F\(last)"/><sheetData>\(rows.joined())</sheetData>\
                <tableParts count="1"><tablePart r:id="rId1"/></tableParts></worksheet>
                """),
            ("xl/worksheets/_rels/sheet1.xml.rels", """
                <Relationships xmlns="\(OOXML.packageRelationships)">\
                <Relationship Id="rId1" Type="\(relationshipBase)/table" Target="../tables/table1.xml"/></Relationships>
                """),
            ("xl/tables/table1.xml", """
                <table xmlns="\(main)" id="1" name="Table1" displayName="Table1" ref="A1:F\(last)" totalsRowShown="0">\
                <tableColumns count="6"><tableColumn id="1" name=" "/><tableColumn id="2" name="Helper"/>\
                <tableColumn id="3" name="\(XMLLite.escape(series[1].name))"/><tableColumn id="4" name="\(XMLLite.escape(series[2].name))"/>\
                <tableColumn id="5" name="Spare"/><tableColumn id="6" name="\(XMLLite.escape(series[0].name))"/></tableColumns></table>
                """),
            ("xl/worksheets/sheet2.xml", """
                <worksheet xmlns="\(main)"><sheetData><row r="1"><c r="A1" t="inlineStr"><is><t>Keep me</t></is></c>\
                <c r="B1"><f>SUM(Sheet1!C2:C\(last))</f><v>0</v></c></row></sheetData></worksheet>
                """),
            ("xl/calcChain.xml", chain),
        ]
        if sharedStrings { parts.append(("xl/sharedStrings.xml", sharedStringsXML)) }
        return try ZipArchive.archive(entries: parts.map { ($0.path, Data((PackagePath.declaration + $0.data).utf8)) })
    }

    /// A chart PowerPoint saved, whose first series reads column F of a workbook with more in it than the chart shows.
    private func presentation(sharedStrings: Bool) throws -> (Presentation, workbook: String) {
        var presentation = Presentation.blank
        let state = EditorState()
        state.selectSlide(presentation.slides[0].id)
        state.insertChart(.column, in: &presentation)
        let chart = try chart(in: presentation)
        let part = String(decoding: try #require(presentation.data(at: chart.path)), as: UTF8.self)
        presentation.addedParts[chart.path] = Data(part.replacingOccurrences(of: "$B$", with: "$F$").utf8)
        let path = try #require(ChartWriter.workbookPath(of: chart, in: presentation))
        presentation.addedParts[path] = try workbook(for: chart, sharedStrings: sharedStrings)
        return (try reread(presentation), path)
    }

    private func edit(_ presentation: inout Presentation, _ change: (inout Chart) -> Void) throws {
        let state = EditorState()
        state.selectSlide(presentation.slides[0].id)
        state.selectedShapeID = presentation.slides[0].shapes.last?.id
        state.updateChart(in: &presentation, change)
        presentation = try reread(presentation)
    }

    @Test(arguments: [false, true])
    func editWorkbook(sharedStrings: Bool) throws {
        var (deck, _) = try presentation(sharedStrings: sharedStrings)
        func read(_ deck: Presentation) throws -> EmbeddedWorkbook {
            let shape = try #require(deck.slides[0].shapes.last)
            return try #require(EmbeddedWorkbook(shape: shape, slide: deck.slides[0], presentation: deck))
        }
        let book = try read(deck)
        let number = try #require(book.cells.first { $0.address == "F2" })
        let title = try #require(book.cells.first { $0.address == "F1" })
        let formula = try #require(book.cells.first { $0.address == "B2" })
        #expect(formula.acceptsFormula)
        #expect(!book.applying([formula.id: "=B2+1"], to: &deck))
        #expect(!book.applying([number.id: "NaN"], to: &deck))
        #expect(book.applying([number.id: "28", title.id: "Forecast"], to: &deck))
        let saved = try reread(deck)
        let rereadBook = try read(saved)
        #expect(rereadBook.cells[number.id].value == "28")
        #expect(rereadBook.cells[formula.id].value == "=F2*10")
        #expect(rereadBook.cells[formula.id].displayValue == "280  (=F2*10)")
        let result = try chart(in: saved)
        #expect(result.allSeries[0].name == "Forecast")
        #expect(result.allSeries[0].values[0] == 28)
    }

    @Test(arguments: [false, true])
    func crossSheetLookups(sharedStrings: Bool) throws {
        var (deck, path) = try presentation(sharedStrings: sharedStrings)
        func apply(_ values: [String: String]) throws -> Bool {
            let shape = try #require(deck.slides[0].shapes.last)
            let book = try #require(EmbeddedWorkbook(shape: shape, slide: deck.slides[0], presentation: deck))
            var edits: [Int: String] = [:]
            for cell in book.cells {
                if let text = values[cell.sheet + "!" + cell.address] { edits[cell.id] = text }
            }
            try #require(edits.count == values.count)
            return book.applying(edits, to: &deck)
        }
        let values = [
            "Sheet1!A2": "North", "Sheet1!A3": "South", "Sheet1!A4": "Southwest",
            "Sheet1!C2": "30", "Sheet1!C3": "20", "Sheet1!C4": "10",
            "Sheet1!D2": "5", "Sheet1!D3": "8", "Sheet1!D4": "13",
            "Notes!B1": #"=VLOOKUP("so?th*",'Sheet1'!$A$2:$D$4,4,FALSE)"#,
            "Sheet1!F2": #"=Notes!B1+MATCH(21,C2:C4,-1)"#,
            "Sheet1!F3": #"=INDEX(D2:D4,MATCH("southwest",A2:A4,0))"#,
            "Sheet1!F4": #"=IFERROR(HLOOKUP(77,C2:D4,2,0),42)"#,
        ]
        try #require(try apply(values))
        deck = try reread(deck)
        #expect(try chart(in: deck).allSeries[0].values.prefix(3) == [9, 13, 42])
        try #require(try apply(["Sheet1!D3": "16", "Sheet1!D4": "26", "Sheet1!D2": "77"]))
        deck = try reread(deck)
        #expect(try chart(in: deck).allSeries[0].values.prefix(3) == [17, 26, 16])
        let entries = try ZipArchive.entries(in: #require(deck.data(at: path)))
        #expect(try cell("B1", in: entries["xl/worksheets/sheet2.xml"]).firstChild(named: "v")?.text == "16")
        #expect(try cell("B2", in: entries["xl/worksheets/sheet1.xml"]).firstChild(named: "v")?.text == "170")
        let before = deck.data(at: path)
        for formula in ["=INDEX(F2:F4,1)", "=VLOOKUP(12,Missing!A1:B2,2)", "=MATCH(1,C2:D4,0)", "=INDEX(D2:D4,1+)"] {
            #expect(try !apply(["Sheet1!F2": formula, "Sheet1!D4": "42"]))
            #expect(deck.data(at: path) == before)
        }
    }

    @Test(arguments: [false, true])
    func linkedLabels(sharedStrings: Bool) throws {
        var (deck, path) = try presentation(sharedStrings: sharedStrings)
        func edit(_ changes: [String: String]) throws {
            let shape = try #require(deck.slides[0].shapes.last)
            let book = try #require(EmbeddedWorkbook(shape: shape, slide: deck.slides[0], presentation: deck))
            #expect(book.cells.first { $0.address == "F1" }?.acceptsFormula == false)
            var edits: [Int: String] = [:]
            for cell in book.cells {
                if let text = changes[cell.sheet + "!" + cell.address] {
                    #expect(cell.acceptsFormula)
                    edits[cell.id] = text
                }
            }
            try #require(edits.count == changes.count)
            try #require(book.applying(edits, to: &deck))
            deck = try reread(deck)
        }
        try edit([
            "Notes!A1": "  East   Coast ", "Sheet1!C2": "5",
            "Sheet1!A2": #"=UPPER(TRIM(Notes!A1))&" "&C2+1"#,
            "Sheet1!A3": #"=IF(C2>5,"High","Low")"#,
            "Sheet1!A4": #"=IFERROR(VLOOKUP("absent",Notes!A1:B1,2,FALSE),LOWER(A3))"#,
            "Sheet1!F2": "=LEN(A3)",
        ])
        #expect(try chart(in: deck).categories.prefix(3) == ["EAST COAST 6", "Low", "low"])
        #expect(try chart(in: deck).allSeries[0].values[0] == 3)
        try edit(["Notes!A1": "'=west", "Sheet1!C2": "7"])
        #expect(try chart(in: deck).categories.prefix(3) == ["=WEST 8", "High", "high"])
        #expect(try chart(in: deck).allSeries[0].values[0] == 4)
        try edit(["Sheet1!A3": #"=CONCATENATE("Zone ",INDEX(Notes!A1:A1,1))"#])
        #expect(try chart(in: deck).categories.prefix(3) == ["=WEST 8", "Zone =west", "zone =west"])
        let entries = try ZipArchive.entries(in: #require(deck.data(at: path)))
        let label = try cell("A3", in: entries["xl/worksheets/sheet1.xml"])
        #expect(label.attribute("t") == "str")
        #expect(label.firstChild(named: "v")?.text == "Zone =west")
        #expect(label.firstChild(named: "f")?.text == #"CONCATENATE("Zone ",INDEX(Notes!A1:A1,1))"#)
    }

    @Test func authorFormulas() throws {
        var (deck, path) = try presentation(sharedStrings: true)
        func read(_ deck: Presentation) throws -> EmbeddedWorkbook {
            let shape = try #require(deck.slides[0].shapes.last)
            return try #require(EmbeddedWorkbook(shape: shape, slide: deck.slides[0], presentation: deck))
        }
        var book = try read(deck)
        let id = try #require(book.cells.first { $0.address == "F2" }?.id)
        let other = try #require(book.cells.first { $0.address == "F3" }?.id)
        let original = deck.data(at: path)
        for invalid in ["=", "=F2*3", "=SUM(F2:F4)", "=5+(", "=Missing!A1", "=IF(1,5,UNKNOWN(A1))",
                        "=IFERROR(7,1+)", "=[outside.xlsx]Sheet1!A1", "=IF(1,6,Missing!F1)"] {
            #expect(!book.applying([id: invalid, other: "15"], to: &deck), "Accepted \(invalid)")
            #expect(deck.data(at: path) == original)
        }
        #expect(!book.applying([id: "=F3", other: "=F2"], to: &deck))
        try #require(book.applying([id: "=IFERROR(12/0,21)", other: "=SUM(F2,2)*2"], to: &deck))
        deck = try reread(deck)
        let parts = try ZipArchive.entries(in: #require(deck.data(at: path)))
        #expect(parts["xl/calcChain.xml"] == nil)
        let sheet = parts["xl/worksheets/sheet1.xml"]
        #expect(try cell("F2", in: sheet).firstChild(named: "f")?.text == "IFERROR(12/0,21)")
        #expect(try cell("B3", in: sheet).firstChild(named: "v")?.text == "460")
        #expect(try chart(in: deck).allSeries[0].values.prefix(2) == [21, 46])
        book = try read(deck)
        #expect(book.cells[id].cachedResult == "21")
        try #require(book.applying([id: "=1/0"], to: &deck))
        book = try read(deck)
        #expect(book.cells[id].cachedResult == "#DIV/0!")
        #expect(book.cells[id].acceptsFormula)
        try #require(book.applying([id: "10"], to: &deck))
        deck = try reread(deck)
        #expect(try chart(in: deck).allSeries[0].values.prefix(2) == [10, 24])
    }

    @Test func protectedFormulaCells() throws {
        var (deck, path) = try presentation(sharedStrings: false)
        var parts = try ZipArchive.orderedEntries(in: #require(deck.data(at: path)))
        for (sheet, replacement) in [
            ("sheet1", ("<f>1+1.5</f>", #"<f t="array" ref="F3:F4">C3:C4*2</f>"#)),
            ("sheet2", ("</sheetData>", #"</sheetData><sheetProtection sheet="1"/>"#))
        ] {
            let index = try #require(parts.firstIndex { $0.path == "xl/worksheets/\(sheet).xml" })
            let xml = String(decoding: parts[index].data, as: UTF8.self)
            parts[index].data = Data(xml.replacingOccurrences(of: replacement.0, with: replacement.1).utf8)
        }
        deck.addedParts[path] = try ZipArchive.archive(entries: parts)
        let shape = try #require(deck.slides[0].shapes.last)
        let book = try #require(EmbeddedWorkbook(shape: shape, slide: deck.slides[0], presentation: deck))
        let locked = book.cells.filter { $0.sheet == "Notes" || ["F3", "F4"].contains($0.address) }
        #expect(locked.count == 4)
        for cell in locked {
            #expect(cell.readOnly)
            #expect(!book.applying([cell.id: "=10"], to: &deck))
        }
    }

    @Test func defaultWorkbookStyle() throws {
        let (deck, _) = try presentation(sharedStrings: false)
        let data = try #require(ChartWriter.workbook(for: chart(in: deck)))
        let styles = try XMLLite.parse(#require(ZipArchive.entries(in: data)["xl/styles.xml"]))
        let normal = try #require(styles.firstDescendant(atPath: "cellStyles/cellStyle"))
        #expect(normal.attribute("name") == "Normal")
        #expect(normal.attribute("xfId") == "0")
        #expect(normal.attribute("builtinId") == "0")
    }

    @Test(arguments: [false, true])
    func sharedConditionalSeries(sharedStrings: Bool) throws {
        var (deck, path) = try presentation(sharedStrings: sharedStrings)
        var parts = try ZipArchive.orderedEntries(in: #require(deck.data(at: path)))
        let index = try #require(parts.firstIndex { $0.path == "xl/worksheets/sheet1.xml" })
        let xml = String(decoding: parts[index].data, as: UTF8.self)
        let more = """
            <c r="G2"><f>SUMIF(A2:A4,"north",C2:C4)</f><v>0</v></c>\
            <c r="H2"><f>COUNTIF(C2:C4,"&gt;="&amp;C2)</f><v>0</v></c>\
            <c r="I2"><f>AVERAGEIF(C2:C4,"&gt;0")</f><v>0</v></c>\
            <c r="J2"><f>IFERROR(C2/(C3-20),C4+3)</f><v>0</v></c>\
            <c r="K2"><f>IF(A2="North",C2,1/0)</f><v>0</v></c>\
            <c r="L2"><f>SUMIFS(C2:C4,A2:A4,A2,C2:C4,"&lt;20")</f><v>0</v></c>\
            <c r="M2"><f>COUNTIFS(A2:A4,"North",C2:C4,"&gt;=10")</f><v>0</v></c>\
            <c r="N2"><f>AVERAGEIFS(C2:C4,A2:A4,"North",C2:C4,"&gt;0")</f><v>0</v></c>\
            <c r="O2"><f t="shared" ref="O2:P2" si="9">C2+$C2+C$2+$C$2</f></c>\
            <c r="P2"><f t="shared" si="9"/></c>\
            <c r="Q2"><f>COUNTIF(A2:A4,"n*r?h")</f></c>\
            <c r="R2"><f>SUMIF(A2:A4,"&lt;&gt;*ST",C2:C4)</f></c>\
            <c r="S2"><f>COUNTIF(A2:A4,"~*")</f></c>\
            <c r="T2"><f>C2*0.01+0.2</f></c>
            """
        let master = #"<f t="shared" ref="F3:F4" si="1">IF($C3&gt;0,SUM($C$2:C3),IFERROR(1/0,7))</f>"#
        parts[index].data = Data(xml.replacingOccurrences(of: "</row><row r=\"3\">", with: more + "</row><row r=\"3\">")
            .replacingOccurrences(of: "<f>1+1.5</f>", with: master)
            .replacingOccurrences(of: #"<c r="F4" s="1">"#, with: #"<c r="F4" s="1"><f t="shared" si="1"/>"#).utf8)
        deck.addedParts[path] = try ZipArchive.archive(entries: parts)
        let shape = try #require(deck.slides[0].shapes.last)
        let book = try #require(EmbeddedWorkbook(shape: shape, slide: deck.slides[0], presentation: deck))
        var changes: [Int: String] = [:]
        let inputs = ["A2": "North", "A3": "NORTH", "A4": "West", "C2": "10", "C3": "20", "C4": "0", "D2": "15"]
        for cell in book.cells where cell.sheet == "Sheet1" {
            if let value = inputs[cell.address] { changes[cell.id] = value }
            if cell.address == "F4" {
                #expect(cell.acceptsFormula)
                #expect(cell.value == "=IF($C4>0,SUM($C$2:C4),IFERROR(1/0,7))")
            }
            if cell.address == "P2" { #expect(cell.value == "=D2+$C2+D$2+$C$2") }
        }
        try #require(changes.count == inputs.count)
        try #require(book.applying(changes, to: &deck))
        let saved = try reread(deck)
        let entries = try ZipArchive.entries(in: #require(saved.data(at: path)))
        let sheet = entries["xl/worksheets/sheet1.xml"]
        let expected = ["F3": 30, "F4": 7, "G2": 30, "H2": 2, "I2": 15, "J2": 3, "K2": 10,
                        "L2": 10, "M2": 2, "N2": 15, "O2": 40, "P2": 50, "B3": 300, "B4": 70, "Q2": 2, "R2": 30, "S2": 0]
        for (address, value) in expected {
            let cached = try cell(address, in: sheet).firstChild(named: "v")?.text
            #expect(cached == String(value), "Wrong result at \(address)")
        }
        let savedShape = try #require(saved.slides[0].shapes.last)
        let edited = try #require(EmbeddedWorkbook(shape: savedShape, slide: saved.slides[0], presentation: saved))
        #expect(edited.cells.first { $0.address == "T2" }?.displayValue == "0.3  (=C2*0.01+0.2)")
        #expect(try cell("F4", in: sheet).firstChild(named: "f")?.attribute("si") == "1")
        let series = try chart(in: saved).allSeries[0]
        #expect(series.values[1] == 30)
        #expect(series.values[2] == 7)
        var detached = saved
        let target = try #require(edited.cells.first { $0.address == "F4" })
        try #require(edited.applying([target.id: "=F3+2"], to: &detached))
        let final = try reread(detached)
        #expect(try chart(in: final).allSeries[0].values[2] == 32)
        let updated = try ZipArchive.entries(in: #require(final.data(at: path)))["xl/worksheets/sheet1.xml"]
        #expect(try cell("F3", in: updated).firstChild(named: "f")?.attribute("si") == nil)
        #expect(try cell("P2", in: updated).firstChild(named: "f")?.attribute("si") == "9")
    }

    @Test func dependentCells() throws {
        var (deck, path) = try presentation(sharedStrings: false)
        var parts = try ZipArchive.orderedEntries(in: #require(deck.data(at: path)))
        let index = try #require(parts.firstIndex { $0.path == "xl/worksheets/sheet1.xml" })
        let xml = String(decoding: parts[index].data, as: UTF8.self)
        let more = """
            <c r="G2"><f>ROUND(AVERAGE($F$2:F3)*2,1)</f></c>\
            <c r="H2"><f>SUM('Sheet1'!B2,G2,10%)</f><v>0</v></c>\
            <c r="I2"><f>F2/(F2-28)</f><v>3</v></c>\
            <c r="J2"><f>J2+F2</f><v>12</v></c>\
            <c r="K2"><f>UNSUPPORTED(F2)</f><v>14</v></c>\
            <c r="L2"><f>F2+2*3^2</f><v>1</v></c>
            """
        parts[index].data = Data(xml.replacingOccurrences(of: "<row r=\"2\">", with: "<row r=\"2\">" + more)
            .replacingOccurrences(of: "<f>1+1.5</f>", with: "<f>F2/2</f>").utf8)
        deck.addedParts[path] = try ZipArchive.archive(entries: parts)
        var direct = deck
        try edit(&direct) { $0.plots[0].series[0].values[0] = 30 }
        #expect(try chart(in: direct).allSeries[0].values[1] == 15)
        let shape = try #require(deck.slides[0].shapes.last)
        let book = try #require(EmbeddedWorkbook(shape: shape, slide: deck.slides[0], presentation: deck))
        let number = try #require(book.cells.first { $0.address == "F2" })
        let other = try #require(book.cells.first { $0.address == "C2" })
        #expect(book.applying([number.id: "28", other.id: "52"], to: &deck))
        let saved = try reread(deck)
        let entries = try ZipArchive.entries(in: #require(saved.data(at: path)))
        let sheet = entries["xl/worksheets/sheet1.xml"]
        func cached(_ address: String) throws -> Double? {
            try cell(address, in: sheet).firstChild(named: "v").flatMap { Double($0.text) }
        }
        #expect(try cached("B2") == 280)
        #expect(try cached("B3") == 140)
        #expect(try cached("G2") == 42)
        #expect(try cached("H2") == 322.1)
        #expect(try cached("J2") == 12)
        #expect(try cached("K2") == 14)
        #expect(try cached("L2") == 46)
        #expect(try cell("I2", in: sheet).attribute("t") == "e")
        #expect(try cell("I2", in: sheet).firstChild(named: "v")?.text == "#DIV/0!")
        #expect(try cell("F3", in: sheet).firstChild(named: "f")?.text == "F2/2")
        let result = try chart(in: saved)
        #expect(result.allSeries[0].values[1] == 14)
        let total = result.allSeries[1].values.compactMap { $0 }.reduce(0, +)
        let otherSheet = try cell("B1", in: entries["xl/worksheets/sheet2.xml"])
        #expect(otherSheet.firstChild(named: "v").flatMap { Double($0.text) } == total)
    }

    private func cell(_ reference: String, in sheet: Data?) throws -> XMLElement {
        let root = try XMLLite.parse(try #require(sheet))
        let cells = root.firstChild(named: "sheetData")?.children(named: "row").flatMap { $0.children(named: "c") } ?? []
        return try #require(cells.first { $0.attribute("r") == reference })
    }

    @Test("Editing a value patches only its cell, keeping other sheets, formulas, tables and the series' references",
          arguments: [true, false])
    func patchesCells(sharedStrings: Bool) throws {
        var (presentation, path) = try presentation(sharedStrings: sharedStrings)
        try edit(&presentation) { chart in
            chart.plots[0].series[0].values[1] = 7
            chart.plots[0].series[1].name = "Renamed"
        }

        let chart = try chart(in: presentation)
        #expect(chart.allSeries[0].values[1] == 7)
        #expect(chart.allSeries[1].name == "Renamed")
        let part = String(decoding: try #require(presentation.data(at: chart.path)), as: UTF8.self)
        #expect(part.contains("<c:f>Sheet1!$F$2:$F$5</c:f>"))
        #expect(part.contains("<c:f>Sheet1!$F$1</c:f>"))
        #expect(part.contains("<c:f>Sheet1!$C$1</c:f>"))
        #expect(!part.contains("Sheet1!$B$"))

        let entries = try ZipArchive.entries(in: try #require(presentation.data(at: path)))
        let sheet = entries["xl/worksheets/sheet1.xml"]
        let edited = try cell("F3", in: sheet)
        #expect(edited.firstChild(named: "f") == nil)
        #expect(edited.firstChild(named: "v")?.text == "7")
        #expect(edited.attribute("s") == "1")
        #expect(edited.attribute("t") == nil)
        #expect(try cell("B2", in: sheet).firstChild(named: "f")?.text == "F2*10")
        #expect(try cell("F2", in: sheet).firstChild(named: "v")?.text == "4.3")

        let name = try cell("C1", in: sheet)
        if sharedStrings {
            #expect(name.attribute("t") == "s")
            let strings = try XMLLite.parse(try #require(entries["xl/sharedStrings.xml"])).children(named: "si")
            let index = try #require(name.firstChild(named: "v").flatMap { Int($0.text) })
            #expect(strings[index].firstChild(named: "t")?.text == "Renamed")
            #expect(try cell("A1", in: sheet).attribute("t") == "s")
        } else {
            #expect(name.attribute("t") == "inlineStr")
            #expect(name.firstDescendant(atPath: "is/t")?.text == "Renamed")
        }
        let table = String(decoding: try #require(entries["xl/tables/table1.xml"]), as: UTF8.self)
        #expect(table.contains("name=\"Renamed\""))

        let notes = String(decoding: try #require(entries["xl/worksheets/sheet2.xml"]), as: UTF8.self)
        #expect(notes.contains("Keep me"))
        #expect(notes.contains("SUM(Sheet1!C2:C5)"))
        let workbook = String(decoding: try #require(entries["xl/workbook.xml"]), as: UTF8.self)
        #expect(workbook.contains("name=\"Notes\""))
        #expect(workbook.contains("fullCalcOnLoad=\"1\""))
        #expect(entries["xl/calcChain.xml"] == nil)
        let types = String(decoding: try #require(entries["[Content_Types].xml"]), as: UTF8.self)
        #expect(!types.contains("calcChain"))
    }

    @Test("A chart whose data changed shape gets a workbook of its own, with references to match")
    func rebuildsWhenShapeChanges() throws {
        var (presentation, path) = try presentation(sharedStrings: true)
        try edit(&presentation) { chart in
            chart.categories.append("Extra")
            for index in chart.plots[0].series.indices { chart.plots[0].series[index].values.append(1) }
        }
        let chart = try chart(in: presentation)
        let part = String(decoding: try #require(presentation.data(at: chart.path)), as: UTF8.self)
        #expect(part.contains("<c:f>Sheet1!$B$2:$B$6</c:f>"))
        let entries = try ZipArchive.entries(in: try #require(presentation.data(at: path)))
        #expect(try cell("B6", in: entries["xl/worksheets/sheet1.xml"]).firstChild(named: "v")?.text == "1")
    }

    @Test("Editing only the title leaves the workbook as it was")
    func untouchedWorkbook() throws {
        var (presentation, path) = try presentation(sharedStrings: true)
        let before = presentation.data(at: path)
        try edit(&presentation) { $0.title = "New title" }
        #expect(presentation.data(at: path) == before)
    }

    @Test("Hiding a slide preserves the chart and its workbook byte for byte")
    func hiddenChart() throws {
        var (original, workbook) = try presentation(sharedStrings: true)
        EditorState().toggleHidden(original.slides[0].id, in: &original)
        let copy = try reread(original)
        #expect(copy.slides[0].isHidden)
        for path in [try chart(in: original).path, workbook] {
            let before = try #require(original.data(at: path))
            #expect(copy.data(at: path) == before)
        }
    }
}
