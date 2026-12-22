import Foundation

/// Updates chart inputs and dependent formula caches in the embedded workbook.
extension ChartWriter {
    struct CellRange {
        var formula: String
        var sheet: String
        var cells: [(column: Int, row: Int)]
    }

    /// The cells a series reads, as its formulas name them.
    struct SeriesCells {
        var name: CellRange
        var categories: CellRange
        var values: CellRange
        var sizes: CellRange?
    }

    /// Each plot's series' cells, or `nil` if any series' formulas no longer
    /// fit its data: a series added, a category added or removed, a kind changed.
    static func extendedReferences(_ chart: Chart, in presentation: Presentation) -> [[SeriesCells]]? {
        guard let data = presentation.data(at: chart.path), let root = try? XMLLite.parse(data),
              let blocks = root.firstChild(named: "chartData")?.children(named: "data"),
              let elements = root.firstDescendant(atPath: "chart/plotArea/plotAreaRegion")?.children(named: "series") else { return nil }
        var result: [SeriesCells] = []
        for element in elements where element.attribute("layoutId") != "paretoLine" {
            guard let id = element.firstChild(named: "dataId")?.attribute("val"),
                  let block = blocks.first(where: { $0.attribute("id") == id }),
                  let name = element.firstDescendant(atPath: "tx/txData/f").flatMap({ cellRange($0.text) }),
                  let categories = block.firstDescendant(atPath: "strDim/f").flatMap({ cellRange($0.text) }),
                  let values = block.firstDescendant(atPath: "numDim/f").flatMap({ cellRange($0.text) }),
                  name.cells.count == 1, categories.cells.count == chart.categories.count,
                  values.cells.count == chart.categories.count else { return nil }
            result.append(SeriesCells(name: name, categories: categories, values: values))
        }
        guard chart.plots.count == 1, result.count == chart.allSeries.count else { return nil }
        return [result]
    }

    static func references(of chart: Chart) -> [[SeriesCells]]? {
        let count = chart.categories.count
        var result: [[SeriesCells]] = []
        for plot in chart.plots {
            var cells: [SeriesCells] = []
            for series in plot.series {
                guard let element = series.source.flatMap(fragment) else { return nil }
                let xy = plot.kind.isXY
                func range(_ name: String, size: Int) -> CellRange? {
                    guard let child = element.firstChild(named: name),
                          let formula = (child.firstChild(named: "strRef") ?? child.firstChild(named: "numRef"))?.firstChild(named: "f")?.text,
                          let range = cellRange(formula), range.cells.count == size else { return nil }
                    return range
                }
                guard let name = range("tx", size: 1), let categories = range(xy ? "xVal" : "cat", size: count),
                      let values = range(xy ? "yVal" : "val", size: count) else { return nil }
                var entry = SeriesCells(name: name, categories: categories, values: values)
                if plot.kind == .bubble {
                    guard let sizes = range("bubbleSize", size: count) else { return nil }
                    entry.sizes = sizes
                }
                cells.append(entry)
            }
            result.append(cells)
        }
        return result
    }

    /// `Sheet1!$B$2:$B$5` as its sheet and cells, for a range along one row or one column.
    static func cellRange(_ formula: String) -> CellRange? {
        let trimmed = formula.trimmed
        guard !trimmed.hasPrefix("("), !trimmed.hasPrefix("["), let bang = trimmed.lastIndex(of: "!"),
              let sheet = Chart.sheetName(in: trimmed) else { return nil }
        let ends = trimmed[trimmed.index(after: bang)...].split(separator: ":", omittingEmptySubsequences: false).map(cellReference)
        guard (1...2).contains(ends.count), let first = ends.first ?? nil, let last = ends.last ?? nil else { return nil }
        let cells: [(column: Int, row: Int)]
        if first.column == last.column, first.row <= last.row {
            cells = (first.row...last.row).map { (first.column, $0) }
        } else if first.row == last.row, first.column <= last.column {
            cells = (first.column...last.column).map { ($0, first.row) }
        } else {
            return nil
        }
        return CellRange(formula: trimmed, sheet: sheet, cells: cells)
    }

    /// `$B$2` or `B2` as a one-based column and row.
    static func cellReference<S: StringProtocol>(_ text: S) -> (column: Int, row: Int)? {
        var column = 0
        var digits = ""
        for character in text where character != "$" {
            if let letter = character.asciiValue, (65...90).contains(letter), digits.isEmpty {
                column = column * 26 + Int(letter - 64)
                guard column <= 16_384 else { return nil }
            } else if character.isASCII, character.isNumber {
                digits.append(character)
            } else {
                return nil
            }
        }
        guard column > 0, let row = Int(digits), row > 0, row <= 1_048_576 else { return nil }
        return (column, row)
    }

    enum CellValue: Equatable {
        case number(Double)
        case text(String)
        case formula(String)
        case empty
    }

    struct CellWrite {
        var sheet: String
        var column: Int
        var row: Int
        var value: CellValue
    }

