import Foundation

public struct DiagramOutline: Equatable, Sendable {
    public enum Layout: String, CaseIterable, Sendable {
        case list = "basicBlockList", process = "basicProcess", cycle = "basicCycle", hierarchy = "orgChart"
        case verticalList = "vList2", horizontalList = "hList1", verticalProcess = "process2"
        case continuousProcess = "hProcess9", chevron = "chevron1", linearVenn = "venn3"
        case pyramid = "basicPyramid", matrix = "basicMatrix", radial = "basicRadial", venn = "basicVenn"
    }

    public var layout: Layout
    public var text: String
    public private(set) var sourceOrder: [Int]?

    public enum Move: String, Sendable { case up, down, indent, outdent }

    private static func lines(_ value: String) -> [String] {
        value.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    public mutating func trackChanges(from previous: String, order: [Int]?) {
        let before = Self.lines(previous)
        let after = Self.lines(text)
        var indices = order ?? Array(before.indices)
        guard indices.count == before.count else { sourceOrder = nil; return }
        let start = zip(before, after).prefix(while: { $0 == $1 }).count
        let end = zip(before.dropFirst(start).reversed(), after.dropFirst(start).reversed()).prefix(while: { $0 == $1 }).count
        if after.count != before.count {
            let keep = min(before.count, after.count) - end
            indices.replaceSubrange(keep..<(before.count - end), with: repeatElement(-1, count: after.count - end - keep))
        }
        sourceOrder = indices
    }

    @discardableResult
    public mutating func move(_ action: Move, at offset: Int) -> Range<Int>? {
        guard offset >= 0, offset <= text.utf16.count else { return nil }
        var rows: [(label: String, depth: Int, origin: Int)] = []
        var position = 0
        var selected: Int?
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let end = position + raw.utf16.count
            let label = raw.trimmingCharacters(in: .whitespaces)
            if !label.isEmpty {
                if (position...end).contains(offset) { selected = rows.count }
                let indent = raw.prefix(while: \.isWhitespace).reduce(0) { $0 + ($1 == "\t" ? 2 : 1) }
                let depth = min(indent / 2, (rows.last?.depth ?? -1) + 1, 15)
                let index = rows.count
                rows.append((label, depth, sourceOrder.flatMap { $0.indices.contains(index) ? $0[index] : nil } ?? index))
            }
            position = end + 1
            if raw.endIndex < text.endIndex, text[raw.endIndex] == "\r\n" { position += 1 }
        }
        guard let index = selected else { return nil }
        let depth = rows[index].depth
        let end = ((index + 1)..<rows.count).first { rows[$0].depth <= depth } ?? rows.count
        var branch = Array(rows[index..<end])
        var destination = index
        switch action {
        case .up:
            guard let prior = (0..<index).last(where: { rows[$0].depth <= depth }), rows[prior].depth == depth else { return nil }
            destination = prior
        case .down:
            guard end < rows.count, rows[end].depth == depth else { return nil }
            destination = (((end + 1)..<rows.count).first { rows[$0].depth <= depth } ?? rows.count) - branch.count
        case .indent:
            guard index > 0, rows[index - 1].depth >= depth, branch.allSatisfy({ $0.depth < 15 }) else { return nil }
            for i in branch.indices { branch[i].depth += 1 }
        case .outdent:
            guard depth > 0 else { return nil }
            destination = ((end..<rows.count).first { rows[$0].depth < depth } ?? rows.count) - branch.count
            for i in branch.indices { branch[i].depth -= 1 }
        }
        rows.removeSubrange(index..<end)
        rows.insert(contentsOf: branch, at: destination)
        let lines = rows.map { String(repeating: "  ", count: $0.depth) + $0.label }
        text = lines.joined(separator: "\n")
        sourceOrder = rows.map(\.origin)
        let start = lines.prefix(destination).reduce(0) { $0 + $1.utf16.count + 1 } + rows[destination].depth * 2
        return start..<(start + rows[destination].label.utf16.count)
    }

