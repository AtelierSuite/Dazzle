import Foundation

/// Writes a shape back as XML.
///
/// A shape read from a file and left alone is written exactly as read. One
/// Dazzle changed has only the changed parts rewritten in its original XML —
/// its frame, fill, line or text — so whatever else it carried survives.
/// One Dazzle made starts from a skeleton and is filled in the same way.
public struct ShapeWriter {
    /// The slide's part, which relationship targets are relative to.
    public let partPath: String
    /// Namespace bindings in scope where the shape goes.
    public let namespaces: [String: String]
    /// The slide's relationships, which a new picture adds to.
    public var relationships: [Relationship]
    /// Where each slide is saved, for links to them.
    public var slidePath: (Slide.ID) -> String? = { _ in nil }

    public mutating func xml(for shape: SlideShape) -> String? {
        if shape.edits.isEmpty, !shape.hasEditedMembers, let source = shape.source { return source }
        guard let element = element(for: shape) else { return shape.source }
        let edits: Set<SlideShape.Edit> = shape.source == nil
            ? [.transform, .fill, .line, .text, .table, .picture, .altText, .effects, .link, .geometry, .connections, .media]
            : shape.edits
        if edits.contains(.transform), shape.hasOwnFrame || shape.source != nil {
            writeTransform(of: shape, into: element)
        }
        if edits.contains(.geometry) {
            writeGeometry(shape.geometry, into: element)
        }
        if edits.contains(.connections) {
            writeConnections(of: shape, into: element)
        }
        if edits.contains(.fill), let fill = shape.fill {
            writeFill(fill, into: element)
        }
        if edits.contains(.line), let line = shape.line {
            writeLine(line, into: element)
        }
        if edits.contains(.text), let text = shape.text {
            writeText(text, into: element)
        }
        if shape.edits.contains(.listStyle), let text = shape.text {
            writeListStyle(text.listStyle, into: element)
        }
        if edits.contains(.table), case .table(let table) = shape.kind {
            writeTable(table, into: element)
        }
        if edits.contains(.effects),
           shape.source != nil || shape.shadow != nil || shape.reflection != nil || !shape.effects.isEmpty
            || shape.scene3D != nil || shape.shape3D != nil {
            writeEffects(of: shape, into: element)
        }
        if edits.contains(.picture), case .picture(let picture) = shape.kind {
            writePicture(picture, into: element)
        }
        if edits.contains(.media), case .picture(let picture) = shape.kind, let media = picture.media {
            writeMediaTiming(media, into: element)
        }
        if edits.contains(.link), shape.link != .other {
            let common = element.children.first { $0.name.hasPrefix("nv") }?.firstChild(named: "cNvPr")
            if let common { writeLink(shape.link, tooltip: shape.linkTooltip, into: common, before: ["hlinkHover", "extLst"], atStart: true) }
        }
        if edits.contains(.altText) {
            let common = element.children.first { $0.name.hasPrefix("nv") }?.firstChild(named: "cNvPr")
            common?.setAttribute("descr", shape.altText?.nilIfEmpty)
        }
        if edits.contains(.identity), shape.source != nil {
            writeIdentity(of: shape, into: element)
        }
        if edits.contains(.placeholder), shape.placeholder == nil {
            let details = element.children.first { $0.name.hasPrefix("nv") }?.firstChild(named: "nvPr")
            if let mark = details?.firstChild(named: "ph") { details?.removeChild(mark) }
        }
        if shape.source != nil, shape.hasEditedMembers || shape.edits.contains(.members), case .group(let group) = shape.kind {
            writeMembers(group.children, into: element)
        }
        return XMLLite.serialize(element, inheritedNamespaces: namespaces)
    }

    public var fragmentNamespaces: [String: String] {
        OOXML.namespaces.merging(namespaces.filter { !$0.key.isEmpty }) { _, inScope in inScope }
    }

    private func fragment(_ xml: String) -> XMLElement? {
        XMLLite.fragment(xml, namespaces: fragmentNamespaces)
    }

    // MARK: - Skeletons

    private mutating func element(for shape: SlideShape) -> XMLElement? {
        if let source = shape.source {
            let original = fragment(source)
            if shape.edits.contains(.text), shape.text?.hasEquation == true, original?.name == "AlternateContent" {
                return original?.firstDescendant(atPath: "Choice/sp")
            }
            return original
        }
        return fragment(skeleton(for: shape))
    }

