#if canImport(CoreGraphics)
import CoreGraphics
#endif
import DazzleEngine
import Foundation

extension DeckAutomation {
    struct ShapeFailure: Error, LocalizedError, Equatable {
        var errorDescription: String?

        init(_ description: String) { errorDescription = description }
    }

    struct Placement: Equatable, Sendable {
        var x: Double?
        var y: Double?
        var width: Double?
        var height: Double?

        var isEmpty: Bool { x == nil && y == nil && width == nil && height == nil }

        func applied(to frame: CGRect, keepingShape: Bool = false) -> CGRect {
            var size = CGSize(width: width ?? frame.width, height: height ?? frame.height)
            if keepingShape, frame.width > 0, frame.height > 0 {
                if let width, height == nil { size.height = width * frame.height / frame.width }
                if let height, width == nil { size.width = height * frame.width / frame.height }
            }
            return CGRect(origin: CGPoint(x: x ?? frame.minX, y: y ?? frame.minY), size: size)
        }
    }

    struct TextFormat: Equatable, Sendable {
        var size: Double?
        var isBold: Bool?
        var isItalic: Bool?
        var color: DrawingColor?
        var alignment: ParagraphAlignment?
        var list: EditorState.ListStyleChoice?

        var isEmpty: Bool { self == TextFormat() }
    }

    struct ShapeChange: Sendable {
        var text: String?
        var format = TextFormat()
        var placement = Placement()
        var rotation: Double?
        var fill: Fill?
        var outline: Fill?
        var altText: String?
    }

    struct ChartSeries: Equatable, Sendable {
        var name: String
        var values: [Double?]
    }

    // MARK: - Reading

    struct ShapeSummary: Sendable {
        var shape: SlideShape
        var group: Int?
    }

    static func shapes(onSlide number: Int, in presentation: Presentation) throws -> [ShapeSummary] {
        let slide = presentation.slides[try index(ofSlide: number, in: presentation)]
        func members(of shape: SlideShape, on slide: Slide, group: Int?) -> [ShapeSummary] {
            var found = [ShapeSummary(shape: shape, group: group)]
            guard case .group(let contents) = shape.kind, let opened = slide.opening(shape.id) else { return found }
            for child in contents.children {
                guard let placed = opened.shapes.first(where: { $0.id == child.id }) else { continue }
                found += members(of: placed, on: opened, group: shape.shapeID)
            }
            return found
        }
        return slide.shapes.flatMap { members(of: $0, on: slide, group: nil) }
    }

    // MARK: - Editing

    @MainActor
    private static func editor(forSlide number: Int, in presentation: Presentation) throws -> EditorState {
        let slide = presentation.slides[try index(ofSlide: number, in: presentation)]
        guard slide.canEditShapes else { throw ShapeFailure("The shapes on slide \(number) can't be changed.") }
        let state = EditorState()
        state.selectSlide(slide.id)
        return state
    }

    @MainActor
    private static func editor(
        forShape shapeID: Int, onSlide number: Int, in presentation: Presentation
    ) throws -> (state: EditorState, shape: SlideShape) {
        let state = try editor(forSlide: number, in: presentation)
        func path(in shapes: [SlideShape]) -> [SlideShape.ID]? {
            for shape in shapes {
                if shape.shapeID == shapeID { return [shape.id] }
                if case .group(let contents) = shape.kind, let rest = path(in: contents.children) { return [shape.id] + rest }
            }
            return nil
        }
        guard let path = path(in: state.storedSlide(in: presentation)?.shapes ?? []) else {
            throw ShapeFailure("There's no shape \(shapeID) on slide \(number). Use list_shapes to see what's there.")
        }
        state.openGroupIDs = path.dropLast()
        state.selectedShapeID = path.last
        guard let shape = state.selectedShape(in: presentation), shape.isEditable else {
            throw ShapeFailure("Shape \(shapeID) on slide \(number) can't be changed.")
        }
        return (state, shape)
    }

    @MainActor
    private static func insertedID(_ state: EditorState, in presentation: Presentation) throws -> Int {
        guard let shape = state.selectedShape(in: presentation) else { throw ShapeFailure("Dazzle couldn't add that to the slide.") }
        return shape.shapeID
    }

