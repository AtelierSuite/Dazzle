@testable import Dazzle
@testable import DazzleEngine
import Foundation
import Testing

/// SmartArt saved without a drawing of itself, as other apps and older
/// files leave it, laid out from its data.
@Suite("SmartArt layout")
struct SmartArtLayoutTests {
    @Test @MainActor func author() throws {
        for kind in DiagramOutline.Layout.allCases {
            var deck = Presentation.blank
            let editor = EditorState()
            editor.selectedSlideID = deck.slides[0].id
            var outline = DiagramOutline(layout: kind, text: "North & West\n  <Team>\nEast")
            editor.setDiagram(outline, in: &deck)
            #expect(editor.selectedDiagram(in: deck) == outline)
            var saved = try PPTXReader.presentation(from: PPTXWriter.data(from: deck))
            editor.selectedSlideID = saved.slides[0].id
            editor.selectedShapeID = saved.slides[0].shapes.last?.id
            #expect(editor.selectedDiagram(in: saved) == outline)
            outline.text = "A\nB\nC"
            editor.setDiagram(outline, in: &saved)
            let external = try PPTXReader.presentation(from: PPTXWriter.data(from: saved))
            #expect(external.slides[0].shapes.count == saved.slides[0].shapes.count)
            let shape = try #require(external.slides[0].shapes.last)
            #expect(DiagramOutline(shape: shape, slide: external.slides[0], presentation: external) == outline)
        }
    }

    private static let diagramNamespace = "http://schemas.openxmlformats.org/drawingml/2006/diagram"
    private static let frame = EMURect(x: 838_200, y: 1_143_000, width: 10_515_600, height: 5_257_800)

    /// A point's text and the points below it.
    private struct Point {
        var text: String
        var children: [Point] = []
    }

    private static func dataModel(_ layout: String, _ points: [Point], drawing: Bool = false, ownFill: String? = nil) -> String {
        var id = 0
        var elements = [
            #"<dgm:pt modelId="{doc}" type="doc"><dgm:prSet loTypeId="urn:microsoft.com/office/officeart/2005/8/layout/\#(layout)"/>"#
                + "<dgm:spPr/><dgm:t><a:bodyPr/><a:lstStyle/><a:p><a:endParaRPr lang=\"en-US\"/></a:p></dgm:t></dgm:pt>",
        ]
        var connections: [String] = []
        func add(_ points: [Point], under parent: String) {
            for (order, point) in points.enumerated() {
                id += 1
                let me = "{n\(id)}"
                let fill = id == 1 ? ownFill.map { "<a:solidFill><a:srgbClr val=\"\($0)\"/></a:solidFill>" } ?? "" : ""
                elements.append(
                    "<dgm:pt modelId=\"\(me)\"><dgm:prSet/><dgm:spPr>\(fill)</dgm:spPr><dgm:t><a:bodyPr/><a:lstStyle/><a:p><a:r>"
                        + "<a:rPr lang=\"en-US\"/><a:t>\(point.text)</a:t></a:r></a:p></dgm:t></dgm:pt>"
                )
                elements.append("<dgm:pt modelId=\"{p\(id)}\" type=\"parTrans\" cxnId=\"{c\(id)}\"><dgm:prSet/><dgm:spPr/></dgm:pt>")
                elements.append("<dgm:pt modelId=\"{s\(id)}\" type=\"sibTrans\" cxnId=\"{c\(id)}\"><dgm:prSet/><dgm:spPr/></dgm:pt>")
                // Presentation points and their connections are the layout's, and are not content.
                elements.append("<dgm:pt modelId=\"{pres\(id)}\" type=\"pres\"><dgm:prSet presAssocID=\"\(me)\" presName=\"node\"/><dgm:spPr/></dgm:pt>")
                connections.append(
                    "<dgm:cxn modelId=\"{c\(id)}\" srcId=\"\(parent)\" destId=\"\(me)\" srcOrd=\"\(order)\" destOrd=\"0\" "
                        + "parTransId=\"{p\(id)}\" sibTransId=\"{s\(id)}\"/>"
                )
                connections.append("<dgm:cxn modelId=\"{x\(id)}\" type=\"presOf\" srcId=\"\(me)\" destId=\"{pres\(id)}\" srcOrd=\"0\" destOrd=\"0\"/>")
                add(point.children, under: me)
            }
        }
        add(points, under: "{doc}")
        let ext = drawing
            ? "<dgm:extLst><a:ext uri=\"http://schemas.microsoft.com/office/drawing/2008/diagram\"><dsp:dataModelExt "
                + "xmlns:dsp=\"http://schemas.microsoft.com/office/drawing/2008/diagram\" relId=\"rIdDr\"/></a:ext></dgm:extLst>"
            : ""
        return "<dgm:dataModel xmlns:dgm=\"\(diagramNamespace)\" xmlns:a=\"\(OOXML.drawingML)\"><dgm:ptLst>\(elements.joined())</dgm:ptLst>"
            + "<dgm:cxnLst>\(connections.joined())</dgm:cxnLst><dgm:bg/><dgm:whole/>\(ext)</dgm:dataModel>"
    }

