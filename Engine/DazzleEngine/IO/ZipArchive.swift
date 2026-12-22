#if canImport(Compression)
import Compression
#endif
import Foundation

public enum ZipError: LocalizedError {
    case notAnArchive
    case unsupportedCompression(UInt16)
    case corruptEntry(String)
    case decompressionFailed(String)
    case compressionFailed(String)
    case protectedPresentation
    case legacyPresentation
    case encryptedEntry(String)

    public var errorDescription: String? {
        switch self {
        case .notAnArchive:
            return "This file isn’t a valid Office Open XML package."
        case .unsupportedCompression(let method):
            return "The package uses an unsupported compression method (\(method))."
        case .corruptEntry(let name):
            return "The package entry “\(name)” is damaged."
        case .decompressionFailed(let name):
            return "Couldn’t decompress “\(name)”."
        case .compressionFailed(let name):
            return "Couldn’t compress “\(name)”."
        case .protectedPresentation:
            return String(localized: "Open.Password", bundle: .engine)
        case .legacyPresentation:
            return "This is a legacy PowerPoint presentation. Save it as .pptx, then try again."
        case .encryptedEntry(let name):
            return """
                The package entry “\(name)” is password-protected. \
                Dazzle can’t open protected presentations — remove the password and save the file again.
                """
        }
    }
}

/// A minimal ZIP reader and writer covering the subset OOXML packages use:
/// stored and deflated entries, no encryption, no spanning.
public enum ZipArchive {

    // MARK: - Format constants

    private static let localHeaderSignature: UInt32 = 0x0403_4B50
    private static let centralDirectorySignature: UInt32 = 0x0201_4B50
    private static let endOfCentralDirectorySignature: UInt32 = 0x0605_4B50
    private static let zip64EndOfCentralDirectorySignature: UInt32 = 0x0606_4B50
    private static let zip64LocatorSignature: UInt32 = 0x0706_4B50

    /// Header id of the ZIP64 extended information extra field.
    private static let zip64ExtraFieldID: UInt16 = 0x0001

    /// The value a 32-bit size or offset carries when the real one lives in the
    /// ZIP64 extra field instead.
    private static let zip64Placeholder: UInt32 = 0xFFFF_FFFF