    public init(layout: Layout = .process, text: String = "A\nB\nC") {
        self.layout = layout
        self.text = text
    }

    private static let namespace = "http://schemas.openxmlformats.org/drawingml/2006/diagram"
    private static let prefix = "urn:microsoft.com/office/officeart/2005/8/layout/"

    public init?(shape: SlideShape, slide: Slide, presentation: Presentation) {
        guard case .diagram = shape.kind, let source = shape.source,
              let frame = XMLLite.fragment(source, namespaces: OOXML.namespaces),
              let refs = frame.firstDescendant(atPath: "graphic/graphicData/relIds") else { return nil }
        let parser = ShapeParser(partPath: slide.sourcePart ?? "ppt/slides/slide1.xml", relationships: slide.relationships,
                                 namespaces: OOXML.namespaces, parts: [:])
        func part(_ key: String) -> XMLElement? {
            refs.attribute(key).flatMap(parser.target).flatMap(presentation.data).flatMap { try? XMLLite.parse($0) }
        }
        guard let model = part("dm") else { return nil }
        let diagram = DiagramLayout(model: model, layout: part("lo"), colors: nil, style: nil, textBody: parser.textBody)
        layout = Layout.allCases.first { DiagramLayout.Family(layoutID: $0.rawValue) == diagram.family } ?? .list
        var lines: [String] = []
        func visit(_ nodes: [DiagramLayout.Node], depth: Int) {
            for node in nodes {
                let value = node.text.map { parser.textBody($0).plainText } ?? ""
                lines.append(String(repeating: "  ", count: depth) + value.replacingOccurrences(of: "\n", with: " "))
                visit(node.children, depth: depth + 1)
            }
        }
        visit(diagram.nodes, depth: 0)
        text = lines.joined(separator: "\n")
    }

