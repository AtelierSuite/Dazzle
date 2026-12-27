import Foundation
#if canImport(CommonCrypto)
import CommonCrypto
#else
import CryptoSwift
#endif

/// Every object in a Keynote document, read from its `Index/*.iwa` files,
/// along with the media under `Data/`.
///
/// A `.key` file is either a ZIP archive or a package directory; both hold
/// the same entries. Each `.iwa` is a Snappy-compressed run of objects: a
/// length-prefixed `TSP.ArchiveInfo` naming the object's identifier and the
/// type and length of each message that follows it.
public struct KeynoteArchive: Sendable {
    public struct Object: Sendable {
        public let identifier: UInt64
        public let type: UInt32
        public let message: ProtoMessage
    }

    /// One object as an `.iwa` file holds it: its `TSP.ArchiveInfo` and its
    /// messages, exactly as read, so it can be written back unchanged.
    public struct Record: Sendable {
        public let identifier: UInt64
        public var header: ProtoFields
        public var messages: [ArraySlice<UInt8>]
    }

    public private(set) var objects: [UInt64: Object] = [:]
    /// Media file contents by data identifier.
    public private(set) var data: [UInt64: (name: String, contents: Data)] = [:]
    /// Each `.iwa` file's objects, in the order the file has them.
    public private(set) var files: [String: [Record]] = [:]
    /// Where each object is kept: its file and its place in it.
    public private(set) var locations: [UInt64: (file: String, index: Int)] = [:]
    /// Files with an object changed since they were read.
    public private(set) var changedFiles: Set<String> = []
    public private(set) var hasZippedIndex = false
    private(set) var nestedIndexPaths: Set<String> = []
    private var nextIdentifier: UInt64?

    private(set) var addedMedia: [(path: String, data: Data)] = []

    mutating func insertMedia(_ bytes: Data, extension ext: String, movie: Bool = false) throws -> UInt64 {
        let formats = movie ? ["mov", "mp4", "m4v", "m4a", "mp3", "aac", "wav", "aiff", "aif", "caf", "usdz"] : ["png", "jpg", "jpeg", "gif", "svg"]
        guard let metadata = objects.values.first(where: { $0.type == KeynoteType.packageMetadata }),
              var info = fields(metadata.identifier), formats.contains(ext),
              bytes.count <= 256 * 1024 * 1024 else { throw KeynoteSaveError.unsupportedChange }
        let last = nextIdentifier ?? max(objects.keys.max() ?? 0, data.keys.max() ?? 0, metadata.message.uint(1) ?? 0)
        guard last < UInt64.max else { throw KeynoteSaveError.unsupportedChange }
        let id = last + 1
        nextIdentifier = id
        let name = (movie ? "Media" : "Image") + "-\(id).\(ext)"
        #if canImport(CommonCrypto)
        var digest = [UInt8](repeating: 0, count: 20)
        _ = bytes.withUnsafeBytes { CC_SHA1($0.baseAddress, CC_LONG(bytes.count), &digest) }
        #else
        let digest = Digest.sha1(Array(bytes))
        #endif
        var entry = ProtoFields()
        entry.setVarint(1, id)
        entry.setBytes(2, digest)
        entry.setBytes(3, Array(name.utf8))
        entry.setBytes(4, Array(name.utf8))
        info.setRepeatedBytes(4, info.all(4) + [entry.bytes])
        info.setVarint(1, id)
        try replace(metadata.identifier, with: info)
        addedMedia.append(("Data/" + name, bytes))
        return id
    }

