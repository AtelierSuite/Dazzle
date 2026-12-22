import Foundation

/// Reads the shapes of one part — a slide, layout, master or SmartArt
/// drawing — into `SlideShape`s.
public final class ShapeParser {
    public let partPath: String
    public let relationships: [Relationship]
    /// Namespace bindings in scope at the shape tree, so a shape's captured
    /// XML need not repeat them.
    public let namespaces: [String: String]
    /// Where placeholders without a frame of their own find one: the
    /// layout's shapes, then the master's.
    public let inheritedShapes: [[SlideShape]]
    public let parts: PackageParts
    /// Whether to keep each top-level shape's XML for writing back. Only a
    /// slide's shapes are ever written.
    public let capturesSource: Bool

    public private(set) var features: Set<UnsupportedFeatureReport.Feature> = []
    /// Set when a shape's XML could not be captured, which means the part
    /// has to be written back exactly as it was read.
    public private(set) var hasUncapturableShape = false

    public init(
        partPath: String, relationships: [Relationship], namespaces: [String: String],
        inheritedShapes: [[SlideShape]] = [], parts: PackageParts, capturesSource: Bool = false
    ) {
        self.partPath = partPath
        self.relationships = relationships
        self.namespaces = namespaces
        self.inheritedShapes = inheritedShapes
        self.parts = parts
        self.capturesSource = capturesSource
    }

    /// The package path a relationship id points to, unless it points outside the package.
    public func target(of relationshipID: String) -> String? {
        guard let relationship = relationships.first(where: { $0.id == relationshipID }),
              !relationship.isExternal else { return nil }
        return PackagePath.resolve(relationship.target, from: partPath)
    }

    // MARK: - Shape trees

    public func shapes(in tree: XMLElement?) -> [SlideShape] {
        guard let tree else { return [] }
        return tree.children.compactMap { element in
            guard var shape = shape(from: element) else { return nil }
            shape.isHidden = ["1", "true"].contains(Self.commonProperties(of: element)?.attribute("hidden") ?? "")
            shape.altText = Self.description(of: element)
            let common = Self.commonProperties(of: element)
            shape.link = link(in: common)
            shape.linkTooltip = Hyperlink.tooltip(of: common?.firstChild(named: "hlinkClick"))
            if element.name == "AlternateContent" { Self.applyZooms(SlideZoom.zooms(in: element), to: &shape) }
            if capturesSource {
                if let source = XMLLite.serialize(element, inheritedNamespaces: namespaces) {
                    shape.source = source
                } else {
                    hasUncapturableShape = true
                }
            }
            return shape
        }
    }

    private func shape(from element: XMLElement) -> SlideShape? {
        switch element.name {
        case "sp": return autoShape(element, connector: false)
        case "cxnSp": return autoShape(element, connector: true)
        case "pic": return picture(element)
        case "grpSp": return group(element)
        case "graphicFrame": return graphicFrame(element)
        case "AlternateContent":
            // One of Office 2016's charts is drawn as itself, from the rendition
            // that has it, rather than from the picture of it kept for older readers.
            if let frame = element.firstChild(named: "Choice")?.children.first, frame.name == "graphicFrame",
               extendedChartPath(in: frame).flatMap({ Chart(path: $0, data: parts[$0]) }) != nil {
                var shape = graphicFrame(frame)
                shape.isLocked = true
                return shape
            }
            // Two renditions of one thing for different readers. The fallback
            // is the one every reader understands; it is drawn, and the whole
            // is kept as it was. An equation's fallback is only a picture of
            // it, so there the equation itself is the one drawn.
            let choice = element.firstChild(named: "Choice")?.children.first
            let fallback = choice.flatMap { MathParser.containsMath($0) ? $0 : nil }
                ?? element.firstChild(named: "Fallback")?.children.first ?? choice
            guard let fallback, var shape = shape(from: fallback) else { return nil }
            shape.isLocked = true
            return shape
        case "contentPart":
            if let strokes = ink(element) { return strokes }
            features.insert(.embeddedObjects)
            return SlideShape(
                shapeID: 0, name: "Ink", kind: .unsupported(String(localized: "Object.Ink", bundle: .engine)), frame: .zero
            )
        default:
            return nil
        }
    }

