import Foundation

/// The files open in documents, kept from any thread. A file can't start opening while it's being written from outside.
enum OpenFiles {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var files: [ObjectIdentifier: [URL]] = [:]

    /// Says which files `document` has open or is opening. It has to give them up before it goes away.
    static func set(_ urls: [URL], for document: AnyObject) {
        lock.withLock { files[ObjectIdentifier(document)] = urls.isEmpty ? nil : urls }
    }

    /// Writes to a file no document has open, or returns false. `write` mustn't wait for the main thread.
    static func whileClosed(_ url: URL, write: () throws -> Void) rethrows -> Bool {
        try lock.withLock {
            guard !files.values.joined().contains(where: { MCPPath.isSame($0, url) }) else { return false }
            try write()
            return true
        }
    }
}
