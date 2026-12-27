import Foundation

final class WorkbookCalculation {
    struct Address: Hashable {
        let sheet: String
        let column: Int
        let row: Int
    }

    enum Value {
        case number(Double), blank, text(String), boolean(Bool), error(String), unknown

        var scalar: Double? {
            switch self {
            case .number(let n): n
            case .blank: 0
            default: nil
            }
        }
    }

    private enum Failure: Error { case unsupported, excel(String) }
    struct SharedFormulas {
        private struct Group {
            let column: Int
            let row: Int
            let lastColumn: Int
            let lastRow: Int
            let expression: String
        }

        private var groups: [UInt32: Group] = [:]
        private var budget = 500_000

        mutating func register(_ formula: XMLElement, column: Int, row: Int) {
            guard formula.attribute("t") == "shared", !formula.text.isEmpty,
                  let index = formula.attribute("si").flatMap(UInt32.init),
                  let range = formula.attribute("ref")?.split(separator: ":"), range.count == 2,
                  let first = ChartWriter.cellReference(range[0]), first == (column, row),
                  let last = ChartWriter.cellReference(range[1]) else { return }
            groups[index] = Group(column: column, row: row, lastColumn: last.column, lastRow: last.row, expression: formula.text)
        }

        mutating func resolve(_ formula: XMLElement, column: Int, row: Int) -> String? {
            guard formula.attribute("t") == "shared" else { return formula.text }
            guard let index = formula.attribute("si").flatMap(UInt32.init), let group = groups[index],
                  (group.column <= column && column <= group.lastColumn),
                  (group.row <= row && row <= group.lastRow) else { return nil }
            if group.column == column && group.row == row { return group.expression }
            let size = group.expression.utf8.count
            guard size <= 8192, size <= budget else { return nil }
            budget -= size
            var remaining = group.expression[...]
            var translated = ""
            while let character = remaining.first {
                if character == "'" || character == "\"" {
                    translated.append(remaining.removeFirst())
                    while !remaining.isEmpty {
                        let c = remaining.removeFirst()
                        translated.append(c)
                        if c == character {
                            if remaining.first != c { break }
                            translated.append(remaining.removeFirst())
                        }
                    }
                } else if character == "[" {
                    return nil
                } else if character.isLetter || character.isNumber || "_.$".contains(character) {
                    let token = remaining.prefix { $0.isLetter || $0.isNumber || "_.$".contains($0) }
                    remaining = remaining.dropFirst(token.count)
                    guard remaining.first != "!", remaining.first != "(",
                          let ref = ChartWriter.cellReference(token.uppercased()) else {
                        translated += token
                        continue
                    }
                    let fixedColumn = token.hasPrefix("$")
                    let fixedRow = token.dropFirst().contains("$")
                    let x = ref.column + (fixedColumn ? 0 : column - group.column)
                    let y = ref.row + (fixedRow ? 0 : row - group.row)
                    guard x <= 16_384, y <= 1_048_576 else { return nil }
                    translated += (fixedColumn ? "$" : "") + ChartWriter.columnLetter(x)
                    translated += (fixedRow ? "$" : "") + String(y)
                } else {
                    translated.append(remaining.removeFirst())
                }
            }
            return translated
        }
    }

    private var shared: [String: SharedFormulas] = [:]
    private let strings: [String]
    private var sheets: Set<String> = []
    private var cells: [Address: XMLElement] = [:]
    private var changed: Set<Address>
    private var results: [Address: Value] = [:]
    private var visiting: Set<Address> = []
    private var budget = 500_000

    static func text(_ item: XMLElement) -> String {
        item.firstChild(named: "t")?.text ?? item.children(named: "r").compactMap { $0.firstChild(named: "t")?.text }.joined()
    }

    init(writes: [ChartWriter.CellWrite], strings: [String] = []) {
        self.strings = strings
        changed = Set(writes.map { Address(sheet: $0.sheet.uppercased(), column: $0.column, row: $0.row) })
    }

