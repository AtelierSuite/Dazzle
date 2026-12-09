import Foundation

/// A package's parts by path. The XML that says what the presentation is
/// is held as read; pictures, movies and everything else stay as the file
/// stores them until they are asked for, and are saved by copying them.
public struct PackageParts: Sendable, ExpressibleByDictionaryLiteral {
    private var storage: [String: ZipArchive.Content]
    private let inflated = InflatedCache()

    public init(_ parts: [String: Data] = [:]) {
        storage = parts.mapValues { .data($0) }
    }

    public init(dictionaryLiteral elements: (String, Data)...) {
        storage = Dictionary(elements.map { ($0.0, .data($0.1)) }) { _, last in last }
    }

    /// The parts of an archive, with the deflated payloads of those held as
    /// read, for saving to copy while they are unchanged.
    public static func reading(_ archive: Data) throws -> (parts: PackageParts, reusable: [String: ZipArchive.CompressedEntry]) {
        var parts = PackageParts()
        var reusable: [String: ZipArchive.CompressedEntry] = [:]
        for (path, entry) in try ZipArchive.storedEntries(in: archive) {
            if isStructure(path) {
                parts.storage[path] = .data(try entry.contents(named: path))
                reusable[path] = entry.method == 8 ? entry : nil
            } else {
                parts.storage[path] = .stored(entry)
                reusable[path] = nil
            }
        }
        return (parts, reusable)
    }

    private static func isStructure(_ path: String) -> Bool {
        ["xml", "rels", "vml"].contains((path as NSString).pathExtension.lowercased())
    }

    public var keys: Dictionary<String, ZipArchive.Content>.Keys { storage.keys }

    public func contains(_ path: String) -> Bool { storage[path] != nil }

    public subscript(path: String) -> Data? {
        get {
            switch storage[path] {
            case .data(let data): data
            case .stored(let entry): inflated.contents(of: entry, at: path)
            case nil: nil
            }
        }
        set { storage[path] = newValue.map { .data($0) } }
    }

    /// The part as it is held, for writing without reading it.
    public func content(at path: String) -> ZipArchive.Content? { storage[path] }

    public func merging(_ added: [String: Data]) -> PackageParts {
        var merged = self
        for (path, data) in added { merged.storage[path] = .data(data) }
        return merged
    }
}

/// Parts inflated on being asked for, kept while they are small enough that
/// a picture drawn again and again is not inflated each time.
private final class InflatedCache: @unchecked Sendable {
    private static let limit = 48 * 1024 * 1024
    private let lock = NSLock()
    private var entries: [String: Data] = [:]
    /// Paths, least recently used first.
    private var order: [String] = []
    private var cost = 0

    func contents(of entry: ZipArchive.CompressedEntry, at path: String) -> Data? {
        // A stored entry is the file's own bytes: nothing to inflate or keep.
        guard entry.method != 0 else { return entry.payload }
        lock.lock()
        if let data = entries[path] {
            if let index = order.firstIndex(of: path) { order.append(order.remove(at: index)) }
            lock.unlock()
            return data
        }
        lock.unlock()
        guard let data = try? entry.contents(named: path) else { return nil }
        guard data.count <= Self.limit / 4 else { return data }
        lock.lock()
        defer { lock.unlock() }
        if entries.updateValue(data, forKey: path) == nil {
            order.append(path)
            cost += data.count
        }
        while cost > Self.limit, let oldest = order.first {
            order.removeFirst()
            cost -= entries.removeValue(forKey: oldest)?.count ?? 0
        }
        return data
    }
}