    private func ink(_ element: XMLElement) -> SlideShape? {
        guard let link = element.attribute("id"), let path = target(of: link), let data = parts[path],
              data.count <= 8_000_000, let root = try? XMLLite.parse(data), root.name == "ink",
              let id = Self.commonProperties(of: element)?.attribute("id").flatMap(Int.init), id > 0 else { return nil }
        var shape = SlideShape(shapeID: id, name: "Ink", kind: .shape, frame: .zero)
        applyTransform(element.firstChild(named: "xfrm"), to: &shape)
        guard shape.frame.width > 0, shape.frame.height > 0 else { return nil }
        var pending = [root], traces: [[CGPoint]] = []
        var color: UInt32 = 0, width = 19050
        var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
        var remaining = 100_000
        while let node = pending.popLast() {
            if node.name == "brushProperty", let value = node.attribute("value") {
                switch node.attribute("name") {
                case "color":
                    if value.hasPrefix("#"), value.count == 7, let rgb = UInt32(value.dropFirst(), radix: 16) { color = rgb }
                case "width":
                    if let size = Double(value), size > 0, size <= 10000 {
                        let scale: Double = switch node.attribute("units") {
                        case "mm": 36000
                        case "cm": 360000
                        case "pt": 12700
                        case "px": 9525
                        default: 360
                        }
                        width = Int(min(1_270_000, max(1, size * scale)))
                    }
                default: break
                }
            }
            guard node.name == "trace" else { pending.append(contentsOf: node.children.reversed()); continue }
            var points: [CGPoint] = []
            var prior = [0.0, 0.0], delta = prior, modes = [0, 0]
            for pair in node.text.split(separator: ",") {
                remaining -= 1
                guard remaining >= 0 else { return nil }
                let fields = pair.split(maxSplits: 2, whereSeparator: \.isWhitespace)
                guard fields.count >= 2 else { return nil }
                for axis in 0...1 {
                    var token = fields[axis]
                    if let prefix = token.first, let mode = ["!", "'", "\""].firstIndex(of: String(prefix)) {
                        modes[axis] = mode
                        token = token.dropFirst()
                    }
                    if token == "*" { continue }
                    guard let value = Double(token), abs(value) <= 1e9 else { return nil }
                    switch modes[axis] {
                    case 0: delta[axis] = value - prior[axis]
                    case 1: delta[axis] = value
                    default: delta[axis] += value
                    }
                    prior[axis] += delta[axis]
                    guard abs(prior[axis]) <= 1e10 else { return nil }
                }
                minX = min(minX, prior[0]); maxX = max(maxX, prior[0])
                minY = min(minY, prior[1]); maxY = max(maxY, prior[1])
                points.append(CGPoint(x: prior[0], y: prior[1]))
            }
            if !points.isEmpty { traces.append(points) }
        }
        guard !traces.isEmpty else { return nil }
        let w = max(1, maxX - minX), h = max(1, maxY - minY)
        var commands: [ShapeGeometry.CustomPath.Command] = []
        for trace in traces {
            for (index, point) in trace.enumerated() {
                let x = maxX == minX ? 0.5 : Double(point.x) - minX
                let y = maxY == minY ? 0.5 : Double(point.y) - minY
                commands.append(index == 0 ? .move(x, y) : .line(x, y))
                if trace.count == 1 { commands.append(.line(x + 0.001, y)) }
            }
        }
        shape.geometry = .custom([.init(width: w, height: h, isFilled: false, isStroked: true, commands: commands)])
        shape.fill = Fill.none
        shape.line = LineStyle(fill: .solid(.rgb(color)), width: width)
        shape.isLocked = true
        return shape
    }

    /// A slide or section zoom's picture leads where the zoom does; each
    /// picture of a summary zoom, in order, to its section.
    private static func applyZooms(_ zooms: [SlideZoom], to shape: inout SlideShape) {
        guard !zooms.isEmpty else { return }
        if case .group(var group) = shape.kind, zooms.count > 1 || group.children.count > 1 {
            for (index, zoom) in zip(group.children.indices, zooms) { group.children[index].link = .zoom(zoom) }
            shape.kind = .group(group)
        } else {
            shape.link = .zoom(zooms[0])
        }
    }

    // MARK: - Shapes