    /// The cells whose values the chart changed since it was read.
    static func changedCells(of chart: Chart, references: [[SeriesCells]]) -> [CellWrite] {
        let count = chart.categories.count
        let numbered = chart.kind.isXY || (chart.categoryFormat != nil && chart.categories.allSatisfy { Double($0) != nil })
        var writes: [CellWrite] = []
        func add(_ range: CellRange, _ index: Int, _ value: CellValue) {
            let cell = range.cells[index]
            writes.append(CellWrite(sheet: range.sheet, column: cell.column, row: cell.row, value: value))
        }
        func padded<T>(_ list: [T?], _ size: Int) -> [T?] {
            (0..<size).map { list.indices.contains($0) ? list[$0] : nil }
        }
        func numbers(_ list: [Double?], against original: [Double?], into range: CellRange) {
            let new = padded(list, count)
            let old = padded(original, count)
            for index in 0..<count where new[index] != old[index] {
                add(range, index, new[index].map(CellValue.number) ?? .empty)
            }
        }
        for (plot, cells) in zip(chart.plots, references) {
            for (series, cells) in zip(plot.series, cells) {
                guard let element = series.source.flatMap(fragment) else { continue }
                if series.name != Chart.cachedText(in: element.firstChild(named: "tx")) ?? "" {
                    add(cells.name, 0, .text(series.name))
                }
                if plot.kind.isXY {
                    numbers(chart.xCoordinates(for: series), against: Chart.numbers(in: element.firstChild(named: "xVal")), into: cells.categories)
                    numbers(series.values, against: Chart.numbers(in: element.firstChild(named: "yVal")), into: cells.values)
                    if let sizes = cells.sizes {
                        numbers(series.sizes, against: Chart.numbers(in: element.firstChild(named: "bubbleSize")), into: sizes)
                    }
                } else {
                    let category = element.firstChild(named: "cat")
                    if numbered {
                        numbers(chart.categories.map { Double($0) }, against: Chart.numbers(in: category), into: cells.categories)
                    } else {
                        let old = padded(Chart.labels(in: category), count)
                        for (index, label) in chart.categories.enumerated() where label != old[index] ?? "" {
                            add(cells.categories, index, .text(label))
                        }
                    }
                    numbers(series.values, against: Chart.numbers(in: element.firstChild(named: "val")), into: cells.values)
                }
            }
        }
        return writes
    }

    static func sync(_ writes: [CellWrite], with chart: inout Chart, references: [[SeriesCells]]) -> Bool {
        guard !writes.isEmpty else { return true }
        var changes: [WorkbookCalculation.Address: String] = [:]
        for write in writes {
            let key = WorkbookCalculation.Address(sheet: write.sheet.uppercased(), column: write.column, row: write.row)
            switch write.value {
            case .empty: changes[key] = ""
            case .number(let number): changes[key] = Chart.number(number)
            case .text(let value): changes[key] = value
            case .formula: continue
            }
        }
        func edits(_ range: CellRange) -> [(Int, String)] {
            let sheet = range.sheet.uppercased()
            return range.cells.enumerated().compactMap { index, cell in
                changes[.init(sheet: sheet, column: cell.column, row: cell.row)].map { (index, $0) }
            }
        }
        func numbers(_ range: CellRange, into values: inout [Double?]) -> Bool {
            for (index, text) in edits(range) {
                guard text.isEmpty || Double(text)?.isFinite == true else { return false }
                while values.count <= index { values.append(nil) }
                values[index] = Double(text)
            }
            return true
        }
        for p in references.indices {
            for i in references[p].indices {
                let ranges = references[p][i]
                var series = chart.plots[p].series[i]
                if let name = edits(ranges.name).first { series.name = name.1 }
                if chart.plots[p].kind.isXY {
                    guard numbers(ranges.categories, into: &series.xValues) else { return false }
                }
                if !chart.plots[p].kind.isXY || (p == 0 && i == 0) {
                    for (index, text) in edits(ranges.categories) { chart.categories[index] = text }
                }
                guard numbers(ranges.values, into: &series.values) else { return false }
                if let range = ranges.sizes, !numbers(range, into: &series.sizes) { return false }
                chart.plots[p].series[i] = series
            }
        }
        return true
    }

    /// `original` with the cells the chart changed written into it, or `nil`
    /// if the chart's formulas no longer fit its data or the workbook can't
    /// be patched safely.
    public static func workbook(for chart: Chart, patching original: Data) -> Data? {
        var updated = chart
        return workbook(updating: &updated, patching: original)
    }

    public static func workbook(updating chart: inout Chart, patching original: Data) -> Data? {
        guard let references = references(of: chart) else { return nil }
        let writes = changedCells(of: chart, references: references)
        guard !writes.isEmpty else { return original }
        guard let entries = try? ZipArchive.orderedEntries(in: original) else { return nil }
        var package = WorkbookPackage(entries: entries)
        guard package.apply(writes) else { return nil }
        guard let data = try? ZipArchive.archive(entries: package.entries, reusing: (try? ZipArchive.compressedEntries(in: original)) ?? [:]),
              sync(package.calculated, with: &chart, references: references) else { return nil }
        return data
    }
}

/// An `.xlsx` package's parts, edited as XML.
private struct WorkbookPackage {
    private(set) var calculated: [ChartWriter.CellWrite] = []
    var entries: [(path: String, data: Data)]

    private func data(_ path: String) -> Data? { entries.first { $0.path == path }?.data }

    func xml(_ path: String) -> XMLElement? { data(path).flatMap { try? XMLLite.parse($0) } }

    private mutating func set(_ path: String, _ root: XMLElement) -> Bool {
        guard let xml = XMLLite.serialize(root), let index = entries.firstIndex(where: { $0.path == path }) else { return false }
        entries[index].data = Data((PackagePath.declaration + xml).utf8)
        return true
    }

    private func relationships(of part: String) -> [Relationship] {
        Relationship.parse(data(PackagePath.relationships(of: part)))
    }

    private func target(of part: String, type: String) -> String? {
        relationships(of: part).first { !$0.isExternal && $0.type.hasSuffix("/" + type) }
            .map { PackagePath.resolve($0.target, from: part) }
    }