    private mutating func skeleton(for shape: SlideShape) -> String {
        let name = XMLLite.escape(shape.name)
        let hidden = shape.isHidden ? " hidden=\"1\"" : ""
        let identity = "<p:cNvPr id=\"\(shape.shapeID)\" name=\"\(name)\"\(hidden)/>"
        switch shape.kind {
        case .group(let group):
            // Members are written in full inside the group, each as it would be on the slide.
            let members = group.children.compactMap { xml(for: $0) }.joined()
            return """
                <p:grpSp><p:nvGrpSpPr>\(identity)<p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm>\
                <a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm>\
                </p:grpSpPr>\(members)</p:grpSp>
                """
        case .chart(let chart?) where chart.kind.isExtended:
            let reference = relationshipID(for: chart.path, type: ChartWriter.extendedRelationship)
            return """
                <p:graphicFrame><p:nvGraphicFramePr>\(identity)<p:cNvGraphicFramePr/><p:nvPr/></p:nvGraphicFramePr>\
                <p:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/></p:xfrm><a:graphic><a:graphicData uri="\(ChartWriter.extendedNamespace)">\
                <cx:chart xmlns:cx="\(ChartWriter.extendedNamespace)" r:id="\(reference)"/></a:graphicData></a:graphic></p:graphicFrame>
                """
        case .chart(let chart?) where !chart.kind.isExtended:
            let reference = relationshipID(for: chart.path, type: OOXML.RelationshipType.chart)
            return """
                <p:graphicFrame><p:nvGraphicFramePr>\(identity)<p:cNvGraphicFramePr/><p:nvPr/></p:nvGraphicFramePr>\
                <p:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/></p:xfrm><a:graphic><a:graphicData \
                uri="http://schemas.openxmlformats.org/drawingml/2006/chart"><c:chart \
                xmlns:c="http://schemas.openxmlformats.org/drawingml/2006/chart" r:id="\(reference)"/></a:graphicData>\
                </a:graphic></p:graphicFrame>
                """
        case .table:
            return """
                <p:graphicFrame><p:nvGraphicFramePr>\(identity)<p:cNvGraphicFramePr><a:graphicFrameLocks noGrp="1"/>\
                </p:cNvGraphicFramePr><p:nvPr/></p:nvGraphicFramePr><p:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/>\
                </p:xfrm><a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/table"><a:tbl>\
                <a:tblPr/><a:tblGrid/></a:tbl></a:graphicData></a:graphic></p:graphicFrame>
                """
        case .picture(let picture):
            let reference = relationshipID(forImage: picture.imagePath ?? "")
            // A video PowerPoint 2010 and later can play: the older link
            // and the newer embedding both name the same file.
            var media = ""
            var action = ""
            if let path = picture.media?.path {
                let isAudio = picture.media?.kind == .audio
                let link = relationshipID(
                    for: path, type: isAudio ? OOXML.RelationshipType.audio : OOXML.RelationshipType.video
                )
                let embed = relationshipID(for: path, type: OOXML.RelationshipType.media)
                media = "<a:\(isAudio ? "audioFile" : "videoFile") r:link=\"\(link)\"/><p:extLst><p:ext "
                    + "uri=\"{DAA4B4D4-6D71-4841-9C94-3DE7FCFB9230}\"><p14:media "
                    + "xmlns:p14=\"http://schemas.microsoft.com/office/powerpoint/2010/main\" r:embed=\"\(embed)\"/>"
                    + "</p:ext></p:extLst>"
                action = "<a:hlinkClick r:id=\"\" action=\"ppaction://media\"/>"
            }
            if let model = picture.usdzPath {
                media = SlideShape.Picture.modelXML(relationshipID(for: model, type: OOXML.RelationshipType.usdz))
            }
            let common = action.isEmpty ? identity
                : "<p:cNvPr id=\"\(shape.shapeID)\" name=\"\(name)\"\(hidden)>\(action)</p:cNvPr>"
            return """
                <p:pic><p:nvPicPr>\(common)<p:cNvPicPr><a:picLocks noChangeAspect="1"/></p:cNvPicPr><p:nvPr>\(media)</p:nvPr>\
                </p:nvPicPr><p:blipFill><a:blip r:embed="\(reference)"/><a:stretch><a:fillRect/></a:stretch>\
                </p:blipFill><p:spPr><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr></p:pic>
                """
        default:
            if let placeholder = shape.placeholder {
                let type = placeholder.type.map { " type=\"\($0)\"" } ?? ""
                let index = placeholder.index.map { " idx=\"\($0)\"" } ?? ""
                return """
                    <p:sp><p:nvSpPr>\(identity)<p:cNvSpPr><a:spLocks noGrp="1"/></p:cNvSpPr><p:nvPr><p:ph\(type)\(index)/>\
                    </p:nvPr></p:nvSpPr><p:spPr/><p:txBody><a:bodyPr/><a:lstStyle/><a:p><a:endParaRPr lang="en-US"/>\
                    </a:p></p:txBody></p:sp>
                    """
            }
            let geometry = shape.geometry.presetName ?? "rect"
            if shape.kind == .connector {
                // PowerPoint's own style for a new line: an accent outline and no fill.
                return """
                    <p:cxnSp><p:nvCxnSpPr>\(identity)<p:cNvCxnSpPr/><p:nvPr/></p:nvCxnSpPr><p:spPr>\
                    <a:prstGeom prst="\(geometry)"><a:avLst/></a:prstGeom></p:spPr><p:style>\
                    <a:lnRef idx="1"><a:schemeClr val="accent1"/></a:lnRef>\
                    <a:fillRef idx="0"><a:schemeClr val="accent1"/></a:fillRef>\
                    <a:effectRef idx="0"><a:schemeClr val="accent1"/></a:effectRef>\
                    <a:fontRef idx="minor"><a:schemeClr val="tx1"/></a:fontRef></p:style></p:cxnSp>
                    """
            }
            if shape.isTextBox {
                return """
                    <p:sp><p:nvSpPr>\(identity)<p:cNvSpPr txBox="1"/><p:nvPr/></p:nvSpPr><p:spPr>\
                    <a:prstGeom prst="rect"><a:avLst/></a:prstGeom><a:noFill/></p:spPr><p:txBody>\
                    <a:bodyPr wrap="square" rtlCol="0"><a:spAutoFit/></a:bodyPr><a:lstStyle/>\
                    <a:p><a:endParaRPr lang="en-US"/></a:p></p:txBody></p:sp>
                    """
            }
            // PowerPoint's own style for a new shape: accent fill, darker
            // outline, light text.
            return """
                <p:sp><p:nvSpPr>\(identity)<p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr>\
                <a:prstGeom prst="\(geometry)"><a:avLst/></a:prstGeom></p:spPr><p:style>\
                <a:lnRef idx="2"><a:schemeClr val="accent1"><a:shade val="15000"/></a:schemeClr></a:lnRef>\
                <a:fillRef idx="1"><a:schemeClr val="accent1"/></a:fillRef>\
                <a:effectRef idx="0"><a:schemeClr val="accent1"/></a:effectRef>\
                <a:fontRef idx="minor"><a:schemeClr val="lt1"/></a:fontRef></p:style>\
                <p:txBody><a:bodyPr rtlCol="0" anchor="ctr"/><a:lstStyle/><a:p><a:pPr algn="ctr"/>\
                <a:endParaRPr lang="en-US"/></a:p></p:txBody></p:sp>
                """
        }
    }

    /// The id of the slide's relationship to an image, adding one if needed.
    private mutating func relationshipID(forImage path: String) -> String {
        relationshipID(for: path, type: OOXML.RelationshipType.image)
    }

    /// The id of the slide's relationship of `type` to a part, adding one if needed.
    public mutating func relationshipID(for path: String, type: String) -> String {
        if let existing = relationships.first(where: {
            $0.type == type && !$0.isExternal && PackagePath.resolve($0.target, from: partPath) == path
        }) {
            return existing.id
        }
        let id = Relationship.unusedID(in: relationships)
        relationships.append(Relationship(id: id, type: type, target: PackagePath.relativeTarget(to: path, from: partPath)))
        return id
    }

    // MARK: - Patching

    private mutating func writeMembers(_ members: [SlideShape], into group: XMLElement) {
        let existing = group.children.compactMap { child -> (Int, XMLElement)? in
            guard let id = ShapeParser.commonProperties(of: child)?.attribute("id").flatMap(Int.init) else { return nil }
            return (id, child)
        }
        var elements = Dictionary(existing) { first, _ in first }
        // Members go where the first of them was, after the group's own properties.
        var position = existing.first.flatMap { first in group.children.firstIndex { $0 === first.1 } } ?? group.children.count
        for (_, child) in existing { group.removeChild(child) }
        position = min(position, group.children.count)
        for member in members {
            var element = elements.removeValue(forKey: member.shapeID)
            if element == nil || !member.edits.isEmpty || member.hasEditedMembers,
               let xml = xml(for: member), let written = fragment(xml) {
                element = written
            }
            guard let element else { continue }
            group.insertChild(element, at: position)
            position += 1
        }
    }

    /// The element holding a shape's visual properties.
    private func properties(of element: XMLElement) -> XMLElement? {
        element.firstChild(named: "spPr") ?? element.firstChild(named: "grpSpPr")
    }

