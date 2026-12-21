import Foundation

/// A Keynote chart (`TSCH.ChartDrawableArchive`) as Dazzle's chart model,
/// which `ChartWriter` turns into a DrawingML chart part.
///
/// The chart's data is a grid of named rows and columns; depending on its
/// series direction, either the rows or the columns are the series.
/// Most of what a chart looks like is in styles, as generated fields
/// numbered by property: only the series colours, the title, the legend and
/// gridlines are read here.
public struct KeynoteChart {
    public let archive: KeynoteArchive
    public let styles: KeynoteStyles

    static func type(of drawable: ProtoMessage) -> Int {
        drawable.has(10_000) ? drawable.message(10_000)?.int(1) ?? 1 : drawable.int(4) ?? 1
    }

    static func needsApproximation(_ type: Int) -> Bool { !(1...27).contains(type) }

    public func chart(_ drawable: ProtoMessage, path: String) -> Chart? {
        let old = !drawable.has(10_000)
        guard let info = old ? drawable.message(2) : drawable.message(10_000),
              let grid = old ? (info.message(5) ?? info.reference(2).flatMap { archive[$0]?.message }) : info.message(7) else { return nil }
        // 3D charts (12 to 19) are drawn with depth. Mixed and two-axis charts
        // give each series a kind of its own, all against the one value axis.
        let type = Self.type(of: drawable)
        let isThreeD = (12...19).contains(type) || type == 26
        let kind: Chart.Kind
        var grouping = Chart.Grouping.standard
        // Columns of the grid each scatter point takes: x and y, and a bubble's size.
        var pointWidth = 1
        switch type {
        case 1, 10, 11, 12, 20: kind = .column
        case 2, 13, 21: kind = .bar
        case 3, 14: kind = .line
        case 27: kind = .radar
        case 4, 15: kind = .area
        case 5, 16: kind = .pie
        case 6, 17: kind = .column; grouping = .stacked
        case 7, 18: kind = .bar; grouping = .stacked
        case 8, 19: kind = .area; grouping = .stacked
        case 9, 23: kind = .scatter; pointWidth = 2
        case 22, 24: kind = .bubble; pointWidth = 3
        case 25, 26: kind = .doughnut
        default: kind = .column
        }

        let rowNames = grid.strings(old ? 2 : 1)
        let columnNames = grid.strings(old ? 3 : 2)
        let values: [[Double?]] = grid.messages(old ? 4 : 3).map { row in
            if old {
                var numbers: [Double?] = []
                for field in row.fields[1] ?? [] {
                    switch field {
                    case .fixed64(let raw):
                        let value = Double(bitPattern: raw)
                        numbers.append(value.isFinite ? value : nil)
                    case .bytes(let bytes) where bytes.count.isMultiple(of: 8):
                        for start in Swift.stride(from: bytes.startIndex, to: bytes.endIndex, by: 8) {
                            var raw: UInt64 = 0
                            for i in 0..<8 { raw |= UInt64(bytes[start + i]) << (8 * i) }
                            let value = Double(bitPattern: raw)
                            numbers.append(value.isFinite ? value : nil)
                        }
                    default: return []
                    }
                }
                return numbers
            }
            return row.messages(1).map { cell in
                let value = cell.float(1) ?? cell.float(4) ?? cell.float(3) ?? cell.float(2)
                return value?.isFinite == true ? value : nil
            }
        }
        guard !rowNames.isEmpty || !columnNames.isEmpty || !values.isEmpty else { return nil }
        func value(_ row: Int, _ column: Int) -> Double? {
            values.indices.contains(row) && values[row].indices.contains(column) ? values[row][column] : nil
        }
        // Series run along rows (1) or down columns (2).
        let byRow = (old ? grid.int(1) : info.int(5)) == 1
        var categories = byRow ? columnNames : rowNames
        var names = byRow ? rowNames : columnNames
        let width = values.map(\.count).max() ?? 0
        let categoryCount = byRow ? width : values.count
        let nameCount = byRow ? values.count : width
        if Self.needsApproximation(type), (categories.isEmpty && categoryCount == 0) || (names.isEmpty && nameCount == 0) { return nil }
        if categories.count < categoryCount {
            categories += (categories.count..<categoryCount).map { String($0 + 1) }
        }
        if names.count < nameCount {
            names += (names.count..<nameCount).map { String(format: String(localized: "Chart.Sample.Series", bundle: .engine), $0 + 1) }
        }
        guard names.count <= 16384, categories.count <= 1_048_576 / max(1, names.count) else { return nil }
        func cell(_ series: Int, _ category: Int) -> Double? {
            byRow ? value(series, category) : value(category, series)
        }

        let themeStyles = info.references(17)
        let privateStyles = Self.sparse(info.message(18))
        let nonStyles = Self.sparse(info.message(19))
        // A scatter series takes its x values from one name's data and its
        // y values from the next, unless every series shares the first's x
        // values (2); a bubble's size comes after its y values.
        let sharesX = kind.isXY && info.int(old ? 4 : 2) == 2
        let stride = sharesX ? pointWidth - 1 : pointWidth
        let seriesCount = switch (kind.isXY, sharesX) {
        case (true, true): max(0, names.count - 1) / stride
        case (true, false): names.count / stride
        default: names.count
        }
        var plots: [Chart.Plot] = []
        var showsValues = false
        for index in 0..<seriesCount {
            let style = privateStyles[index] ?? (themeStyles.isEmpty ? nil : themeStyles[index % themeStyles.count])
            var seriesKind = kind
            if type == 10 || type == 11 || Self.needsApproximation(type) {
                seriesKind = switch generated(nonStyles[index], 26, { $0.int(26) }) {
                case 3: .line
                case 4: .area
                default: .column
                }
            }
            // The name whose data are the series' values.
            let column = switch (kind.isXY, sharesX) {
            case (true, true): 1 + index * stride
            case (true, false): index * stride + 1
            default: index
            }
            var series = Chart.Series(name: names[column], values: categories.indices.map { cell(column, $0) })
            if kind.isXY { series.xValues = categories.indices.map { cell(sharesX ? 0 : column - 1, $0) } }
            let label = Self.labelField(seriesKind, mixed: type == 10 || type == 11)
            if generated(nonStyles[index], label, { $0.bool(label) }) ?? generated(nonStyles[index], 41, { $0.bool(41) }) ?? false {
                showsValues = true
            }
            if kind == .bubble, column + 1 < names.count { series.sizes = categories.indices.map { cell(column + 1, $0) } }
            series.color = color(style, kind: seriesKind)
            if let last = plots.indices.last, plots[last].kind == seriesKind {
                plots[last].series.append(series)
            } else {
                plots.append(Chart.Plot(kind: seriesKind, grouping: grouping, series: [series], isThreeD: isThreeD))
            }
        }
        if plots.isEmpty { plots = [Chart.Plot(kind: kind, grouping: grouping, series: [], isThreeD: isThreeD)] }

        let xValues = categories.indices.map { index in
            cell(0, index).map { $0 == $0.rounded() && abs($0) < 1e15 ? String(Int64($0)) : String($0) } ?? ""
        }
        var chart = Chart(path: path, plots: plots, categories: kind.isXY ? xValues : categories)
        if old {
            let style = drawable.reference(14).flatMap { archive[$0]?.message }
            if style?.bool(13) == true { chart.title = style?.string(10) }
            chart.hasLegend = style?.bool(11) ?? false
            return chart
        }
        let nonStyle = info.reference(10)
        if generated(nonStyle, 21, { $0.bool(21) }) == true {
            chart.title = generated(nonStyle, 23) { $0.string(23) }
        }
        chart.hasLegend = generated(nonStyle, 20) { $0.bool(20) } ?? false
        chart.showsValueLabels = showsValues
        let axis = info.references(14).first
        chart.showsGridlines = generated(info.references(13).first, 28) { $0.bool(28) } ?? true
        chart.minimum = generated(axis, 18) { $0.message(18)?.float(1) }
        chart.maximum = generated(axis, 17) { $0.message(17)?.float(1) }
        return chart
    }