    mutating func apply(_ writes: [ChartWriter.CellWrite]) -> Bool {
        let main = Relationship.parse(data("_rels/.rels")).first { $0.type.hasSuffix("/officeDocument") }
            .map { PackagePath.resolve($0.target, from: "") } ?? "xl/workbook.xml"
        guard let workbook = xml(main), let sheets = workbook.firstChild(named: "sheets") else { return false }
        let workbookRelationships = relationships(of: main)
        let stringsPath = target(of: main, type: "sharedStrings")
        let strings = stringsPath.flatMap(xml)
        if stringsPath != nil, strings == nil { return false }
        var formulasChanged = false

        for (name, sheetWrites) in Dictionary(grouping: writes, by: \.sheet) {
            guard let id = sheets.children(named: "sheet").first(where: { $0.attribute("name") == name })?.attribute("id"),
                  let relationship = workbookRelationships.first(where: { $0.id == id && !$0.isExternal }) else { return false }
            let path = PackagePath.resolve(relationship.target, from: main)
            guard let sheet = xml(path), let sheetData = sheet.firstChild(named: "sheetData") else { return false }
            let protected = Self.protectedRanges(in: sheetData)
            guard !sheetWrites.contains(where: { write in protected.contains { $0.contains(write.column, write.row) } }),
                  Self.detachSharedFormulas(in: sheetData, writes: sheetWrites) else { return false }
            var headerNames: [(column: Int, row: Int, name: String)] = []
            for write in sheetWrites {
                guard let cell = Self.cell(column: write.column, row: write.row, in: sheetData) else { return false }
                if let formula = cell.firstChild(named: "f") {
                    guard formula.attribute("ref") == nil, (formula.attribute("t") ?? "normal") == "normal" else { return false }
                    cell.removeChild(formula)
                    formulasChanged = true
                }
                for child in cell.children where child.name == "v" || child.name == "is" { cell.removeChild(child) }
                switch write.value {
                case .formula(let source):
                    cell.setAttribute("t", nil)
                    cell.insertChild(Self.element("f", like: cell, text: source), at: 0)
                    formulasChanged = true
                case .number(let value):
                    cell.setAttribute("t", nil)
                    cell.insertChild(Self.element("v", like: cell, text: Chart.number(value)), at: 0)
                case .text(let text):
                    if let strings {
                        cell.setAttribute("t", "s")
                        cell.insertChild(Self.element("v", like: cell, text: String(Self.index(of: text, in: strings))), at: 0)
                    } else {
                        cell.setAttribute("t", "inlineStr")
                        let inline = Self.element("is", like: cell)
                        inline.insertChild(Self.textElement(text, like: cell), at: 0)
                        cell.insertChild(inline, at: 0)
                    }
                    headerNames.append((write.column, write.row, text))
                case .empty:
                    cell.setAttribute("t", nil)
                }
            }
            guard set(path, sheet) else { return false }
            guard renameTableColumns(headerNames, of: path) else { return false }
        }

        if let stringsPath, let strings, !set(stringsPath, strings) { return false }
        guard recalculate(writes, main: main, sheets: sheets, links: workbookRelationships) else { return false }
        if formulasChanged, let chain = target(of: main, type: "calcChain") {
            // The chain lists formula cells; Excel rebuilds it from what is left.
            entries.removeAll { $0.path == chain }
            if let rels = xml(PackagePath.relationships(of: main)) {
                for child in rels.children where PackagePath.resolve(child.attribute("Target") ?? "", from: main) == chain {
                    rels.removeChild(child)
                }
                guard set(PackagePath.relationships(of: main), rels) else { return false }
            }
            if let types = xml("[Content_Types].xml") {
                for child in types.children where child.attribute("PartName") == "/" + chain { types.removeChild(child) }
                guard set("[Content_Types].xml", types) else { return false }
            }
        }
        // Formulas that read the changed cells are worked out again when the workbook opens.
        if let calculation = workbook.firstChild(named: "calcPr") {
            calculation.setAttribute("fullCalcOnLoad", "1")
        } else {
            let after: Set<String> = ["oleSize", "customWorkbookViews", "pivotCaches", "smartTagPr", "smartTagTypes",
                                      "webPublishing", "fileRecoveryPr", "webPublishObjects", "extLst"]
            let before = workbook.children.firstIndex { after.contains($0.name) }
            workbook.insertChild(Self.element("calcPr", like: sheets, attributes: ["fullCalcOnLoad": "1"]), at: before ?? workbook.children.count)
        }
        return set(main, workbook)
    }

    /// Keeps a table's column names in step with the header cells written.
    private mutating func renameTableColumns(_ cells: [(column: Int, row: Int, name: String)], of sheet: String) -> Bool {
        guard !cells.isEmpty else { return true }
        for relationship in relationships(of: sheet) where !relationship.isExternal && relationship.type.hasSuffix("/table") {
            let path = PackagePath.resolve(relationship.target, from: sheet)
            guard let table = xml(path), let ref = table.attribute("ref") else { return false }
            let ends = ref.split(separator: ":").map(ChartWriter.cellReference)
            guard let first = ends.first ?? nil, let last = ends.last ?? nil else { return false }
            guard table.attribute("headerRowCount") != "0", let columns = table.firstChild(named: "tableColumns")?.children(named: "tableColumn")
            else { continue }
            var changed = false
            for cell in cells where cell.row == first.row && (first.column...last.column).contains(cell.column) {
                let index = cell.column - first.column
                guard columns.indices.contains(index) else { continue }
                columns[index].setAttribute("name", cell.name)
                changed = true
            }
            if changed, !set(path, table) { return false }
        }
        return true
    }

    private struct ProtectedRange {
        let columns: ClosedRange<Int>
        let rows: ClosedRange<Int>

        func contains(_ column: Int, _ row: Int) -> Bool {
            columns.contains(column) && rows.contains(row)
        }
    }

    private static func protectedRanges(in data: XMLElement) -> [ProtectedRange] {
        var ranges: [ProtectedRange] = []
        for row in data.children(named: "row") {
            for cell in row.children(named: "c") {
                guard let formula = cell.firstChild(named: "f"), formula.attribute("t") != "shared",
                      let range = formula.attribute("ref")?.split(separator: ":"), range.count == 2,
                      let first = ChartWriter.cellReference(range[0]), let last = ChartWriter.cellReference(range[1]) else { continue }
                ranges.append(ProtectedRange(columns: min(first.column, last.column)...max(first.column, last.column),
                                             rows: min(first.row, last.row)...max(first.row, last.row)))
                if ranges.count > 1024 { return [ProtectedRange(columns: 1...16_384, rows: 1...1_048_576)] }
            }
        }
        return ranges
    }