    private static func colors(_ nodeFills: [String]) -> String {
        let fills = nodeFills.map { "<a:schemeClr val=\"\($0)\"/>" }.joined()
        return "<dgm:colorsDef xmlns:dgm=\"\(diagramNamespace)\" xmlns:a=\"\(OOXML.drawingML)\" uniqueId=\"urn:test/colors\">"
            + "<dgm:styleLbl name=\"node1\"><dgm:fillClrLst meth=\"repeat\">\(fills)</dgm:fillClrLst>"
            + "<dgm:linClrLst meth=\"repeat\"><a:schemeClr val=\"lt1\"/></dgm:linClrLst><dgm:txFillClrLst/></dgm:styleLbl>"
            + "</dgm:colorsDef>"
    }

    private static let style = """
        <dgm:styleDef xmlns:dgm="\(diagramNamespace)" xmlns:a="\(OOXML.drawingML)" uniqueId="urn:test/style">\
        <dgm:styleLbl name="node1"><dgm:style><a:lnRef idx="2"><a:scrgbClr r="0" g="0" b="0"/></a:lnRef>\
        <a:fillRef idx="1"><a:scrgbClr r="0" g="0" b="0"/></a:fillRef><a:effectRef idx="0"><a:scrgbClr r="0" g="0" b="0"/></a:effectRef>\
        <a:fontRef idx="minor"><a:schemeClr val="lt2"/></a:fontRef></dgm:style></dgm:styleLbl></dgm:styleDef>
        """

    private static let drawing = """
        <dsp:drawing xmlns:dsp="http://schemas.microsoft.com/office/drawing/2008/diagram" xmlns:a="\(OOXML.drawingML)"><dsp:spTree>\
        <dsp:nvGrpSpPr><dsp:cNvPr id="0" name=""/><dsp:cNvGrpSpPr/></dsp:nvGrpSpPr><dsp:grpSpPr/>\
        <dsp:sp modelId="{d}"><dsp:nvSpPr><dsp:cNvPr id="0" name=""/><dsp:cNvSpPr/></dsp:nvSpPr><dsp:spPr><a:xfrm><a:off x="0" y="0"/>\
        <a:ext cx="100" cy="100"/></a:xfrm><a:prstGeom prst="snip1Rect"><a:avLst/></a:prstGeom></dsp:spPr><dsp:txBody><a:bodyPr/>\
        <a:p><a:r><a:t>Drawn</a:t></a:r></a:p></dsp:txBody></dsp:sp></dsp:spTree></dsp:drawing>
        """