    @MainActor
    private static func apply(_ change: ShapeChange, with state: EditorState, keepingShape: Bool = false,
                              in presentation: inout Presentation) throws {
        guard let shape = state.selectedShape(in: presentation) else { return }
        if !change.placement.isEmpty || change.rotation != nil {
            if change.rotation != nil, !shape.canRotate { throw ShapeFailure("Shape \(shape.shapeID) can't be turned.") }
            let frame = change.placement.applied(to: shape.frame.points, keepingShape: keepingShape)
            guard frame.width >= 0, frame.height >= 0 else { throw ShapeFailure("A shape's width and height can't be negative.") }
            state.setTransform(frame: frame, rotation: change.rotation ?? shape.rotation, of: shape.id, in: &presentation)
        }
        if let fill = change.fill {
            guard case .shape = shape.kind else { throw ShapeFailure("Shape \(shape.shapeID) can't be given a fill.") }
            state.setFill(fill, in: &presentation)
        }
        if let outline = change.outline {
            switch shape.kind {
            case .shape, .connector, .picture: state.setLine({ $0.fill = outline }, in: &presentation)
            default: throw ShapeFailure("Shape \(shape.shapeID) can't be given an outline.")
            }
        }
        if let altText = change.altText { state.setAltText(altText, in: &presentation) }
        guard change.text != nil || !change.format.isEmpty else { return }
        guard shape.canHoldText else {
            throw ShapeFailure("Shape \(shape.shapeID) holds no text of its own. Use set_table_cells for a table and set_chart_data for a chart.")
        }
        var body = state.selectedShape(in: presentation)?.text ?? TextBody(paragraphs: [Paragraph(runs: [])])
        if let text = change.text { body.setPlainText(text) }
        let format = change.format
        body.updateRuns { run in
            if let size = format.size { run.size = Int((size * 100).rounded()) }
            if let isBold = format.isBold { run.isBold = isBold }
            if let isItalic = format.isItalic { run.isItalic = isItalic }
            if let color = format.color { run.color = color }
        }
        if let alignment = format.alignment { body.updateParagraphs { $0.alignment = alignment } }
        state.setTextBody(body, in: &presentation)
        if let list = format.list { state.setListStyle(list, in: &presentation) }
    }

    @MainActor
    static func changeShape(_ shapeID: Int, onSlide number: Int, _ change: ShapeChange, in presentation: inout Presentation) throws {
        let (state, shape) = try editor(forShape: shapeID, onSlide: number, in: presentation)
        try apply(change, with: state, keepingShape: shape.isPicture, in: &presentation)
    }

    @MainActor
    static func deleteShape(_ shapeID: Int, onSlide number: Int, in presentation: inout Presentation) throws {
        let state = try editor(forShape: shapeID, onSlide: number, in: presentation).state
        state.deleteSelectedShape(in: &presentation)
    }

    @MainActor
    static func addTextBox(_ change: ShapeChange, toSlide number: Int, in presentation: inout Presentation) throws -> Int {
        let state = try editor(forSlide: number, in: presentation)
        state.insertTextBox(in: &presentation)
        try apply(change, with: state, in: &presentation)
        return try insertedID(state, in: presentation)
    }

    @MainActor
    static func addShape(_ preset: String, _ change: ShapeChange, toSlide number: Int, in presentation: inout Presentation) throws -> Int {
        guard ShapeChoice.all.contains(where: { $0.preset == preset }) else { throw ShapeFailure("Dazzle has no \(preset) shape.") }
        let state = try editor(forSlide: number, in: presentation)
        state.insertShape(preset, in: &presentation)
        try apply(change, with: state, in: &presentation)
        return try insertedID(state, in: presentation)
    }

    @MainActor
    static func addPicture(_ data: Data, _ change: ShapeChange, toSlide number: Int, in presentation: inout Presentation) throws -> Int {
        let state = try editor(forSlide: number, in: presentation)
        guard let media = PreparedMedia(data: data) else { throw ShapeFailure("That isn't a picture Dazzle can read.") }
        state.insertPicture(media, in: &presentation)
        try apply(change, with: state, keepingShape: true, in: &presentation)
        return try insertedID(state, in: presentation)
    }

    // MARK: - Tables

    static let tableLimit = (rows: 75, columns: 75)

    @MainActor
    static func addTable(_ rows: [[String]], _ change: ShapeChange, toSlide number: Int, in presentation: inout Presentation) throws -> Int {
        let columns = rows.map(\.count).max() ?? 0
        guard columns > 0 else { throw ShapeFailure("A table needs at least one row and one column.") }
        guard rows.count <= tableLimit.rows, columns <= tableLimit.columns else {
            throw ShapeFailure("A table can have up to \(tableLimit.rows) rows and \(tableLimit.columns) columns.")
        }
        let state = try editor(forSlide: number, in: presentation)
        state.insertTable(rows: rows.count, columns: columns, in: &presentation)
        try apply(change, with: state, in: &presentation)
        let cells = rows.enumerated().flatMap { row, texts in
            texts.enumerated().map { (row: row + 1, column: $0.offset + 1, text: $0.element) }
        }
        try setCells(cells, with: state, in: &presentation)
        return try insertedID(state, in: presentation)
    }

    @MainActor
    static func setCells(_ cells: [(row: Int, column: Int, text: String)], ofTable shapeID: Int, onSlide number: Int,
                         in presentation: inout Presentation) throws {
        try setCells(cells, with: editor(forShape: shapeID, onSlide: number, in: presentation).state, in: &presentation)
    }