    /// A shape's `cNvPr`, looking inside an alternative's rendition if need be.
    static func commonProperties(of element: XMLElement) -> XMLElement? {
        var shape: XMLElement? = element
        if element.name == "AlternateContent" {
            let choice = element.firstChild(named: "Choice")?.children.first
            shape = choice.flatMap { MathParser.containsMath($0) ? $0 : nil }
                ?? (element.firstChild(named: "Fallback") ?? element.firstChild(named: "Choice"))?.children.first
        }
        return shape?.children.first { $0.name.hasPrefix("nv") }?.firstChild(named: "cNvPr")
    }

    /// A shape's `descr`.
    private static func description(of element: XMLElement) -> String? {
        commonProperties(of: element)?.attribute("descr")?.nilIfEmpty
    }

    /// The link an element's `a:hlinkClick` makes. A link to a slide names
    /// its part, until the slides have ids.
    public func link(in element: XMLElement?) -> Hyperlink? {
        let link = Hyperlink(element: element?.firstChild(named: "hlinkClick")) { id in
            relationships.first { $0.id == id }
        }
        if case .slidePart(let target) = link { return .slidePart(PackagePath.resolve(target, from: partPath)) }
        return link
    }

    private func nonVisualProperties(_ element: XMLElement) -> (id: Int, name: String, nv: XMLElement?) {
        let nonVisual = element.children.first { $0.name.hasPrefix("nv") }
        let common = nonVisual?.firstChild(named: "cNvPr")
        return (common?.attribute("id").flatMap(Int.init) ?? 0, common?.attribute("name") ?? "", nonVisual)
    }

    private func autoShape(_ element: XMLElement, connector: Bool) -> SlideShape {
        let (id, name, nonVisual) = nonVisualProperties(element)
        let placeholder = Placeholder(element: nonVisual?.firstChild(named: "nvPr")?.firstChild(named: "ph"))
        let properties = element.firstChild(named: "spPr")
        var shape = SlideShape(shapeID: id, name: name, kind: connector ? .connector : .shape, frame: .zero)
        shape.placeholder = placeholder
        shape.isTextBox = nonVisual?.firstChild(named: "cNvSpPr")?.attribute("txBox") == "1"
        if connector, let ends = nonVisual?.firstChild(named: "cNvCxnSpPr") {
            shape.startConnection = Self.connection(ends.firstChild(named: "stCxn"))
            shape.endConnection = Self.connection(ends.firstChild(named: "endCxn"))
        }
        applyTransform(properties?.firstChild(named: "xfrm"), to: &shape)
        shape.geometry = geometry(in: properties)
        shape.fill = Fill.parse(in: properties, image: target(of:))
        shape.line = properties?.firstChild(named: "ln").map(LineStyle.init(element:))
        applyEffects(properties, to: &shape)
        shape.style = StyleReferences(element: element.firstChild(named: "style"))
        shape.text = element.firstChild(named: "txBody").map(textBody)
        // An equation is drawn, but cannot be written back from what is read of it.
        if shape.text?.hasEquation == true { shape.isLocked = true }
        if let textTransform = element.firstChild(named: "txXfrm") {
            var holder = SlideShape(shapeID: 0, name: "", kind: .shape, frame: .zero)
            applyTransform(textTransform, to: &holder)
            shape.textFrame = holder.frame
        }
        inheritFrame(&shape)
        // A stand-in for an object a converted file had that Dazzle can't show.
        if let label = StandIn.label(in: nonVisual?.firstChild(named: "nvPr")) {
            shape.kind = .unsupported(label)
        }
        return shape
    }

    /// `a:stCxn` or `a:endCxn`: the shape and site an end of a connector is attached to.
    private static func connection(_ element: XMLElement?) -> SlideShape.Connection? {
        guard let id = element?.attribute("id").flatMap(Int.init) else { return nil }
        return SlideShape.Connection(shapeID: id, site: element?.attribute("idx").flatMap(Int.init) ?? 0)
    }