    private static func detachSharedFormulas(in data: XMLElement, writes: [ChartWriter.CellWrite]) -> Bool {
        var targets: Set<String> = []
        for write in writes {
            if let f = cell(column: write.column, row: write.row, in: data)?.firstChild(named: "f"),
               f.attribute("t") == "shared", let id = f.attribute("si") { targets.insert(id) }
        }
        guard !targets.isEmpty else { return true }
        var groups = WorkbookCalculation.SharedFormulas()
        var members: [(XMLElement, Int, Int)] = []
        for row in data.children(named: "row") {
            for cell in row.children(named: "c") {
                guard let f = cell.firstChild(named: "f"), f.attribute("t") == "shared",
                      let id = f.attribute("si"), targets.contains(id) else { continue }
                guard let reference = cell.attribute("r"), let position = ChartWriter.cellReference(reference) else { return false }
                groups.register(f, column: position.column, row: position.row)
                members.append((f, position.column, position.row))
            }
        }
        for (formula, column, row) in members {
            guard let source = groups.resolve(formula, column: column, row: row) else { return false }
            for key in ["t", "ref", "si"] { formula.setAttribute(key, nil) }
            formula.setText(source)
        }
        return true
    }

    private mutating func recalculate(_ writes: [ChartWriter.CellWrite], main: String, sheets: XMLElement, links: [Relationship]) -> Bool {
        let strings = target(of: main, type: "sharedStrings").flatMap(xml)?.children(named: "si") ?? []
        let engine = WorkbookCalculation(writes: writes, strings: strings.map(WorkbookCalculation.text))
        var sources: [String: (name: String, path: String, sheet: XMLElement)] = [:]
        for sheet in sheets.children(named: "sheet") {
            guard let id = sheet.attribute("id"), let name = sheet.attribute("name"),
                  let link = links.first(where: { $0.id == id && !$0.isExternal && $0.type.hasSuffix("/worksheet") }) else { continue }
            let path = PackagePath.resolve(link.target, from: main)
            guard let root = xml(path), let data = root.firstChild(named: "sheetData") else { continue }
            sources[name.uppercased()] = (name, path, root)
            engine.add(sheet: name, data: data)
        }
        var pending = Set<WorkbookCalculation.Address>()
        for write in writes {
            guard case .formula(let formula) = write.value else { continue }
            let address = WorkbookCalculation.Address(sheet: write.sheet.uppercased(), column: write.column, row: write.row)
            guard engine.accepts(formula, at: address) else { return false }
            pending.insert(address)
        }
        var dirty: Set<String> = []
        for (address, cell, value) in engine.updates() {
            guard let source = sources[address.sheet] else { return false }
            let result: String
            let write: ChartWriter.CellValue
            switch value {
            case .number(let n):
                cell.setAttribute("t", nil)
                result = Chart.number(n)
                write = .number(n)
            case .error(let error):
                cell.setAttribute("t", "e")
                result = error
                write = .empty
            case .text(let text):
                guard text.utf16.count <= 32_767 else { return false }
                cell.setAttribute("t", "str")
                result = text
                write = .text(text)
            case .unknown, .blank, .boolean: continue
            }
            pending.remove(address)
            if let cached = cell.firstChild(named: "v") {
                cached.setText(result)
            } else {
                cell.insertChild(Self.element("v", like: cell, text: result), at: 1)
            }
            dirty.insert(address.sheet)
            calculated.append(.init(sheet: source.name, column: address.column, row: address.row, value: write))
        }
        guard pending.isEmpty else { return false }
        for name in dirty {
            guard let source = sources[name], set(source.path, source.sheet) else { return false }
        }
        return true
    }

    /// The cell at `column` and `row`, made if the sheet has none there yet.
    private static func cell(column: Int, row: Int, in sheetData: XMLElement) -> XMLElement? {
        let rows = sheetData.children(named: "row")
        let numbers = rows.map { $0.attribute("r").flatMap(Int.init) }
        // Rows and cells that leave out their position can't be placed among safely.
        guard !numbers.contains(nil) else { return nil }
        let rowElement: XMLElement
        if let index = numbers.firstIndex(of: row) {
            rowElement = rows[index]
        } else {
            rowElement = element("row", like: sheetData, attributes: ["r": String(row)])
            let next = rows.firstIndex { ($0.attribute("r").flatMap(Int.init) ?? 0) > row }
            let position = next.flatMap { index in sheetData.children.firstIndex { $0 === rows[index] } }
            sheetData.insertChild(rowElement, at: position ?? sheetData.children.count)
        }
        let cells = rowElement.children(named: "c")
        let columns = cells.map { $0.attribute("r").flatMap(ChartWriter.cellReference)?.column }
        guard !columns.contains(nil) else { return nil }
        if let index = columns.firstIndex(of: column) { return cells[index] }
        let reference = ChartWriter.columnLetter(column) + String(row)
        let cell = element("c", like: rowElement, attributes: ["r": reference])
        let next = cells.firstIndex { ($0.attribute("r").flatMap(ChartWriter.cellReference)?.column ?? 0) > column }
        let position = next.flatMap { index in rowElement.children.firstIndex { $0 === cells[index] } }
            ?? rowElement.children.firstIndex { $0.name == "extLst" }
        rowElement.insertChild(cell, at: position ?? rowElement.children.count)
        rowElement.setAttribute("spans", nil)
        return cell
    }

    /// The index of `text` among the shared strings, added if it isn't there.
    private static func index(of text: String, in strings: XMLElement) -> Int {
        let items = strings.children(named: "si")
        if let index = items.firstIndex(where: { item in
            item.firstChild(named: "t")?.text ?? item.children(named: "r").compactMap { $0.firstChild(named: "t")?.text }.joined() == text
        }) {
            return index
        }
        let item = element("si", like: strings)
        item.insertChild(textElement(text, like: strings), at: 0)
        let before = strings.children.firstIndex { $0.name == "extLst" }
        strings.insertChild(item, at: before ?? strings.children.count)
        strings.setAttribute("uniqueCount", String(items.count + 1))
        if let count = strings.attribute("count").flatMap(Int.init) { strings.setAttribute("count", String(count + 1)) }
        return items.count
    }

    /// An element in the same namespace, spelled with the same prefix, as `sibling`.
    private static func element(_ name: String, like sibling: XMLElement, attributes: [String: String] = [:], text: String? = nil) -> XMLElement {
        let prefix = sibling.qualifiedName.firstIndex(of: ":").map { String(sibling.qualifiedName[...$0]) } ?? ""
        let element = XMLElement(name: name, qualifiedName: prefix + name, attributes: attributes, qualifiedAttributes: attributes)
        if let text { element.setText(text) }
        return element
    }

