import Foundation

public struct CompoundDocument {
    public static func matches(_ data: Data) -> Bool {
        data.starts(with: [0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1])
    }

    public let streams: [String: Data]
    let streamDirectory: Data

    public init(_ data: Data) throws {
        try self.init(data, readingAllStreams: false)
    }

    init(_ data: Data, readingAllStreams: Bool) throws {
        let invalid = ZipError.notAnArchive
        guard Self.matches(data), data.count >= 512, data.count <= 512 * 1024 * 1024 else { throw invalid }
        let bytes = [UInt8](data)
        func read(_ b: [UInt8], _ i: Int) -> Int {
            let lo = UInt32(b[i]) | UInt32(b[i + 1]) << 8
            let hi = UInt32(b[i + 2]) | UInt32(b[i + 3]) << 8
            return Int(Int32(bitPattern: lo | (hi << 16)))
        }
        guard [9, 12].contains(bytes[30]), bytes[31] == 0, bytes[32] == 6, bytes[33] == 0,
              bytes[28] == 254, bytes[29] == 255, read(bytes, 56) == 4096 else { throw invalid }
        let size = 1 << Int(bytes[30])
        let count = bytes.count / size - 1
        let fatCount = read(bytes, 44)
        guard fatCount > 0, fatCount <= count, fatCount <= 16384 else { throw invalid }
        func offset(_ id: Int) throws -> Int {
            guard id >= 0 && id < count else { throw invalid }
            return (id + 1) * size
        }
        var sectors = stride(from: 76, to: 512, by: 4).map { read(bytes, $0) }.filter { $0 >= 0 }
        var next = read(bytes, 68)
        var visited = Set<Int>()
        while sectors.count < fatCount {
            guard visited.insert(next).inserted, visited.count <= 132 else { throw invalid }
            let start = try offset(next)
            for i in stride(from: start, to: start + size - 4, by: 4) where read(bytes, i) >= 0 { sectors.append(read(bytes, i)) }
            next = read(bytes, start + size - 4)
        }
        guard sectors.count == fatCount, Set(sectors).count == fatCount else { throw invalid }
        let fat = try sectors.map(offset)
        func chain(_ start: Int, limit: Int) throws -> [UInt8] {
            var id = start
            var result: [UInt8] = []
            var seen = Set<Int>()
            while id != -2 {
                let pos = try offset(id)
                guard seen.insert(id).inserted, result.count < limit, id / (size / 4) < fat.count else { throw invalid }
                result += bytes[pos..<pos + min(size, limit - result.count)]
                id = read(bytes, fat[id / (size / 4)] + (id % (size / 4)) * 4)
            }
            return result
        }
        let directory = try chain(read(bytes, 48), limit: 8 * 1024 * 1024)
        guard directory.count >= 128, directory[66] == 5 else { throw invalid }
        let miniCount = read(bytes, 64)
        guard miniCount >= 0, miniCount <= count else { throw invalid }
        let miniFAT = miniCount > 0 ? try chain(read(bytes, 60), limit: miniCount * size) : []
        let mini = miniCount > 0 ? try chain(read(directory, 116), limit: 16 * 1024 * 1024) : []
        streamDirectory = readingAllStreams ? Data(directory) : Data()
        var result: [String: Data] = [:]
        var budget = 16 * 1024 * 1024
        for i in stride(from: 128, through: directory.count - 128, by: 128) where directory[i + 66] == 2 {
            let length = Int(directory[i + 64])
            guard (2...64).contains(length), length % 2 == 0 else { throw invalid }
            let name = String(decoding: stride(from: i, to: i + length - 2, by: 2).map {
                UInt16(directory[$0]) | UInt16(directory[$0 + 1]) << 8
            }, as: UTF16.self)
            guard readingAllStreams || ["EncryptionInfo", "EncryptedPackage", "PowerPoint Document"].contains(name) else { continue }
            guard result[name] == nil else { throw invalid }
            if name == "PowerPoint Document" && !readingAllStreams { result[name] = Data(); continue }
            let lengthInBytes = read(directory, i + 120)
            if readingAllStreams {
                guard result.count < 256, (0...budget).contains(lengthInBytes), read(directory, i + 124) == 0 else { throw invalid }
                if lengthInBytes == 0 { result[name] = Data(); continue }
                budget -= lengthInBytes
            }
            guard lengthInBytes > 0, lengthInBytes <= bytes.count, name != "EncryptionInfo" || lengthInBytes <= 1_048_576 else { throw invalid }
            var id = read(directory, i + 116)
            var stream = Data()
            if lengthInBytes < 4096 {
                var seen = Set<Int>()
                while id != -2 {
                    guard id >= 0, id < mini.count / 64, id < miniFAT.count / 4,
                          seen.insert(id).inserted, stream.count < lengthInBytes else { throw invalid }
                    stream.append(contentsOf: mini[id * 64..<id * 64 + min(64, lengthInBytes - stream.count)])
                    id = read(miniFAT, id * 4)
                }
            } else { stream = Data(try chain(id, limit: lengthInBytes)) }
            guard stream.count == lengthInBytes else { throw invalid }
            result[name] = stream
        }
        streams = result
    }
}