    @MainActor
    private static func setCells(_ cells: [(row: Int, column: Int, text: String)], with state: EditorState,
                                 in presentation: inout Presentation) throws {
        guard var table = state.selectedTable(in: presentation) else { throw ShapeFailure("That shape isn't a table.") }
        for cell in cells {
            guard table.rows.indices.contains(cell.row - 1), table.rows[cell.row - 1].cells.indices.contains(cell.column - 1) else {
                throw ShapeFailure("The table has no cell at row \(cell.row), column \(cell.column).")
            }
            guard !table.rows[cell.row - 1].cells[cell.column - 1].isMerged else {
                throw ShapeFailure("Row \(cell.row), column \(cell.column) is merged into another cell.")
            }
            var body = table.rows[cell.row - 1].cells[cell.column - 1].text ?? TextBody(paragraphs: [Paragraph(runs: [])])
            body.setPlainText(cell.text)
            table.rows[cell.row - 1].cells[cell.column - 1].text = body
        }
        state.updateShape(state.selectedShapeID, edits: [.table], in: &presentation) { $0.kind = .table(table) }
    }

    // MARK: - Charts

    static let chartKinds: [Chart.Kind] = [.column, .bar, .line, .area, .pie, .doughnut, .radar]

    @MainActor
    static func addChart(_ kind: Chart.Kind, categories: [String], series: [ChartSeries], title: String?, _ change: ShapeChange,
                         toSlide number: Int, in presentation: inout Presentation) throws -> Int {
        let state = try editor(forSlide: number, in: presentation)
        state.insertChart(kind, in: &presentation)
        try setData(categories: categories, series: series, title: title ?? "", with: state, in: &presentation)
        try apply(change, with: state, in: &presentation)
        return try insertedID(state, in: presentation)
    }

    @MainActor
    static func setChartData(_ shapeID: Int, onSlide number: Int, categories: [String], series: [ChartSeries], title: String?,
                             in presentation: inout Presentation) throws {
        let state = try editor(forShape: shapeID, onSlide: number, in: presentation).state
        try setData(categories: categories, series: series, title: title, with: state, in: &presentation)
    }

    @MainActor
    private static func setData(categories: [String], series: [ChartSeries], title: String?, with state: EditorState,
                                in presentation: inout Presentation) throws {
        guard !categories.isEmpty, !series.isEmpty else { throw ShapeFailure("A chart needs at least one category and one series.") }
        if let uneven = series.first(where: { $0.values.count != categories.count }) {
            throw ShapeFailure("“\(uneven.name)” has \(uneven.values.count) values for \(categories.count) categories.")
        }
        guard let chart = state.selectedChart(in: presentation) else { throw ShapeFailure("That shape isn't a chart Dazzle can change.") }
        guard chart.plots.allSatisfy({ chartKinds.contains($0.kind) }) else {
            throw ShapeFailure("The data of a \(chart.kind.rawValue) chart can only be changed in Dazzle itself.")
        }
        state.updateChart(in: &presentation) { chart in
            chart.categories = categories
            if let title { chart.title = title.nilIfEmpty }
            while chart.allSeries.count > series.count { chart.removeSeries(at: chart.allSeries.count - 1) }
            for (index, item) in series.enumerated() {
                if index < chart.allSeries.count {
                    chart.updateSeries(at: index) {
                        $0.name = item.name
                        $0.values = item.values
                    }
                } else {
                    chart.plots[chart.plots.count - 1].series.append(Chart.Series(name: item.name, values: item.values))
                }
            }
        }
        guard let written = state.selectedChart(in: presentation), written.categories == categories,
              written.allSeries.map(\.values) == series.map(\.values) else {
            throw ShapeFailure("Dazzle couldn't write that data into the chart.")
        }
    }

    // MARK: - Slides

    @MainActor
    static func duplicateSlide(_ number: Int, in presentation: inout Presentation) throws -> Int {
        let slide = presentation.slides[try index(ofSlide: number, in: presentation)]
        EditorState().duplicateSlide(slide.id, in: &presentation)
        return number + 1
    }

    @MainActor
    static func moveSlide(_ number: Int, to position: Int, in presentation: inout Presentation) throws {
        let slide = presentation.slides[try index(ofSlide: number, in: presentation)]
        EditorState().moveSlide(slide.id, to: try index(ofSlide: position, in: presentation), in: &presentation)
    }

    static func setHidden(_ isHidden: Bool, slide number: Int, in presentation: inout Presentation) throws {
        let index = try index(ofSlide: number, in: presentation)
        guard presentation.slides[index].isHidden != isHidden else { return }
        presentation.slides[index].isHidden = isHidden
        presentation.slides[index].isModified = true
    }
}