    private static func textElement(_ text: String, like sibling: XMLElement) -> XMLElement {
        let preserves = text.first?.isWhitespace == true || text.last?.isWhitespace == true
        let prefix = sibling.qualifiedName.firstIndex(of: ":").map { String(sibling.qualifiedName[...$0]) } ?? ""
        let element = XMLElement(
            name: "t", qualifiedName: prefix + "t",
            attributes: preserves ? ["space": "preserve"] : [:], qualifiedAttributes: preserves ? ["xml:space": "preserve"] : [:]
        )
        element.setText(text)
        return element
    }
}

public struct EmbeddedWorkbook: Sendable {
    public struct Cell: Sendable, Identifiable {
        public let id: Int
        public let sheet: String
        public let address: String
        public let value: String
        public let readOnly: Bool
        fileprivate let numeric: Bool
        public let acceptsFormula: Bool
        public fileprivate(set) var cachedResult: String?
        public var displayValue: String {
            guard let cachedResult else { return value }
            return cachedResult + "  (" + value + ")"
        }
    }

    public let path: String
    public let cells: [Cell]
    private let original: Data
    private let archive: Data
    private let spreadsheet: Bool
    private let previewFrame: EMURect?

    public init?(shape: SlideShape, slide: Slide, presentation: Presentation) {
        let location: String
        if case .chart(let chart?) = shape.kind {
            guard let path = ChartWriter.workbookPath(of: chart, in: presentation) else { return nil }
            location = path
            previewFrame = nil
        } else {
            guard let source = shape.source, let frame = XMLLite.fragment(source, namespaces: OOXML.namespaces) else { return nil }
            func object(_ node: XMLElement) -> String? {
                if node.name == "oleObj" { return node.relationshipID }
                for child in node.children {
                    if let id = object(child) { return id }
                }
                return nil
            }
            guard let id = object(frame),
                  let link = slide.relationships.first(where: { $0.id == id && !$0.isExternal }),
                  [".xlsx", ".docx", ".pptx", ".bin"].contains(where: link.target.lowercased().hasSuffix) else { return nil }
            location = PackagePath.resolve(link.target, from: slide.partName ?? slide.sourcePart ?? "ppt/slides/slide1.xml")
            previewFrame = shape.frame.width > 0 && shape.frame.height > 0 ? shape.frame : nil
        }
        guard let data = presentation.data(at: location) else { return nil }
        if CompoundDocument.matches(data) {
            guard let document = try? CompoundDocument(data, readingAllStreams: true),
                  let contents = document.streams["Package"] else { return nil }
            archive = contents
        } else {
            archive = data
        }
        guard let entries = try? ZipArchive.orderedEntries(in: archive),
              !entries.contains(where: { $0.path.lowercased().hasPrefix("_xmlsignatures/") }) else { return nil }
        let package = WorkbookPackage(entries: entries)
        let values: [Cell]
        spreadsheet = location.lowercased().hasSuffix(".xlsx") || entries.contains { $0.path == "xl/workbook.xml" }
        if spreadsheet {
            guard let cells = package.readCells() else { return nil }
            values = cells
        } else {
            values = package.textRuns().enumerated().map { index, item in
                Cell(id: index, sheet: item.part, address: "#\(item.index + 1)", value: item.node.text, readOnly: false, numeric: false, acceptsFormula: false)
            }
        }
        guard !values.isEmpty else { return nil }
        path = location
        original = data
        cells = values
    }

    public func applying(_ changes: [Int: String], to presentation: inout Presentation, preview: Data? = nil) -> Bool {
        guard applyContents(changes, to: &presentation) else { return false }
        guard previewFrame != nil else { return true }
        var image = preview
        #if canImport(CoreText)
        if image == nil, let deck = previewDeck(in: presentation), let slide = deck.slides.first {
            image = SlideExporter.image(of: slide, in: deck, width: min(1440, Int(1440 * deck.slideSize.aspectRatio)), format: .png)
        }
        #endif
        if let image, image.count <= 16_777_216, image.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) {
            replacePreview(image, in: &presentation)
        }
        return true
    }

    public func preview(after changes: [Int: String], in presentation: Presentation) -> Presentation? {
        guard previewFrame != nil else { return nil }
        var edited = presentation
        guard applyContents(changes, to: &edited) else { return nil }
        return previewDeck(in: edited)
    }

    private func applyContents(_ changes: [Int: String], to presentation: inout Presentation) -> Bool {
        guard !changes.isEmpty, presentation.data(at: path) == original,
              let entries = try? ZipArchive.orderedEntries(in: archive) else { return false }
        var package = WorkbookPackage(entries: entries)
        func save() throws -> Data {
            let saved = try ZipArchive.archive(entries: package.entries, reusing: (try? ZipArchive.compressedEntries(in: archive)) ?? [:])
            guard CompoundDocument.matches(original) else { return saved }
            let wrapper = try CompoundDocument(original, readingAllStreams: true)
            let result = try wrapper.replacingPackage(with: saved)
            let verified = try CompoundDocument(result, readingAllStreams: true)
            guard verified.streams["Package"] == saved else { throw ZipError.notAnArchive }
            return result
        }
        if !spreadsheet {
            guard package.updateText(changes), let saved = try? save() else { return false }
            presentation.addedParts[path] = saved
            return true
        }
        var writes: [ChartWriter.CellWrite] = []
        for (id, text) in changes {
            guard cells.indices.contains(id), !cells[id].readOnly,
                  let position = ChartWriter.cellReference(cells[id].address) else { return false }
            let cell = cells[id]
            if text == cell.value { continue }
            let value: ChartWriter.CellValue
            if text.isEmpty { value = .empty }
            else if cell.acceptsFormula, text.hasPrefix("'=") {
                value = .text(String(text.dropFirst()))
            } else if cell.acceptsFormula, text.hasPrefix("=") {
                value = .formula(String(text.dropFirst()).trimmingCharacters(in: .whitespaces))
            } else if cell.numeric {
                guard let number = Double(text), number.isFinite else { return false }
                value = .number(number)
            } else { value = .text(text) }
            writes.append(.init(sheet: cell.sheet, column: position.column, row: position.row, value: value))
        }
        guard !writes.isEmpty, package.apply(writes), let saved = try? save() else { return false }
        var updated = presentation
        for s in updated.slides.indices {
            for index in updated.slides[s].shapes.indices {
                guard case .chart(var chart?) = updated.slides[s].shapes[index].kind,
                      ChartWriter.workbookPath(of: chart, in: presentation) == path else { continue }
                let ranges = chart.kind.isExtended ? ChartWriter.extendedReferences(chart, in: presentation) : ChartWriter.references(of: chart)
                guard let references = ranges else { return false }
                let before = chart
                guard ChartWriter.sync(writes + package.calculated, with: &chart, references: references) else { return false }
                if chart != before {
                    guard let data = ChartWriter.data(for: chart, original: presentation.data(at: chart.path), keepsReferences: true),
                          let written = Chart(path: chart.path, data: data) else { return false }
                    updated.addedParts[chart.path] = data
                    updated.slides[s].shapes[index].kind = .chart(written)
                    updated.slides[s].isModified = true
                }
            }
        }
        updated.addedParts[path] = saved
        presentation = updated
        return true
    }
}