    private var model: String? {
        func guid() -> String { "{\(UUID().uuidString)}" }
        let root = guid()
        var parents = [root]
        var points = "<dgm:pt modelId=\"\(root)\" type=\"doc\"><dgm:prSet loTypeId=\"\(Self.prefix + layout.rawValue)\"/><dgm:spPr/></dgm:pt>"
        var links = ""
        var orders: [String: Int] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let value = line.trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty else { continue }
            let indent = line.prefix(while: \.isWhitespace).reduce(0) { $0 + ($1 == "\t" ? 2 : 1) }
            let depth = min(indent / 2, parents.count - 1, 15)
            parents.removeLast(parents.count - depth - 1)
            let parent = parents[depth], id = guid(), edge = guid(), par = guid(), sib = guid()
            let order = orders[parent, default: 0]
            orders[parent] = order + 1
            parents.append(id)
            points += """
            <dgm:pt modelId="\(id)"><dgm:prSet/><dgm:spPr/><dgm:t><a:bodyPr/><a:lstStyle/><a:p><a:r><a:t>\(XMLLite.escape(value))</a:t></a:r></a:p></dgm:t></dgm:pt>\
            <dgm:pt modelId="\(par)" type="parTrans" cxnId="\(edge)"><dgm:prSet/><dgm:spPr/></dgm:pt>\
            <dgm:pt modelId="\(sib)" type="sibTrans" cxnId="\(edge)"><dgm:prSet/><dgm:spPr/></dgm:pt>
            """
            links += """
            <dgm:cxn modelId="\(edge)" srcId="\(parent)" destId="\(id)" srcOrd="\(order)" destOrd="0" parTransId="\(par)" sibTransId="\(sib)"/>
            """
        }
        guard !links.isEmpty else { return nil }
        return "<dgm:ptLst>\(points)</dgm:ptLst><dgm:cxnLst>\(links)</dgm:cxnLst><dgm:bg/><dgm:whole/>"
    }

    private var layoutBody: String {
        let algorithm = switch layout {
        case .cycle, .radial, .venn: "cycle"
        case .hierarchy: "hierRoot"
        case .list, .matrix: "snake"
        case .pyramid: "pyra"
        default: "lin"
        }
        let vertical = layout == .verticalList || layout == .verticalProcess
        let direction = vertical ? "<dgm:param type=\"linDir\" val=\"fromT\"/>" : ""
        let preset = switch layout {
        case .chevron: "chevron"
        case .cycle, .radial, .venn, .linearVenn: "ellipse"
        default: "rect"
        }
        return """
        <dgm:title val="\(layout.rawValue)"/><dgm:desc val=""/><dgm:layoutNode name="root"><dgm:alg type="\(algorithm)">\(direction)</dgm:alg>\
        <dgm:forEach axis="ch" ptType="node"><dgm:layoutNode name="node" styleLbl="node1"><dgm:alg type="tx"/>\
        <dgm:shape type="\(preset)"/><dgm:presOf axis="self"/></dgm:layoutNode></dgm:forEach></dgm:layoutNode>
        """
    }

    private func rename(_ runs: [XMLElement], to value: String) {
        let before = runs.map(\.text).joined()
        let prefix = zip(before, value).prefix(while: { $0 == $1 }).count
        let suffix = zip(before.dropFirst(prefix).reversed(), value.dropFirst(prefix).reversed()).prefix(while: { $0 == $1 }).count
        let replacement = value.dropFirst(prefix).dropLast(suffix)
        let oldEnd = before.count - suffix
        var start = 0
        for (index, run) in runs.enumerated() {
            let end = start + run.text.count
            defer { start = end }
            guard end >= prefix, start <= oldEnd else { continue }
            let left = run.text.prefix(max(0, prefix - start))
            let right = run.text.suffix(max(0, end - oldEnd))
            let ownsEdit = start <= prefix && (end > prefix || index == runs.count - 1)
            run.setText(String(left) + (ownsEdit ? String(replacement) : "") + String(right))
        }
    }

    private func reconcile(_ data: XMLElement, current: DiagramLayout, changingLayout: Bool) -> Bool {
        let bindings = ["dgm": Self.namespace, "a": OOXML.drawingML]
        guard let model, let proposed = XMLLite.fragment("<dgm:dataModel>\(model)</dgm:dataModel>", namespaces: bindings),
              let nodes = proposed.firstChild(named: "ptLst")?.children(named: "pt"),
              let root = nodes.first?.attribute("modelId"),
              let links = proposed.firstChild(named: "cxnLst")?.children(named: "cxn"),
              let points = data.firstChild(named: "ptLst"), let edges = data.firstChild(named: "cxnLst") else { return false }
        var original: [String: XMLElement] = [:]
        for point in points.children(named: "pt") {
            guard let id = point.attribute("modelId"), original[id] == nil else { return false }
            original[id] = point
        }
        func insert(_ child: XMLElement, into list: XMLElement) {
            child.declareNamespaces(bindings)
            list.insertChild(child, at: list.children.firstIndex { $0.name == "extLst" } ?? list.children.count)
        }
        let document = points.children.first { $0.attribute("type") == "doc" } ?? nodes[0]
        if document === nodes[0] { insert(document, into: points) }
        guard let documentID = document.attribute("modelId") else { return false }
        if changingLayout {
            if let settings = document.firstChild(named: "prSet") {
                settings.setAttribute("loTypeId", Self.prefix + layout.rawValue)
                settings.setAttribute("loCatId", nil)
            } else if let settings = nodes[0].firstChild(named: "prSet") {
                settings.declareNamespaces(bindings)
                document.insertChild(settings, at: 0)
            }
        }
        var oldIDs: [String] = []
        var labels: [String: String] = [:]
        func collect(_ items: [DiagramLayout.Node]) {
            for item in items {
                if let id = item.modelID {
                    oldIDs.append(id)
                    labels[id] = item.text.map { current.textBody($0).plainText.replacingOccurrences(of: "\n", with: " ") } ?? ""
                }
                collect(item.children)
            }
        }
        collect(current.nodes)
        let content = nodes.filter { $0.attribute("type") == nil }
        var byLabel: [String: [String]] = [:]
        for id in oldIDs.reversed() { byLabel[labels[id] ?? "", default: []].append(id) }
        var ids = [root: documentID]
        var unused = Set(oldIDs)
        let tracked = sourceOrder.flatMap { $0.count == content.count ? $0 : nil }
        var assigned: [String: String] = [:]
        for (index, point) in content.enumerated() {
            guard let key = point.attribute("modelId"), let label = point.firstDescendant(atPath: "t/p/r/t")?.text else { return false }
            if let tracked {
                let position = tracked[index]
                if position == -1 { continue }
                guard oldIDs.indices.contains(position), unused.contains(oldIDs[position]) else { return false }
                let match = oldIDs[position]
                if labels[match] == label {
                    ids[key] = match
                    unused.remove(match)
                } else {
                    assigned[key] = match
                }
            } else if let match = byLabel[label]?.popLast() {
                ids[key] = match
                unused.remove(match)
            }
        }
        var renames = oldIDs.filter { unused.contains($0) }.makeIterator()
        let sameCount = content.count == oldIDs.count
        for (index, point) in content.enumerated() {
            guard let key = point.attribute("modelId") else { return false }
            if ids[key] != nil { continue }
            let candidate = tracked != nil ? assigned[key]
                : sameCount ? renames.next() : (oldIDs.indices.contains(index) ? oldIDs[index] : nil)
            if let candidate, unused.remove(candidate) != nil, let previous = original[candidate],
               let body = point.firstChild(named: "t"), let value = body.firstDescendant(atPath: "p/r/t")?.text {
                ids[key] = candidate
                if let text = previous.firstChild(named: "t") {
                    let runs = text.children(named: "p").flatMap { $0.children(named: "r") }.compactMap { $0.firstChild(named: "t") }
                    if !runs.isEmpty, text.children(named: "p").count == 1,
                       text.firstDescendant(atPath: "p/fld") == nil, text.firstDescendant(atPath: "p/br") == nil {
                        rename(runs, to: value)
                    } else {
                        body.declareNamespaces(bindings)
                        previous.replaceChild(text, with: body)
                    }
                } else { insert(body, into: previous) }
            } else {
                ids[key] = key
                insert(point, into: points)
            }
        }
        var incoming: [String: XMLElement] = [:]
        var removed = unused
        for edge in edges.children(named: "cxn") where (edge.attribute("type") ?? "parOf") == "parOf" {
            guard let target = edge.attribute("destId") else { continue }
            if unused.contains(target) {
                for attribute in ["parTransId", "sibTransId"] {
                    if let id = edge.attribute(attribute) { removed.insert(id) }
                }
                edges.removeChild(edge)
            } else {
                incoming[target] = edge
            }
        }
        var newEdges: Set<String> = []
        for link in links {
            guard let start = link.attribute("srcId").flatMap({ ids[$0] }),
                  let end = link.attribute("destId").flatMap({ ids[$0] }) else { return false }
            let edge = incoming[end] ?? link
            edge.setAttribute("srcId", start)
            edge.setAttribute("destId", end)
            edge.setAttribute("srcOrd", link.attribute("srcOrd"))
            if edge === link, let id = link.attribute("modelId") {
                newEdges.insert(id)
                insert(edge, into: edges)
            }
        }
        for point in nodes where newEdges.contains(point.attribute("cxnId") ?? "") { insert(point, into: points) }
        for (id, point) in original where point.attribute("type") == "pres" {
            if changingLayout || removed.contains(point.firstChild(named: "prSet")?.attribute("presAssocID") ?? "") {
                removed.insert(id)
            }
        }
        for id in removed {
            if let point = original[id] { points.removeChild(point) }
        }
        for edge in edges.children(named: "cxn") where removed.contains(edge.attribute("srcId") ?? "") ||
            removed.contains(edge.attribute("destId") ?? "") { edges.removeChild(edge) }
        return true
    }

    private func revise(_ original: SlideShape, slide: inout Slide, presentation: inout Presentation) -> SlideShape? {
        guard let source = original.source, let frame = XMLLite.fragment(source, namespaces: OOXML.namespaces),
              let refs = frame.firstDescendant(atPath: "graphic/graphicData/relIds") else { return nil }
        let path = slide.sourcePart ?? "ppt/slides/slide1.xml"
        let parser = ShapeParser(partPath: path, relationships: slide.relationships, namespaces: OOXML.namespaces, parts: [:])
        func part(_ key: String) -> XMLElement? {
            refs.attribute(key).flatMap(parser.target).flatMap(presentation.data).flatMap { try? XMLLite.parse($0) }
        }
        guard let old = refs.attribute("dm").flatMap(parser.target), let model = part("dm") else { return nil }
        var layoutPart = part("lo")
        let colors = part("cs"), style = part("qs")
        func diagram() -> DiagramLayout {
            DiagramLayout(model: model, layout: layoutPart, colors: colors, style: style, textBody: parser.textBody)
        }
        let current = diagram()
        let previous = Layout.allCases.first { DiagramLayout.Family(layoutID: $0.rawValue) == current.family } ?? .list
        var writer = ShapeWriter(partPath: path, namespaces: OOXML.namespaces, relationships: slide.relationships)
        var newLayout: (path: String, bytes: Data)?
        if previous != layout {
            let bytes = Data("""
                <dgm:layoutDef xmlns:dgm="\(Self.namespace)" xmlns:a="\(OOXML.drawingML)" uniqueId="\(Self.prefix + layout.rawValue)">\(layoutBody)</dgm:layoutDef>
                """.utf8)
            let target = PackagePath.unused(prefix: "ppt/diagrams/layout", suffix: ".xml", taken: presentation.partNames)
            layoutPart = try? XMLLite.parse(bytes)
            if refs.attribute("lo") == nil { refs.declareNamespaces(["r": OOXML.relationshipsNS]) }
            refs.setAttribute(refs.attribute("lo") == nil ? "r:lo" : "lo",
                              writer.relationshipID(for: target, type: OOXML.relationshipsNS + "/diagramLayout"))
            newLayout = (target, bytes)
        }
        guard reconcile(model, current: current, changingLayout: previous != layout) else { return nil }
        if let extensions = model.firstChild(named: "extLst") {
            for ext in extensions.children where ext.firstChild(named: "dataModelExt") != nil { extensions.removeChild(ext) }
            if extensions.children.isEmpty { model.removeChild(extensions) }
        }
        guard let xml = XMLLite.serialize(model) else { return nil }
        let members = diagram().shapes(in: original.frame)
        guard !members.isEmpty else { return nil }
        let prefix = PackagePath.resolve("data", from: old)
        let target = PackagePath.unused(prefix: prefix, suffix: ".xml", taken: presentation.partNames)
        let id = writer.relationshipID(for: target, type: OOXML.relationshipsNS + "/diagramData")
        refs.setAttribute("dm", id)
        var shape = original
        guard let updated = XMLLite.serialize(frame, inheritedNamespaces: OOXML.namespaces) else { return nil }
        shape.source = updated
        shape.kind = .diagram(members)
        if let newLayout {
            presentation.addedParts[newLayout.path] = newLayout.bytes
            presentation.addedContentTypes[newLayout.path] = "application/vnd.openxmlformats-officedocument.drawingml.diagramLayout+xml"
        }
        presentation.addedParts[target] = Data(xml.utf8)
        presentation.addedContentTypes[target] = "application/vnd.openxmlformats-officedocument.drawingml.diagramData+xml"
        if let rels = presentation.data(at: PackagePath.relationships(of: old)) {
            presentation.addedParts[PackagePath.relationships(of: target)] = rels
        }
        slide.relationships = writer.relationships
        return shape
    }

    public func apply(to slide: inout Slide, replacing original: SlideShape?, in presentation: inout Presentation) -> SlideShape? {
        if let original { return revise(original, slide: &slide, presentation: &presentation) }
        guard let model else { return nil }
        let size = presentation.slideSize.points
        let frame = EMURect(points: CGRect(x: size.width * 0.1, y: size.height * 0.2, width: size.width * 0.8, height: size.height * 0.65))
        var shape = SlideShape(shapeID: slide.nextShapeID, name: "SmartArt \(slide.nextShapeID)", kind: .diagram([]), frame: frame)
        var writer = ShapeWriter(partPath: slide.sourcePart ?? "ppt/slides/slide1.xml", namespaces: OOXML.namespaces, relationships: slide.relationships)
        let ns = "xmlns:dgm=\"\(Self.namespace)\" xmlns:a=\"\(OOXML.drawingML)\""
        var parts = PackageParts()
        var types: [String: String] = [:]
        func add(_ name: String, _ tag: String, _ attrs: String, _ body: String) -> String {
            let path = PackagePath.unused(prefix: "ppt/diagrams/" + name, suffix: ".xml", taken: presentation.partNames)
            parts[path] = Data("<dgm:\(tag) \(ns) \(attrs)>\(body)</dgm:\(tag)>".utf8)
            types[path] = "application/vnd.openxmlformats-officedocument.drawingml.diagram\(name.prefix(1).uppercased() + name.dropFirst())+xml"
            let type = OOXML.relationshipsNS + "/diagram" + name.prefix(1).uppercased() + name.dropFirst()
            return writer.relationshipID(for: path, type: type)
        }
        let dm = add("data", "dataModel", "", model)
        let lo = add("layout", "layoutDef", "uniqueId=\"\(Self.prefix + layout.rawValue)\"", layoutBody)
        let qs = add("quickStyle", "styleDef", "uniqueId=\"urn:microsoft.com/office/officeart/2005/8/quickstyle/simple1\"", """
        <dgm:title val="Simple"/><dgm:desc val=""/><dgm:styleLbl name="node1"><dgm:style>\
        <a:lnRef idx="2"><a:schemeClr val="accent1"/></a:lnRef><a:fillRef idx="1"><a:schemeClr val="accent1"/></a:fillRef>\
        <a:effectRef idx="0"><a:schemeClr val="accent1"/></a:effectRef><a:fontRef idx="minor"><a:schemeClr val="lt1"/></a:fontRef></dgm:style></dgm:styleLbl>
        """)
        let cs = add("colors", "colorsDef", "uniqueId=\"urn:microsoft.com/office/officeart/2005/8/colors/accent1_2\"", """
        <dgm:title val="Accent"/><dgm:desc val=""/><dgm:styleLbl name="node1"><dgm:fillClrLst meth="repeat">\
        <a:schemeClr val="accent1"/><a:schemeClr val="accent2"/><a:schemeClr val="accent3"/></dgm:fillClrLst></dgm:styleLbl>
        """)
        let source = """
        <p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id="\(shape.shapeID)" name="\(XMLLite.escape(shape.name))"/><p:cNvGraphicFramePr/><p:nvPr/></p:nvGraphicFramePr>\
        <p:xfrm><a:off x="\(frame.x)" y="\(frame.y)"/><a:ext cx="\(frame.width)" cy="\(frame.height)"/></p:xfrm>\
        <a:graphic><a:graphicData uri="\(Self.namespace)"><dgm:relIds xmlns:dgm="\(Self.namespace)" xmlns:r="\(OOXML.relationshipsNS)" \
        r:dm="\(dm)" r:lo="\(lo)" r:qs="\(qs)" r:cs="\(cs)"/></a:graphicData></a:graphic></p:graphicFrame>
        """
        let parser = ShapeParser(partPath: writer.partPath, relationships: writer.relationships, namespaces: OOXML.namespaces, parts: parts)
        guard let tree = XMLLite.fragment("<p:spTree>\(source)</p:spTree>", namespaces: OOXML.namespaces),
              let parsed = parser.shapes(in: tree).first, case .diagram = parsed.kind else { return nil }
        for (path, type) in types {
            presentation.addedParts[path] = parts[path]
            presentation.addedContentTypes[path] = type
        }
        slide.relationships = writer.relationships
        shape.kind = parsed.kind
        shape.source = source
        return shape
    }
}