    private func writeTransform(of shape: SlideShape, into element: XMLElement) {
        let transform: XMLElement
        if element.name == "graphicFrame" {
            if let existing = element.firstChild(named: "xfrm") {
                transform = existing
            } else {
                guard let created = fragment("<p:xfrm/>") else { return }
                element.insertChild(created, at: 1)
                transform = created
            }
        } else {
            guard let properties = properties(of: element) else { return }
            if let existing = properties.firstChild(named: "xfrm") {
                transform = existing
            } else {
                guard let created = fragment("<a:xfrm/>") else { return }
                properties.insertChild(created, at: 0)
                transform = created
            }
        }
        let rotation = Int((shape.rotation * 60_000).rounded())
        transform.setAttribute("rot", rotation == 0 ? nil : String(rotation))
        transform.setAttribute("flipH", shape.flipsHorizontally ? "1" : nil)
        transform.setAttribute("flipV", shape.flipsVertically ? "1" : nil)

        let offset = transform.firstChild(named: "off") ?? fragment("<a:off/>")
        let extent = transform.firstChild(named: "ext") ?? fragment("<a:ext/>")
        guard let offset, let extent else { return }
        offset.setAttribute("x", String(shape.frame.x))
        offset.setAttribute("y", String(shape.frame.y))
        extent.setAttribute("cx", String(max(shape.frame.width, 0)))
        extent.setAttribute("cy", String(max(shape.frame.height, 0)))
        if offset.parent == nil { transform.insertChild(offset, at: 0) }
        if extent.parent == nil { transform.insertChild(extent, at: 1) }
        if case .group(let group) = shape.kind {
            transform.firstChild(named: "chOff")?.setAttribute("x", String(group.childFrame.x))
            transform.firstChild(named: "chOff")?.setAttribute("y", String(group.childFrame.y))
            transform.firstChild(named: "chExt")?.setAttribute("cx", String(max(group.childFrame.width, 0)))
            transform.firstChild(named: "chExt")?.setAttribute("cy", String(max(group.childFrame.height, 0)))
        }
    }

    /// Names the preset the shape is drawn as, with its adjust values. A
    /// freeform outline is left as it was.
    private func writeGeometry(_ geometry: ShapeGeometry, into element: XMLElement) {
        guard case .preset(let name, let adjustments) = geometry,
              let preset = properties(of: element)?.firstChild(named: "prstGeom") else { return }
        preset.setAttribute("prst", name)
        let values = adjustments.sorted { $0.key < $1.key }
            .map { "<a:gd name=\"\(XMLLite.escape($0.key))\" fmla=\"val \($0.value)\"/>" }.joined()
        guard let list = fragment("<a:avLst>\(values)</a:avLst>") else { return }
        for old in preset.children(named: "avLst") { preset.removeChild(old) }
        preset.insertChild(list, at: 0)
    }

    /// Says which shapes a connector's ends are attached to, or that they are attached to none.
    private func writeConnections(of shape: SlideShape, into element: XMLElement) {
        guard element.name == "cxnSp",
              let ends = element.firstChild(named: "nvCxnSpPr")?.firstChild(named: "cNvCxnSpPr") else { return }
        for old in ends.children where old.name == "stCxn" || old.name == "endCxn" { ends.removeChild(old) }
        var index = ends.children.firstIndex { $0.name == "extLst" } ?? ends.children.count
        for (name, connection) in [("stCxn", shape.startConnection), ("endCxn", shape.endConnection)] {
            guard let connection,
                  let new = fragment("<a:\(name) id=\"\(connection.shapeID)\" idx=\"\(connection.site)\"/>") else { continue }
            ends.insertChild(new, at: index)
            index += 1
        }
    }

    /// Gives a copied shape, and everything inside it, ids of its own.
    private func writeIdentity(of shape: SlideShape, into element: XMLElement) {
        var next = shape.shapeID
        func renumber(_ element: XMLElement) {
            if element.name == "cNvPr" {
                element.setAttribute("id", String(next))
                // Children of a copied group are numbered well clear of the slide's own.
                next = next == shape.shapeID ? shape.shapeID * 1_000 + 1 : next + 1
            }
            element.children.forEach(renumber)
        }
        renumber(element)
    }

    /// A fill as DrawingML, a picture fill naming its image by a
    /// relationship of the slide's, added if the slide has none to it.
    public mutating func fillXML(_ fill: Fill) -> String {
        switch fill {
        case .picture(let path, let effects), .tiledPicture(let path, let effects, _):
            let reference = relationshipID(forImage: path)
            let layout = if case .tiledPicture(_, _, let tile) = fill {
                tile.xml
            } else {
                "<a:stretch><a:fillRect/></a:stretch>"
            }
            return "<a:blipFill dpi=\"0\" rotWithShape=\"1\"><a:blip r:embed=\"\(reference)\">\(effects.xml)</a:blip>"
                + "<a:srcRect/>\(layout)</a:blipFill>"
        default:
            return fill.xml
        }
    }

    private mutating func writeFill(_ fill: Fill, into element: XMLElement) {
        guard let properties = properties(of: element), let new = fragment(fillXML(fill)) else { return }
        for child in properties.children where Fill.elementNames.contains(child.name) {
            properties.removeChild(child)
        }
        let after = properties.children.lastIndex { ["xfrm", "prstGeom", "custGeom"].contains($0.name) }
        properties.insertChild(new, at: (after ?? -1) + 1)
    }

    /// Replaces the shape's effects with its shadow, reflection, glow, soft
    /// edges and inner shadow, or with none at all, which outranks any its
    /// style would give it; and its camera, lights, bevel and depth.
    private func writeEffects(of shape: SlideShape, into element: XMLElement) {
        guard let properties = properties(of: element) else { return }
        for child in properties.children where child.name == "effectDag" { properties.removeChild(child) }
        // A preset shadow or a blur, which Dazzle draws but does not edit, stays as it was.
        guard let effects = properties.firstChild(named: "effectLst") ?? fragment("<a:effectLst/>") else { return }
        if effects.parent !== properties {
            let before = properties.children.firstIndex { ["scene3d", "sp3d", "extLst"].contains($0.name) }
            properties.insertChild(effects, at: before ?? properties.children.count)
        }
        if shape.shadow != nil {
            for old in effects.children(named: "prstShdw") { effects.removeChild(old) }
        }
        // Each effect that reads back as the model has it keeps its own spelling.
        replace("outerShdw", in: effects, with: shape.shadow?.xml) { Shadow(element: $0) == shape.shadow }
        replace("reflection", in: effects, with: shape.reflection?.xml) { Reflection(element: $0) == shape.reflection }
        replace("glow", in: effects, with: shape.effects.glow?.xml) { Glow(element: $0) == shape.effects.glow }
        replace("innerShdw", in: effects, with: shape.effects.innerShadow?.xml) {
            InnerShadow(element: $0) == shape.effects.innerShadow
        }
        replace("softEdge", in: effects, with: shape.effects.softEdge.map { "<a:softEdge rad=\"\($0)\"/>" }) {
            $0.attribute("rad").flatMap(Int.init) == shape.effects.softEdge
        }
        let order = ["blur", "fillOverlay", "glow", "innerShdw", "outerShdw", "prstShdw", "reflection", "softEdge"]
        effects.reorderChildren(effects.children.sorted {
            (order.firstIndex(of: $0.name) ?? order.count) < (order.firstIndex(of: $1.name) ?? order.count)
        })
        // The camera and lights, then the bevel and depth, after the effects and before any extensions.
        replace("scene3d", in: properties, with: shape.scene3D?.xml) { Scene3D(element: $0) == shape.scene3D }
        replace("sp3d", in: properties, with: shape.shape3D?.xml) { Shape3D(element: $0) == shape.shape3D }
        let ranks = ["scene3d": 1, "sp3d": 2, "extLst": 3]
        properties.reorderChildren(properties.children.enumerated().sorted {
            (ranks[$0.element.name] ?? 0, $0.offset) < (ranks[$1.element.name] ?? 0, $1.offset)
        }.map(\.element))
    }