private extension WorkbookPackage {
    struct Run {
        let part: String
        let root: XMLElement
        let node: XMLElement
        let index: Int
    }

    func textRuns() -> [Run] {
        if xml("word/settings.xml")?.firstChild(named: "documentProtection") != nil { return [] }
        var runs: [Run] = []
        for entry in entries {
            let path = entry.path
            let section = ["word/header", "word/footer", "ppt/slides/slide", "ppt/notesSlides/notesSlide"].contains { prefix in
                guard path.hasPrefix(prefix), path.hasSuffix(".xml") else { return false }
                let number = path.dropFirst(prefix.count).dropLast(4)
                return !number.isEmpty && number.allSatisfy(\.isNumber)
            }
            guard section || ["word/document.xml", "word/footnotes.xml", "word/endnotes.xml"].contains(path),
                  let root = try? XMLLite.parse(entry.data) else { continue }
            var index = 0
            func visit(_ node: XMLElement) {
                if node.name == "t", node.parent?.name == "r", !node.text.isEmpty {
                    runs.append(Run(part: path, root: root, node: node, index: index))
                    index += 1
                } else if !["del", "fldSimple", "instrText", "extLst"].contains(node.name) {
                    for child in node.children where runs.count < 10000 { visit(child) }
                }
            }
            visit(root)
            if runs.count >= 10000 { return [] }
        }
        return runs
    }

    mutating func updateText(_ changes: [Int: String]) -> Bool {
        let runs = textRuns()
        var modified: [String: XMLElement] = [:]
        for (id, text) in changes {
            guard runs.indices.contains(id), text.utf8.count < 1_000_000 else { return false }
            let run = runs[id]
            if run.node.text == text { continue }
            run.node.setText(text)
            if run.part.hasPrefix("word/"), run.node.qualifiedName == "w:t" || !run.node.qualifiedName.contains(":") { run.node.setAttribute("xml:space", "preserve") }
            modified[run.part] = run.root
        }
        for (part, root) in modified where !set(part, root) { return false }
        return !modified.isEmpty
    }

    func readCells(showResults: Bool = false) -> [EmbeddedWorkbook.Cell]? {
        let main = target(of: "", type: "officeDocument") ?? "xl/workbook.xml"
        guard let book = xml(main), let sheets = book.firstChild(named: "sheets") else { return nil }
        let links = relationships(of: main)
        let shared = target(of: main, type: "sharedStrings").flatMap(xml)?.children(named: "si").map(WorkbookCalculation.text) ?? []
        var result: [EmbeddedWorkbook.Cell] = []
        for sheet in sheets.children(named: "sheet") where (sheet.attribute("state") ?? "visible") == "visible" {
            guard let id = sheet.attribute("id"), let name = sheet.attribute("name"),
                  let link = links.first(where: { !$0.isExternal && $0.id == id && $0.type.hasSuffix("/worksheet") }),
                  let root = xml(PackagePath.resolve(link.target, from: main)),
                  let rows = root.firstChild(named: "sheetData") else { continue }
            let locked = root.firstChild(named: "sheetProtection") != nil
            let protected = Self.protectedRanges(in: rows)
            let sheetPath = PackagePath.resolve(link.target, from: main)
            var headers: [ProtectedRange] = []
            for tableLink in relationships(of: sheetPath) where !tableLink.isExternal && tableLink.type.hasSuffix("/table") {
                guard let table = xml(PackagePath.resolve(tableLink.target, from: sheetPath)),
                      let ref = table.attribute("ref") else { return nil }
                if table.attribute("headerRowCount") == "0" { continue }
                let bounds = ref.split(separator: ":")
                guard let start = bounds.first.flatMap(ChartWriter.cellReference),
                      let end = bounds.last.flatMap(ChartWriter.cellReference), start.column <= end.column else { return nil }
                headers.append(ProtectedRange(columns: start.column...end.column, rows: start.row...start.row))
            }
            var groups = WorkbookCalculation.SharedFormulas()
            for row in rows.children(named: "row") {
                for cell in row.children(named: "c") {
                    guard let address = cell.attribute("r"), let position = ChartWriter.cellReference(address) else { continue }
                    let type = cell.attribute("t") ?? "n"
                    let formula = cell.firstChild(named: "f")
                    var value = cell.firstChild(named: "v")?.text ?? ""
                    if type == "s" {
                        guard let index = Int(value), shared.indices.contains(index) else { continue }
                        value = shared[index]
                    } else if let inline = cell.firstChild(named: "is") { value = WorkbookCalculation.text(inline) }
                    var cached: String?
                    if let formula {
                        groups.register(formula, column: position.column, row: position.row)
                        if type == "n", let number = Double(value), number.isFinite {
                            value = String(format: "%.15g", number)
                        }
                        if !showResults || value.isEmpty {
                            let source = groups.resolve(formula, column: position.column, row: position.row) ?? formula.text
                            if !source.isEmpty {
                                if !value.isEmpty { cached = value }
                                value = "=" + source
                            }
                        }
                    }
                    let numeric = type == "n" || (type == "e" && formula != nil)
                    let editable: Bool
                    if let formula {
                        let kind = formula.attribute("t") ?? "normal"
                        editable = (numeric || type == "str") && value.hasPrefix("=") && (kind == "shared" || (kind == "normal" && formula.attribute("ref") == nil))
                    } else { editable = numeric || ["s", "inlineStr", "str"].contains(type) }
                    let blocked = locked || !editable || protected.contains { $0.contains(position.column, position.row) }
                    result.append(.init(id: result.count, sheet: name, address: address, value: value,
                                        readOnly: blocked, numeric: numeric,
                                        acceptsFormula: !blocked && !headers.contains { $0.contains(position.column, position.row) },
                                        cachedResult: cached))
                }
            }
        }
        return result
    }
}