    /// The template deck with one SmartArt on its slide, and the parts that make it.
    private static func parts(
        _ layout: String, _ points: [Point], nodeFills: [String] = ["accent1"], drawing: Bool = false,
        ownFill: String? = nil, layoutPart: Bool = true
    ) -> [String: Data] {
        var parts = PresentationTemplate.parts()
        let slide = "ppt/slides/slide1.xml"
        let frame = """
            <p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id="91" name="Diagram"/><p:cNvGraphicFramePr/><p:nvPr/></p:nvGraphicFramePr>\
            <p:xfrm><a:off x="\(Self.frame.x)" y="\(Self.frame.y)"/><a:ext cx="\(Self.frame.width)" cy="\(Self.frame.height)"/></p:xfrm>\
            <a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/diagram"><dgm:relIds \
            xmlns:dgm="\(diagramNamespace)" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" \
            r:dm="rIdDm" r:lo="rIdLo" r:qs="rIdQs" r:cs="rIdCs"/></a:graphicData></a:graphic></p:graphicFrame>
            """
        parts[slide] = Data(String(decoding: parts[slide]!, as: UTF8.self).replacingOccurrences(of: "</p:spTree>", with: frame + "</p:spTree>").utf8)
        let base = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"
        let slideRels = "ppt/slides/_rels/slide1.xml.rels"
        var relationships = Relationship.parse(parts[slideRels])
        relationships += [
            Relationship(id: "rIdDm", type: base + "diagramData", target: "../diagrams/data1.xml"),
            Relationship(id: "rIdLo", type: base + "diagramLayout", target: "../diagrams/layout1.xml"),
            Relationship(id: "rIdQs", type: base + "diagramQuickStyle", target: "../diagrams/quickStyle1.xml"),
            Relationship(id: "rIdCs", type: base + "diagramColors", target: "../diagrams/colors1.xml"),
        ]
        if drawing {
            relationships.append(Relationship(id: "rIdDr", type: OOXML.RelationshipType.diagramDrawing, target: "../diagrams/drawing1.xml"))
            parts["ppt/diagrams/drawing1.xml"] = Data(Self.drawing.utf8)
        }
        parts[slideRels] = Relationship.xml(relationships)
        parts["ppt/diagrams/data1.xml"] = Data(dataModel(layout, points, drawing: drawing, ownFill: ownFill).utf8)
        if layoutPart {
            parts["ppt/diagrams/layout1.xml"] = Data("""
                <dgm:layoutDef xmlns:dgm="\(diagramNamespace)" uniqueId="urn:microsoft.com/office/officeart/2005/8/layout/\(layout)"/>
                """.utf8)
        }
        parts["ppt/diagrams/quickStyle1.xml"] = Data(style.utf8)
        parts["ppt/diagrams/colors1.xml"] = Data(colors(nodeFills).utf8)
        return parts
    }

    private static func members(_ presentation: Presentation) throws -> [SlideShape] {
        let shape = try #require(presentation.slides[0].shapes.first { $0.name == "Diagram" })
        guard case .diagram(let members) = shape.kind else {
            Issue.record("Expected a diagram, got \(shape.kind)")
            return []
        }
        return members
    }

    private static func texts(_ members: [SlideShape]) -> [String] {
        members.compactMap { $0.text?.plainText }.flatMap { $0.components(separatedBy: "\n") }
    }

    private static let three = [Point(text: "One"), Point(text: "Two"), Point(text: "Three")]

    @Test("Layout ids choose their family")
    func families() {
        let prefix = "urn:microsoft.com/office/officeart/2005/8/layout/"
        let expected: [String: DiagramLayout.Family] = [
            "default": .blockList, "vList2": .verticalList, "hList1": .horizontalList, "process1": .process(vertical: false),
            "process2": .process(vertical: true), "hProcess9": .continuousProcess, "chevron1": .chevron, "hChevron3": .chevron,
            "cycle2": .cycle, "cycle1": .cycle, "hierarchy1": .hierarchy, "orgChart1": .hierarchy, "pyramid1": .pyramid,
            "radial1": .radial, "venn1": .venn(linear: false), "venn3": .venn(linear: true), "matrix3": .matrix, "gear1": .blockList,
        ]
        for (name, family) in expected {
            #expect(DiagramLayout.Family(layoutID: prefix + name) == family, "\(name)")
        }
        #expect(DiagramLayout.Family(layoutID: "urn:microsoft.com/office/officeart/2008/layout/NameandTitleOrganizationalChart") == .hierarchy)
        #expect(DiagramLayout.Family(layoutID: nil) == .blockList)
    }

    @Test("A basic process is laid out as boxes in order with arrows between them, in the colours part's colours")
    func process() throws {
        let presentation = try PPTXReader.presentation(fromParts: Self.parts("process1", Self.three))
        let members = try Self.members(presentation)
        let boxes = members.filter { $0.text != nil }
        let arrows = members.filter { $0.geometry.presetName == "rightArrow" }
        #expect(boxes.map { $0.text?.plainText } == ["One", "Two", "Three"])
        #expect(arrows.count == 2)
        #expect(boxes.map(\.frame.x) == boxes.map(\.frame.x).sorted())
        #expect(boxes.allSatisfy { $0.fill == .solid(.scheme("accent1")) })
        #expect(boxes.allSatisfy { $0.line?.fill == .solid(.scheme("lt1")) })
        // Text takes the style part's font colour, the colours part leaving it unsaid, and is set at one size.
        #expect(boxes.allSatisfy { $0.style?.fontColor == .scheme("lt2") })
        #expect(Set(boxes.compactMap { $0.text?.paragraphs.first?.runs.first?.properties.size }).count == 1)
        #expect(members.allSatisfy { Self.frame.contains($0.frame) })
    }

