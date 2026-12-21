import Foundation

public struct EquationPreview {
    private struct Mark {
        var x: Double
        var y: Double
        var width: Double
        var height: Double
        var text: String?
        var stroke: Double?
    }

    private struct Box {
        var width = 0.0
        var above = 0.0
        var below = 0.0
        var marks: [Mark] = []

        var height: Double { above + below }

        mutating func place(_ child: Box, x: Double, y: Double = 0) {
            width = max(width, x + child.width)
            above = max(above, child.above - y)
            below = max(below, child.below + y)
            for var mark in child.marks {
                mark.x += x
                mark.y += y
                marks.append(mark)
            }
        }

        mutating func rule(_ x: Double, _ y: Double, _ w: Double, _ h: Double) {
            marks.append(Mark(x: x, y: y, width: w, height: h))
        }
    }

    private let box: Box

    public init(_ equation: MathEquation) {
        box = Self.row(equation.content, 1)
    }

    private static func text(_ string: String, _ size: Double, width: Double? = nil) -> Box {
        guard !string.isEmpty else { return Box() }
        let units = string.reduce(0.0) { total, char in
            if "iIl1.,:;!|()[] ".contains(char) { return total + 0.36 }
            if "mwMW∑∏".contains(char) || (!char.isWholeNumber && !char.isLetter) { return total + 0.84 }
            return total + (char.isUppercase ? 0.73 : 0.57)
        }
        let w = width ?? units * size
        let glyph = Mark(x: 0, y: 0, width: w, height: size, text: string)
        return Box(width: w, above: size * 0.8, below: size * 0.22, marks: [glyph])
    }

    private static func row(_ nodes: [MathNode], _ size: Double) -> Box {
        if nodes.count == 3, case .run(let left) = nodes.first, case .run(let right) = nodes.last,
           ["(": ")", "[": "]", "{": "}", "|": "|"][left.text] == right.text,
           nodes.dropFirst().dropLast().contains(where: { node in
               switch node { case .matrix, .fraction: true; default: false }
           }) {
            let content = Array(nodes.dropFirst().dropLast())
            return layout(.delimited(open: left.text, close: right.text, separator: "", parts: [content]), size)
        }
        var result = Box()
        for node in nodes {
            result.place(layout(node, size), x: result.width)
        }
        return result
    }