    func add(sheet: String, data: XMLElement) {
        let name = sheet.uppercased()
        sheets.insert(name)
        for row in data.children(named: "row") {
            for cell in row.children(named: "c") {
                guard let reference = cell.attribute("r"), let position = ChartWriter.cellReference(reference) else { continue }
                let address = Address(sheet: name, column: position.column, row: position.row)
                cells[address] = cell
                if let formula = cell.firstChild(named: "f") {
                    shared[name, default: SharedFormulas()].register(formula, column: position.column, row: position.row)
                }
            }
        }
    }

    func accepts(_ formula: String, at address: Address) -> Bool {
        guard !formula.isEmpty, formula.utf8.count <= 8192, formula.utf8.count <= budget,
              !formula.contains(where: { $0.isNewline || $0 == "[" || $0 == "]" || $0 == "|" }) else { return false }
        budget -= formula.utf8.count
        let parser = Expression(book: self, sheet: address.sheet, input: Array(formula))
        parser.validating = address
        do {
            _ = try parser.value(depth: 0)
            parser.spaces()
            return parser.index == parser.input.count
        } catch { return false }
    }

    func updates() -> [(Address, XMLElement, Value)] {
        let formulas = cells.keys.filter { cells[$0]?.firstChild(named: "f") != nil }.sorted {
            ($0.sheet, $0.row, $0.column) < ($1.sheet, $1.row, $1.column)
        }
        var pending = formulas
        while !pending.isEmpty, budget > 0 {
            let count = results.count
            pending = pending.filter { address in
                if case .unknown = value(address, depth: 0) { return true }
                return false
            }
            if results.count == count { break }
        }
        return formulas.compactMap { address in
            guard changed.contains(address), let cell = cells[address] else { return nil }
            return (address, cell, results[address] ?? .unknown)
        }
    }

    private func value(_ address: Address, depth: Int) -> Value {
        if let cached = results[address] { return cached }
        guard sheets.contains(address.sheet) else { return .unknown }
        guard let cell = cells[address] else { return .blank }
        guard let formula = cell.firstChild(named: "f") else {
            switch cell.attribute("t") ?? "n" {
            case "n":
                guard let text = cell.firstChild(named: "v")?.text, !text.isEmpty else { return .blank }
                guard let number = Double(text), number.isFinite else { return .unknown }
                return .number(number)
            case "s":
                guard let index = cell.firstChild(named: "v").flatMap({ Int($0.text) }), strings.indices.contains(index) else { return .unknown }
                return .text(strings[index])
            case "str": return .text(cell.firstChild(named: "v")?.text ?? "")
            case "inlineStr": return .text(cell.firstChild(named: "is").map(Self.text) ?? "")
            case "b": return .boolean(cell.firstChild(named: "v")?.text == "1")
            case "e": return .error(cell.firstChild(named: "v")?.text ?? "#VALUE!")
            default: return .unknown
            }
        }
        guard ["normal", "shared"].contains(formula.attribute("t") ?? "normal"),
              let source = shared[address.sheet]?.resolve(formula, column: address.column, row: address.row) else { return .unknown }
        guard depth < 48, budget > 0, source.utf8.count <= 8192, visiting.insert(address).inserted else { return .unknown }
        defer { visiting.remove(address) }
        budget -= source.utf8.count
        let parser = Expression(book: self, sheet: address.sheet, input: Array(source))
        let result: Value
        do {
            let computed = try parser.value(depth: depth + 1)
            parser.spaces()
            guard parser.index == parser.input.count else { throw Failure.unsupported }
            switch computed {
            case .number(let number) where !number.isFinite: result = .error("#NUM!")
            case .blank: result = .number(0)
            default: result = computed
            }
        } catch Failure.excel(let message) {
            result = .error(message)
        } catch {
            result = .unknown
        }
        if parser.affected { changed.insert(address) }
        if case .unknown = result { return result }
        results[address] = result
        return result
    }

    private final class Expression {
        let book: WorkbookCalculation
        let sheet: String
        let input: [Character]
        var index = 0
        var affected = false
        var validating: Address?