private extension EmbeddedWorkbook {
    func replacePreview(_ bytes: Data, in presentation: inout Presentation) {
        let image = "ppt/media/preview-\(UUID().uuidString).png"
        for index in presentation.slides.indices {
            var slide = presentation.slides[index]
            guard slide.canEditShapes else { continue }
            let part = slide.partName ?? slide.sourcePart ?? "ppt/slides/slide1.xml"
            let ids = Set(slide.relationships.filter {
                !$0.isExternal && PackagePath.resolve($0.target, from: part) == path
            }.map(\.id))
            guard !ids.isEmpty else { continue }
            var writer = ShapeWriter(partPath: part, namespaces: OOXML.namespaces, relationships: slide.relationships)
            let reference = writer.relationshipID(for: image, type: OOXML.RelationshipType.image)
            var changed = false
            var pictureID = slide.shapes.flatMap(\.flattened).map(\.shapeID).max() ?? 1
            for i in slide.shapes.indices {
                let shape = slide.shapes[i]
                guard let source = shape.source, source.contains("oleObj"),
                      let root = XMLLite.fragment(source, namespaces: OOXML.namespaces) else { continue }
                func refresh(_ node: XMLElement) -> Bool {
                    if node.name != "oleObj" {
                        guard ["graphicFrame", "graphic", "graphicData", "AlternateContent", "Choice", "Fallback"].contains(node.name) else { return false }
                        var found = false
                        for child in node.children where refresh(child) { found = true }
                        return found
                    }
                    guard let id = node.relationshipID, ids.contains(id),
                          !["1", "true"].contains(node.attribute("showAsIcon") ?? "") else { return false }
                    if let picture = node.firstChild(named: "pic") {
                        guard let blip = picture.firstDescendant(atPath: "blipFill/blip") else { return false }
                        guard blip.attribute("embed") != nil else { return false }
                        blip.setAttribute("embed", reference)
                        blip.setAttribute("link", nil)
                        if let list = blip.firstChild(named: "extLst") {
                            for ext in list.children where ext.firstChild(named: "svgBlip") != nil { list.removeChild(ext) }
                        }
                    } else {
                        guard pictureID < Int.max else { return false }
                        pictureID += 1
                        let xml = """
                        <p:pic><p:nvPicPr><p:cNvPr id="\(pictureID)" name="Preview"/><p:cNvPicPr/><p:nvPr/></p:nvPicPr>\
                        <p:blipFill><a:blip r:embed="\(reference)"/><a:stretch><a:fillRect/></a:stretch></p:blipFill>\
                        <p:spPr><a:xfrm><a:off x="\(shape.frame.x)" y="\(shape.frame.y)"/><a:ext cx="\(shape.frame.width)" cy="\(shape.frame.height)"/></a:xfrm>\
                        <a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr></p:pic>
                        """
                        guard let picture = XMLLite.fragment(xml, namespaces: OOXML.namespaces) else { return false }
                        node.insertChild(picture, at: node.children.firstIndex { $0.name == "extLst" } ?? node.children.count)
                    }
                    return true
                }
                guard refresh(root), let xml = XMLLite.serialize(root, inheritedNamespaces: OOXML.namespaces) else { continue }
                slide.shapes[i].source = xml
                if case .picture(var picture) = shape.kind {
                    picture.imagePath = image
                    slide.shapes[i].kind = .picture(picture)
                } else {
                    slide.shapes[i].kind = .picture(SlideShape.Picture(imagePath: image))
                }
                changed = true
            }
            guard changed else { continue }
            presentation.addedParts[image] = bytes
            presentation.addedContentTypes[image] = "image/png"
            slide.relationships = writer.relationships
            slide.isModified = true
            presentation.slides[index] = slide
        }
    }