    mutating func append(_ type: UInt32, fields: ProtoFields, near owner: UInt64, references: [UInt64] = [],
                         dataReferences: [UInt64] = []) throws -> UInt64 {
        guard let location = locations[owner], let records = files[location.file] else { throw KeynoteWriteError.missingObject }
        let metadata = objects.values.first { $0.type == KeynoteType.packageMetadata }
        let last = nextIdentifier ?? max(objects.keys.max() ?? 0, data.keys.max() ?? 0, metadata?.message.uint(1) ?? 0)
        guard last < UInt64.max else { throw KeynoteSaveError.unsupportedChange }
        let id = last + 1
        nextIdentifier = id
        if let metadata, var fields = self.fields(metadata.identifier) {
            fields.setVarint(1, id)
            try replace(metadata.identifier, with: fields)
        }
        let bytes = fields.bytes
        var info = ProtoFields()
        info.setVarint(1, UInt64(type))
        let sample = objects.values.filter { $0.type == type }.map(\.identifier).min() ?? owner
        if let source = locations[sample], let record = files[source.file]?[source.index],
           let version = record.header.nested(2)?.all(2).first { info.setBytes(2, version) }
        info.setVarint(3, UInt64(bytes.count))
        if !references.isEmpty { info.setBytes(5, references.flatMap(ProtoFields.varint)) }
        if !dataReferences.isEmpty { info.setBytes(6, dataReferences.flatMap(ProtoFields.varint)) }
        var header = ProtoFields()
        header.setVarint(1, id)
        header.setBytes(2, info.bytes)
        locations[id] = (location.file, records.count)
        files[location.file]?.append(Record(identifier: id, header: header, messages: [bytes[...]]))
        objects[id] = Object(identifier: id, type: type, message: try ProtoMessage(bytes))
        changedFiles.insert(location.file)
        return id
    }

    mutating func reference(_ child: UInt64, from owner: UInt64, removing: Bool = false) throws {
        guard let location = locations[owner], var record = files[location.file]?[location.index] else {
            throw KeynoteWriteError.missingObject
        }
        var infos = record.header.all(2)
        guard let first = infos.first else { throw KeynoteWriteError.missingObject }
        var info = try ProtoFields(first)
        let existing = try ProtoMessage(first).uints(5)
        if removing {
            let remaining = existing.filter { $0 != child }
            if remaining.isEmpty { info.remove(5) } else { info.setBytes(5, remaining.flatMap(ProtoFields.varint)) }
        } else if !existing.contains(child) {
            info.setBytes(5, (existing + [child]).flatMap(ProtoFields.varint))
        }
        infos[0] = info.bytes
        record.header.setRepeatedBytes(2, infos)
        files[location.file]?[location.index] = record
        changedFiles.insert(location.file)
    }

    public init(entries: [String: Data]) throws {
        var entries = entries
        // Packages from older versions keep the index zipped inside the package.
        if let index = entries["Index.zip"], let inner = try? ZipArchive.entries(in: index) {
            for (path, contents) in inner { entries[path] = contents }
            hasZippedIndex = true
            nestedIndexPaths = Set(inner.keys)
        }
        let indexFiles = entries.filter { $0.key.hasPrefix("Index/") && $0.key.hasSuffix(".iwa") }
        guard !indexFiles.isEmpty else { throw KeynoteReadError.notKeynote }
        for (path, contents) in indexFiles {
            try read(Snappy.iwaStream(contents), file: path)
        }

        let metadata = objects.values.first { $0.type == KeynoteType.packageMetadata }
        for info in metadata?.message.messages(4) ?? [] {
            guard let identifier = info.uint(1) else { continue }
            let name = info.string(4) ?? info.string(3) ?? ""
            if let contents = entries["Data/" + name] {
                data[identifier] = (name, contents)
            }
        }
    }

    private mutating func read(_ stream: [UInt8], file: String) throws {
        let bytes = stream[...]
        var index = bytes.startIndex
        var records: [Record] = []
        while index < bytes.endIndex {
            guard let headerLength = Int(exactly: try ProtoMessage.varint(bytes, &index)),
                  headerLength <= bytes.endIndex - index else { throw KeynoteReadError.corrupt }
            let headerBytes = bytes[index..<index + headerLength]
            let info = try ProtoMessage(headerBytes)
            index += headerLength
            guard let identifier = info.uint(1) else { throw KeynoteReadError.corrupt }
            var messages: [ArraySlice<UInt8>] = []
            for (position, messageInfo) in info.messages(2).enumerated() {
                guard let length = Int(exactly: messageInfo.uint(3) ?? 0), length <= bytes.endIndex - index else { throw KeynoteReadError.corrupt }
                // The first message is the object; any after it extend it.
                if position == 0, let type = messageInfo.uint(1) {
                    objects[identifier] = Object(
                        identifier: identifier, type: UInt32(truncatingIfNeeded: type),
                        message: try ProtoMessage(bytes[index..<index + length])
                    )
                }
                messages.append(bytes[index..<index + length])
                index += length
            }
            locations[identifier] = (file, records.count)
            records.append(Record(identifier: identifier, header: try ProtoFields(headerBytes), messages: messages))
        }
        files[file] = records
    }