        init(book: WorkbookCalculation, sheet: String, input: [Character]) {
            self.book = book
            self.sheet = sheet
            self.input = input
        }

        var current: Character? { index < input.count ? input[index] : nil }
        func spaces() { while current?.isWhitespace == true { index += 1 } }

        func take(_ token: Character) -> Bool {
            spaces()
            guard current == token else { return false }
            index += 1
            return true
        }

        func expression(depth: Int) throws -> Double {
            guard let number = try value(depth: depth).scalar else { throw Failure.unsupported }
            return number
        }

        private func string(_ value: Value) throws -> String {
            switch value {
            case .blank: return ""
            case .text(let text): return text
            case .number(let n): return Chart.number(n)
            case .boolean(let flag): return flag ? "TRUE" : "FALSE"
            default: throw Failure.unsupported
            }
        }

        private func join(_ lhs: String, _ rhs: String) throws -> String {
            let size = lhs.utf8.count + rhs.utf8.count
            guard size <= book.budget else { throw Failure.unsupported }
            book.budget -= size
            let result = lhs + rhs
            guard result.utf16.count <= 32_767 else { throw Failure.excel("#VALUE!") }
            return result
        }

        func value(depth: Int, minimum: Int = 0) throws -> Value {
            guard depth < 48 else { throw Failure.unsupported }
            spaces()
            let signed = current == "-" || current == "+"
            var sign = 1.0
            while current == "-" || current == "+" {
                if current == "-" { sign *= -1 }
                index += 1
                spaces()
            }
            var term: Value
            if current == "\"" {
                term = .text(try quoted())
            } else if take("(") {
                term = try value(depth: depth + 1)
                guard take(")") else { throw Failure.unsupported }
            } else if current?.isNumber == true || current == "." {
                let start = index
                while current?.isNumber == true || current == "." { index += 1 }
                if current == "E" || current == "e" {
                    index += 1
                    if current == "+" || current == "-" { index += 1 }
                    while current?.isNumber == true { index += 1 }
                }
                guard let n = Double(String(input[start..<index])), n.isFinite else { throw Failure.unsupported }
                term = .number(n)
            } else {
                let quotedName = current == "'"
                let name = try identifier()
                if take("(") {
                    guard !quotedName else { throw Failure.unsupported }
                    term = try function(name, depth: depth + 1)
                } else {
                    let address = try reference(name)
                    term = try read(address, depth: depth)
                }
            }
            spaces()
            if signed || current == "%" {
                guard var n = term.scalar else { throw Failure.unsupported }
                n *= sign
                while take("%") { n /= 100 }
                term = .number(n)
            }
            while let op = current {
                let rank: Int
                switch op {
                case "&": rank = 0
                case "+", "-": rank = 1
                case "*", "/": rank = 2
                case "^": rank = 3
                default: return term
                }
                if rank < minimum { break }
                index += 1
                let right = try value(depth: depth + 1, minimum: rank + 1)
                if validating != nil { term = .number(1); spaces(); continue }
                if op == "&" {
                    term = .text(try join(string(term), string(right)))
                    spaces()
                    continue
                }
                guard var number = term.scalar, let rhs = right.scalar else { throw Failure.unsupported }
                switch op {
                case "+": number += rhs
                case "-": number -= rhs
                case "*": number *= rhs
                case "/":
                    guard rhs != 0 else { throw Failure.excel("#DIV/0!") }
                    number /= rhs
                default: number = pow(number, rhs)
                }
                guard number.isFinite else { throw Failure.excel("#NUM!") }
                term = .number(number)
                spaces()
            }
            return term
        }

        func identifier() throws -> String {
            spaces()
            if current == "'" {
                index += 1
                var text = ""
                while let c = current {
                    index += 1
                    if c == "'" {
                        if current != "'" { return text.uppercased() }
                        index += 1
                    }
                    text.append(c)
                }
                throw Failure.unsupported
            }
            let start = index
            while let c = current, c.isLetter || c.isNumber || c == "_" || c == "$" || c == "." { index += 1 }
            guard start != index else { throw Failure.unsupported }
            return String(input[start..<index]).uppercased()
        }