    private func picture(_ element: XMLElement) -> SlideShape {
        let (id, name, nonVisual) = nonVisualProperties(element)
        let blipFill = element.firstChild(named: "blipFill")
        var picture = SlideShape.Picture()
        for ext in element.firstDescendant(atPath: "nvPicPr/nvPr/extLst")?.children(named: "ext") ?? [] {
            if let id = ext.firstChild(named: "usdz")?.attribute("embed"),
               relationships.contains(where: { $0.id == id && $0.type == OOXML.RelationshipType.usdz }) {
                picture.usdzPath = target(of: id)
            }
        }
        if let reference = blipFill?.firstChild(named: "blip")?.attribute("embed") {
            picture.imagePath = target(of: reference)
        }
        picture.effects = BlipEffects(blip: blipFill?.firstChild(named: "blip"))
        if let crop = blipFill?.firstChild(named: "srcRect") {
            func fraction(_ key: String) -> Double { Double(crop.attribute(key).flatMap(Int.init) ?? 0) / 100_000 }
            picture.cropLeft = fraction("l")
            picture.cropTop = fraction("t")
            picture.cropRight = fraction("r")
            picture.cropBottom = fraction("b")
        }
        let details = nonVisual?.firstChild(named: "nvPr")
        picture.media = media(in: details)
        let properties = element.firstChild(named: "spPr")
        var shape = SlideShape(shapeID: id, name: name, kind: .picture(picture), frame: .zero)
        shape.placeholder = Placeholder(element: details?.firstChild(named: "ph"))
        applyTransform(properties?.firstChild(named: "xfrm"), to: &shape)
        shape.geometry = geometry(in: properties)
        shape.line = properties?.firstChild(named: "ln").map(LineStyle.init(element:))
        applyEffects(properties, to: &shape)
        inheritFrame(&shape)
        return shape
    }

    /// The shadow, reflection and other effects a shape's properties list.
    private func applyEffects(_ properties: XMLElement?, to shape: inout SlideShape) {
        let list = properties?.firstChild(named: "effectLst")
        let style = EffectStyle(element: list)
        shape.shadow = style.shadow
        shape.reflection = style.reflection
        shape.effects = style.effects
        shape.hasOwnEffects = list != nil || properties?.firstChild(named: "effectDag") != nil
        shape.scene3D = Scene3D(element: properties?.firstChild(named: "scene3d"))
        shape.shape3D = Shape3D(element: properties?.firstChild(named: "sp3d"))
    }

    /// A picture's video or sound: the copy in the package PowerPoint 2010
    /// and later embed, or failing that, the file the older link names.
    private func media(in details: XMLElement?) -> SlideShape.Media? {
        guard let details else { return nil }
        let video = details.firstChild(named: "videoFile")
        let audio = details.firstChild(named: "audioFile")
        let embedded = details.firstChild(named: "extLst")?.children
            .compactMap { $0.firstChild(named: "media") }.first
        guard video != nil || audio != nil || embedded != nil else { return nil }
        var media = SlideShape.Media(kind: audio != nil ? .audio : .video)
        if let id = embedded?.qualifiedAttributes.first(where: { $0.key.hasSuffix(":embed") })?.value {
            media.path = target(of: id)
        }
        if media.path == nil, let id = (video ?? audio)?.qualifiedAttributes.first(where: { $0.key.hasSuffix(":link") })?.value,
           let relationship = relationships.first(where: { $0.id == id }) {
            if relationship.isExternal {
                media.url = relationship.target
            } else {
                media.path = PackagePath.resolve(relationship.target, from: partPath)
            }
        }
        if let trim = embedded?.firstChild(named: "trim") {
            media.trimStart = Self.mediaTime(trim.attribute("st")) ?? 0
            media.trimEnd = Self.mediaTime(trim.attribute("end")) ?? 0
        }
        if let fade = embedded?.firstChild(named: "fade") {
            media.fadeIn = Self.mediaTime(fade.attribute("in")) ?? 0
            media.fadeOut = Self.mediaTime(fade.attribute("out")) ?? 0
        }
        if media.path == nil && media.url == nil { features.insert(.media) }
        if let path = media.path {
            // An old Windows format or a codec the device lacks still shows its picture; it just will not play.
            let ext = (path as NSString).pathExtension.lowercased()
            if ["wmv", "avi", "wma", "asf", "mpg", "mpeg"].contains(ext) { features.insert(.media) }
        }
        return media
    }

    /// Seconds from a `p14:trim` or `p14:fade` time: milliseconds, or the
    /// clock form `h:mm:ss.fff` some writers use.
    static func mediaTime(_ value: String?) -> Double? {
        guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        if value.contains(":") {
            let parts = value.split(separator: ":").compactMap { Double($0) }
            guard !parts.isEmpty else { return nil }
            return max(parts.reduce(0) { $0 * 60 + $1 }, 0)
        }
        return Double(value).map { max($0 / 1_000, 0) }
    }