    @Test("Every family lays out every point inside the frame")
    func everyFamily() throws {
        let nested = [Point(text: "Top", children: [Point(text: "Left", children: [Point(text: "Leaf")]), Point(text: "Right")])]
        let bulleted = [Point(text: "One", children: [Point(text: "Sub one")]), Point(text: "Two", children: [Point(text: "Sub two")])]
        let cases: [(String, [Point], [String])] = [
            ("default", Self.three, ["One", "Two", "Three"]), ("vList2", bulleted, ["One", "Sub one", "Two", "Sub two"]),
            ("hList1", bulleted, ["One", "Sub one", "Two", "Sub two"]), ("process2", Self.three, ["One", "Two", "Three"]),
            ("hProcess9", Self.three, ["One", "Two", "Three"]), ("chevron1", Self.three, ["One", "Two", "Three"]),
            ("cycle2", Self.three, ["One", "Two", "Three"]), ("hierarchy1", nested, ["Top", "Left", "Leaf", "Right"]),
            ("orgChart1", nested, ["Top", "Left", "Leaf", "Right"]), ("pyramid1", Self.three, ["One", "Two", "Three"]),
            ("radial1", nested, ["Top", "Left", "Leaf", "Right"]), ("venn1", Self.three, ["One", "Two", "Three"]),
            ("venn3", Self.three, ["One", "Two", "Three"]), ("matrix3", Self.three, ["One", "Two", "Three"]),
            ("gear1", Self.three, ["One", "Two", "Three"]),
        ]
        for (layout, points, expected) in cases {
            let presentation = try PPTXReader.presentation(fromParts: Self.parts(layout, points))
            let members = try Self.members(presentation)
            #expect(Set(Self.texts(members)) == Set(expected), "\(layout)")
            for member in members where member.rotation == 0 {
                // A little room for rounding.
                #expect(Self.frame.insetBy(-2).contains(member.frame), "\(layout): \(member.frame)")
            }
        }
    }

    @Test("Hierarchies join each point to the points below it, and cycles point round the ring")
    func connections() throws {
        let tree = [Point(text: "Top", children: [Point(text: "A"), Point(text: "B"), Point(text: "C")])]
        let hierarchy = try Self.members(PPTXReader.presentation(fromParts: Self.parts("hierarchy1", tree)))
        let lines = hierarchy.filter { $0.kind == .connector }
        // Down from the top, across, and down to each of three.
        #expect(lines.count == 5)
        let top = try #require(hierarchy.first { $0.text?.plainText == "Top" })
        #expect(hierarchy.filter { $0.text != nil && $0.text?.plainText != "Top" }.allSatisfy { $0.frame.y > top.frame.y + top.frame.height })

        let cycle = try Self.members(PPTXReader.presentation(fromParts: Self.parts("cycle2", Self.three)))
        let arrows = cycle.filter { $0.geometry.presetName == "rightArrow" }
        #expect(arrows.count == 3)
        #expect(arrows.map { Int($0.rotation.rounded()) } == [60, 180, 300])
    }

    @Test @MainActor func blankParent() throws {
        var deck = Presentation.blank
        let editor = EditorState()
        editor.selectedSlideID = deck.slides[0].id
        editor.setDiagram(DiagramOutline(layout: .hierarchy, text: "A\n\n  X\nB"), in: &deck)
        var outline = try #require(editor.selectedDiagram(in: deck))
        #expect(outline.text == "A\n\n  X\nB")
        let before = outline.text
        outline.text = "A\n\n  X\nC"
        outline.trackChanges(from: before, order: nil)
        #expect(outline.sourceOrder == [0, 1, 2, 3])
        editor.setDiagram(outline, in: &deck)
        let saved = try PPTXReader.presentation(from: PPTXWriter.data(from: deck))
        let slide = saved.slides[0]
        let shape = try #require(slide.shapes.last)
        #expect(DiagramOutline(shape: shape, slide: slide, presentation: saved)?.text == outline.text)
    }

