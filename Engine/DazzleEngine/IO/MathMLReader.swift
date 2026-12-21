import Foundation

extension MathEquation {
    public init?(mathML: String) {
        guard mathML.utf8.count <= 256_000, !mathML.contains("<!DOCTYPE"), !mathML.contains("<!ENTITY"),
              let root = try? XMLLite.parse(Data(mathML.utf8)), root.name == "math",
              let nodes = try? MathMLReader.read(root), !nodes.isEmpty else { return nil }
        self.init(content: nodes, isDisplay: root.attribute("displaystyle") != "false")
    }

    static func keynote(_ image: ProtoMessage) -> MathEquation? {
        for field in [103, 100] {
            guard let source = image.string(field)?.trimmingCharacters(in: .whitespacesAndNewlines), !source.isEmpty else { continue }
            if let equation = source.hasPrefix("<") ? MathEquation(mathML: source) : MathEquation(tex: source) {
                return equation
            }
        }
        return nil
    }
}

private enum MathMLReader {
    enum Failure: Error { case unsupported }

    static let alphabet: [String: (String, MathVariant)] = {
        var result: [String: (String, MathVariant)] = [:]
        for variant in [MathVariant.italic, .bold, .boldItalic] {
            for letter in "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789ΑΒΓΔΕΖΗΘΙΚΛΜΝΞΟΠΡΣΤΥΦΧΨΩαβγδεζηθικλμνξοπρςστυφχψω∂ϵϑϰϕϱϖ∇" {
                let styled = MathAlphabet.styled(String(letter), variant: variant)
                if styled != String(letter) { result[styled] = (String(letter), variant) }
            }
        }
        return result
    }()