    private func group(_ element: XMLElement) -> SlideShape {
        let (id, name, _) = nonVisualProperties(element)
        let transform = element.firstChild(named: "grpSpPr")?.firstChild(named: "xfrm")
        // Members keep their own XML too, so that ungrouping can write
        // each back on its own.
        let children = ShapeParser(
            partPath: partPath, relationships: relationships, namespaces: namespaces,
            inheritedShapes: inheritedShapes, parts: parts, capturesSource: capturesSource
        )
        let shapes = children.shapes(in: element)
        features.formUnion(children.features)
        if children.hasUncapturableShape { hasUncapturableShape = true }
        var childFrame = EMURect.zero
        if let offset = transform?.firstChild(named: "chOff"), let extent = transform?.firstChild(named: "chExt") {
            childFrame = EMURect(
                x: offset.attribute("x").flatMap(Int.init) ?? 0, y: offset.attribute("y").flatMap(Int.init) ?? 0,
                width: extent.attribute("cx").flatMap(Int.init) ?? 0, height: extent.attribute("cy").flatMap(Int.init) ?? 0
            )
        }
        var shape = SlideShape(
            shapeID: id, name: name, kind: .group(SlideShape.ShapeGroup(childFrame: childFrame, children: shapes)),
            frame: .zero
        )
        applyTransform(transform, to: &shape)
        if childFrame == .zero, case .group(var group) = shape.kind {
            group.childFrame = shape.frame
            shape.kind = .group(group)
        }
        return shape
    }

    /// The part of the `cx:chart` a graphic frame shows, if that is what it shows.
    private func extendedChartPath(in frame: XMLElement) -> String? {
        let data = frame.firstChild(named: "graphic")?.firstChild(named: "graphicData")
        guard data?.attribute("uri")?.contains("chartex") == true else { return nil }
        return data?.children.first { $0.name == "chart" }?.relationshipID.flatMap(target(of:))
    }

    private func graphicFrame(_ element: XMLElement) -> SlideShape {
        let (id, name, nonVisual) = nonVisualProperties(element)
        let data = element.firstChild(named: "graphic")?.firstChild(named: "graphicData")
        let uri = data?.attribute("uri") ?? ""
        var shape = SlideShape(
            shapeID: id, name: name, kind: .unsupported(String(localized: "Object.Embedded", bundle: .engine)), frame: .zero
        )
        shape.placeholder = Placeholder(element: nonVisual?.firstChild(named: "nvPr")?.firstChild(named: "ph"))
        applyTransform(element.firstChild(named: "xfrm"), to: &shape)
        inheritFrame(&shape)

        if let table = data?.firstChild(named: "tbl") {
            shape.kind = .table(self.table(table))
        } else if uri.hasSuffix("/table") {
            // A frame with no table in it, as a Keynote table Dazzle can't read becomes, is shown as a stand-in.
            shape.kind = .unsupported(String(localized: "Object.Table", bundle: .engine))
        } else if uri.hasSuffix("/chart") || uri.contains("chartex") {
            let path = data?.children.first { $0.name == "chart" }?.relationshipID.flatMap(target(of:))
            let chart = path.flatMap { Chart(path: $0, data: parts[$0]) }
            // Charts Dazzle cannot read, such as Office 2016's newer kinds, are kept and shown as a stand-in.
            // A frame with no chart part, as a Keynote chart Dazzle can't read becomes, has nothing to keep.
            if chart == nil, path != nil { features.insert(.charts) }
            shape.kind = .chart(chart)
        } else if uri.hasSuffix("/diagram") {
            shape.kind = diagram(data, frame: shape.frame) ?? .unsupported(String(localized: "Object.SmartArt", bundle: .engine))
        } else if uri.hasSuffix("/ole") {
            features.insert(.embeddedObjects)
            // An embedded object usually carries a picture of itself.
            let object = data?.firstChild(named: "oleObj")
                ?? data?.firstChild(named: "AlternateContent")?.firstChild(named: "Fallback")?.firstChild(named: "oleObj")
            if let preview = object?.firstChild(named: "pic"), case .picture(let picture) = self.picture(preview).kind {
                shape.kind = .picture(picture)
            }
        } else {
            features.insert(.embeddedObjects)
        }
        return shape
    }