    private static func layout(_ node: MathNode, _ s: Double) -> Box {
        let small = s * 0.72, gap = 0.1 * s, stroke = 0.052 * s, axis = -0.25 * s
        var result = Box()
        func stack(_ base: Box, _ lower: Box?, _ upper: Box?) -> Box {
            let width = max(base.width, lower?.width ?? 0, upper?.width ?? 0)
            var box = Box()
            box.place(base, x: (width - base.width) / 2)
            if let lower { box.place(lower, x: (width - lower.width) / 2, y: base.below + gap + lower.above) }
            if let upper { box.place(upper, x: (width - upper.width) / 2, y: -base.above - gap - upper.below) }
            return box
        }
        func scripts(_ base: Box, _ lower: Box?, _ upper: Box?, _ before: Bool) -> Box {
            var box = Box()
            let width = max(lower?.width ?? 0, upper?.width ?? 0)
            box.place(base, x: before ? width : 0)
            let x = before ? 0 : base.width
            if let upper { box.place(upper, x: x, y: -max(s * 0.45, base.above - upper.above * 0.6, upper.below - axis + gap)) }
            if let lower { box.place(lower, x: x, y: max(s * 0.27, base.below, lower.above + axis + gap)) }
            return box
        }
        switch node {
        case .run(let run): return text(run.displayText, s)
        case .fraction(let kind, let numerator, let denominator):
            if kind == .linear || kind == .skewed {
                let scale = kind == .linear ? s : small
                result.place(row(numerator, scale), x: 0, y: scale - s)
                result.place(text(kind == .linear ? "/" : "⁄", s), x: result.width)
                result.place(row(denominator, scale), x: result.width)
            } else {
                let top = row(numerator, s * 0.9), bottom = row(denominator, s * 0.9)
                let w = max(top.width, bottom.width) + 2 * gap
                result.place(top, x: (w - top.width) / 2, y: axis - gap - top.below)
                result.place(bottom, x: (w - bottom.width) / 2, y: axis + gap + bottom.above)
                result.width = w
                if kind == .bar { result.rule(0, axis - stroke / 2, w, stroke) }
            }
        case .scripts(let base, let sub, let sup, let before):
            return scripts(row(base, s), sub.map { row($0, small) }, sup.map { row($0, small) }, before)
        case .radical(let degree, let radicand):
            let base = row(radicand, s)
            let top = -base.above - gap, bottom = base.below - stroke
            if let degree { result.place(row(degree, s * 0.55), x: 0, y: bottom - s * 0.67) }
            let x = max(0, result.width - gap)
            result.place(base, x: x + 0.76 * s)
            let hook = bottom - min(0.46 * s, base.height * 0.48)
            let points = [(x, hook + gap), (x + 0.15 * s, hook), (x + 0.35 * s, bottom),
                          (x + 0.64 * s, top), (result.width, top)]
            for (a, b) in zip(points, points.dropFirst()) {
                result.marks.append(Mark(x: a.0, y: a.1, width: b.0 - a.0, height: b.1 - a.1, stroke: stroke))
            }
            result.above = max(result.above, base.above + 2 * gap)
        case .nary(let symbol, let limits, let sub, let sup, let body):
            let op = text(symbol, 1.3 * s)
            let lower = sub.map { row($0, small) }, upper = sup.map { row($0, small) }
            result = limits == .underOver ? stack(op, lower, upper) : scripts(op, lower, upper, false)
            result.place(row(body, s), x: result.width + gap)
        case .delimited(let open, let close, let separator, let parts):
            let contents = parts.map { row($0, s) }
            let above = contents.map(\.above).max() ?? 0, below = contents.map(\.below).max() ?? 0
            let h = max(s, above + below)
            func delimiter(_ value: String) -> Box { text(value, h, width: 0.42 * s * Double(value.count)) }
            let y = (below - above) / 2 + 0.29 * h
            result.place(delimiter(open), x: 0, y: y)
            for (i, part) in contents.enumerated() {
                if i != 0 { result.place(delimiter(separator), x: result.width, y: y) }
                result.place(part, x: result.width)
            }
            result.place(delimiter(close), x: result.width, y: y)
        case .matrix(let rows, let alignments, let array):
            let cells = rows.map { $0.map { row($0, s) } }
            var widths = [Double](repeating: 0, count: cells.map(\.count).max() ?? 0)
            for line in cells {
                for (i, cell) in line.enumerated() { widths[i] = max(widths[i], cell.width) }
            }
            let above = cells.map { $0.map(\.above).max() ?? 0 }, below = cells.map { $0.map(\.below).max() ?? 0 }
            let height = above.reduce(0, +) + below.reduce(0, +) + 2 * gap * Double(max(0, cells.count - 1))
            var y = axis - height / 2
            for (j, line) in cells.enumerated() {
                var x = 0.0
                for (i, cell) in line.enumerated() {
                    let alignment = i < alignments.count ? alignments[i] : .center
                    let inset = (widths[i] - cell.width) * (alignment == .left ? 0 : alignment == .right ? 1 : 0.5)
                    result.place(cell, x: x + inset, y: y + above[j])
                    x += widths[i] + (array ? 0 : 5 * gap)
                }
                y += above[j] + below[j] + 2 * gap
            }
        case .function(let name, let argument):
            result = row(name, s)
            result.place(row(argument, s), x: result.width + gap)
        case .limit(let base, let limit, let upper):
            let label = row(limit, small)
            return stack(row(base, s), upper ? nil : label, upper ? label : nil)
        case .accent(let character, let base):
            let symbol = ["\u{302}": "^", "\u{303}": "~", "\u{307}": "˙", "\u{308}": "¨", "\u{20d7}": "→"][character] ?? character
            return stack(row(base, s), nil, text(symbol, small))
        case .groupCharacter(let character, let over, let centered, let base):
            let body = row(base, centered ? small : s)
            let sign = text(character, small, width: max(s, body.width))
            let label = centered ? body : sign
            return stack(centered ? sign : body, over == centered ? label : nil, over != centered ? label : nil)
        case .bar(let base, let over):
            result = row(base, s)
            if over { result.above += gap + stroke } else { result.below += gap + stroke }
            result.rule(0, over ? -result.above : result.below - stroke, result.width, stroke)
        case .box(let bordered, let content):
            let body = row(content, s)
            guard bordered else { return body }
            result.place(body, x: gap)
            result.width += gap
            result.above += gap
            result.below += gap
            for x in [0, result.width - stroke] { result.rule(x, -result.above, stroke, result.height) }
            for y in [-result.above, result.below - stroke] { result.rule(0, y, result.width, stroke) }
        case .phantom(let shown, let content):
            result = row(content, s)
            if !shown { result.marks.removeAll() }
        }
        return result
    }

    public var drawing: [String: Any] {
        let marks = box.marks.map { mark -> [String: Any] in
            var item: [String: Any] = ["x": mark.x, "y": mark.y + box.above, "w": mark.width, "h": mark.height]
            item["stroke"] = mark.stroke
            item["t"] = mark.text
            return item
        }
        return ["w": box.width, "h": box.height, "marks": marks]
    }

    func svg(size: Double) -> Data {
        let width = box.width + 0.4, height = box.height + 0.4
        let scale = min(size, 4096 / max(width, height))
        var svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="\(width * scale)" height="\(height * scale)" viewBox="0 0 \(width) \(height)" font-family="Cambria Math, STIX Two Math, serif">
        """
        for mark in box.marks {
            let position = "x=\"\(mark.x + 0.2)\" y=\"\(mark.y + box.above + 0.2)\""
            if let stroke = mark.stroke {
                svg += "<path d=\"M\(mark.x + 0.2) \(mark.y + box.above + 0.2)l\(mark.width) \(mark.height)\" stroke=\"black\" stroke-width=\"\(stroke)\" stroke-linecap=\"round\"/>"
            } else if let text = mark.text {
                svg += "<text \(position) font-size=\"\(mark.height)\" textLength=\"\(mark.width)\" lengthAdjust=\"spacingAndGlyphs\" xml:space=\"preserve\">\(XMLLite.escape(text))</text>"
            } else {
                svg += "<rect \(position) width=\"\(mark.width)\" height=\"\(mark.height)\"/>"
            }
        }
        svg += "</svg>"
        return Data(svg.utf8)
    }
}