    @Test func moveBranches() throws {
        var outline = DiagramOutline(layout: .hierarchy, text: "🗂\r\n  A\r\n    Child\r\n  B\r\nRoot")
        let selectionRange = outline.move(.down, at: 6)
        let selection = try #require(selectionRange)
        #expect(outline.text == "🗂\n  B\n  A\n    Child\nRoot")
        #expect(outline.sourceOrder == [0, 3, 1, 2, 4])
        #expect(selection == 9..<10)
        let promotedRange = outline.move(.outdent, at: 5)
        let promoted = try #require(promotedRange)
        #expect(outline.text == "🗂\n  A\n    Child\nB\nRoot")
        #expect(outline.sourceOrder == [0, 1, 2, 3, 4])
        let backRange = outline.move(.indent, at: promoted.lowerBound)
        let back = try #require(backRange)
        #expect(outline.text == "🗂\n  A\n    Child\n  B\nRoot")
        #expect(outline.move(.down, at: back.lowerBound) == nil)
        #expect(outline.move(.outdent, at: 0) == nil)
        #expect(outline.move(.up, at: 0) == nil)
        #expect(outline.move(.up, at: -1) == nil)
        let previous = outline.text
        outline.text = "🗂\n  A\n    Child\n  Inserted\n  B\nRoot"
        outline.trackChanges(from: previous, order: outline.sourceOrder)
        #expect(outline.sourceOrder == [0, 1, 2, -1, 3, 4])
    }

    @Test @MainActor func moveIdenticalLabels() throws {
        let parts = Self.parts("default", [Point(text: "Team"), Point(text: "Team")],
                               nodeFills: ["accent2", "accent3"], ownFill: "FF0000")
        let editor = EditorState()
        for rename in [true, false] {
            var deck = try PPTXReader.presentation(fromParts: parts)
            editor.selectedSlideID = deck.slides[0].id
            editor.selectedShapeID = deck.slides[0].shapes.last?.id
            var outline = try #require(editor.selectedDiagram(in: deck))
            let selectedRange = outline.move(.up, at: 5)
            let selected = try #require(selectedRange)
            #expect(selected == 0..<4)
            if rename {
                let old = outline.text
                outline.text = "East\nWest"
                outline.trackChanges(from: old, order: outline.sourceOrder)
            }
            editor.setDiagram(outline, in: &deck)
            let saved = try PPTXReader.presentation(from: PPTXWriter.data(from: deck))
            let members = try Self.members(saved)
            #expect(members.map(\.fill) == [.solid(.scheme("accent2")), .solid(.rgb(0xFF0000))])
            #expect(members.compactMap { $0.text?.plainText }.joined(separator: "\n") == outline.text)
        }
    }