    static func labelField(_ kind: Chart.Kind, mixed: Bool) -> Int {
        if mixed { return 43 }
        switch kind {
        case .area: return 38
        case .bar, .column: return 39
        case .bubble: return 40
        case .line: return 42
        case .pie, .doughnut: return 44
        case .scatter: return 45
        default: return 41
        }
    }

    /// Style references by series index, from a `TSP.SparseReferenceArray`.
    static func sparse(_ array: ProtoMessage?) -> [Int: UInt64] {
        var references: [Int: UInt64] = [:]
        for entry in array?.messages(2) ?? [] {
            if let index = entry.int(1), let reference = entry.reference(2) { references[index] = reference }
        }
        return references
    }

    /// A generated property, read through the style's parents.
    private func generated<Value>(_ style: UInt64?, _ field: Int, _ read: (ProtoMessage) -> Value?) -> Value? {
        styles.resolve(style) { object in
            object.message.message(10_000).flatMap { $0.has(field) ? read($0) : nil }
        }
    }

    /// The fill a series is drawn in for the chart's kind: lines by their
    /// stroke, scatter points by their symbol.
    private func color(_ style: UInt64?, kind: Chart.Kind) -> DrawingColor? {
        let fields: [Int] = switch kind {
        case .column: [13, 14]
        case .bar: [12, 14]
        case .area: [11, 14]
        case .pie, .doughnut, .pieOfPie, .barOfPie: [17, 14]
        case .line, .radar, .stock: [48]
        case .scatter: [59, 14]
        case .bubble: [14, 59]
        case .surface, .waterfall, .funnel, .treemap, .sunburst, .histogram, .pareto, .boxWhisker: [14]
        }
        for field in fields {
            let property = generated(style, field) { $0.message(field) }
            // Fills keep their colour at 1; strokes too.
            let colorMessage = property?.message(1) ?? property?.message(2)?.messages(2).first?.message(1)
            if let hex = KeynoteStyles.color(colorMessage)?.hex, let value = UInt32(hex, radix: 16) {
                return .rgb(value)
            }
        }
        return nil
    }
}
