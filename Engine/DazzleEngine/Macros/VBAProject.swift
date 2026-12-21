import Foundation

public struct VBAProject: Hashable, Sendable {
    public struct Module: Hashable, Sendable, Identifiable {
        public enum Kind: Hashable, Sendable {
            case standard
            case classModule
            case document
            case designer
        }

        public var name: String
        public var kind: Kind
        public var source: String
        public var attributes: String
        public var streamName: String
        public var storedName: String?

        public var id: String { storedName ?? name }

        public init(
            name: String, kind: Kind = .standard, source: String, attributes: String = "",
            streamName: String = "", storedName: String? = nil
        ) {
            self.name = name
            self.kind = kind
            self.source = source
            self.attributes = attributes
            self.streamName = streamName.isEmpty ? name : streamName
            self.storedName = storedName
        }
    }

    public struct FormatError: LocalizedError, Sendable {
        public var message: String
        public var errorDescription: String? { message }
    }

    public var name: String
    public var modules: [Module]
    public var codePage: UInt32

    public func module(named name: String) -> Module? {
        modules.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    public init(name: String = "VBAProject", modules: [Module], codePage: UInt32 = 1252) {
        self.name = name
        self.modules = modules
        self.codePage = codePage
    }

    public init(data: Data) throws {
        let compound = try CompoundDocument(data, readingAllStreams: true)
        guard let compressedDirectory = compound.streams["dir"] else {
            throw FormatError(message: "The macro project has no VBA directory.")
        }
        let directory = try DirectoryStream(VBACompression.decompress(compressedDirectory))
        codePage = directory.codePage
        name = directory.projectName
        let kinds = Self.moduleKinds(in: compound.streams["PROJECT"], codePage: directory.codePage)
        modules = try directory.modules.map { entry in
            guard let stream = compound.streams[entry.streamName] else {
                throw FormatError(message: "The macro project is missing module \(entry.name).")
            }
            let bytes = [UInt8](stream)
            guard entry.offset <= bytes.count else {
                throw FormatError(message: "Module \(entry.name) points past the end of its stream.")
            }
            let text = Self.decode(
                [UInt8](try VBACompression.decompress(bytes[entry.offset...])), codePage: directory.codePage
            )
            let (attributes, source) = Self.splitAttributes(text)
            let kind = kinds[entry.name.lowercased()] ?? (entry.isProcedural ? .standard : .classModule)
            return Module(
                name: entry.name, kind: kind, source: source, attributes: attributes,
                streamName: entry.streamName, storedName: entry.name
            )
        }
    }

    public struct Entry: Hashable, Sendable {
        public var module: String
        public var procedure: String
        public var qualifiedName: String { "\(module).\(procedure)" }
    }

    public var runnableMacros: [Entry] {
        var result: [Entry] = []
        for module in modules where module.kind == .standard || module.kind == .document {
            guard let parsed = try? VBAParser.parse(module: module.name, source: module.source) else { continue }
            for procedure in parsed.procedures
            where procedure.kind == .sub && !procedure.isPrivate && procedure.parameters.isEmpty {
                result.append(Entry(module: module.name, procedure: procedure.name))
            }
        }
        return result
    }

    public static func encoding(forCodePage codePage: UInt32) -> String.Encoding {
        #if canImport(Darwin)
        let encoding = CFStringConvertWindowsCodepageToEncoding(codePage)
        guard encoding != kCFStringEncodingInvalidId else { return .windowsCP1252 }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))
        #else
        switch codePage {
        case 932: return .shiftJIS
        case 1200: return .utf16LittleEndian
        case 1201: return .utf16BigEndian
        case 1250: return .windowsCP1250
        case 1251: return .windowsCP1251
        case 1253: return .windowsCP1253
        case 1254: return .windowsCP1254
        case 10000: return .macOSRoman
        case 20932, 51932: return .japaneseEUC
        case 28591: return .isoLatin1
        case 28592: return .isoLatin2
        case 50220, 50221, 50222: return .iso2022JP
        case 65001: return .utf8
        default: return .windowsCP1252
        }
        #endif
    }

    public static func decode(_ bytes: [UInt8], codePage: UInt32) -> String {
        String(data: Data(bytes), encoding: encoding(forCodePage: codePage))
            ?? String(decoding: bytes, as: UTF8.self)
    }

    public static func splitAttributes(_ text: String) -> (attributes: String, source: String) {
        let lines = text.components(separatedBy: "\r\n")
        let headerCount = lines.prefix { $0.hasPrefix("Attribute ") }.count
        let attributes = lines.prefix(headerCount).map { $0 + "\r\n" }.joined()
        let source = lines.dropFirst(headerCount).joined(separator: "\n")
        return (attributes, source)
    }

    public static func moduleKinds(in stream: Data?, codePage: UInt32) -> [String: Module.Kind] {
        guard let stream else { return [:] }
        var kinds: [String: Module.Kind] = [:]
        for line in decode([UInt8](stream), codePage: codePage).components(separatedBy: .newlines) {
            guard let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals]
            let value = line[line.index(after: equals)...]
            switch key {
            case "Module": kinds[value.lowercased()] = .standard
            case "Class": kinds[value.lowercased()] = .classModule
            case "BaseClass": kinds[value.lowercased()] = .designer
            case "Document":
                let name = value.split(separator: "/", maxSplits: 1).first.map(String.init) ?? String(value)
                kinds[name.lowercased()] = .document
            default:
                continue
            }
        }
        return kinds
    }
}