    /// Takes out `parent`'s `name` children that `keeps` turns down, and adds
    /// `xml` at the end in their place, unless one it keeps is left.
    private func replace(_ name: String, in parent: XMLElement, with xml: String?, keeps: (XMLElement) -> Bool) {
        for old in parent.children(named: name) where xml == nil || !keeps(old) { parent.removeChild(old) }
        if let xml, parent.firstChild(named: name) == nil, let new = fragment(xml) {
            parent.insertChild(new, at: parent.children.count)
        }
    }

    /// Writes the outline's fill, width, compound, cap, dash, join and
    /// arrowheads over what the file had, keeping anything else.
    private func writeLine(_ line: LineStyle, into element: XMLElement) {
        guard let properties = properties(of: element) else { return }
        let outline: XMLElement
        if let existing = properties.firstChild(named: "ln") {
            outline = existing
        } else {
            guard let created = fragment("<a:ln/>") else { return }
            let after = properties.children.lastIndex {
                ["xfrm", "prstGeom", "custGeom"].contains($0.name) || Fill.elementNames.contains($0.name)
            }
            properties.insertChild(created, at: (after ?? -1) + 1)
            outline = created
        }
        if let width = line.width { outline.setAttribute("w", String(width)) }
        if let cap = line.cap { outline.setAttribute("cap", cap) }
        if let compound = line.compound { outline.setAttribute("cmpd", compound) }
        func place(_ xml: String?, replacing names: Set<String>) {
            for child in outline.children where names.contains(child.name) { outline.removeChild(child) }
            guard let xml, let new = fragment(xml) else { return }
            let before = outline.children.firstIndex { Self.lineChildOrder(of: $0.name) > Self.lineChildOrder(of: new.name) }
            outline.insertChild(new, at: before ?? outline.children.count)
        }
        // The fill as read stays as it was, picture and all, unless it was changed.
        if let fill = line.fill, Fill.parse(in: outline, image: { _ in nil }) != fill {
            place(fill.xml, replacing: Fill.elementNames)
        }
        if let dash = line.dash { place("<a:prstDash val=\"\(XMLLite.escape(dash))\"/>", replacing: ["prstDash", "custDash"]) }
        if let join = line.join { place(join.xml, replacing: ["round", "bevel", "miter"]) }
        place(line.head.map { "<a:headEnd type=\"\(XMLLite.escape($0))\"/>" }, replacing: ["headEnd"])
        place(line.tail.map { "<a:tailEnd type=\"\(XMLLite.escape($0))\"/>" }, replacing: ["tailEnd"])
    }

    /// Where a child of `a:ln` goes among its siblings.
    private static func lineChildOrder(of name: String) -> Int {
        switch name {
        case "noFill", "solidFill", "gradFill", "pattFill": 0
        case "prstDash", "custDash": 1
        case "round", "bevel", "miter": 2
        case "headEnd": 3
        case "tailEnd": 4
        default: 5
        }
    }

    private mutating func writeText(_ text: TextBody, into element: XMLElement) {
        let body: XMLElement
        if let existing = element.firstChild(named: "txBody") {
            body = existing
        } else {
            guard let created = fragment("<p:txBody><a:bodyPr/><a:lstStyle/></p:txBody>") else { return }
            let before = element.children.firstIndex { $0.name == "extLst" } ?? element.children.count
            element.insertChild(created, at: before)
            body = created
        }
        // Columns the text is set in, which the file may not have said yet.
        if let properties = body.firstChild(named: "bodyPr") {
            if let count = text.properties.columnCount { properties.setAttribute("numCol", String(count)) }
            if let spacing = text.properties.columnSpacing { properties.setAttribute("spcCol", String(spacing)) }
            if let rightToLeft = text.properties.columnsRightToLeft { properties.setAttribute("rtlCol", rightToLeft ? "1" : "0") }
            if case .normal(let scale, let reduction) = text.properties.autofit { writeShrink(scale, reduction, into: properties) }
            // The WordArt warp, first among bodyPr's children. One that reads back the same is kept as it was.
            for old in properties.children(named: "prstTxWarp") where TextWarp(element: old) != text.properties.warp {
                properties.removeChild(old)
            }
            if let warp = text.properties.warp, properties.firstChild(named: "prstTxWarp") == nil,
               let element = fragment(warp.xml) {
                properties.insertChild(element, at: 0)
            }
        }
        for paragraph in body.children(named: "p") {
            body.removeChild(paragraph)
        }
        let paragraphs = text.paragraphs.isEmpty ? [Paragraph(runs: [])] : text.paragraphs
        for paragraph in paragraphs {
            if let element = fragment(paragraphXML(paragraph)) {
                body.insertChild(element, at: body.children.count)
            }
        }
    }

    /// Writes the text styles a placeholder hands down into its `a:lstStyle`,
    /// over what each level said already.
    private mutating func writeListStyle(_ style: ListStyle, into element: XMLElement) {
        guard let body = element.firstChild(named: "txBody") else { return }
        let list: XMLElement
        if let existing = body.firstChild(named: "lstStyle") {
            list = existing
        } else {
            guard let created = fragment("<a:lstStyle/>") else { return }
            body.insertChild(created, at: body.firstChild(named: "bodyPr") == nil ? 0 : 1)
            list = created
        }
        for number in style.levels.keys.sorted() {
            guard let properties = style.levels[number] else { continue }
            let name = "lvl\(number)pPr"
            guard let level = list.firstChild(named: name) ?? fragment("<a:\(name)/>") else { continue }
            apply(properties, to: level)
            let existing = level.firstChild(named: "defRPr")
            if existing != nil || properties.defaultRun != RunProperties() {
                let source = existing.flatMap { XMLLite.serialize($0, inheritedNamespaces: fragmentNamespaces) } ?? "<a:defRPr/>"
                if let run = fragment(runPropertiesXML(properties.defaultRun, source: source, name: "defRPr")) {
                    if let existing {
                        level.replaceChild(existing, with: run)
                    } else {
                        let before = level.children.firstIndex { $0.name == "extLst" }
                        level.insertChild(run, at: before ?? level.children.count)
                    }
                }
            }
            guard level.parent == nil, !level.attributes.isEmpty || !level.children.isEmpty else { continue }
            // Levels go in order, after `defPPr` and before any extensions.
            let before = list.children.firstIndex { child in
                if child.name == "extLst" { return true }
                guard child.name.hasPrefix("lvl"), let other = Int(child.name.dropFirst(3).prefix(1)) else { return false }
                return other > number
            }
            list.insertChild(level, at: before ?? list.children.count)
        }
    }