enum SlideNavigation {
    static func expand(_ input: ArraySlice<UInt8>, limit: Int) -> [UInt8]? {
        guard input.first == 1 else { return nil }
        var i = input.startIndex + 1
        var output: [UInt8] = []
        func word() -> Int { Int(input[i]) | Int(input[i + 1]) << 8 }
        while i < input.endIndex {
            guard input.endIndex - i >= 2 else { return nil }
            let header = word()
            let end = i + (header & 4095) + 3
            guard header & 0x7000 == 0x3000, end <= input.endIndex else { return nil }
            i += 2
            let start = output.count
            if header & 0x8000 == 0 {
                guard end - i == 4096, output.count + 4096 <= limit else { return nil }
                output += input[i..<end]
                i = end
                continue
            }
            while i < end {
                let flags = input[i]
                i += 1
                for bit in 0..<8 where i < end {
                    let used = output.count - start
                    guard used < 4096, output.count < limit else { return nil }
                    if flags & (1 << bit) == 0 {
                        output.append(input[i])
                        i += 1
                    } else {
                        guard i + 2 <= end, used > 0 else { return nil }
                        let bits = max(4, Int.bitWidth - (used - 1).leadingZeroBitCount)
                        let token = word()
                        i += 2
                        let distance = (token >> (16 - bits)) + 1
                        let count = (token & (65535 >> bits)) + 3
                        guard distance <= used, used + count <= 4096, output.count + count <= limit else { return nil }
                        for _ in 0..<count { output.append(output[output.count - distance]) }
                    }
                }
            }
        }
        return output
    }

    static func routines(_ source: String) -> [String: [String]] {
        var routines: [String: [String]] = [:]
        var current: String?
        var continued = ""
        for line in source.split(whereSeparator: \.isNewline) {
            var quoted = false
            let code = line.prefix { c in
                if c == "\"" { quoted.toggle() }
                return quoted || c != "'"
            }
            var text = code.lowercased().trimmingCharacters(in: .whitespaces)
            if text.isEmpty || text.hasPrefix("rem ") { continue }
            guard !quoted, text.utf8.count + continued.utf8.count <= 8192 else { return [:] }
            if text.hasSuffix(" _") {
                continued += text.dropLast()
                continue
            }
            text = continued + text
            continued = ""
            if let name = current {
                if text == "end sub" {
                    current = nil
                } else if routines[name, default: []].count < 65 {
                    routines[name, default: []].append(text)
                }
            } else {
                if text.hasPrefix("public ") { text.removeFirst(7) }
                guard text.hasPrefix("sub "), text.hasSuffix("()") else { continue }
                let name = String(text.dropFirst(4).dropLast(2)).trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty, name.count <= 255, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { continue }
                guard routines[name] == nil else { return [:] }
                current = name
                routines[name] = []
            }
        }
        if let current { routines[current] = nil }
        return routines
    }

    static func links(_ source: String, slides: [Slide], shows: [CustomShow] = []) -> [String: Hyperlink] {
        navigationLinks(routines(source), slides: slides, shows: shows)
    }