private struct DirectoryStream {
    struct ModuleEntry {
        var name: String
        var streamName: String
        var offset: Int
        var isProcedural: Bool
    }

    private enum RecordID: UInt16 {
        case codePage = 0x0003
        case projectName = 0x0004
        case projectVersion = 0x0009
        case moduleName = 0x0019
        case moduleStreamName = 0x001A
        case moduleTypeProcedural = 0x0021
        case moduleTypeOther = 0x0022
        case moduleTerminator = 0x002B
        case moduleOffset = 0x0031
        case moduleStreamNameUnicode = 0x0032
        case moduleNameUnicode = 0x0047
        case terminator = 0x0010
    }

    var codePage: UInt32 = 1252
    var projectName = ""
    var modules: [ModuleEntry] = []

    private static func uint16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func uint32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    init(_ data: Data) throws {
        let bytes = [UInt8](data)
        var position = 0
        var current: ModuleEntry?
        var unicodeName: String?
        var unicodeStreamName: String?

        func text(_ payload: ArraySlice<UInt8>) -> String { VBAProject.decode(Array(payload), codePage: codePage) }
        func unicode(_ payload: ArraySlice<UInt8>) -> String {
            let units = stride(from: payload.startIndex, to: payload.endIndex - 1, by: 2).map {
                UInt16(payload[$0]) | UInt16(payload[$0 + 1]) << 8
            }
            return String(decoding: units, as: UTF16.self)
        }

        while position + 6 <= bytes.count {
            let rawID = Self.uint16(bytes, position)
            var size = Int(Self.uint32(bytes, position + 2))
            if rawID == RecordID.projectVersion.rawValue { size = 6 }
            let start = position + 6
            guard start + size <= bytes.count else {
                throw VBAProject.FormatError(message: "The macro project's directory is truncated.")
            }
            let payload = bytes[start..<(start + size)]
            position = start + size

            switch RecordID(rawValue: rawID) {
            case .codePage:
                guard size >= 2 else { continue }
                codePage = UInt32(Self.uint16(bytes, start))
            case .projectName:
                projectName = text(payload)
            case .moduleName:
                current = ModuleEntry(name: text(payload), streamName: text(payload), offset: 0, isProcedural: true)
                unicodeName = nil
                unicodeStreamName = nil
            case .moduleNameUnicode:
                unicodeName = unicode(payload)
            case .moduleStreamName:
                current?.streamName = text(payload)
            case .moduleStreamNameUnicode:
                unicodeStreamName = unicode(payload)
            case .moduleOffset:
                guard size >= 4 else { continue }
                current?.offset = Int(Self.uint32(bytes, start))
            case .moduleTypeProcedural:
                current?.isProcedural = true
            case .moduleTypeOther:
                current?.isProcedural = false
            case .moduleTerminator:
                guard var module = current else { continue }
                if let unicodeName, !unicodeName.isEmpty { module.name = unicodeName }
                if let unicodeStreamName, !unicodeStreamName.isEmpty { module.streamName = unicodeStreamName }
                modules.append(module)
                current = nil
            case .terminator:
                return
            default:
                continue
            }
        }
    }
}