    /// Says in `a:bodyPr` how far its text is shrunk to fit, so other apps
    /// set it the same size, in place of how it was fitted before.
    private func writeShrink(_ scale: Double, _ reduction: Double, into properties: XMLElement) {
        let fitNames: Set = ["noAutofit", "normAutofit", "spAutoFit"]
        let at = properties.children.firstIndex { fitNames.contains($0.name) }
            ?? properties.children.firstIndex { $0.name != "prstTxWarp" }
            ?? properties.children.count
        for child in properties.children where fitNames.contains(child.name) { properties.removeChild(child) }
        var xml = "<a:normAutofit"
        let fontScale = Int((scale * 100_000).rounded())
        let lineSpacingReduction = Int((reduction * 100_000).rounded())
        if fontScale < 100_000 { xml += " fontScale=\"\(fontScale)\"" }
        if lineSpacingReduction > 0 { xml += " lnSpcReduction=\"\(lineSpacingReduction)\"" }
        guard let element = fragment(xml + "/>") else { return }
        properties.insertChild(element, at: min(at, properties.children.count))
    }

    // MARK: - Links

    /// Replaces an element's `a:hlinkClick` with `link` and its ScreenTip,
    /// or with none.
    private mutating func writeLink(_ link: Hyperlink?, tooltip: String?, into element: XMLElement, before names: Set<String>, atStart: Bool = false) {
        for child in element.children(named: "hlinkClick") { element.removeChild(child) }
        guard let link, let xml = linkXML(link, tooltip: tooltip), let new = fragment(xml) else { return }
        let before = element.children.firstIndex { names.contains($0.name) }
        element.insertChild(new, at: before ?? (atStart ? 0 : element.children.count))
    }

    /// A link's `a:hlinkClick`, with the relationship it needs added.
    private mutating func linkXML(_ link: Hyperlink, tooltip: String?) -> String? {
        switch link {
        case .url(let address):
            let id: String
            if let existing = relationships.first(where: {
                $0.type == OOXML.RelationshipType.hyperlink && $0.isExternal && $0.target == address
            }) {
                id = existing.id
            } else {
                id = Relationship.unusedID(in: relationships)
                relationships.append(Relationship(id: id, type: OOXML.RelationshipType.hyperlink, target: address, isExternal: true))
            }
            return link.xml(relationshipID: id, tooltip: tooltip)
        case .slide(let slideID):
            guard let path = slidePath(slideID) else { return nil }
            return link.xml(relationshipID: relationshipID(for: path, type: OOXML.RelationshipType.slide), tooltip: tooltip)
        default:
            return link.xml(relationshipID: nil, tooltip: tooltip)
        }
    }

    // MARK: - Pictures

    /// Points the picture at its image, and cuts it as its crop says.
    private mutating func writePicture(_ picture: SlideShape.Picture, into element: XMLElement) {
        guard let fill = element.firstChild(named: "blipFill") else { return }
        if let path = picture.imagePath, let blip = fill.firstChild(named: "blip") {
            blip.setAttribute("embed", relationshipID(forImage: path))
            for child in blip.children where BlipEffects.colorElementNames.contains(child.name) {
                blip.removeChild(child)
            }
            if let effects = fragment("<a:blip>\(picture.effects.colorXML)</a:blip>") {
                for child in effects.children { blip.insertChild(child, at: blip.children.firstIndex { $0.name == "extLst" } ?? blip.children.count) }
            }
            // Artistic effects the blip was read with stay as they were, original picture and all.
            let hasArtistic = blip.firstChild(named: "extLst")?.children(named: "ext").contains { $0.firstChild(named: "imgProps") != nil } ?? false
            if !hasArtistic, let list = fragment("<a:blip>\(picture.effects.artisticXML)</a:blip>")?.firstChild(named: "extLst") {
                if let existing = blip.firstChild(named: "extLst") {
                    for ext in list.children { existing.insertChild(ext, at: 0) }
                } else {
                    blip.insertChild(list, at: blip.children.count)
                }
            }
        }
        fill.firstChild(named: "srcRect").map(fill.removeChild)
        let edges = [("l", picture.cropLeft), ("t", picture.cropTop), ("r", picture.cropRight), ("b", picture.cropBottom)]
            .filter { $0.1 != 0 }
            .map { " \($0.0)=\"\(Int(($0.1 * 100_000).rounded()))\"" }
        guard !edges.isEmpty, let crop = fragment("<a:srcRect\(edges.joined())/>") else { return }
        let after = fill.children.firstIndex { $0.name == "blip" }
        fill.insertChild(crop, at: (after ?? -1) + 1)
    }

    /// Writes a video or sound's trim and fades into its `p14:media`, which
    /// PowerPoint 2010 and later read; the rest of how it plays is in the
    /// slide's timing.
    private func writeMediaTiming(_ media: SlideShape.Media, into element: XMLElement) {
        let details = element.children.first { $0.name.hasPrefix("nv") }?.firstChild(named: "nvPr")
        guard let embedded = details?.firstChild(named: "extLst")?.children
            .compactMap({ $0.firstChild(named: "media") }).first else { return }
        let prefix = embedded.qualifiedName.split(separator: ":").dropLast().last.map(String.init) ?? "p14"
        let uri = embedded.sourceNamespaceBinding(forPrefix: prefix) ?? Self.powerPoint2010
        let namespaces = fragmentNamespaces.merging([prefix: uri]) { _, new in new }
        for name in ["trim", "fade"] { embedded.firstChild(named: name).map(embedded.removeChild) }
        func ms(_ seconds: Double) -> String { String(Int((max(seconds, 0) * 1_000).rounded())) }
        var added: [String] = []
        if media.trimStart > 0 || media.trimEnd > 0 {
            let start = media.trimStart > 0 ? " st=\"\(ms(media.trimStart))\"" : ""
            let end = media.trimEnd > 0 ? " end=\"\(ms(media.trimEnd))\"" : ""
            added.append("<\(prefix):trim\(start)\(end)/>")
        }
        if media.fadeIn > 0 || media.fadeOut > 0 {
            let fadeIn = media.fadeIn > 0 ? " in=\"\(ms(media.fadeIn))\"" : ""
            let fadeOut = media.fadeOut > 0 ? " out=\"\(ms(media.fadeOut))\"" : ""
            added.append("<\(prefix):fade\(fadeIn)\(fadeOut)/>")
        }
        // Trim, then fade, before any bookmarks and extensions.
        for (offset, xml) in added.enumerated() {
            if let child = XMLLite.fragment(xml, namespaces: namespaces) { embedded.insertChild(child, at: offset) }
        }
    }

    private static let powerPoint2010 = "http://schemas.microsoft.com/office/powerpoint/2010/main"

