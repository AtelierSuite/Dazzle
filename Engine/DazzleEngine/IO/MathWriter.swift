import Foundation

extension MathEquation {
    public init(linear input: String) {
        if input.first(where: { !$0.isWhitespace }) == "<", let parsed = MathEquation(mathML: input) {
            self = parsed
            return
        }
        var parser = LinearMath(input: input[...])
        if input.contains("\\") || input.contains("{"), let parsed = MathEquation(tex: input) {
            self = parsed
        } else { self.init(content: parser.row(depth: 0)) }
    }

    public init?(tex: String) {
        guard tex.utf8.count <= 64_000 else { return nil }
        var parser = TeXMath(input: tex[...])
        guard let content = parser.row(depth: 0), parser.input.isEmpty, !content.isEmpty else { return nil }
        self.init(content: content)
    }

    public var editingText: String { content.map(\.expression).joined() }

    func officeMath(properties: (RunProperties) -> String) -> String {
        let body = "<m:oMath>" + content.map { $0.officeMath(properties) }.joined() + "</m:oMath>"
        return #"<a14:m xmlns:a14="http://schemas.microsoft.com/office/drawing/2010/main" xmlns:m="http://schemas.openxmlformats.org/officeDocument/2006/math">"#
            + (isDisplay ? "<m:oMathPara>\(body)</m:oMathPara>" : body) + "</a14:m>"
    }
}

private struct TeXMath {
    var input: Substring

    static let symbols = [
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε", "theta": "θ", "lambda": "λ",
        "mu": "μ", "pi": "π", "sigma": "σ", "phi": "ϕ", "psi": "ψ", "omega": "ω", "Delta": "Δ", "Omega": "Ω",
        "infty": "∞", "pm": "±", "times": "×", "cdot": "·", "leq": "≤", "geq": "≥", "neq": "≠", "approx": "≈",
        "partial": "∂", "nabla": "∇", "to": "→", "rightarrow": "→", "in": "∈", "forall": "∀", "exists": "∃",
        "sum": "∑", "prod": "∏", "int": "∫", "sin": "sin", "cos": "cos", "tan": "tan", "log": "log", "lim": "lim",
    ]

    static let fences: [String: (String, String)] = [
        "pmatrix": ("(", ")"), "bmatrix": ("[", "]"), "Bmatrix": ("{", "}"),
        "vmatrix": ("|", "|"), "Vmatrix": ("‖", "‖"), "cases": ("{", ""),
    ]

    static func matrix(_ name: String, rows: [[[MathNode]]]) -> MathNode? {
        guard let first = rows.first, !first.isEmpty, rows.allSatisfy({ $0.count == first.count }) else { return nil }
        let alignments = [MathAlignment](repeating: name == "cases" ? .left : .center, count: first.count)
        let matrix = MathNode.matrix(rows: rows, alignments: alignments, isEquationArray: false)
        guard let (open, close) = fences[name] else { return matrix }
        return .delimited(open: open, close: close, separator: "", parts: [[matrix]])
    }

    mutating func matrix(_ depth: Int) -> MathNode? {
        guard input.popFirst() == "{" else { return nil }
        let name = String(input.prefix(10).prefix(while: \.isLetter))
        guard name == "matrix" || Self.fences[name] != nil else { return nil }
        input.removeFirst(name.count)
        guard input.popFirst() == "}" else { return nil }
        let end = "\\end{" + name + "}"
        var rows: [[[MathNode]]] = []
        var cells: [[MathNode]] = []
        for _ in 0..<4096 {
            guard let cell = row(depth: depth + 1, cell: true) else { return nil }
            cells.append(cell)
            if input.first == "&" {
                input.removeFirst()
                continue
            }
            guard cells.count == (rows.first?.count ?? cells.count) else { return nil }
            rows.append(cells)
            cells = []
            if input.hasPrefix("\\\\") {
                input.removeFirst(2)
                while input.first?.isWhitespace == true { input.removeFirst() }
                if !input.hasPrefix(end) { continue }
            }
            guard input.hasPrefix(end), rows.contains(where: { $0.contains(where: { !$0.isEmpty }) }) else { return nil }
            input.removeFirst(end.count)
            return Self.matrix(name, rows: rows)
        }
        return nil
    }

    mutating func row(depth: Int, cell: Bool = false, degree: Bool = false) -> [MathNode]? {
        guard depth <= 32 else { return nil }
        var result: [MathNode] = []
        while let first = input.first {
            if cell {
                if first == "&" || input.hasPrefix("\\\\") || input.hasPrefix("\\end{") { return result }
                if first.isWhitespace { input.removeFirst(); continue }
            }
            if degree && first == "]" { input.removeFirst(); return result }
            if first == "}" {
                guard !degree && !cell else { return nil }
                guard depth > 0 else { return nil }
                input.removeFirst()
                return result
            }
            guard let base = atom(depth) else { return nil }
            var lower: [MathNode]?, upper: [MathNode]?
            while let next = input.first, next == "^" || next == "_" {
                input.removeFirst()
                guard let argument = atom(depth), !argument.isEmpty else { return nil }
                if next == "^", upper == nil { upper = argument }
                else if next == "_", lower == nil { lower = argument }
                else { return nil }
            }
            if lower == nil && upper == nil { result += base }
            else { result.append(.scripts(base: base, sub: lower, sup: upper, isBefore: false)) }
        }
        return depth == 0 ? result : nil
    }