        func reference(_ name: String) throws -> Address {
            let qualified = take("!")
            if validating != nil, qualified, !book.sheets.contains(name) { throw Failure.unsupported }
            let token = qualified ? try identifier() : name
            return try address(token, in: qualified ? name : sheet)
        }

        func address(_ token: String, in sheet: String) throws -> Address {
            guard let ref = ChartWriter.cellReference(token) else { throw Failure.unsupported }
            if validating != nil {
                let letter = ChartWriter.columnLetter(ref.column)
                let row = String(ref.row)
                guard [letter + row, "$" + letter + row, letter + "$" + row, "$" + letter + "$" + row].contains(token) else {
                    throw Failure.unsupported
                }
            }
            return Address(sheet: sheet, column: ref.column, row: ref.row)
        }

        func read(_ address: Address, depth: Int) throws -> Value {
            guard book.budget > 0 else { throw Failure.unsupported }
            book.budget -= 1
            if let validating {
                guard validating != address else { throw Failure.unsupported }
                return .number(1)
            }
            let value = book.value(address, depth: depth)
            affected = affected || book.changed.contains(address)
            switch value {
            case .unknown: throw Failure.unsupported
            case .error(let error): throw Failure.excel(error)
            default: return value
            }
        }

        private func quoted() throws -> String {
            guard take("\"") else { throw Failure.unsupported }
            var text = ""
            while let c = current {
                index += 1
                if c == "\"" {
                    if current != "\"" { return text }
                    index += 1
                }
                text.append(c)
            }
            throw Failure.unsupported
        }

        private func matches(_ value: Value, _ op: String, _ target: Value) throws -> Bool {
            let order: Int
            switch (value, target) {
            case (.text(let a), .text(let b)):
                order = a.uppercased().compare(b.uppercased()).rawValue
            case (.blank, .text(let b)): order = b.isEmpty ? 0 : -1
            case (.text(let a), .blank): order = a.isEmpty ? 0 : 1
            case (.text, .number): order = 1
            case (.number, .text): order = -1
            case (.boolean(let a), .boolean(let b)): order = a == b ? 0 : a ? 1 : -1
            default:
                guard let a = value.scalar, let b = target.scalar else { throw Failure.unsupported }
                order = a == b ? 0 : a < b ? -1 : 1
            }
            switch op {
            case "=": return order == 0
            case "<>": return order != 0
            case "<": return order < 0
            case ">": return order > 0
            case "<=": return order <= 0
            case ">=": return order >= 0
            default: throw Failure.unsupported
            }
        }

        private func condition(depth: Int) throws -> Bool {
            let lhs = try value(depth: depth)
            spaces()
            let start = index
            while let c = current, "<>=".contains(c) { index += 1 }
            if index == start {
                if case .boolean(let value) = lhs { return value }
                guard let n = lhs.scalar else { throw Failure.unsupported }
                return n != 0
            }
            let op = String(input[start..<index])
            return try matches(lhs, op, value(depth: depth))
        }

        private func skipArgument() throws {
            var level = 0
            while let c = current {
                if c == ")" && level == 0 || c == "," && level == 0 { return }
                if c == "\"" { _ = try quoted(); continue }
                if c == "'" { _ = try identifier(); continue }
                if c == "(" { level += 1 }
                if c == ")" { level -= 1 }
                index += 1
            }
            throw Failure.unsupported
        }