    @Test @MainActor func restructureImportedDiagram() throws {
        let parts = Self.parts("default", [Point(text: "First"), Point(text: "Second"), Point(text: "Last")],
                               nodeFills: ["accent2", "accent3"], drawing: true, ownFill: "FF0000")
        var deck = try PPTXReader.presentation(fromParts: parts)
        let editor = EditorState()
        func update(_ outline: DiagramOutline) throws -> XMLElement {
            editor.selectedSlideID = deck.slides[0].id
            editor.selectedShapeID = deck.slides[0].shapes.last?.id
            editor.setDiagram(outline, in: &deck)
            deck = try PPTXReader.presentation(from: PPTXWriter.data(from: deck))
            let slide = deck.slides[0]
            let shape = try #require(slide.shapes.last)
            #expect(DiagramOutline(shape: shape, slide: slide, presentation: deck) == outline)
            let source = try #require(shape.source)
            let frame = try #require(XMLLite.fragment(source, namespaces: OOXML.namespaces))
            let ids = try #require(frame.firstDescendant(atPath: "graphic/graphicData/relIds"))
            #expect(ids.attribute("cs") == "rIdCs")
            #expect(ids.attribute("qs") == "rIdQs")
            let link = try #require(slide.relationships.first { $0.id == ids.attribute("dm") })
            let path = PackagePath.resolve(link.target, from: "ppt/slides/slide1.xml")
            let model = try XMLLite.parse(#require(deck.data(at: path)))
            let points = try #require(model.firstChild(named: "ptLst")).children(named: "pt")
            let edges = try #require(model.firstChild(named: "cxnLst")).children(named: "cxn")
            let keys = Set(points.compactMap { $0.attribute("modelId") })
            #expect(keys.count == points.count)
            for edge in edges {
                for name in ["srcId", "destId", "parTransId", "sibTransId"] {
                    if let key = edge.attribute(name) { #expect(keys.contains(key)) }
                }
            }
            #expect(model.firstDescendant(atPath: "extLst/ext/dataModelExt") == nil)
            let first = try #require(points.first { $0.attribute("modelId") == "{n1}" })
            #expect(first.firstDescendant(atPath: "spPr/solidFill/srgbClr")?.attribute("val") == "FF0000")
            #expect(first.firstDescendant(atPath: "t/p/r/rPr")?.attribute("lang") == "en-US")
            return model
        }
        _ = try update(DiagramOutline(layout: .list, text: "Second\nFirst\nLast"))
        let reordered = try Self.members(deck)
        #expect(reordered[0].fill == .solid(.scheme("accent2")))
        #expect(reordered[1].fill == .solid(.rgb(0xFF0000)))
        let hierarchy = try update(DiagramOutline(layout: .hierarchy, text: "Second\n  First\n  Added\nLast"))
        let parent = hierarchy.firstChild(named: "cxnLst")?.children.first { $0.attribute("destId") == "{n1}" }
        #expect(parent?.attribute("srcId") == "{n2}")
        #expect(parent?.attribute("modelId") == "{c1}")
        let trimmed = try update(DiagramOutline(layout: .hierarchy, text: "First\n  Added"))
        let kept = try #require(trimmed.firstChild(named: "ptLst")).children.compactMap { $0.attribute("modelId") }
        #expect(!kept.contains("{n2}"))
        #expect(!kept.contains("{p2}"))
        #expect(!kept.contains("{s2}"))
        #expect(!kept.contains("{pres2}"))
        #expect(kept.count == 7)
    }

    #if canImport(CoreText)
    @Test(arguments: ["basicCycle", "basicRadial"])
    func wholeWordsInCircles(_ layout: String) throws {
        let nodes = [Point(text: "Check", children: [Point(text: "Plan"), Point(text: "Review")]), Point(text: "Deliver")]
        let deck = try PPTXReader.presentation(fromParts: Self.parts(layout, nodes))
        let renderer = TextRenderer(style: SlideStyleContext(presentation: deck, slide: deck.slides[0]), slideNumber: 1, presentation: deck)
        var words = 0
        for member in try Self.members(deck) {
            guard let text = member.text else { continue }
            let parts = text.paragraphs.enumerated().map { index, paragraph in
                SlideMorph.TextPart(paragraph: index, start: 0, length: paragraph.plainText.utf16.count)
            }
            words += renderer.morphBounds(parts, shape: member).count
        }
        #expect(words == 4)
    }
    #endif

    @Test @MainActor func preserveFormattedSuffix() throws {
        var parts = Self.parts("default", [Point(text: "A team"), Point(text: "B")])
        let path = "ppt/diagrams/data1.xml"
        let xml = String(decoding: try #require(parts[path]), as: UTF8.self)
        parts[path] = Data(xml.replacingOccurrences(of: "<a:t>A team</a:t>",
            with: "<a:t>A</a:t></a:r><a:r><a:rPr b=\"1\"/><a:t> team</a:t>").utf8)
        var deck = try PPTXReader.presentation(fromParts: parts)
        let editor = EditorState()
        editor.selectedSlideID = deck.slides[0].id
        editor.selectedShapeID = deck.slides[0].shapes.last?.id
        editor.setDiagram(DiagramOutline(layout: .verticalList, text: "North team\nB"), in: &deck)
        let reopened = try PPTXReader.presentation(from: PPTXWriter.data(from: deck))
        let items = try Self.members(reopened)
        let label = try #require(items.compactMap(\.text).first { $0.plainText == "North team" })
        let runs = try #require(label.paragraphs.first?.runs)
        #expect(runs.map(\.text) == ["North", " team"])
        #expect(runs.last?.properties.isBold == true)
    }

    @Test @MainActor func preserveColorsOnRelabel() throws {
        let parts = Self.parts("default", [Point(text: "A"), Point(text: "B")], nodeFills: ["accent2", "accent3"], ownFill: "FF0000")
        var deck = try PPTXReader.presentation(fromParts: parts)
        let editor = EditorState()
        editor.selectedSlideID = deck.slides[0].id
        editor.selectedShapeID = deck.slides[0].shapes.last?.id
        var outline = try #require(editor.selectedDiagram(in: deck))
        outline.text = "East & West\n東京"
        editor.setDiagram(outline, in: &deck)
        let reopened = try PPTXReader.presentation(from: PPTXWriter.data(from: deck))
        let members = try Self.members(reopened)
        #expect(members.map(\.fill) == [.solid(.rgb(0xFF0000)), .solid(.scheme("accent3"))])
        let shape = try #require(reopened.slides[0].shapes.last)
        #expect(DiagramOutline(shape: shape, slide: reopened.slides[0], presentation: reopened) == outline)
    }

    @Test("A colourful colour set paints points in turn, and a point's own fill wins")
    func colours() throws {
        let points = [Point(text: "A"), Point(text: "B"), Point(text: "C")]
        let colourful = try Self.members(PPTXReader.presentation(fromParts: Self.parts("default", points, nodeFills: ["accent2", "accent3"])))
        #expect(colourful.map(\.fill) == [.solid(.scheme("accent2")), .solid(.scheme("accent3")), .solid(.scheme("accent2"))])

        let own = try Self.members(PPTXReader.presentation(fromParts: Self.parts("default", points, ownFill: "FF0000")))
        #expect(own.map(\.fill) == [.solid(.rgb(0xFF0000)), .solid(.scheme("accent1")), .solid(.scheme("accent1"))])
    }

    @Test("Without a layout part, the data model's layout id chooses")
    func layoutFromData() throws {
        let members = try Self.members(PPTXReader.presentation(fromParts: Self.parts("cycle2", Self.three, layoutPart: false)))
        #expect(members.filter { $0.geometry.presetName == "ellipse" }.count == 3)
    }

    @Test("PowerPoint's own drawing is shown when there is one")
    func drawing() throws {
        let members = try Self.members(PPTXReader.presentation(fromParts: Self.parts("process1", Self.three, drawing: true)))
        #expect(members.count == 1)
        #expect(members.first?.geometry.presetName == "snip1Rect")
        #expect(members.first?.text?.plainText == "Drawn")
    }

    @Test("SmartArt with no points is a stand-in")
    func empty() throws {
        let presentation = try PPTXReader.presentation(fromParts: Self.parts("default", []))
        let shape = try #require(presentation.slides[0].shapes.first { $0.name == "Diagram" })
        guard case .unsupported = shape.kind else {
            Issue.record("Expected a stand-in")
            return
        }
    }

    @Test("Laid-out SmartArt saves back its parts unchanged, and is laid out again when reopened")
    func saving() throws {
        let parts = Self.parts("hierarchy1", [Point(text: "Top", children: [Point(text: "A")])])
        var presentation = try PPTXReader.presentation(fromParts: parts)
        // An edit elsewhere on the slide makes it be written anew.
        let title = try #require(presentation.slides[0].shapes.firstIndex { $0.placeholder != nil })
        presentation.slides[0].shapes[title].frame.x += 12_700
        presentation.slides[0].shapes[title].edits.insert(.transform)
        presentation.slides[0].isModified = true

        let saved = try ZipArchive.entries(in: PPTXWriter.data(from: presentation))
        for name in ["data1", "layout1", "quickStyle1", "colors1"] {
            #expect(saved["ppt/diagrams/\(name).xml"] == parts["ppt/diagrams/\(name).xml"], "\(name)")
        }
        #expect(saved["ppt/diagrams/drawing1.xml"] == nil, "no drawing is made up")
        let slide = String(decoding: try #require(saved["ppt/slides/slide1.xml"]), as: UTF8.self)
        #expect(slide.components(separatedBy: "<p:graphicFrame>").count == 2, "just the one frame, and no laid-out shapes")
        #expect(slide.contains("r:dm=\"rIdDm\""))
        #expect(!slide.contains(">Top<"))

        let reopened = try PPTXReader.presentation(fromParts: saved)
        #expect(Set(Self.texts(try Self.members(reopened))) == ["Top", "A"])
    }
}

private extension EMURect {
    func contains(_ other: EMURect) -> Bool {
        other.x >= x && other.y >= y && other.x + other.width <= x + width && other.y + other.height <= y + height
    }

    func insetBy(_ amount: Int) -> EMURect {
        EMURect(x: x + amount, y: y + amount, width: width - 2 * amount, height: height - 2 * amount)
    }
}