    private static func navigationLinks(_ routines: [String: [String]], slides: [Slide], shows: [CustomShow]) -> [String: Hyperlink] {
        var named: [String: Hyperlink] = [:]
        for show in shows {
            let key = show.name.lowercased()
            named[key] = named[key] == nil ? .customShow(show.id, returns: false) : .other
        }
        let views = ["slideshowwindows(1).view", "activepresentation.slideshowwindow.view"]
        func navigation(_ lines: [String]) -> Hyperlink? {
            var action: String
            if lines.count == 3, lines[0].hasPrefix("with "), lines[1].hasPrefix("."), lines[2] == "end with" {
                action = String(lines[0].dropFirst(5)) + lines[1]
            } else if lines.count == 1 {
                action = lines[0]
            } else { return nil }
            if action.hasPrefix("call ") { action.removeFirst(5) }
            if action.hasPrefix("application.") { action.removeFirst(12) }
            guard let view = views.first(where: { action.hasPrefix($0 + ".") }) else { return nil }
            var command = String(action.dropFirst(view.count + 1))
            if command.hasSuffix("()") { command.removeLast(2) }
            switch command {
            case "next": return .nextSlide
            case "previous": return .previousSlide
            case "first": return .firstSlide
            case "last": return .lastSlide
            case "exit": return .endShow
            default: break
            }
            let method = command.prefix { $0.isLetter }
            var argument = String(command.dropFirst(method.count)).trimmingCharacters(in: .whitespaces)
            if argument.hasPrefix("("), argument.hasSuffix(")") {
                argument = String(argument.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
            }
            if method == "gotonamedshow", argument.count > 2, argument.first == "\"", argument.last == "\"" {
                let name = String(argument.dropFirst().dropLast())
                guard !name.contains("\"") else { return nil }
                return named[name]
            }
            guard method == "gotoslide" else { return nil }
            let args = argument.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard args.count == 1 || (args.count == 2 && ["msotrue", "true", "-1", "resetslide:=msotrue"].contains(args[1])) else { return nil }
            let target = args[0].hasPrefix("index:=") ? String(args[0].dropFirst(7)) : args[0]
            if target == "activepresentation.slides.count" { return .lastSlide }
            guard let index = Int(target), index > 0, index <= slides.count else { return nil }
            return .slide(slides[index - 1].id)
        }
        return routines.compactMapValues(navigation)
    }

    private static func hasButton(_ shape: SlideShape) -> Bool {
        if shape.link == .other { return true }
        if case .group(let group) = shape.kind { return group.children.contains(where: hasButton) }
        return false
    }

    static func translate(_ data: Data, in slides: inout [Slide], shows: [CustomShow] = []) {
        guard data.count <= 16_777_216, slides.contains(where: { $0.shapes.contains { hasButton($0) } }),
              let streams = try? CompoundDocument(data, readingAllStreams: true).streams,
              let compressed = streams["dir"], let directory = expand(Array(compressed)[...], limit: 1_048_576) else { return }
        var modules: [String: [String]] = [:]
        var stream: String?
        var budget = 4_194_304
        var i = 0
        while i + 6 <= directory.count {
            defer { i += 1 }
            guard directory[i + 1] == 0, directory[i + 4] == 0, directory[i + 5] == 0 else { continue }
            let size = Int(directory[i + 2]) + Int(directory[i + 3]) * 256
            guard i + 6 + size <= directory.count else { continue }
            if directory[i] == 0x1a, size > 0, size <= 64 {
                stream = String(decoding: directory[(i + 6)..<(i + 6 + size)], as: UTF8.self)
            } else if directory[i] == 0x31, size == 4, let name = stream {
                stream = nil
                guard directory[i + 9] == 0, let module = streams[name] else { continue }
                let offset = Int(directory[i + 6]) + Int(directory[i + 7]) * 256 + Int(directory[i + 8]) * 65536
                guard offset < module.count, module.count <= budget else { continue }
                budget -= module.count
                guard let body = expand(Array(module)[offset...], limit: budget) else { continue }
                budget -= body.count
                for (key, lines) in routines(String(decoding: body, as: UTF8.self)) {
                    for alias in [key, name.lowercased() + "." + key] {
                        modules[alias] = modules[alias] == nil ? lines : []
                    }
                }
            }
        }
        apply(modules, in: &slides, shows: shows)
    }

    private struct Assignment {
        let slide: Int?
        let name: String
        let action: Slide.VisibilityAction
    }

    private static func assignments(_ lines: [String]) -> [Assignment]? {
        guard !lines.isEmpty, lines.count <= 64 else { return nil }
        var result: [Assignment] = []
        var scope: String?
        for line in lines {
            if line.hasPrefix("with "), scope == nil {
                scope = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                continue
            }
            if line == "end with", scope != nil { scope = nil; continue }
            guard let marker = line.range(of: ".visible", options: .backwards, range: line.startIndex..<(line.lastIndex(of: "=") ?? line.endIndex)) else { return nil }
            let ref = String(line[..<marker.lowerBound])
            let target = (ref.isEmpty || ref.first == "." ? scope ?? "" : "") + ref
            var body = line[marker.upperBound...].drop(while: \.isWhitespace)
            guard body.first == "=" else { return nil }
            body = body.dropFirst().drop(while: \.isWhitespace)
            let action: Slide.VisibilityAction
            switch body {
            case "msotrue", "true", "-1": action = .show
            case "msofalse", "false", "0": action = .hide
            default:
                guard body.hasPrefix("not "), body.dropFirst(4).trimmingCharacters(in: .whitespaces) == ref + ".visible" else { return nil }
                action = .toggle
            }
            let path = target.hasPrefix("application.") ? target.dropFirst(12) : target[...]
            guard let shape = path.range(of: ".shapes(\""), path.hasSuffix("\")") else { return nil }
            let view = path[..<shape.lowerBound]
            let name = String(path[shape.upperBound...].dropLast(2))
            guard !name.isEmpty, !name.contains("\"") else { return nil }
            let index: Int?
            switch view {
            case "slideshowwindows(1).view.slide", "activepresentation.slideshowwindow.view.slide": index = nil
            default:
                let prefix = "activepresentation.slides("
                guard view.hasPrefix(prefix), view.hasSuffix(")"),
                      let number = Int(view.dropFirst(prefix.count).dropLast()), number > 0 else { return nil }
                index = number - 1
            }
            result.append(Assignment(slide: index, name: name, action: action))
        }
        return scope == nil && !result.isEmpty ? result : nil
    }

    static func apply(_ routines: [String: [String]], in slides: inout [Slide], shows: [CustomShow] = []) {
        guard !routines.isEmpty else { return }
        let links = navigationLinks(routines, slides: slides, shows: shows)
        let actions = routines.compactMapValues(assignments)
        for index in slides.indices {
            if !links.isEmpty { resolve(links, in: &slides[index].shapes) }
            guard !actions.isEmpty else { continue }
            let targets = Dictionary(grouping: slides[index].shapes, by: { $0.name.lowercased() })
            for shape in slides[index].animationTargets {
                guard let name = buttonName(shape), let program = actions[name] else { continue }
                var changes: [Int: Slide.VisibilityAction] = [:]
                for item in program {
                    guard item.slide == nil || item.slide == index, let matches = targets[item.name], matches.count == 1,
                          let target = matches.first, changes[target.shapeID] == nil else { break }
                    changes[target.shapeID] = item.action
                }
                if changes.count == program.count { slides[index].visibilityButtons[shape.shapeID] = changes }
            }
        }
    }

    private static func buttonName(_ shape: SlideShape) -> String? {
        let prefix = "ppaction://macro?name="
        guard shape.link == .other, let source = shape.source,
              let root = XMLLite.fragment(source, namespaces: OOXML.namespaces),
              let action = root.children.first?.firstDescendant(atPath: "cNvPr/hlinkClick")?.attribute("action")?.lowercased(),
              action.hasPrefix(prefix) else { return nil }
        return String(action.dropFirst(prefix.count)).removingPercentEncoding?.lowercased()
    }

    static func resolve(_ links: [String: Hyperlink], in shapes: inout [SlideShape]) {
        for index in shapes.indices {
            if case .group(var group) = shapes[index].kind {
                resolve(links, in: &group.children)
                shapes[index].kind = .group(group)
            }
            guard let name = buttonName(shapes[index]), let target = links[name] else { continue }
            shapes[index].link = target
        }
    }
}