    // MARK: - Tables

    /// Writes the table's grid, rows and cells from the model. Rows, columns
    /// and cells the file had keep their elements, extensions and all, with
    /// only what changed rewritten; ones Dazzle added are built afresh.
    private mutating func writeTable(_ table: SlideTable, into element: XMLElement) {
        guard let data = element.firstChild(named: "graphic")?.firstChild(named: "graphicData"),
              let grid = data.firstChild(named: "tbl") else { return }
        let properties = table.sourceProperties.flatMap(fragment) ?? grid.firstChild(named: "tblPr") ?? fragment("<a:tblPr/>")
        guard let properties else { return }
        for option in SlideTable.StyleOption.allCases {
            properties.setAttribute(option.attribute, table[option] ? "1" : nil)
        }
        if let styleID = table.styleID, properties.firstChild(named: "tableStyleId") == nil,
           let style = fragment("<a:tableStyleId>\(XMLLite.escape(styleID))</a:tableStyleId>") {
            properties.insertChild(style, at: properties.children.count)
        }
        let extensions = grid.firstChild(named: "extLst")
        let sourceGrid = grid.firstChild(named: "tblGrid")
        let sourceColumns = sourceGrid?.children(named: "gridCol") ?? []
        let sourceRows = grid.children(named: "tr")
        for child in grid.children { grid.removeChild(child) }
        grid.insertChild(properties, at: 0)

        // Each column's element in the file, used once at most.
        var usedColumns = Set<Int>()
        let columnSources: [Int?] = table.columnWidths.indices.map { index in
            guard table.sourceColumns.count == table.columnWidths.count, let source = table.sourceColumns[index],
                  sourceColumns.indices.contains(source), usedColumns.insert(source).inserted else { return nil }
            return source
        }
        if let columnGrid = sourceGrid ?? fragment("<a:tblGrid/>") {
            for child in columnGrid.children(named: "gridCol") { columnGrid.removeChild(child) }
            var columnIDs = IdentifierPool(sourceColumns, name: "colId")
            for (index, width) in table.columnWidths.enumerated() {
                let column: XMLElement?
                if let source = columnSources[index] {
                    column = sourceColumns[source]
                    if column?.attribute("w").flatMap(Int.init) != width { column?.setAttribute("w", String(width)) }
                } else {
                    column = fragment("<a:gridCol w=\"\(width)\"/>")
                    if let column, let ids = columnIDs.extensions(using: fragmentNamespaces) {
                        column.insertChild(ids, at: column.children.count)
                    }
                }
                if let column { columnGrid.insertChild(column, at: index) }
            }
            grid.insertChild(columnGrid, at: grid.children.count)
        }

        var rowIDs = IdentifierPool(sourceRows, name: "rowId")
        var usedRows = Set<Int>()
        for row in table.rows {
            let source = row.sourceIndex.flatMap { sourceRows.indices.contains($0) && usedRows.insert($0).inserted ? $0 : nil }
            let rowElement: XMLElement
            if let source {
                rowElement = sourceRows[source]
                if rowElement.attribute("h").flatMap(Int.init) != row.height { rowElement.setAttribute("h", String(row.height)) }
            } else {
                guard let fresh = fragment("<a:tr h=\"\(row.height)\"/>") else { continue }
                if let ids = rowIDs.extensions(using: fragmentNamespaces) { fresh.insertChild(ids, at: 0) }
                rowElement = fresh
            }
            let sourceCells = rowElement.children(named: "tc")
            for cell in sourceCells { rowElement.removeChild(cell) }
            let originals = source.flatMap { table.sourceCells.indices.contains($0) ? table.sourceCells[$0] : nil } ?? []
            var usedCells = Set<Int>()
            var position = 0
            for (index, cell) in row.cells.enumerated() {
                let cellElement: XMLElement?
                if source != nil, columnSources.indices.contains(index), let column = columnSources[index],
                   sourceCells.indices.contains(column), usedCells.insert(column).inserted {
                    cellElement = update(sourceCells[column], to: cell, from: originals.indices.contains(column) ? originals[column] : nil)
                } else {
                    cellElement = self.cellElement(cell)
                }
                guard let cellElement else { continue }
                rowElement.insertChild(cellElement, at: position)
                position += 1
            }
            grid.insertChild(rowElement, at: grid.children.count)
        }
        if let extensions { grid.insertChild(extensions, at: grid.children.count) }
    }

    /// The `a16:rowId` or `a16:colId` values a table's rows or columns carry,
    /// and new ones for rows or columns Dazzle adds, if the table uses them.
    private struct IdentifierPool {
        private var template: XMLElement?
        private let name: String
        private var used: Set<String> = []

        init(_ elements: [XMLElement], name: String) {
            self.name = name
            for element in elements {
                for entry in element.firstChild(named: "extLst")?.children(named: "ext") ?? [] {
                    guard let id = entry.firstChild(named: name) else { continue }
                    if template == nil { template = entry }
                    if let value = id.attribute("val") { used.insert(value) }
                }
            }
        }

        /// An `a:extLst` holding a copy of the table's own ID extension with a value none of its others has.
        mutating func extensions(using namespaces: [String: String]) -> XMLElement? {
            guard let template, let entry = XMLLite.serialize(template, inheritedNamespaces: namespaces),
                  let list = XMLLite.fragment("<a:extLst>\(entry)</a:extLst>", namespaces: namespaces),
                  let id = list.firstChild(named: "ext")?.firstChild(named: name) else { return nil }
            var value: String
            repeat { value = String(UInt32.random(in: 1...UInt32.max)) } while used.contains(value)
            used.insert(value)
            id.setAttribute("val", value)
            return list
        }
    }

    /// A cell the file had, with only what differs from how it was read rewritten.
    private mutating func update(_ element: XMLElement, to cell: SlideTable.Cell, from original: SlideTable.Cell?) -> XMLElement {
        func flag(_ key: String, _ value: Bool) {
            if ["1", "true"].contains(element.attribute(key)) != value { element.setAttribute(key, value ? "1" : nil) }
        }
        func span(_ key: String, _ value: Int) {
            if (element.attribute(key).flatMap(Int.init) ?? 1) != value { element.setAttribute(key, value > 1 ? String(value) : nil) }
        }
        span("gridSpan", cell.columnSpan)
        span("rowSpan", cell.rowSpan)
        flag("hMerge", cell.isHorizontalMerge)
        flag("vMerge", cell.isVerticalMerge)

        if original == nil || cell.text != original?.text || cell.sourceBody != original?.sourceBody {
            for body in element.children(named: "txBody") { element.removeChild(body) }
            if let body = bodyElement(for: cell) { element.insertChild(body, at: 0) }
        }

        var properties = element.firstChild(named: "tcPr")
        if properties == nil || original == nil || cell.sourceProperties != original?.sourceProperties {
            if let old = properties { element.removeChild(old) }
            properties = cell.sourceProperties.flatMap(fragment) ?? fragment("<a:tcPr/>")
            if let properties {
                let before = element.children.firstIndex { $0.name == "extLst" }
                element.insertChild(properties, at: before ?? element.children.count)
            }
        }
        if let properties { apply(cell, to: properties) }
        return element
    }