    /// SmartArt keeps a drawing of itself in a part of its own, reached
    /// through the data part's extension. Without one, it is laid out from
    /// its data, in shapes that are never saved: its parts are written back
    /// as they were read.
    private func diagram(_ data: XMLElement?, frame: EMURect) -> SlideShape.Kind? {
        guard let references = data?.firstChild(named: "relIds"),
              let dataPath = references.attribute("dm").flatMap(target(of:)),
              let dataPart = parts[dataPath], let model = try? XMLLite.parse(dataPart) else { return nil }
        if let drawn = drawing(of: model, frame: frame) { return .diagram(drawn) }
        func part(_ key: String) -> XMLElement? {
            references.attribute(key).flatMap(target(of:)).flatMap { parts[$0] }.flatMap { try? XMLLite.parse($0) }
        }
        let laidOut = DiagramLayout(
            model: model, layout: part("lo"), colors: part("cs"), style: part("qs"), textBody: textBody
        ).shapes(in: frame)
        // A diagram with no points in it is left to the stand-in, which at least says what it is.
        return laidOut.isEmpty ? nil : .diagram(laidOut)
    }

    /// The shapes of the drawing PowerPoint saved of a diagram, if it saved one with anything in it.
    private func drawing(of model: XMLElement, frame: EMURect) -> [SlideShape]? {
        func findDrawingReference(_ element: XMLElement) -> String? {
            if element.name == "dataModelExt", let id = element.attribute("relId") { return id }
            for child in element.children {
                if let found = findDrawingReference(child) { return found }
            }
            return nil
        }
        let drawingPath = findDrawingReference(model).flatMap(target(of:))
            ?? (relationships.filter { $0.type.hasSuffix("/diagramData") }.count == 1
                ? relationships.first { $0.type == OOXML.RelationshipType.diagramDrawing }.map { PackagePath.resolve($0.target, from: partPath) }
                : nil)
        guard let drawingPath, let drawingPart = parts[drawingPath],
              let drawing = try? XMLLite.parse(drawingPart) else { return nil }
        let drawingParser = ShapeParser(
            partPath: drawingPath, relationships: Relationship.parse(parts[PackagePath.relationships(of: drawingPath)]),
            namespaces: [:], parts: parts
        )
        // The drawing's coordinates start at the frame's corner.
        let shapes = drawingParser.shapes(in: drawing.firstChild(named: "spTree")).map { shape in
            var moved = shape
            moved.frame.x += frame.x
            moved.frame.y += frame.y
            if var text = moved.textFrame {
                text.x += frame.x
                text.y += frame.y
                moved.textFrame = text
            }
            return moved
        }
        return shapes.isEmpty ? nil : shapes
    }

    private func table(_ element: XMLElement) -> SlideTable {
        let properties = element.firstChild(named: "tblPr")
        let widths = element.firstChild(named: "tblGrid")?.children(named: "gridCol")
            .map { $0.attribute("w").flatMap(Int.init) ?? 0 } ?? []
        let rows = element.children(named: "tr").enumerated().map { index, row in
            SlideTable.Row(
                height: row.attribute("h").flatMap(Int.init) ?? 0,
                cells: row.children(named: "tc").map { cell in
                    let cellProperties = cell.firstChild(named: "tcPr")
                    func margin(_ key: String) -> Int? { cellProperties?.attribute(key).flatMap(Int.init) }
                    func border(_ name: String) -> LineStyle? {
                        cellProperties?.firstChild(named: name).map(LineStyle.init(element:))
                    }
                    return SlideTable.Cell(
                        text: cell.firstChild(named: "txBody").map(textBody),
                        fill: Fill.parse(in: cellProperties, image: target(of:)),
                        columnSpan: cell.attribute("gridSpan").flatMap(Int.init) ?? 1,
                        rowSpan: cell.attribute("rowSpan").flatMap(Int.init) ?? 1,
                        isHorizontalMerge: cell.attribute("hMerge") == "1",
                        isVerticalMerge: cell.attribute("vMerge") == "1",
                        anchor: cellProperties?.attribute("anchor").flatMap(BodyProperties.Anchor.init(rawValue:)),
                        marginLeft: margin("marL"), marginRight: margin("marR"),
                        marginTop: margin("marT"), marginBottom: margin("marB"),
                        borderLeft: border("lnL"), borderRight: border("lnR"),
                        borderTop: border("lnT"), borderBottom: border("lnB"),
                        borderDiagonalDown: border("lnTlToBr"), borderDiagonalUp: border("lnBlToTr"),
                        sourceProperties: cellProperties.flatMap(capture),
                        sourceBody: cell.firstChild(named: "txBody").flatMap(capture)
                    )
                },
                sourceIndex: index
            )
        }
        var table = SlideTable(
            columnWidths: widths, rows: rows, hasHeaderRow: false, hasBandedRows: false,
            styleID: properties?.firstChild(named: "tableStyleId")?.text.trimmed.nilIfEmpty,
            sourceProperties: properties.flatMap(capture),
            sourceColumns: widths.indices.map { $0 }, sourceCells: rows.map(\.cells)
        )
        for option in SlideTable.StyleOption.allCases {
            table[option] = ["1", "true"].contains(properties?.attribute(option.attribute))
        }
        return table
    }