    func previewDeck(in presentation: Presentation) -> Presentation? {
        guard let frame = previewFrame, let file = presentation.data(at: path) else { return nil }
        let data: Data
        if CompoundDocument.matches(file) {
            guard let document = try? CompoundDocument(file, readingAllStreams: true),
                  let contents = document.streams["Package"] else { return nil }
            data = contents
        } else { data = file }
        guard let entries = try? ZipArchive.orderedEntries(in: data) else { return nil }
        let package = WorkbookPackage(entries: entries)
        if !spreadsheet, entries.contains(where: { $0.path == "ppt/presentation.xml" }) {
            guard let deck = try? PPTXReader.presentation(from: data), !deck.slides.isEmpty,
                  (0.1...10).contains(deck.slideSize.aspectRatio), deck.slideSize.width > 0, deck.slideSize.height > 0 else { return nil }
            return deck
        }
        var deck = Presentation.blank
        var slide = deck.slides[0]
        slide.shapes = []
        slide.background = .fill(.solid(.rgb(0xffffff)))
        let ratio = max(0.2, min(5, Double(frame.width) / Double(frame.height)))
        var width = 612.0
        var height = width / ratio
        if spreadsheet {
            guard let values = package.readCells(showResults: true), let sheet = values.first?.sheet else { return nil }
            let cells = values.filter { $0.sheet == sheet }.compactMap { cell -> (Int, Int, Cell)? in
                guard let address = ChartWriter.cellReference(cell.address) else { return nil }
                return (address.column, address.row, cell)
            }
            guard let left = cells.map(\.0).min(), let top = cells.map(\.1).min(),
                  let right = cells.map(\.0).max(), let bottom = cells.map(\.1).max() else { return nil }
            let columns = min(12, right - left + 1)
            let rows = min(40, bottom - top + 1)
            func extent(_ value: String) -> Double {
                value.unicodeScalars.prefix(256).reduce(0) { $0 + ($1.isASCII ? 7.2 : 12) }
            }
            var widths = Array(repeating: 60.0, count: columns)
            var contents: [Int: Cell] = [:]
            for (x, y, cell) in cells where x - left < columns && y - top < rows {
                contents[(y - top) * columns + x - left] = cell
                widths[x - left] = max(widths[x - left], min(240, 14 + extent(cell.value)))
            }
            let tableWidth = widths.reduce(0, +)
            height = max(Double(rows) * 22, tableWidth / ratio)
            width = height * ratio
            let originX = (width - tableWidth) / 2
            let originY = (height - Double(rows) * 22) / 2
            for i in 0..<(columns * rows) {
                let column = i % columns
                let columnWidth = widths[column]
                let box = CGRect(x: originX + widths.prefix(column).reduce(0, +), y: originY + Double(i / columns) * 22,
                                 width: columnWidth, height: 22)
                var shape = SlideShape(shapeID: i + 2, name: "", kind: .shape, frame: EMURect(points: box))
                shape.geometry = .preset("rect", adjustments: [:])
                shape.fill = .solid(.rgb(0xffffff))
                shape.line = LineStyle(fill: .solid(.rgb(0xd9d9d9)), width: 6350)
                if let cell = contents[i] {
                    var style = RunProperties()
                    let limit = columnWidth - 12
                    let value = cell.value.replacingOccurrences(of: "\n", with: " ")
                    let length = max(1, extent(value))
                    let scale = max(0.65, min(1, limit / length))
                    let label = length * scale > limit ? String(value.prefix(Int((limit - 12) / (12 * scale)))) + "…" : String(value.prefix(256))
                    style.size = Int(1100 * scale)
                    style.color = .rgb(0x111111)
                    var paragraph = Paragraph(runs: [TextRun(text: label, properties: style)])
                    paragraph.properties.alignment = cell.numeric ? .right : .left
                    var body = BodyProperties()
                    body.anchor = .center
                    body.wraps = false
                    body.leftInset = 50800
                    body.rightInset = 50800
                    body.topInset = 0
                    body.bottomInset = 0
                    body.autofit = .normal(fontScale: 1, lineSpacingReduction: 0)
                    shape.text = TextBody(properties: body, paragraphs: [paragraph])
                }
                slide.shapes.append(shape)
            }
        } else {
            guard let body = package.xml("word/document.xml")?.firstChild(named: "body") else { return nil }
            var paragraphs: [Paragraph] = []
            var remaining = 12_000
            func collect(_ node: XMLElement, depth: Int) {
                guard depth < 24, remaining > 0, paragraphs.count < 100 else { return }
                guard node.name == "p" else {
                    for child in node.children where ["tbl", "tr", "tc", "p", "sdt", "sdtContent"].contains(child.name) {
                        collect(child, depth: depth + 1)
                    }
                    return
                }
                let properties = node.firstChild(named: "pPr")
                let heading = properties?.firstChild(named: "pStyle")?.attribute("val")?.lowercased() ?? ""
                let title = heading == "title" || heading.hasPrefix("heading")
                var runs: [TextRun] = []
                for item in node.children where remaining > 0 {
                    for run in item.name == "r" ? [item] : item.children(named: "r") {
                        let format = run.firstChild(named: "rPr")
                        var style = RunProperties()
                        style.size = title ? 2000 : 1100
                        if let value = format?.firstChild(named: "sz")?.attribute("val").flatMap(Int.init), (2...400).contains(value) {
                            style.size = value * 50
                        }
                        style.isBold = title || format?.firstChild(named: "b") != nil
                        style.isItalic = format?.firstChild(named: "i") != nil
                        style.latinFont = format?.firstChild(named: "rFonts")?.attribute("ascii")
                        style.color = .rgb(0x111111)
                        if let color = format?.firstChild(named: "color")?.attribute("val"), color.count == 6, let rgb = UInt32(color, radix: 16) {
                            style.color = .rgb(rgb)
                        }
                        for child in run.children where remaining > 0 {
                            if child.name == "br" && child.attribute("type") == "page" { remaining = 0; break }
                            let value = child.name == "t" ? String(child.text.prefix(remaining)) : child.name == "tab" ? "\t" : child.name == "br" ? "\n" : ""
                            if !value.isEmpty { runs.append(TextRun(text: value, properties: style)); remaining -= value.count }
                        }
                    }
                }
                var paragraph = Paragraph(runs: runs)
                switch properties?.firstChild(named: "jc")?.attribute("val") {
                case "center": paragraph.properties.alignment = .center
                case "right", "end": paragraph.properties.alignment = .right
                default: paragraph.properties.alignment = .left
                }
                paragraphs.append(paragraph)
            }
            collect(body, depth: 0)
            guard paragraphs.contains(where: { !$0.runs.isEmpty }) else { return nil }
            var shape = SlideShape(shapeID: 2, name: "", kind: .shape, frame: EMURect(points: CGRect(x: 0, y: 0, width: width, height: height)))
            var text = BodyProperties()
            text.leftInset = EMU.from(points: 24)
            text.rightInset = text.leftInset
            text.topInset = EMU.from(points: 18)
            text.bottomInset = text.topInset
            text.wraps = true
            text.anchor = .top
            shape.text = TextBody(properties: text, paragraphs: paragraphs)
            slide.shapes = [shape]
        }
        deck.slideSize = EMUSize(width: EMU.from(points: width), height: EMU.from(points: height))
        deck.slides[0] = slide
        return deck
    }
}
