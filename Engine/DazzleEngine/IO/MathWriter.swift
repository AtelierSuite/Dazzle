import Foundation

extension MathEquation {
    public init(linear input: String) {
        var parser = LinearMath(input: input[...])
        self.init(content: parser.row(depth: 0))
    }

    func officeMath(properties: (RunProperties) -> String) -> String {
        let body = "<m:oMath>" + content.map { $0.officeMath(properties) }.joined() + "</m:oMath>"
        return #"<a14:m xmlns:a14="http://schemas.microsoft.com/office/drawing/2010/main" xmlns:m="http://schemas.openxmlformats.org/officeDocument/2006/math">"#
            + (isDisplay ? "<m:oMathPara>\(body)</m:oMathPara>" : body) + "</a14:m>"
    }
}

private struct LinearMath {
    var input: Substring

    mutating func row(depth: Int) -> [MathNode] {
        var nodes: [MathNode] = []
        while !input.isEmpty {
            if depth > 0, input.first == ")" { input.removeFirst(); break }
            let base = term(depth)
            if input.first == "/", input.count > 1 {
                input.removeFirst()
                nodes.append(.fraction(.bar, numerator: base, denominator: term(depth)))
            } else {
                nodes += base
            }
        }
        return nodes
    }

    mutating func term(_ depth: Int) -> [MathNode] {
        let base = atom(depth)
        var lower: [MathNode]?
        var upper: [MathNode]?
        while input.dropFirst().first != nil {
            if input.first == "^", upper == nil {
                input.removeFirst()
                upper = atom(depth)
            } else if input.first == "_", lower == nil {
                input.removeFirst()
                lower = atom(depth)
            } else { break }
        }
        if lower == nil && upper == nil { return base }
        return [.scripts(base: base, sub: lower, sup: upper, isBefore: false)]
    }

    mutating func atom(_ depth: Int) -> [MathNode] {
        guard let first = input.first else { return [] }
        if depth < 32 {
            if input.hasPrefix("sqrt(") || input.hasPrefix("√(") {
                input.removeFirst(first == "√" ? 2 : 5)
                return [.radical(degree: nil, radicand: row(depth: depth + 1))]
            }
            if first == "√" {
                input.removeFirst()
                return [.radical(degree: nil, radicand: atom(depth + 1))]
            }
            if first == "(" {
                input.removeFirst()
                let body = row(depth: depth + 1)
                return [.delimited(open: "(", close: ")", separator: "|", parts: [body])]
            }
        }
        let start = input.startIndex
        input.removeFirst()
        if first.isNumber {
            while let next = input.first, next.isNumber || next == "." { input.removeFirst() }
        }
        return [.run(MathRun(text: String(input.base[start..<input.startIndex])))]
    }
}

private extension MathNode {
    func officeMath(_ properties: (RunProperties) -> String) -> String {
        func wrap(_ tag: String, _ body: String) -> String { "<m:\(tag)>\(body)</m:\(tag)>" }
        func val(_ key: String, _ value: String) -> String { "<m:\(key) m:val=\"\(XMLLite.escape(value))\"/>" }
        func row(_ nodes: [MathNode]) -> String { nodes.map { $0.officeMath(properties) }.joined() }
        func e(_ nodes: [MathNode]) -> String { wrap("e", row(nodes)) }
        switch self {
        case .run(let run):
            return wrap("r", wrap("rPr", (run.isNormalText ? "<m:nor/>" : "") + val("sty", run.variant.rawValue))
                + properties(run.properties) + wrap("t", XMLLite.escape(run.text)))
        case .fraction(let kind, let num, let den):
            return wrap("f", wrap("fPr", val("type", kind.rawValue)) + wrap("num", row(num)) + wrap("den", row(den)))
        case .radical(let degree, let base):
            return wrap("rad", wrap("radPr", val("degHide", degree == nil ? "1" : "0")) + wrap("deg", row(degree ?? [])) + e(base))
        case .scripts(let base, let lower, let upper, let before):
            let tag = before ? "sPre" : lower == nil ? "sSup" : upper == nil ? "sSub" : "sSubSup"
            let scripts = (lower.map { wrap("sub", row($0)) } ?? "") + (upper.map { wrap("sup", row($0)) } ?? "")
            return wrap(tag, before ? scripts + e(base) : e(base) + scripts)
        case .nary(let symbol, let location, let lower, let upper, let body):
            let options = val("chr", symbol) + val("limLoc", location.rawValue)
                + val("subHide", lower == nil ? "1" : "0") + val("supHide", upper == nil ? "1" : "0")
            return wrap("nary", wrap("naryPr", options) + wrap("sub", row(lower ?? [])) + wrap("sup", row(upper ?? [])) + e(body))
        case .delimited(let open, let close, let separator, let parts):
            return wrap("d", wrap("dPr", val("begChr", open) + val("sepChr", separator) + val("endChr", close)) + parts.map(e).joined())
        case .matrix(let rows, let alignments, let array):
            if array {
                return wrap("eqArr", rows.map { wrap("e", $0.map(row).joined(separator: "<m:r><m:t>&amp;</m:t></m:r>")) }.joined())
            }
            let columns = alignments.map { wrap("mc", wrap("mcPr", val("count", "1") + val("mcJc", $0.rawValue))) }.joined()
            return wrap("m", wrap("mPr", wrap("mcs", columns)) + rows.map { wrap("mr", $0.map(e).joined()) }.joined())
        case .function(let name, let body): return wrap("func", wrap("fName", row(name)) + e(body))
        case .limit(let base, let limit, let upper): return wrap(upper ? "limUpp" : "limLow", e(base) + wrap("lim", row(limit)))
        case .accent(let character, let base): return wrap("acc", wrap("accPr", val("chr", character)) + e(base))
        case .bar(let base, let over): return wrap("bar", wrap("barPr", val("pos", over ? "top" : "bot")) + e(base))
        case .groupCharacter(let character, let over, let centered, let base):
            let options = val("chr", character) + val("pos", over ? "top" : "bot") + val("vertJc", centered == over ? "top" : "bot")
            return wrap("groupChr", wrap("groupChrPr", options) + e(base))
        case .box(let bordered, let body): return wrap(bordered ? "borderBox" : "box", e(body))
        case .phantom(let shown, let body): return wrap("phant", wrap("phantPr", val("show", shown ? "1" : "0")) + e(body))
        }
    }
}