    // MARK: - Transforms and geometry

    private func applyTransform(_ transform: XMLElement?, to shape: inout SlideShape) {
        guard let transform else {
            shape.hasOwnFrame = false
            return
        }
        let offset = transform.firstChild(named: "off")
        let extent = transform.firstChild(named: "ext")
        shape.frame = EMURect(
            x: offset?.attribute("x").flatMap(Int.init) ?? 0, y: offset?.attribute("y").flatMap(Int.init) ?? 0,
            width: extent?.attribute("cx").flatMap(Int.init) ?? 0, height: extent?.attribute("cy").flatMap(Int.init) ?? 0
        )
        shape.hasOwnFrame = offset != nil || extent != nil
        shape.rotation = Double(transform.attribute("rot").flatMap(Int.init) ?? 0) / 60_000
        shape.flipsHorizontally = transform.attribute("flipH") == "1"
        shape.flipsVertically = transform.attribute("flipV") == "1"
    }

    /// A placeholder that does not say where it goes goes where its layout's does.
    private func inheritFrame(_ shape: inout SlideShape) {
        guard !shape.hasOwnFrame, let placeholder = shape.placeholder else { return }
        for (level, shapes) in inheritedShapes.enumerated() {
            let source = level == 0 && inheritedShapes.count > 1
                ? shapes.inheritedPlaceholder(for: placeholder)
                : shapes.masterPlaceholder(for: placeholder)
            if let source {
                shape.frame = source.frame
                return
            }
        }
    }

    private func geometry(in properties: XMLElement?) -> ShapeGeometry {
        if let preset = properties?.firstChild(named: "prstGeom") {
            var adjustments: [String: Int] = [:]
            for guide in preset.firstChild(named: "avLst")?.children(named: "gd") ?? [] {
                if let name = guide.attribute("name"), let formula = guide.attribute("fmla"), formula.hasPrefix("val ") {
                    adjustments[name] = Int(String(formula.dropFirst(4)).trimmed)
                }
            }
            return .preset(preset.attribute("prst") ?? "rect", adjustments: adjustments)
        }
        if let custom = properties?.firstChild(named: "custGeom") {
            let paths = custom.firstChild(named: "pathLst")?.children(named: "path").map(customPath) ?? []
            return .custom(paths)
        }
        return .preset("rect", adjustments: [:])
    }