    mutating func atom(_ depth: Int) -> [MathNode]? {
        guard depth <= 32, let value = input.popFirst(), !"^_}".contains(value) else { return nil }
        if value == "{" { return row(depth: depth + 1) }
        guard value == "\\" else { return [.run(MathRun(text: String(value)))] }
        if let escaped = input.first, "&%#_{}$".contains(escaped) {
            input.removeFirst()
            return [.run(MathRun(text: String(escaped), variant: .plain))]
        }
        let command = String(input.prefix(20).prefix(while: \.isLetter))
        input.removeFirst(command.count)
        if let symbol = Self.symbols[command] { return [.run(MathRun(text: symbol))] }
        if command == "begin" { return matrix(depth).map { [$0] } }
        if command == "sqrt", input.first == "[" {
            input.removeFirst()
            guard let degree = row(depth: depth + 1, degree: true), !degree.isEmpty, input.first == "{",
                  let body = atom(depth + 1) else { return nil }
            return [.radical(degree: degree, radicand: body)]
        }
        if command == "text", input.first == "{" {
            input.removeFirst()
            var text = ""
            while let c = input.popFirst() {
                if c == "}" { return [.run(MathRun(text: text, variant: .plain))] }
                if c == "{" { return nil }
                if c == "\\" {
                    guard let escaped = input.popFirst(), "&%#_{}$".contains(escaped) else { return nil }
                    text.append(escaped)
                } else { text.append(c) }
            }
            return nil
        }
        guard ["frac", "sqrt", "bar", "hat", "vec", "boxed", "prescript"].contains(command),
              input.first == "{", let body = atom(depth + 1) else { return nil }
        switch command {
        case "prescript":
            guard input.first == "{", let lower = atom(depth + 1), !lower.isEmpty || !body.isEmpty,
                  input.first == "{", let base = atom(depth + 1), !base.isEmpty else { return nil }
            return [.scripts(base: base, sub: lower, sup: body, isBefore: true)]
        case "frac":
            guard input.first == "{", let denominator = atom(depth + 1) else { return nil }
            return [.fraction(.bar, numerator: body, denominator: denominator)]
        case "sqrt": return [.radical(degree: nil, radicand: body)]
        case "bar": return [.bar(base: body, isOver: true)]
        case "boxed": return [.box(isBordered: true, content: body)]
        default: return [.accent(character: command == "hat" ? "\u{302}" : "\u{20D7}", base: body)]
        }
    }
}

private struct LinearMath {
    var input: Substring