    private mutating func cellElement(_ cell: SlideTable.Cell) -> XMLElement? {
        guard let element = fragment("<a:tc/>") else { return nil }
        element.setAttribute("gridSpan", cell.columnSpan > 1 ? String(cell.columnSpan) : nil)
        element.setAttribute("rowSpan", cell.rowSpan > 1 ? String(cell.rowSpan) : nil)
        element.setAttribute("hMerge", cell.isHorizontalMerge ? "1" : nil)
        element.setAttribute("vMerge", cell.isVerticalMerge ? "1" : nil)
        if let body = bodyElement(for: cell) { element.insertChild(body, at: element.children.count) }
        if let properties = cell.sourceProperties.flatMap(fragment) ?? fragment("<a:tcPr/>") {
            apply(cell, to: properties)
            element.insertChild(properties, at: element.children.count)
        }
        return element
    }

    private mutating func bodyElement(for cell: SlideTable.Cell) -> XMLElement? {
        guard let body = cell.sourceBody.flatMap(fragment) ?? fragment("<a:txBody><a:bodyPr/><a:lstStyle/></a:txBody>") else {
            return nil
        }
        for paragraph in body.children(named: "p") { body.removeChild(paragraph) }
        let paragraphs = cell.text?.paragraphs.nilIfEmpty ?? [Paragraph(runs: [])]
        for paragraph in paragraphs {
            if let paragraphElement = fragment(paragraphXML(paragraph)) {
                body.insertChild(paragraphElement, at: body.children.count)
            }
        }
        return body
    }

    /// Writes the cell's margins, anchor and fill into its `a:tcPr` where they differ from what it says.
    private func apply(_ cell: SlideTable.Cell, to properties: XMLElement) {
        func set(_ key: String, _ value: String?) {
            if let value, properties.attribute(key) != value { properties.setAttribute(key, value) }
        }
        set("marL", cell.marginLeft.map(String.init))
        set("marR", cell.marginRight.map(String.init))
        set("marT", cell.marginTop.map(String.init))
        set("marB", cell.marginBottom.map(String.init))
        set("anchor", cell.anchor?.rawValue)
        // A picture fill is left as the file had it, and so is any other that reads back as the model has it.
        switch cell.fill {
        case .picture?, .tiledPicture?:
            return
        default:
            guard Fill.parse(in: properties, image: { $0 }) != cell.fill else { return }
        }
        for child in properties.children where Fill.elementNames.contains(child.name) { properties.removeChild(child) }
        if let fill = cell.fill, let fillElement = fragment(fill.xml) {
            let before = properties.children.firstIndex { ["headers", "extLst"].contains($0.name) }
            properties.insertChild(fillElement, at: before ?? properties.children.count)
        }
    }

    // MARK: - Paragraphs

    public mutating func paragraphXML(_ paragraph: Paragraph) -> String {
        var xml = "<a:p>"
        if let properties = paragraphPropertiesXML(paragraph) { xml += properties }
        for run in paragraph.runs {
            let properties = runPropertiesXML(run.properties, source: run.sourceProperties, name: "rPr")
            switch run.kind {
            case .lineBreak:
                xml += "<a:br>\(properties)</a:br>"
            case .field(let type):
                let id = run.fieldID ?? "{\(UUID().uuidString)}"
                xml += "<a:fld id=\"\(XMLLite.escape(id))\" type=\"\(XMLLite.escape(type))\">\(properties)"
                    + "<a:t>\(XMLLite.escape(run.text))</a:t></a:fld>"
            case .equation(let equation):
                xml += equation.officeMath { self.runPropertiesXML($0, source: nil, name: "rPr") }
            case .text:
                let lines = run.text.components(separatedBy: "\u{2028}")
                for (index, line) in lines.enumerated() {
                    if index > 0 { xml += "<a:br>\(properties)</a:br>" }
                    if !line.isEmpty { xml += "<a:r>\(properties)<a:t>\(XMLLite.escape(line))</a:t></a:r>" }
                }
            }
        }
        let end = paragraph.endProperties ?? paragraph.runs.last?.properties ?? RunProperties()
        xml += runPropertiesXML(end, source: paragraph.sourceEndProperties, name: "endParaRPr")
        return xml + "</a:p>"
    }

    private func paragraphPropertiesXML(_ paragraph: Paragraph) -> String? {
        let element = paragraph.sourceProperties.flatMap(fragment) ?? fragment("<a:pPr/>")
        guard let element else { return nil }
        apply(paragraph.properties, to: element)
        guard !element.attributes.isEmpty || !element.children.isEmpty else { return nil }
        return XMLLite.serialize(element, inheritedNamespaces: fragmentNamespaces)
    }

    /// Lays paragraph properties over an `a:pPr`, or a list style's level.
    private func apply(_ properties: ParagraphProperties, to element: XMLElement) {
        if let alignment = properties.alignment {
            element.setAttribute("algn", alignment.rawValue)
        }
        if let level = properties.level {
            element.setAttribute("lvl", level == 0 ? nil : String(level))
        }
        if let margin = properties.marginLeft { element.setAttribute("marL", String(margin)) }
        if let indent = properties.indent { element.setAttribute("indent", String(indent)) }
        if let size = properties.defaultTabSize { element.setAttribute("defTabSz", String(size)) }
        if let rightToLeft = properties.isRightToLeft { element.setAttribute("rtl", rightToLeft ? "1" : "0") }

        // Children, each in its place in the schema's order.
        func place(_ xml: String, replacing names: Set<String>) {
            for child in element.children where names.contains(child.name) { element.removeChild(child) }
            guard let new = fragment(xml) else { return }
            let before = element.children.firstIndex { Self.paragraphChildOrder(of: $0.name) > Self.paragraphChildOrder(of: new.name) }
            element.insertChild(new, at: before ?? element.children.count)
        }
        func spacing(_ value: Spacing) -> String {
            switch value {
            case .percent(let percent): "<a:spcPct val=\"\(Int((percent * 100_000).rounded()))\"/>"
            case .points(let points): "<a:spcPts val=\"\(Int((points * 100).rounded()))\"/>"
            }
        }
        if let line = properties.lineSpacing { place("<a:lnSpc>\(spacing(line))</a:lnSpc>", replacing: ["lnSpc"]) }
        if let before = properties.spaceBefore { place("<a:spcBef>\(spacing(before))</a:spcBef>", replacing: ["spcBef"]) }
        if let after = properties.spaceAfter { place("<a:spcAft>\(spacing(after))</a:spcAft>", replacing: ["spcAft"]) }
        if let stops = properties.tabStops { place(TabStop.xml(stops), replacing: ["tabLst"]) }
        if let font = properties.bulletFont {
            place("<a:buFont typeface=\"\(XMLLite.escape(font))\"/>", replacing: ["buFont", "buFontTx"])
        }
        let bullets: Set<String> = ["buNone", "buAutoNum", "buChar", "buBlip"]
        switch properties.bullet {
        case .none?: place("<a:buNone/>", replacing: bullets)
        case .character(let character)?: place("<a:buChar char=\"\(XMLLite.escape(character))\"/>", replacing: bullets)
        case .autoNumber(let scheme, let start)?:
            let startAt = start == 1 ? "" : " startAt=\"\(start)\""
            place("<a:buAutoNum type=\"\(XMLLite.escape(scheme))\"\(startAt)/>", replacing: bullets)
        // Only ever read from the file, whose `a:buBlip` and its relationship are kept as they were.
        case .picture?, nil: break
        }
    }