    private func customPath(_ path: XMLElement) -> ShapeGeometry.CustomPath {
        func value(_ element: XMLElement?, _ key: String) -> Double {
            Double(element?.attribute(key) ?? "") ?? 0
        }
        func point(_ element: XMLElement, _ index: Int) -> (Double, Double) {
            let points = element.children(named: "pt")
            guard points.indices.contains(index) else { return (0, 0) }
            return (value(points[index], "x"), value(points[index], "y"))
        }
        let commands: [ShapeGeometry.CustomPath.Command] = path.children.compactMap { command in
            switch command.name {
            case "moveTo":
                let (x, y) = point(command, 0)
                return .move(x, y)
            case "lnTo":
                let (x, y) = point(command, 0)
                return .line(x, y)
            case "cubicBezTo":
                let (x1, y1) = point(command, 0)
                let (x2, y2) = point(command, 1)
                let (x3, y3) = point(command, 2)
                return .cubic(x1, y1, x2, y2, x3, y3)
            case "quadBezTo":
                let (x1, y1) = point(command, 0)
                let (x2, y2) = point(command, 1)
                return .quadratic(x1, y1, x2, y2)
            case "arcTo":
                return .arc(
                    widthRadius: value(command, "wR"), heightRadius: value(command, "hR"),
                    start: value(command, "stAng") / 60_000, sweep: value(command, "swAng") / 60_000
                )
            case "close":
                return .close
            default:
                return nil
            }
        }
        return ShapeGeometry.CustomPath(
            width: value(path, "w"), height: value(path, "h"),
            isFilled: path.attribute("fill") != "none", isStroked: path.attribute("stroke") != "0",
            commands: commands
        )
    }

    // MARK: - Text

    public func textBody(_ element: XMLElement) -> TextBody {
        TextBody(
            properties: BodyProperties(element: element.firstChild(named: "bodyPr")),
            listStyle: ListStyle(element: element.firstChild(named: "lstStyle"), image: target(of:)),
            paragraphs: element.children(named: "p").map(paragraph)
        )
    }

    private func paragraph(_ element: XMLElement) -> Paragraph {
        var paragraph = Paragraph(runs: [])
        for child in element.children {
            switch child.name {
            case "pPr":
                paragraph.properties = ParagraphProperties(element: child, image: target(of:))
                paragraph.sourceProperties = capture(child)
            case "r", "fld", "br":
                let properties = child.firstChild(named: "rPr")
                var run = TextRun(
                    text: child.name == "br" ? "\u{2028}" : child.firstChild(named: "t")?.text ?? "",
                    properties: RunProperties(element: properties)
                )
                if child.name == "br" { run.kind = .lineBreak }
                if child.name == "fld" {
                    run.kind = .field(type: child.attribute("type") ?? "")
                    run.fieldID = child.attribute("id")
                }
                run.properties.link = link(in: properties)
                run.properties.linkTooltip = Hyperlink.tooltip(of: properties?.firstChild(named: "hlinkClick"))
                run.sourceProperties = properties.flatMap(capture)
                paragraph.runs.append(run)
            case "m":
                // `a14:m`: an equation, or a math paragraph of them, each on a line of its own.
                let math = MathParser.equations(in: child)
                let properties = RunProperties(element: MathParser.firstRunProperties(in: child))
                for (index, equation) in math.equations.enumerated() {
                    if index > 0 { paragraph.runs.append(TextRun(kind: .lineBreak, text: "\u{2028}", properties: properties)) }
                    paragraph.runs.append(TextRun(kind: .equation(equation), text: equation.linearText, properties: properties))
                }
                if paragraph.properties.alignment == nil, !math.equations.isEmpty { paragraph.properties.alignment = math.alignment }
            case "endParaRPr":
                paragraph.endProperties = RunProperties(element: child)
                paragraph.sourceEndProperties = capture(child)
            default:
                break
            }
        }
        return paragraph
    }

    private func capture(_ element: XMLElement) -> String? {
        capturesSource ? XMLLite.serialize(element, inheritedNamespaces: namespaces) : nil
    }
}


/// A stand-in Dazzle writes for an object a converted file had that it
/// can't show, such as a Keynote equation or 3D object: a box naming it,
/// marked by an extension of its non-visual properties, which readers that
/// don't know it skip, as extensions are meant to be.
public enum StandIn {
    public static let extensionURI = "{5D3E7A41-9C2B-4F86-A1D0-6B8E2C4F7A93}"
    public static let namespace = "https://dazzle.ktgk.app/2026/standin"

    public static func extensionXML(label: String) -> String {
        "<p:extLst><p:ext uri=\"\(extensionURI)\"><dz:standIn xmlns:dz=\"\(namespace)\" label=\"\(XMLLite.escape(label))\"/>"
            + "</p:ext></p:extLst>"
    }

    /// What a stand-in's `p:nvPr` says it stands in for, if it is one.
    public static func label(in properties: XMLElement?) -> String? {
        properties?.firstChild(named: "extLst")?.children
            .first { $0.attribute("uri") == extensionURI }?.firstChild(named: "standIn")?.attribute("label")
    }
}