    mutating func row(depth: Int, arguments: Bool = false) -> [MathNode] {
        var nodes: [MathNode] = []
        while !input.isEmpty {
            if arguments, let next = input.first, ",;)".contains(next) { break }
            if depth > 0, input.first == ")" { input.removeFirst(); break }
            let base = term(depth)
            if input.first == "/", !input.dropFirst().isEmpty {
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

    static let commands: Set<String> = Set(TeXMath.fences.keys).union(["nary", "naryside", "accent", "matrix", "sum", "prod", "int", "root", "frac", "lim", "hat", "vec", "bar", "box", "sin", "cos", "tan", "log", "ln", "scripts", "prescripts"])

    static func command(_ name: String, _ rows: [[[MathNode]]]) -> MathNode? {
        let args = rows[0]
        if name == "matrix" || TeXMath.fences[name] != nil { return TeXMath.matrix(name, rows: rows) }
        guard rows.count == 1 else { return nil }
        switch (name, args.count) {
        case ("accent", 2), ("nary", 4), ("naryside", 4):
            let code = args[0].map(\.expression).joined()
            guard let number = UInt32(code), let scalar = Unicode.Scalar(number), number >= 32 else { return nil }
            if name == "accent" { return .accent(character: String(scalar), base: args[1]) }
            return .nary(operator: String(scalar), limits: name == "naryside" ? .subSup : .underOver,
                         sub: args[1].isEmpty ? nil : args[1], sup: args[2].isEmpty ? nil : args[2], body: args[3])
        case ("sum", 3), ("prod", 3), ("int", 3):
            return .nary(operator: name == "sum" ? "∑" : name == "prod" ? "∏" : "∫",
                         limits: name == "int" ? .subSup : .underOver,
                         sub: args[0].isEmpty ? nil : args[0], sup: args[1].isEmpty ? nil : args[1], body: args[2])
        case ("root", 2): return .radical(degree: args[0], radicand: args[1])
        case ("frac", 2): return .fraction(.bar, numerator: args[0], denominator: args[1])
        case ("prescripts", 3): return .scripts(base: args[0], sub: args[1], sup: args[2], isBefore: true)
        case ("scripts", 3): return .scripts(base: args[0], sub: args[1].isEmpty ? nil : args[1], sup: args[2].isEmpty ? nil : args[2], isBefore: false)
        case ("lim", 2): return .limit(base: args[0], limit: args[1], isUpper: false)
        case ("hat", 1): return .accent(character: "\u{302}", base: args[0])
        case ("vec", 1): return .accent(character: "\u{20D7}", base: args[0])
        case ("bar", 1): return .bar(base: args[0], isOver: true)
        case ("box", 1): return .box(isBordered: true, content: args[0])
        case ("sin", 1), ("cos", 1), ("tan", 1), ("log", 1), ("ln", 1):
            return .function(name: [.run(MathRun(text: name))], argument: args[0])
        default: return nil
        }
    }

    mutating func atom(_ depth: Int) -> [MathNode] {
        guard let first = input.first else { return [] }
        if depth < 32 {
            if first.isLetter {
                let name = input.prefix(10).prefix(while: { $0.isLetter })
                if Self.commands.contains(String(name)), input[name.endIndex...].first == "(" {
                    input = input[name.endIndex...].dropFirst()
                    var rows: [[[MathNode]]] = [[]]
                    let original = name.startIndex
                    repeat {
                        let value = row(depth: depth + 1, arguments: true)
                        rows[rows.count - 1].append(value)
                        guard let delimiter = input.popFirst() else { break }
                        if delimiter == ")" {
                            if let node = Self.command(String(name), rows) { return [node] }
                            break
                        }
                        if delimiter == ";" { rows.append([]) }
                    } while !input.isEmpty
                    return [.run(MathRun(text: String(input.base[original..<input.startIndex])))]
                }
            }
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
    var expression: String {
        func text(_ nodes: [MathNode]?) -> String { (nodes ?? []).map(\.expression).joined() }
        switch self {
        case .fraction(_, let top, let bottom): return "frac(\(text(top)),\(text(bottom)))"
        case .radical(let degree, let base):
            return degree?.isEmpty == false ? "root(\(text(degree)),\(text(base)))" : "sqrt(\(text(base)))"
        case .scripts(let base, let lower, let upper, true):
            return "prescripts(\(text(base)),\(text(lower)),\(text(upper)))"
        case .scripts(let base, let lower, let upper, false):
            if base.count == 1, case .scripts(_, _, _, false) = base[0] {
                return "scripts(\(text(base)),\(text(lower)),\(text(upper)))"
            }
            if base.count == 1 && text(lower).count <= 1 && text(upper).count <= 1 {
                return text(base) + (lower.map { "_" + text($0) } ?? "") + (upper.map { "^" + text($0) } ?? "")
            }
            return "scripts(\(text(base)),\(text(lower)),\(text(upper)))"
        case .nary(let symbol, let location, let lower, let upper, let body):
            if !["∑", "∏", "∫"].contains(symbol), let scalar = symbol.unicodeScalars.first {
                let command = location == .subSup ? "naryside" : "nary"
                return "\(command)(\(scalar.value),\(text(lower)),\(text(upper)),\(text(body)))"
            }
            let name = symbol == "∑" ? "sum" : symbol == "∏" ? "prod" : "int"
            return "\(name)(\(text(lower)),\(text(upper)),\(text(body)))"
        case .matrix(let rows, _, false):
            return "matrix(" + rows.map { $0.map { text($0) }.joined(separator: ",") }.joined(separator: ";") + ")"
        case .limit(let base, let limit, false): return "lim(\(text(base)),\(text(limit)))"
        case .function(let name, let argument): return "\(text(name))(\(text(argument)))"
        case .accent(let mark, let base):
            if mark != "\u{302}", mark != "\u{20D7}", let scalar = mark.unicodeScalars.first {
                return "accent(\(scalar.value),\(text(base)))"
            }
            return (mark == "\u{302}" ? "hat(" : "vec(") + text(base) + ")"
        case .bar(let base, true): return "bar(\(text(base)))"
        case .box(true, let base): return "box(\(text(base)))"
        case .delimited(let open, let close, let separator, let parts):
            if parts.count == 1, parts[0].count == 1, case .matrix(_, _, false) = parts[0][0],
               let name = TeXMath.fences.first(where: { $0.value == (open, close) })?.key {
                return name + text(parts[0]).dropFirst("matrix".count)
            }
            return open + parts.map { text($0) }.joined(separator: separator) + close
        default: return Self.linearText([self])
        }
    }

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