    static func read(_ element: XMLElement, depth: Int = 0, inherited: String? = nil) throws -> [MathNode] {
        guard depth < 48 else { throw Failure.unsupported }
        let children = element.children
        let variant = element.attribute("mathvariant") ?? inherited
        func child(_ item: XMLElement) throws -> [MathNode] {
            try read(item, depth: depth + 1, inherited: variant)
        }
        func part(_ index: Int) throws -> [MathNode] {
            guard children.indices.contains(index) else { throw Failure.unsupported }
            return try child(children[index])
        }
        func row() throws -> [MathNode] { try children.flatMap(child) }
        switch element.name {
        case "math", "mrow", "mstyle", "mtd", "mpadded":
            if children.count == 3, children[1].name == "mo", children[1].text == "\u{2061}" {
                return [.function(name: try part(0), argument: try part(2))]
            }
            if children.count == 2, children[1].name == "mrow",
               children[0].name == "mo" ? children[0].attribute("largeop") == "true" :
                children[0].children.first?.attribute("largeop") == "true" {
                let op = try part(0)
                if case .nary(let symbol, let limits, let lower, let upper, _) = op.first {
                    return [.nary(operator: symbol, limits: limits, sub: lower, sup: upper, body: try part(1))]
                }
                if children[0].name == "mo" {
                    return [.nary(operator: children[0].text, limits: .subSup, sub: nil, sup: nil, body: try part(1))]
                }
                return op + (try part(1))
            }
            let left = children.first?.attribute("fence") == "true"
            let right = children.last?.attribute("fence") == "true"
            if (left || right), children.count > (left ? 1 : 0) + (right ? 1 : 0) {
                var parts = [[MathNode]()]
                var separator = ""
                for item in children.dropFirst(left ? 1 : 0).dropLast(right ? 1 : 0) {
                    if item.attribute("separator") == "true" {
                        guard separator.isEmpty || separator == item.text else { throw Failure.unsupported }
                        separator = item.text
                        parts.append([])
                    } else {
                        parts[parts.count - 1] += try child(item)
                    }
                }
                return [.delimited(open: left ? children[0].text : "", close: right ? children[children.count - 1].text : "", separator: separator, parts: parts)]
            }
            let items = try row()
            if element.attribute("style")?.contains("border:") == true { return [.box(isBordered: true, content: items)] }
            return items
        case "semantics":
            if let body = try? part(0), !body.isEmpty { return body }
            for annotation in children.dropFirst() where annotation.name == "annotation-xml" {
                let encoding = annotation.attribute("encoding")?.lowercased() ?? ""
                if ["mathml-presentation", "application/mathml-presentation+xml", "application/mathml+xml"].contains(encoding),
                   let nodes = try? annotation.children.flatMap(child), !nodes.isEmpty { return nodes }
            }
            for annotation in children where annotation.name == "annotation" {
                if annotation.attribute("encoding")?.lowercased().contains("tex") == true,
                   let equation = MathEquation(tex: annotation.text) { return equation.content }
            }
            throw Failure.unsupported
        case "mi", "mn", "mo", "mtext", "ms":
            guard children.isEmpty else { throw Failure.unsupported }
            let label = element.text.replacingOccurrences(of: "\u{a0}", with: " ")
            if let (plain, style) = alphabet[label] { return [.run(MathRun(text: plain, variant: style))] }
            let style: MathVariant = switch variant {
            case "bold": .bold
            case "bold-italic": .boldItalic
            case "normal": .plain
            case "italic": .italic
            default: element.name == "mi" && label.count == 1 ? .italic : .plain
            }
            return [.run(MathRun(text: label, variant: style, isNormalText: element.name == "mtext" || element.name == "ms"))]
        case "mspace": return [.run(MathRun(text: " ", variant: .plain))]
        case "none": return []
        case "mfrac":
            guard children.count == 2 else { throw Failure.unsupported }
            let kind: MathFractionKind = element.attribute("bevelled") == "true" ? .skewed :
                (["0", "0px", "0pt", "0em"].contains(element.attribute("linethickness") ?? "") ? .noBar : .bar)
            return [.fraction(kind, numerator: try part(0), denominator: try part(1))]
        case "msqrt": return [.radical(degree: nil, radicand: try row())]
        case "mroot":
            guard children.count == 2 else { throw Failure.unsupported }
            return [.radical(degree: try part(1), radicand: try part(0))]
        case "msub", "msup", "msubsup", "munder", "mover", "munderover":
            let base = try part(0)
            let under = element.name.hasPrefix("munder") || element.name == "mover"
            let both = element.name == "munderover" || element.name == "msubsup"
            guard children.count == (both ? 3 : 2) else { throw Failure.unsupported }
            let lower = element.name == "msup" || element.name == "mover" ? nil : try part(1)
            let upper = element.name == "msub" || element.name == "munder" ? nil : try part(both ? 2 : 1)
            if children[0].name == "mo", let symbol = children.first?.text,
               children[0].attribute("largeop") == "true" || ["∑", "∏", "∫", "∮", "⋃", "⋂"].contains(symbol) {
                return [.nary(operator: symbol, limits: under ? .underOver : .subSup, sub: lower, sup: upper, body: [])]
            }
            if under {
                if !both, children[1].name == "mo" {
                    let mark = children[1].text
                    if ["¯", "‾", "_"].contains(mark) { return [.bar(base: base, isOver: upper != nil)] }
                    if children[1].attribute("stretchy") == "true", element.attribute("accent") != "true" {
                        return [.groupCharacter(character: mark, isOver: upper != nil, isCentered: false, base: base)]
                    }
                    if element.attribute("accent") == "true" {
                        let accents = ["^": "\u{302}", "ˆ": "\u{302}", "→": "\u{20d7}", "←": "\u{20d6}",
                                       "↔": "\u{20e1}", "˙": "\u{307}", "¨": "\u{308}", "~": "\u{303}"]
                        return [.accent(character: accents[mark] ?? mark, base: base)]
                    }
                }
                var nodes = base
                if let lower { nodes = [.limit(base: nodes, limit: lower, isUpper: false)] }
                if let upper { nodes = [.limit(base: nodes, limit: upper, isUpper: true)] }
                return nodes
            }
            return [.scripts(base: base, sub: lower, sup: upper, isBefore: false)]
        case "mmultiscripts":
            guard children.count >= 3, depth + children.count / 2 < 48 else { throw Failure.unsupported }
            var base = try part(0)
            guard !base.isEmpty else { throw Failure.unsupported }
            var before = false, index = 1
            while index < children.count {
                if children[index].name == "mprescripts" {
                    guard !before else { throw Failure.unsupported }
                    before = true
                    index += 1
                }
                guard index + 1 < children.count else { throw Failure.unsupported }
                let lower = try part(index), upper = try part(index + 1)
                if !lower.isEmpty || !upper.isEmpty {
                    base = [.scripts(base: base, sub: before || !lower.isEmpty ? lower : nil,
                                     sup: before || !upper.isEmpty ? upper : nil, isBefore: before)]
                }
                index += 2
            }
            return base
        case "mfenced":
            return [.delimited(open: element.attribute("open") ?? "(", close: element.attribute("close") ?? ")",
                               separator: element.attribute("separators") ?? ",", parts: try children.map(child))]
        case "mtable":
            var rows: [[[MathNode]]] = []
            let alignments = (element.attribute("columnalign") ?? "").split(separator: " ").map { MathAlignment(rawValue: String($0)) ?? .center }
            for line in children {
                guard line.name == "mtr", line.children.allSatisfy({ $0.name == "mtd" }) else { throw Failure.unsupported }
                rows.append(try line.children.map(child))
            }
            guard let count = rows.map(\.count).max(), count > 0, rows.count <= 16_384 / count else {
                throw Failure.unsupported
            }
            for index in rows.indices {
                let padding = count - rows[index].count
                rows[index].append(contentsOf: repeatElement([], count: padding))
            }
            let columns: [MathAlignment] = (0..<count).map { index in
                if let cell = children.first(where: { $0.children.count > index })?.children[index],
                   let style = cell.attribute("style"),
                   let value = style.split(separator: ":").last, style.hasPrefix("text-align:"),
                   let alignment = MathAlignment(rawValue: String(value)) { return alignment }
                return alignments.indices.contains(index) ? alignments[index] : alignments.last ?? .center
            }
            return [.matrix(rows: rows, alignments: columns, isEquationArray: false)]
        case "mphantom": return [.phantom(isShown: false, content: try row())]
        case "menclose" where element.attribute("notation") == "box": return [.box(isBordered: true, content: try row())]
        default: throw Failure.unsupported
        }
    }
}