        private func conditional(_ name: String, depth: Int) throws -> Value {
            if validating != nil {
                if name == "IF" { _ = try condition(depth: depth) }
                else { _ = try value(depth: depth) }
                guard take(",") else { throw Failure.unsupported }
                _ = try value(depth: depth)
                if name == "IF", take(",") { _ = try value(depth: depth) }
                guard take(")") else { throw Failure.unsupported }
                return .number(1)
            }
            let result: Value
            if name == "IFERROR" {
                let start = index
                do {
                    result = try value(depth: depth)
                } catch Failure.excel {
                    index = start
                    try skipArgument()
                    guard take(",") else { throw Failure.unsupported }
                    let fallback = try value(depth: depth)
                    guard take(")") else { throw Failure.unsupported }
                    return fallback
                }
                guard take(",") else { throw Failure.unsupported }
                try skipArgument()
            } else {
                let useFirst = try condition(depth: depth)
                guard take(",") else { throw Failure.unsupported }
                if useFirst {
                    result = try value(depth: depth)
                    if take(",") { try skipArgument() }
                } else {
                    try skipArgument()
                    guard take(",") else { throw Failure.unsupported }
                    result = try value(depth: depth)
                }
            }
            guard take(")") else { throw Failure.unsupported }
            return result
        }

        private struct Area {
            let first: Address
            let width: Int
            let height: Int

            func cell(_ x: Int, _ y: Int) -> Address {
                Address(sheet: first.sheet, column: first.column + x, row: first.row + y)
            }
        }

        private func area() throws -> Area {
            let first = try reference(identifier())
            let last = try take(":") ? address(identifier(), in: first.sheet) : first
            guard last.column >= first.column, last.row >= first.row else { throw Failure.unsupported }
            return Area(first: first, width: last.column - first.column + 1, height: last.row - first.row + 1)
        }

        private func wildcard(_ text: String, pattern: String) throws -> Bool {
            guard text.utf8.count <= book.budget, pattern.utf8.count <= book.budget else { throw Failure.unsupported }
            book.budget -= text.utf8.count + pattern.utf8.count
            let value = Array(text.uppercased()), mask = Array(pattern.uppercased())
            var i = 0, j = 0, resume: Int?, consumed = 0
            while i < value.count {
                guard book.budget > 0 else { throw Failure.unsupported }
                book.budget -= 1
                if j < mask.count {
                    if mask[j] == "*" {
                        j += 1
                        resume = j
                        consumed = i
                        continue
                    }
                    let escape = mask[j] == "~" && j + 1 < mask.count && "*?~".contains(mask[j + 1])
                    if mask[j] == "?" || mask[j + (escape ? 1 : 0)] == value[i] {
                        i += 1
                        j += escape ? 2 : 1
                        continue
                    }
                }
                guard let resume else { return false }
                consumed += 1
                i = consumed
                j = resume
            }
            return mask[j...].allSatisfy { $0 == "*" }
        }

        private func criterion(depth: Int) throws -> (String, Value) {
            let term = try value(depth: depth)
            guard case .text(let text) = term else { return ("=", term) }
            let prefix = text.prefix { "<>=".contains($0) }
            let op = prefix.isEmpty ? "=" : String(prefix)
            let rhs = String(text.dropFirst(prefix.count))
            if let n = Double(rhs), n.isFinite { return (op, .number(n)) }
            return (op, .text(rhs))
        }