    // MARK: - Writing

    /// The fields of an object's message, ready to change.
    public func fields(_ identifier: UInt64) -> ProtoFields? {
        guard let location = locations[identifier],
              let message = files[location.file]?[location.index].messages.first else { return nil }
        return try? ProtoFields(message)
    }

    /// Puts a changed message in place of an object's own, keeping any
    /// messages that extend it, and its length in the header in step.
    public mutating func replace(_ identifier: UInt64, with fields: ProtoFields, dataReferences: [UInt64]? = nil) throws {
        guard let location = locations[identifier], var record = files[location.file]?[location.index],
              let object = objects[identifier], !record.messages.isEmpty else { throw KeynoteWriteError.missingObject }
        let bytes = fields.bytes
        var infos = record.header.all(2)
        guard !infos.isEmpty else { throw KeynoteWriteError.missingObject }
        var first = try ProtoFields(infos[0])
        first.setVarint(3, UInt64(bytes.count))
        if let dataReferences { first.setBytes(6, dataReferences.flatMap(ProtoFields.varint)) }
        infos[0] = first.bytes
        record.header.setRepeatedBytes(2, infos)
        record.messages[0] = bytes[...]
        files[location.file]?[location.index] = record
        objects[identifier] = Object(identifier: identifier, type: object.type, message: try ProtoMessage(bytes))
        changedFiles.insert(location.file)
    }

    /// An `.iwa` file's contents: each object's header and messages, compressed.
    public func iwaData(_ file: String) -> Data? {
        guard let records = files[file] else { return nil }
        var stream: [UInt8] = []
        for record in records {
            let header = record.header.bytes
            stream += ProtoFields.varint(UInt64(header.count))
            stream += header
            for message in record.messages { stream += message }
        }
        return Snappy.iwaFile(stream)
    }

    public subscript(identifier: UInt64?) -> Object? {
        identifier.flatMap { objects[$0] }
    }

    /// The locale the document was written in, from its `TSA.DocumentArchive`.
    public var locale: Locale {
        let document = objects.values.first { $0.type == KeynoteType.document }
        let identifier = document?.message.message(3)?.message(1)?.string(4)
        return identifier.map(Locale.init(identifier:)) ?? Locale(identifier: "en_US")
    }
}

/// Message type numbers from Keynote's type registry.
public enum KeynoteType {
    public static let document: UInt32 = 1
    public static let show: UInt32 = 2
    public static let slideNode: UInt32 = 4
    public static let slide: UInt32 = 5
    public static let build: UInt32 = 8
    public static let buildChunk: UInt32 = 153
    public static let templateSlide: UInt32 = 6
    public static let placeholder: UInt32 = 7
    public static let slideStyle: UInt32 = 9
    public static let note: UInt32 = 15
    public static let storage: UInt32 = 2001
    public static let shapeInfo: UInt32 = 2011
    /// A sticky comment, a `TSWP.CommentInfoArchive`.
    public static let commentInfo: UInt32 = 2014
    public static let characterStyle: UInt32 = 2021
    public static let paragraphStyle: UInt32 = 2022
    public static let listStyle: UInt32 = 2023
    public static let textShapeStyle: UInt32 = 2025
    public static let shape: UInt32 = 3004
    public static let image: UInt32 = 3005
    public static let mask: UInt32 = 3006
    public static let movie: UInt32 = 3007
    public static let group: UInt32 = 3008
    public static let connectionLine: UInt32 = 3009
    public static let shapeStyle: UInt32 = 3015
    public static let mediaStyle: UInt32 = 3016
    /// A chart from before 2013, a `TSCH.PreUFF.ChartInfoArchive`.
    public static let olderChart: UInt32 = 5000
    public static let chart: UInt32 = 5021
    public static let table: UInt32 = 6000
    public static let tableModel: UInt32 = 6001
    public static let tableStyle: UInt32 = 6003
    public static let cellStyle: UInt32 = 6004
    public static let packageMetadata: UInt32 = 11006
}

public enum KeynoteWriteError: Error {
    /// An object a change was meant for isn't in the document.
    case missingObject
}

public enum KeynoteReadError: LocalizedError {
    case notKeynote
    case corrupt

    public var errorDescription: String? {
        String(localized: "Error.NotAKeynotePresentation", bundle: .engine)
    }
}