    /// OLE compound file signature, which is what password-protected and legacy
    /// `.ppt` presentations start with.
    private static let compoundFileSignature: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]

    /// A ceiling on how much we will allocate for one inflated entry, so a
    /// damaged or hostile header can't ask us to reserve gigabytes.
    private static let maximumInflatedSize = 512 * 1024 * 1024

    // MARK: - Reading

    /// Reads every entry into a path-keyed table.
    public static func entries(in data: Data) throws -> [String: Data] {
        Dictionary(try orderedEntries(in: data).map { ($0.path, $0.data) }, uniquingKeysWith: { _, last in last })
    }

    /// Reads every entry, in the order the central directory lists them.
    public static func orderedEntries(in data: Data) throws -> [(path: String, data: Data)] {
        try storedEntries(in: data).map { ($0.path, try $0.entry.contents(named: $0.path)) }
    }

    /// Reads every entry, along with the deflated payloads `archive(entries:compresses:reusing:)`
    /// can copy back unchanged instead of compressing them again.
    public static func entriesKeepingPayloads(
        in data: Data
    ) throws -> (entries: [String: Data], reusable: [String: CompressedEntry]) {
        var entries: [String: Data] = [:]
        var reusable: [String: CompressedEntry] = [:]
        for (path, entry) in try storedEntries(in: data) {
            entries[path] = try entry.contents(named: path)
            // Media is stored rather than deflated on save, so its payload is no use.
            reusable[path] = entry.method == 8 && !isAlreadyCompressed(path: path) ? entry : nil
        }
        return (entries, reusable)
    }

    /// One entry of an existing archive, kept exactly as it sits on disk:
    /// still compressed, so an unchanged entry can be copied without
    /// decompressing and recompressing it.
    public struct CompressedEntry: Equatable, Sendable {
        /// 0 for stored, 8 for deflated.
        public let method: UInt16
        public let crc: UInt32
        public let uncompressedSize: Int
        /// The entry's bytes as stored: the compressed payload for method 8.
        public let payload: Data

        /// The entry's contents, inflated if it is deflated. The checksum is
        /// what catches a stream that stopped early; `verifies` off skips it.
        public func contents(named name: String = "", verifies: Bool = true) throws -> Data {
            let content: Data
            switch method {
            case 0:
                content = payload
            case 8:
                // An entry that deflates to nothing decodes to zero bytes, which the
                // Compression framework reports the same way it reports failure. A
                // zero size with a real CRC means the writer just omitted the size.
                if uncompressedSize == 0, crc == 0 {
                    content = Data()
                } else if let inflated = ZipArchive.inflate(payload, expectedSize: uncompressedSize) {
                    content = inflated
                } else {
                    throw ZipError.decompressionFailed(name)
                }
            default:
                throw ZipError.unsupportedCompression(method)
            }
            guard !verifies || ZipArchive.crc32(content) == crc else { throw ZipError.corruptEntry(name) }
            return content
        }
    }

    /// Every entry of an archive with its stored payload, path-keyed, for
    /// inspecting how an archive stores them.
    public static func compressedEntries(in data: Data) throws -> [String: CompressedEntry] {
        Dictionary(try storedEntries(in: data, skipsEncrypted: true).map { ($0.path, $0.entry) }, uniquingKeysWith: { _, last in last })
    }

    /// Every entry as the archive stores it, in the order the central
    /// directory lists them, read from the directory alone: nothing is
    /// inflated, and each payload is the archive's own bytes, not a copy.
    public static func storedEntries(
        in data: Data, skipsEncrypted: Bool = false
    ) throws -> [(path: String, entry: CompressedEntry)] {
        let located: [(record: DirectoryRecord, payload: Range<Int>)] = try data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            if bytes.starts(with: compoundFileSignature) {
                let streams = try CompoundDocument(data).streams
                if streams["EncryptedPackage"] != nil { throw ZipError.protectedPresentation }
                if streams["PowerPoint Document"] != nil { throw ZipError.legacyPresentation }
                throw ZipError.notAnArchive
            }
            guard let directoryStart = locateCentralDirectory(bytes) else { throw ZipError.notAnArchive }
            var located: [(record: DirectoryRecord, payload: Range<Int>)] = []
            var offset = directoryStart
            while offset + 46 <= bytes.count, readUInt32(bytes, offset) == centralDirectorySignature {
                let record = try directoryRecord(bytes, at: offset)
                offset += record.length
                // Bit 0 of the general purpose flags means the entry's bytes are
                // encrypted; decompressing them anyway would yield noise.
                if record.flags & 1 != 0 {
                    if skipsEncrypted { continue }
                    throw ZipError.encryptedEntry(record.name)
                }
                guard !record.name.hasSuffix("/") else { continue }
                located.append((record, try payloadRange(bytes, record: record)))
            }
            return located
        }
        guard !located.isEmpty else { throw ZipError.notAnArchive }
        let source = Source(data)
        return located.map { record, payload in
            (record.name, CompressedEntry(
                method: record.method, crc: record.crc, uncompressedSize: record.uncompressedSize, payload: source.view(payload)
            ))
        }
    }

    /// An archive's bytes, for handing out parts of without copying them.
    private struct Source {
        #if canImport(Darwin)
        private final class Owner: @unchecked Sendable {
            let data: NSData
            init(_ data: NSData) { self.data = data }
        }

        private let owner: Owner

        init(_ data: Data) {
            owner = Owner(data as NSData)
        }

        func view(_ range: Range<Int>) -> Data {
            guard !range.isEmpty else { return Data() }
            return Data(
                bytesNoCopy: UnsafeMutableRawPointer(mutating: owner.data.bytes + range.lowerBound), count: range.count,
                deallocator: .custom { [owner] _, _ in withExtendedLifetime(owner) {} }
            )
        }
        #else
        private let data: Data

        init(_ data: Data) {
            self.data = data
        }

        func view(_ range: Range<Int>) -> Data {
            data.subdata(in: (data.startIndex + range.lowerBound)..<(data.startIndex + range.upperBound))
        }
        #endif
    }

    private typealias Bytes = UnsafeBufferPointer<UInt8>

    /// Where an entry's stored (possibly compressed) bytes sit in the archive.
    private static func payloadRange(_ bytes: Bytes, record: DirectoryRecord) throws -> Range<Int> {
        guard record.localHeaderOffset >= 0, record.localHeaderOffset + 30 <= bytes.count,
              readUInt32(bytes, record.localHeaderOffset) == localHeaderSignature else {
            throw ZipError.corruptEntry(record.name)
        }
        let nameLength = Int(readUInt16(bytes, record.localHeaderOffset + 26))
        let extraLength = Int(readUInt16(bytes, record.localHeaderOffset + 28))
        let start = record.localHeaderOffset + 30 + nameLength + extraLength
        guard record.compressedSize >= 0, start + record.compressedSize <= bytes.count else {
            throw ZipError.corruptEntry(record.name)
        }
        return start..<(start + record.compressedSize)
    }

    /// Everything one central directory record says about a single entry.
    private struct DirectoryRecord {
        var name: String
        var flags: UInt16
        var method: UInt16
        var crc: UInt32
        var compressedSize: Int
        var uncompressedSize: Int
        var localHeaderOffset: Int
        /// Byte length of the record itself, for walking to the next one.
        var length: Int
    }

    private static func directoryRecord(_ bytes: Bytes, at offset: Int) throws -> DirectoryRecord {
        let nameLength = Int(readUInt16(bytes, offset + 28))
        let extraLength = Int(readUInt16(bytes, offset + 30))
        let commentLength = Int(readUInt16(bytes, offset + 32))

        guard offset + 46 + nameLength + extraLength <= bytes.count else { throw ZipError.notAnArchive }
        let name = String(decoding: bytes[(offset + 46)..<(offset + 46 + nameLength)], as: UTF8.self)

        let compressed = readUInt32(bytes, offset + 20)
        let uncompressed = readUInt32(bytes, offset + 24)
        let localOffset = readUInt32(bytes, offset + 42)

        var record = DirectoryRecord(
            name: name,
            flags: readUInt16(bytes, offset + 8),
            method: readUInt16(bytes, offset + 10),
            crc: readUInt32(bytes, offset + 16),
            compressedSize: Int(compressed),
            uncompressedSize: Int(uncompressed),
            localHeaderOffset: Int(localOffset),
            length: 46 + nameLength + extraLength + commentLength
        )

        if compressed == zip64Placeholder || uncompressed == zip64Placeholder || localOffset == zip64Placeholder {
            let extra = (offset + 46 + nameLength)..<(offset + 46 + nameLength + extraLength)
            guard var cursor = zip64ExtraField(bytes, in: extra) else { throw ZipError.corruptEntry(name) }

            // The field carries only the saturated values, always in this order.
            if uncompressed == zip64Placeholder {
                record.uncompressedSize = try readZip64Value(bytes, at: &cursor, name: name)
            }
            if compressed == zip64Placeholder {
                record.compressedSize = try readZip64Value(bytes, at: &cursor, name: name)
            }
            if localOffset == zip64Placeholder {
                record.localHeaderOffset = try readZip64Value(bytes, at: &cursor, name: name)
            }
        }
        return record
    }

    /// Locates the body of the ZIP64 extended information field inside an extra
    /// field block, returning a cursor over its 64-bit values.
    private static func zip64ExtraField(_ bytes: Bytes, in range: Range<Int>) -> Zip64Cursor? {
        var offset = range.lowerBound
        while offset + 4 <= range.upperBound {
            let identifier = readUInt16(bytes, offset)
            let size = Int(readUInt16(bytes, offset + 2))
            let body = (offset + 4)..<min(offset + 4 + size, range.upperBound)
            if identifier == zip64ExtraFieldID { return Zip64Cursor(offset: body.lowerBound, end: body.upperBound) }
            offset += 4 + size
        }
        return nil
    }

    /// Walks the fixed-order 64-bit values of a ZIP64 extended information field.
    private struct Zip64Cursor {
        var offset: Int
        let end: Int
    }

    private static func readZip64Value(_ bytes: Bytes, at cursor: inout Zip64Cursor, name: String) throws -> Int {
        guard cursor.offset + 8 <= cursor.end else { throw ZipError.corruptEntry(name) }
        let value = readUInt64(bytes, cursor.offset)
        guard value <= UInt64(Int.max) else { throw ZipError.corruptEntry(name) }
        cursor.offset += 8
        return Int(value)
    }

    /// Scans backwards for the end-of-central-directory record, preferring the
    /// ZIP64 record behind it when the archive has one.
    private static func locateCentralDirectory(_ bytes: Bytes) -> Int? {
        guard bytes.count >= 22 else { return nil }
        let lowerBound = max(0, bytes.count - 22 - 65_535)
        var offset = bytes.count - 22
        while offset >= lowerBound {
            if readUInt32(bytes, offset) == endOfCentralDirectorySignature {
                if let zip64Start = zip64CentralDirectoryStart(bytes, endOfCentralDirectory: offset) {
                    return zip64Start
                }
                let start = readUInt32(bytes, offset + 16)
                // A saturated offset with no usable ZIP64 record behind it is a lie.
                guard start != zip64Placeholder else { return nil }
                return Int(start)
            }
            offset -= 1
        }
        return nil
    }

    /// Follows the ZIP64 locator that sits immediately before the classic
    /// end-of-central-directory record.
    private static func zip64CentralDirectoryStart(_ bytes: Bytes, endOfCentralDirectory: Int) -> Int? {
        let locator = endOfCentralDirectory - 20
        guard locator >= 0, readUInt32(bytes, locator) == zip64LocatorSignature else { return nil }

        guard let record = offsetWithin(bytes, readUInt64(bytes, locator + 8)),
              record + 56 <= bytes.count,
              readUInt32(bytes, record) == zip64EndOfCentralDirectorySignature else { return nil }
        return offsetWithin(bytes, readUInt64(bytes, record + 48))
    }

    private static func offsetWithin(_ bytes: Bytes, _ value: UInt64) -> Int? {
        guard value <= UInt64(bytes.count) else { return nil }
        return Int(value)
    }

    // MARK: - Writing

    /// File extensions whose contents are already compressed, so deflating
    /// them again is pure wasted work: JPEG/PNG and friends, and the usual
    /// movie and sound containers.
    private static let alreadyCompressedExtensions: Set<String> = [
        "jpg", "jpeg", "jfif", "png", "gif", "webp", "avif", "heic", "heif",
        "mp4", "m4v", "mov", "3gp", "3g2", "webm", "mkv",
        "mp3", "m4a", "m4b", "aac", "ogg", "oga", "opus", "flac", "wma",
    ]

    /// Whether a part's type is already compressed, by its extension.
    static func isAlreadyCompressed(path: String) -> Bool {
        alreadyCompressedExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    /// Builds an archive. Entries are written in the order given, which matters
    /// for OOXML readers that expect `[Content_Types].xml` first. Keynote
    /// stores every entry as it is, which `compresses` turned off matches.
    ///
    /// An entry in `reusable` whose CRC and size still match is copied with its
    /// stored bytes instead of being deflated again. Types that are already
    /// compressed are stored without a deflate attempt at all.
    public static func archive(
        entries: [(path: String, data: Data)], compresses: Bool = true, reusing reusable: [String: CompressedEntry] = [:]
    ) throws -> Data {
        try archive(contents: entries.map { ($0.path, .data($0.data)) }, compresses: compresses, reusing: reusable)
    }

    /// What an entry of a new archive is made from.
    public enum Content: Sendable {
        case data(Data)
        /// An entry of another archive, copied as it sits there.
        case stored(CompressedEntry)
    }

    public static func archive(
        contents: [(path: String, content: Content)], compresses: Bool = true, reusing reusable: [String: CompressedEntry] = [:]
    ) throws -> Data {
        var output = Data()
        var directory = Data()
        var count: UInt16 = 0

        for entry in contents {
            let nameBytes = Array(entry.path.utf8)
            let localOffset = UInt32(output.count)

            var payload: Data
            var method: UInt16 = 0
            let crc: UInt32
            let size: Int
            var data: Data?
            switch entry.content {
            case .stored(let stored) where stored.method == 0 || (compresses && stored.method == 8):
                (payload, method, crc, size) = (stored.payload, stored.method, stored.crc, stored.uncompressedSize)
            case .stored(let stored):
                let contents = try stored.contents(named: entry.path)
                (payload, crc, size, data) = (contents, stored.crc, contents.count, contents)
            case .data(let contents):
                (payload, crc, size, data) = (contents, crc32(contents), contents.count, contents)
            }
            if let data {
                if let stored = reusable[entry.path], stored.method == 0 || (compresses && stored.method == 8),
                   stored.crc == crc, stored.uncompressedSize == size {
                    // Unchanged since it was read: keep its compressed bytes.
                    payload = stored.payload
                    method = stored.method
                } else if compresses, size > 64, !isAlreadyCompressed(path: entry.path),
                          let deflated = deflate(data), deflated.count < size {
                    payload = deflated
                    method = 8
                }
            }

            var header = Data()
            header.appendUInt32(0x0403_4B50)
            header.appendUInt16(20)             // version needed
            header.appendUInt16(0)              // flags
            header.appendUInt16(method)
            header.appendUInt16(0)              // modification time
            header.appendUInt16(0x21)           // modification date (1980-01-01)
            header.appendUInt32(crc)
            header.appendUInt32(UInt32(payload.count))
            header.appendUInt32(UInt32(size))
            header.appendUInt16(UInt16(nameBytes.count))
            header.appendUInt16(0)              // extra field length
            header.append(contentsOf: nameBytes)
            output.append(header)
            output.append(payload)

            var record = Data()
            record.appendUInt32(0x0201_4B50)
            record.appendUInt16(20)             // version made by
            record.appendUInt16(20)             // version needed
            record.appendUInt16(0)              // flags
            record.appendUInt16(method)
            record.appendUInt16(0)
            record.appendUInt16(0x21)
            record.appendUInt32(crc)
            record.appendUInt32(UInt32(payload.count))
            record.appendUInt32(UInt32(size))
            record.appendUInt16(UInt16(nameBytes.count))
            record.appendUInt16(0)              // extra
            record.appendUInt16(0)              // comment
            record.appendUInt16(0)              // disk number
            record.appendUInt16(0)              // internal attributes
            record.appendUInt32(0)              // external attributes
            record.appendUInt32(localOffset)
            record.append(contentsOf: nameBytes)
            directory.append(record)
            count += 1
        }

        let directoryOffset = UInt32(output.count)
        output.append(directory)
        output.appendUInt32(0x0605_4B50)
        output.appendUInt16(0)                  // this disk
        output.appendUInt16(0)                  // disk with central directory
        output.appendUInt16(count)
        output.appendUInt16(count)
        output.appendUInt32(UInt32(directory.count))
        output.appendUInt32(directoryOffset)
        output.appendUInt16(0)                  // comment length
        return output
    }

    // MARK: - DEFLATE

    /// ZIP stores raw DEFLATE streams, which is exactly `COMPRESSION_ZLIB` here.
    ///
    /// A `nil` result means the decoder produced nothing usable. Output that is
    /// merely short — a truncated stream — still comes back here; the caller's
    /// CRC check is what rejects it.
    fileprivate static func inflate(_ data: Data, expectedSize: Int) -> Data? {
        guard !data.isEmpty else { return Data() }

        // The central directory usually tells us the exact output size, but a
        // damaged header can name an absurd one, so don't reserve it blindly.
        if expectedSize > 0, expectedSize <= maximumInflatedSize,
           let exact = decode(data, into: expectedSize), exact.count == expectedSize {
            return exact
        }
        // Otherwise grow the buffer until the output fits with room to spare,
        // which is how we know the buffer, not the stream, ended it.
        var capacity = max(min(data.count, maximumInflatedSize / 8) * 8, 64 * 1024)
        while capacity <= maximumInflatedSize {
            if let decoded = decode(data, into: capacity), decoded.count < capacity {
                return decoded
            }
            capacity *= 4
        }
        return nil
    }

    #if canImport(Compression)
    private static func decode(_ data: Data, into capacity: Int) -> Data? {
        let destination = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        let written = data.withUnsafeBytes { raw -> Int in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return compression_decode_buffer(destination, capacity, base, data.count, nil, COMPRESSION_ZLIB)
        }
        // A buffer the output fills is kept as the result rather than copied.
        guard written == capacity else {
            defer { destination.deallocate() }
            return written > 0 ? Data(bytes: destination, count: written) : nil
        }
        return Data(bytesNoCopy: destination, count: written, deallocator: .custom { pointer, _ in pointer.deallocate() })
    }

    private static func deflate(_ data: Data) -> Data? {
        let capacity = data.count + 1024
        let destination = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        defer { destination.deallocate() }
        let written = data.withUnsafeBytes { raw -> Int in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return compression_encode_buffer(destination, capacity, base, data.count, nil, COMPRESSION_ZLIB)
        }
        guard written > 0 else { return nil }
        return Data(bytes: destination, count: written)
    }
    #else
    private static func decode(_ data: Data, into capacity: Int) -> Data? {
        // Stops at `capacity`, as the buffer would: output that fills it is
        // taken as cut short, and the caller tries again with more room.
        guard let decoded = RawDeflate.inflate(data, limit: capacity), !decoded.isEmpty else { return nil }
        return decoded
    }

    private static func deflate(_ data: Data) -> Data? {
        RawDeflate.deflate(data)
    }
    #endif

    // MARK: - CRC-32

    private static let crcTable: [UInt32] = {
        (0..<256).map { index -> UInt32 in
            var value = UInt32(index)
            for _ in 0..<8 {
                value = (value & 1) == 1 ? (value >> 1) ^ 0xEDB8_8320 : value >> 1
            }
            return value
        }
    }()

    public static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        crcTable.withUnsafeBufferPointer { table in
            data.withUnsafeBytes { raw in
                for byte in raw {
                    crc = (crc >> 8) ^ table[Int((crc ^ UInt32(byte)) & 0xFF)]
                }
            }
        }
        return crc ^ 0xFFFF_FFFF
    }

    // MARK: - Byte access

    private static func readUInt16(_ bytes: Bytes, _ offset: Int) -> UInt16 {
        guard offset + 2 <= bytes.count else { return 0 }
        return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func readUInt32(_ bytes: Bytes, _ offset: Int) -> UInt32 {
        guard offset + 4 <= bytes.count else { return 0 }
        return UInt32(bytes[offset]) | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16) | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func readUInt64(_ bytes: Bytes, _ offset: Int) -> UInt64 {
        guard offset + 8 <= bytes.count else { return 0 }
        return UInt64(readUInt32(bytes, offset)) | (UInt64(readUInt32(bytes, offset + 4)) << 32)
    }
}

private extension Data {
    mutating func appendUInt16(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
    }

    mutating func appendUInt32(_ value: UInt32) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 24) & 0xFF))
    }
}