        private func conditionalTotal(_ name: String, depth: Int) throws -> Double {
            let multiple = name.hasSuffix("IFS")
            let counting = name.hasPrefix("COUNT")
            var values: Area?
            if multiple && !counting {
                values = try area()
                guard take(",") else { throw Failure.unsupported }
            }
            var tests: [(Area, String, Value)] = []
            repeat {
                let range = try area()
                guard take(","), tests.count < 127 else { throw Failure.unsupported }
                let (op, target) = try criterion(depth: depth)
                tests.append((range, op, target))
            } while multiple && take(",")
            if !multiple && !counting && take(",") { values = try area() }
            let source = values ?? tests[0].0
            guard take(")"), tests.allSatisfy({ $0.0.width == source.width && $0.0.height == source.height }) else {
                throw Failure.unsupported
            }
            if let validating {
                for area in tests.map({ $0.0 }) + [source] where area.first.sheet == validating.sheet {
                    if (0..<area.width).contains(validating.column - area.first.column),
                       (0..<area.height).contains(validating.row - area.first.row) { throw Failure.unsupported }
                }
                return 1
            }
            var total = 0.0, count = 0
            for y in 0..<source.height {
                cells: for x in 0..<source.width {
                    for (range, op, target) in tests {
                        let value = try read(range.cell(x, y), depth: depth)
                        if case .text(let pattern) = target, op == "=" || op == "<>",
                           pattern.contains("*") || pattern.contains("?") || pattern.contains("~") {
                            let matched: Bool
                            if case .text(let text) = value { matched = try wildcard(text, pattern: pattern) }
                            else { matched = false }
                            if matched != (op == "=") { continue cells }
                            continue
                        }
                        if case .text = value, case .number = target, op != "<>" { continue cells }
                        if case .blank = value, case .number = target, op != "<>" { continue cells }
                        guard try matches(value, op, target) else { continue cells }
                    }
                    if counting { count += 1 }
                    else if case .number(let n) = try read(source.cell(x, y), depth: depth) {
                        total += n
                        count += 1
                    }
                }
            }
            if counting { return Double(count) }
            if name.hasPrefix("AVERAGE") {
                guard count > 0 else { throw Failure.excel("#DIV/0!") }
                return total / Double(count)
            }
            return total
        }

        private func lookupArea() throws -> Area {
            let range = try area()
            guard book.sheets.contains(range.first.sheet) else { throw Failure.unsupported }
            if let validating, validating.sheet == range.first.sheet,
               (0..<range.width).contains(validating.column - range.first.column),
               (0..<range.height).contains(validating.row - range.first.row) { throw Failure.unsupported }
            return range
        }

        private func position(_ value: Double, limit: Int) throws -> Int {
            guard value >= 1 else { throw Failure.excel("#VALUE!") }
            guard value < Double(limit + 1) else { throw Failure.excel("#REF!") }
            return Int(value) - 1
        }

        private func indexValue(depth: Int) throws -> Value {
            let range = try lookupArea()
            guard take(",") else { throw Failure.unsupported }
            let first = try expression(depth: depth)
            let second = try take(",") ? expression(depth: depth) : nil
            guard take(")") else { throw Failure.unsupported }
            if validating != nil { return .number(1) }
            let across = second == nil && range.height == 1
            guard across || second != nil || range.width == 1 else { throw Failure.unsupported }
            let row = try position(across ? 1 : first, limit: range.height)
            let column = try position(second ?? (across ? first : 1), limit: range.width)
            return try read(range.cell(column, row), depth: depth)
        }

        private func lookup(_ name: String, depth: Int) throws -> Value {
            let target = try value(depth: depth)
            guard take(",") else { throw Failure.unsupported }
            let range = try lookupArea()
            let match = name == "MATCH"
            let horizontal = name == "HLOOKUP" || (match && range.height == 1)
            var offset = 1.0
            if match {
                guard range.height == 1 || range.width == 1 else { throw Failure.unsupported }
            } else {
                guard take(",") else { throw Failure.unsupported }
                offset = try expression(depth: depth)
            }
            var mode = 1.0
            if take(",") {
                let start = index
                if !match, let flag = try? identifier(), flag == "FALSE" || flag == "TRUE" {
                    mode = flag == "TRUE" ? 1 : 0
                } else {
                    index = start
                    mode = try expression(depth: depth)
                }
            }
            guard take(")") else { throw Failure.unsupported }
            if validating != nil { return .number(1) }
            if match && ![-1, 0, 1].contains(mode) { throw Failure.excel("#N/A") }
            let resultIndex = try position(offset, limit: horizontal ? range.height : range.width)
            var found: Int?
            for i in 0..<(horizontal ? range.width : range.height) {
                let candidate = try read(horizontal ? range.cell(i, 0) : range.cell(0, i), depth: depth)
                if case .blank = candidate { continue }
                if case .text(let text) = candidate, case .text(let pattern) = target, mode == 0 {
                    if try wildcard(text, pattern: pattern) { found = i; break }
                    continue
                }
                switch (candidate, target) {
                case (.text, .text), (.number, .number), (.number, .blank), (.boolean, .boolean): break
                default: continue
                }
                if mode == 0 {
                    if try matches(candidate, "=", target) { found = i; break }
                } else if try matches(candidate, match && mode < 0 ? ">=" : "<=", target) {
                    found = i
                } else { break }
            }
            guard let found else { throw Failure.excel("#N/A") }
            if match { return .number(Double(found + 1)) }
            let result = horizontal ? range.cell(found, resultIndex) : range.cell(resultIndex, found)
            return try read(result, depth: depth)
        }