    /// Where a child of `a:pPr` goes among its siblings.
    private static func paragraphChildOrder(of name: String) -> Int {
        switch name {
        case "lnSpc": 0
        case "spcBef": 1
        case "spcAft": 2
        case "buClrTx", "buClr": 3
        case "buSzTx", "buSzPct", "buSzPts": 4
        case "buFontTx", "buFont": 5
        case "buNone", "buAutoNum", "buChar", "buBlip": 6
        case "tabLst": 7
        case "defRPr": 8
        default: 9
        }
    }

    /// Run properties as the file had them, with what Dazzle models laid over.
    public mutating func runPropertiesXML(_ properties: RunProperties, source: String?, name: String) -> String {
        var element = source.flatMap(fragment) ?? fragment("<a:\(name) lang=\"en-US\" dirty=\"0\"/>")
        if let existing = element, existing.name != name, let renamed = fragment("<a:\(name)/>") {
            // `endParaRPr` lending its properties to a run, or the other way round.
            for (key, value) in existing.attributes { renamed.setAttribute(key, value) }
            for child in existing.children { renamed.insertChild(child, at: renamed.children.count) }
            element = renamed
        }
        guard let element else { return "" }
        if let size = properties.size { element.setAttribute("sz", String(size)) }
        if let bold = properties.isBold { element.setAttribute("b", bold ? "1" : "0") }
        if let italic = properties.isItalic { element.setAttribute("i", italic ? "1" : "0") }
        if let underline = properties.underline { element.setAttribute("u", underline.rawValue) }
        if let strike = properties.strike { element.setAttribute("strike", strike.rawValue) }
        if let baseline = properties.baseline { element.setAttribute("baseline", baseline == 0 ? nil : String(baseline)) }
        if let spacing = properties.spacing { element.setAttribute("spc", spacing == 0 ? nil : String(spacing)) }
        if let paint = properties.fill, let fill = fragment(paint.xml) {
            for child in element.children where Fill.elementNames.contains(child.name) {
                element.removeChild(child)
            }
            let after = element.children.firstIndex { $0.name == "ln" }
            element.insertChild(fill, at: after.map { $0 + 1 } ?? 0)
        }
        // Outlines and shadows the file had are kept as written, with whatever Dazzle doesn't model.
        if let outline = properties.outline, element.firstChild(named: "ln") == nil, let line = fragment(outline.xml) {
            element.insertChild(line, at: 0)
        }
        if let shadow = properties.shadow, element.firstChild(named: "effectLst") == nil,
           element.firstChild(named: "effectDag") == nil, let effects = fragment(shadow.xml) {
            let after = element.children.lastIndex { $0.name == "ln" || Fill.elementNames.contains($0.name) }
            element.insertChild(effects, at: after.map { $0 + 1 } ?? 0)
        }
        // An underline colour the file had is kept as written.
        if let color = properties.underlineColor, !element.children.contains(where: { ["uFill", "uFillTx"].contains($0.name) }),
           let fill = fragment("<a:uFill><a:solidFill>\(color.xml)</a:solidFill></a:uFill>") {
            let before = element.children.firstIndex {
                ["latin", "ea", "cs", "sym", "hlinkClick", "hlinkMouseOver", "rtl", "extLst"].contains($0.name)
            }
            element.insertChild(fill, at: before ?? element.children.count)
        }
        switch properties.highlight {
        case .color(let color)?:
            if let highlight = fragment("<a:highlight>\(color.xml)</a:highlight>") {
                if let existing = element.firstChild(named: "highlight") {
                    element.replaceChild(existing, with: highlight)
                } else {
                    // A highlight follows the line, fill and effects, before underlines and typefaces.
                    let after = element.children.lastIndex {
                        ["ln", "effectLst", "effectDag"].contains($0.name) || Fill.elementNames.contains($0.name)
                    }
                    element.insertChild(highlight, at: after.map { $0 + 1 } ?? 0)
                }
            }
        case TextHighlight.none?:
            if let existing = element.firstChild(named: "highlight") { element.removeChild(existing) }
        case nil: break
        }
        if let font = properties.latinFont, let latin = fragment("<a:latin typeface=\"\(XMLLite.escape(font))\"/>") {
            if let existing = element.firstChild(named: "latin") {
                element.replaceChild(existing, with: latin)
            } else {
                // Typefaces come after fills and underlines, before links.
                let before = element.children.firstIndex {
                    ["ea", "cs", "sym", "hlinkClick", "hlinkMouseOver", "rtl", "extLst"].contains($0.name)
                }
                element.insertChild(latin, at: before ?? element.children.count)
            }
        }
        if let font = properties.eastAsianFont, let eastAsian = fragment("<a:ea typeface=\"\(XMLLite.escape(font))\"/>") {
            if let existing = element.firstChild(named: "ea") {
                if existing.attribute("typeface") != font { element.replaceChild(existing, with: eastAsian) }
            } else {
                let before = element.children.firstIndex { ["cs", "sym", "hlinkClick", "hlinkMouseOver", "rtl", "extLst"].contains($0.name) }
                element.insertChild(eastAsian, at: before ?? element.children.count)
            }
        }
        if let font = properties.complexScriptFont, let complex = fragment("<a:cs typeface=\"\(XMLLite.escape(font))\"/>") {
            if let existing = element.firstChild(named: "cs") {
                // Its other attributes, such as `pitchFamily`, describe the typeface it named.
                if existing.attribute("typeface") != font { element.replaceChild(existing, with: complex) }
            } else {
                // After the Latin and East Asian typefaces, before symbols and links.
                let before = element.children.firstIndex {
                    ["sym", "hlinkClick", "hlinkMouseOver", "rtl", "extLst"].contains($0.name)
                }
                element.insertChild(complex, at: before ?? element.children.count)
            }
        }
        // A link Dazzle does not follow is left as the file had it.
        if properties.link != .other, name == "rPr" {
            writeLink(properties.link, tooltip: properties.linkTooltip, into: element, before: ["hlinkMouseOver", "rtl", "extLst"])
        }
        return XMLLite.serialize(element, inheritedNamespaces: fragmentNamespaces) ?? ""
    }
}

private extension SlideShape {
    var hasEditedMembers: Bool {
        guard case .group(let group) = kind else { return false }
        return group.children.contains { !$0.edits.isEmpty || $0.hasEditedMembers }
    }
}