        func function(_ name: String, depth: Int) throws -> Value {
            guard depth < 48 else { throw Failure.unsupported }
            if name == "INDEX" { return try indexValue(depth: depth) }
            if ["VLOOKUP", "HLOOKUP", "MATCH"].contains(name) { return try lookup(name, depth: depth) }
            if name == "IF" || name == "IFERROR" { return try conditional(name, depth: depth) }
            if name == "CONCATENATE" {
                var result = ""
                repeat { result = try join(result, string(value(depth: depth))) } while take(",")
                guard take(")") else { throw Failure.unsupported }
                return .text(result)
            }
            if ["LOWER", "UPPER", "TRIM", "LEN"].contains(name) {
                let text = try string(value(depth: depth))
                guard take(")"), text.utf8.count <= book.budget else { throw Failure.unsupported }
                book.budget -= text.utf8.count
                switch name {
                case "LEN": return .number(Double(text.utf16.count))
                case "LOWER": return .text(text.lowercased())
                case "UPPER": return .text(text.uppercased())
                default: return .text(text.split(separator: " ").joined(separator: " "))
                }
            }
            return .number(try numericFunction(name, depth: depth))
        }

        private func numericFunction(_ name: String, depth: Int) throws -> Double {
            if ["COUNTIF", "COUNTIFS", "SUMIF", "SUMIFS", "AVERAGEIF", "AVERAGEIFS"].contains(name) {
                return try conditionalTotal(name, depth: depth)
            }
            if name == "ABS" || name == "ROUND" {
                let value = try expression(depth: depth)
                if name == "ABS" {
                    guard take(")") else { throw Failure.unsupported }
                    return abs(value)
                }
                guard take(",") else { throw Failure.unsupported }
                let digits = try expression(depth: depth)
                guard (-15...15).contains(digits), take(")") else { throw Failure.unsupported }
                let scale = pow(10.0, digits.rounded(.towardZero))
                return (value * scale).rounded() / scale
            }
            guard ["SUM", "COUNT", "AVERAGE", "MIN", "MAX", "PRODUCT"].contains(name) else { throw Failure.unsupported }
            var total = name == "PRODUCT" ? 1.0 : 0.0
            var count = 0
            func include(_ value: Double) {
                switch name {
                case "MIN": total = count == 0 ? value : min(total, value)
                case "MAX": total = count == 0 ? value : max(total, value)
                case "PRODUCT": total *= value
                default: total += value
                }
                count += 1
            }
            repeat {
                spaces()
                let start = index
                if let token = try? identifier(), let first = try? reference(token),
                   current == ":" || current == "," || current == ")" {
                    var last = first
                    if take(":") {
                        last = try address(identifier(), in: first.sheet)
                    }
                    for row in min(first.row, last.row)...max(first.row, last.row) {
                        for column in min(first.column, last.column)...max(first.column, last.column) {
                            let address = Address(sheet: first.sheet, column: column, row: row)
                            if case .number(let n) = try read(address, depth: depth) { include(n) }
                        }
                    }
                } else {
                    index = start
                    include(try expression(depth: depth))
                }
            } while take(",")
            guard take(")") else { throw Failure.unsupported }
            if name == "AVERAGE" {
                guard count > 0 else { throw Failure.excel("#DIV/0!") }
                return total / Double(count)
            }
            if name == "COUNT" { return Double(count) }
            return count == 0 ? 0 : total
        }
    }
}
