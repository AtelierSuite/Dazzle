import CoreSpotlight
import DazzleEngine
import Foundation
import UniformTypeIdentifiers
#if canImport(AppKit) && !targetEnvironment(macCatalyst)
import AppKit
#endif

enum PresentationLibrary {
    struct Record: Codable, Equatable, Sendable {
        var id: String
        var name: String
        var bookmark: String
        var slideTitles: [String]
        var text: String
    }

    enum Failure: Error, LocalizedError {
        case unreachable(String)
        case keynoteChange(String)
        case cannotOpen

        var errorDescription: String? {
            switch self {
            case .unreachable(let name): String(format: String(localized: "Automation.Error.Unreachable"), name)
            case .keynoteChange(let name): String(format: String(localized: "Automation.Error.KeynoteChange"), name)
            case .cannotOpen: String(localized: "Automation.Error.CannotOpen")
            }
        }
    }

    private static let recordsKey = "PresentationLibrary.Records"
    private static let currentKey = "PresentationLibrary.Current"
    private static let currentSlideKey = "PresentationLibrary.CurrentSlide"
    private static let limit = 40
    private static let titleLimit = 60
    private static let textLimit = 2000
    private static let lock = NSLock()

    #if os(macOS)
    static let bookmarkCreation: URL.BookmarkCreationOptions = [.withSecurityScope]
    static let bookmarkResolution: URL.BookmarkResolutionOptions = [.withSecurityScope]
    #else
    static let bookmarkCreation: URL.BookmarkCreationOptions = []
    static let bookmarkResolution: URL.BookmarkResolutionOptions = []
    #endif

    static var records: [Record] {
        guard let data = UserDefaults.standard.data(forKey: recordsKey) else { return [] }
        return (try? JSONDecoder().decode([Record].self, from: data)) ?? []
    }

    static func identifier(for url: URL) -> String { url.standardizedFileURL.path }

    static var currentID: String? { UserDefaults.standard.string(forKey: currentKey) }

    static var currentRecord: Record? {
        guard let id = currentID else { return nil }
        return records.first { $0.id == id }
    }

    static func currentSlide(in id: String) -> Int? {
        guard currentID == id else { return nil }
        let number = UserDefaults.standard.integer(forKey: currentSlideKey)
        return number > 0 ? number : nil
    }

    // MARK: - Keeping track

    static func record(for presentation: Presentation, at url: URL) -> Record? {
        guard let bookmark = bookmark(for: url) else { return nil }
        let titles = DeckAutomation.outline(of: presentation).prefix(titleLimit).map { String($0.prefix(120)) }
        return Record(id: identifier(for: url), name: url.deletingPathExtension().lastPathComponent, bookmark: bookmark,
                      slideTitles: Array(titles), text: DeckAutomation.searchableText(of: presentation, limit: textLimit))
    }

    static func remember(_ presentation: Presentation, at url: URL, isCurrent: Bool? = nil, showing slide: Int? = nil) {
        if isCurrent == true { makeCurrent(url, showing: slide) } else if isCurrent == false { resignCurrent(url) }
        guard !presentation.isInMasterView else { return }
        Task.detached(priority: .utility) {
            guard let record = record(for: presentation, at: url), store(record) else { return }
            await index([record])
        }
    }

    static func makeCurrent(_ url: URL, showing slide: Int? = nil) {
        UserDefaults.standard.set(identifier(for: url), forKey: currentKey)
        UserDefaults.standard.set(slide ?? 0, forKey: currentSlideKey)
    }

    static func show(slide number: Int, in url: URL) {
        guard currentID == identifier(for: url) else { return }
        UserDefaults.standard.set(number, forKey: currentSlideKey)
    }

    static func resignCurrent(_ url: URL) {
        guard currentID == identifier(for: url) else { return }
        UserDefaults.standard.removeObject(forKey: currentKey)
        UserDefaults.standard.removeObject(forKey: currentSlideKey)
    }

    @discardableResult
    static func store(_ record: Record) -> Bool {
        lock.withLock {
            let existing = records
            if let kept = existing.first(where: { $0.id == record.id }),
               kept.name == record.name, kept.slideTitles == record.slideTitles, kept.text == record.text {
                return false
            }
            var all = existing.filter { $0.id != record.id }
            let renamed = all.filter { resolve($0.bookmark).map(identifier(for:)) == record.id }.map(\.id)
            all.removeAll { renamed.contains($0.id) }
            all.insert(record, at: 0)
            save(all, dropping: renamed)
            return true
        }
    }

    private static func save(_ all: [Record], dropping removed: [String] = []) {
        let dropped = removed + all.dropFirst(limit).map(\.id)
        UserDefaults.standard.set(try? JSONEncoder().encode(Array(all.prefix(limit))), forKey: recordsKey)
        guard !dropped.isEmpty else { return }
        Task.detached { await unindex(dropped) }
    }

    static func index(_ records: [Record]) async {
        guard #available(iOS 27.3, macOS 27.3, *) else { return }
        try? await CSSearchableIndex.default().indexAppEntities(records.map(PresentationEntity.init))
    }

    private static func unindex(_ ids: [String]) async {
        guard #available(iOS 27.3, macOS 27.3, *) else { return }
        try? await CSSearchableIndex.default().deleteAppEntities(identifiedBy: ids, ofType: PresentationEntity.self)
    }

    // MARK: - Files

    static func bookmark(for url: URL) -> String? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return (try? url.bookmarkData(options: bookmarkCreation, includingResourceValuesForKeys: nil, relativeTo: nil))?
            .base64EncodedString()
    }

    static func resolve(_ bookmark: String) -> URL? {
        guard let data = Data(base64Encoded: bookmark) else { return nil }
        var stale = false
        return try? URL(resolvingBookmarkData: data, options: bookmarkResolution, relativeTo: nil, bookmarkDataIsStale: &stale)
    }

    static func location(of id: String) -> URL? {
        guard let record = records.first(where: { $0.id == id }), let data = Data(base64Encoded: record.bookmark) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: bookmarkResolution, relativeTo: nil,
                                 bookmarkDataIsStale: &stale) else { return nil }
        let newID = identifier(for: url)
        guard stale || newID != id, let bookmark = bookmark(for: url) else { return url }
        let moved = lock.withLock { () -> Record? in
            var all = records
            guard let index = all.firstIndex(where: { $0.id == id }) else { return nil }
            all[index].id = newID
            all[index].bookmark = bookmark
            all[index].name = url.deletingPathExtension().lastPathComponent
            let record = all[index]
            all.removeAll { $0.id == newID && $0 != record }
            save(all, dropping: id == newID ? [] : [id])
            return record
        }
        if currentID == id { UserDefaults.standard.set(newID, forKey: currentKey) }
        if let moved, moved.id != id { Task.detached { await index([moved]) } }
        return url
    }

    static func contentType(of url: URL) -> UTType {
        (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)
            ?? UTType(filenameExtension: url.pathExtension) ?? .openXMLPresentation
    }

    static func isKeynote(_ type: UTType) -> Bool {
        type.conforms(to: .keynote) || type.conforms(to: .keynotePackage)
    }

    private static func read(_ url: URL, type: UTType) throws -> Presentation {
        try read(FileWrapper(url: url, options: .immediate), type: type)
    }

    private static func read(_ contents: FileWrapper, type: UTType) throws -> Presentation {
        if isKeynote(type) { return try KeynoteImporter.presentation(from: contents) }
        guard let data = contents.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        return try PPTXReader.presentation(from: data)
    }

    private static var authorName: String? {
        let name = UserDefaults.standard.string(forKey: "commentAuthorName")?.nilIfEmpty
        #if os(macOS)
        return name ?? NSFullUserName()
        #else
        return name
        #endif
    }

    static func fileWrapper(for presentation: Presentation, type: UTType) throws -> FileWrapper {
        if isKeynote(type) { return try KeynoteWriter.fileWrapper(for: presentation) }
        return FileWrapper(regularFileWithContents: try PPTXWriter.data(from: presentation.stampedForSaving(by: authorName)))
    }

    static func open(_ id: String, name: String) throws -> Presentation {
        guard let url = location(of: id) else { throw Failure.unreachable(name) }
        return try open(url, name: name)
    }

    static func open(_ url: URL, name: String) throws -> Presentation {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let type = contentType(of: url)
        var coordinationError: NSError?
        var result: Result<Presentation, Error> = .failure(Failure.unreachable(name))
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { target in
            result = Result { try read(target, type: type) }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }

    @discardableResult
    static func change<T>(_ id: String, name: String, _ change: (inout Presentation) throws -> T) throws -> T {
        guard let url = location(of: id) else { throw Failure.unreachable(name) }
        let type = contentType(of: url)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        // One coordinated read and write, so a copy open in the editor neither loses nor overwrites the change.
        var coordinationError: NSError?
        var outcome: Result<(T, Presentation), Error> = .failure(Failure.unreachable(name))
        NSFileCoordinator().coordinate(
            readingItemAt: url, options: [], writingItemAt: url, options: .forReplacing, error: &coordinationError
        ) { readURL, writeURL in
            outcome = Result {
                var presentation = try read(readURL, type: type)
                let value = try change(&presentation)
                if presentation.keynoteSource != nil, !KeynoteEditor.canSave(presentation) {
                    throw Failure.keynoteChange(name)
                }
                let wrapper = try fileWrapper(for: presentation, type: type)
                try wrapper.write(to: writeURL, options: .atomic, originalContentsURL: readURL)
                return (value, presentation)
            }
        }
        if let coordinationError { throw coordinationError }
        let (value, presentation) = try outcome.get()
        if let record = record(for: presentation, at: url), store(record) {
            Task.detached { await index([record]) }
        }
        return value
    }

    /// A file as it was read, for changing it without holding it meanwhile.
    struct Snapshot: @unchecked Sendable {
        let presentation: Presentation
        fileprivate let type: UTType
        fileprivate let contents: FileWrapper
    }

    static func snapshot(of url: URL, name: String) throws -> Snapshot {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let type = contentType(of: url)
        var coordinationError: NSError?
        var result: Result<Snapshot, Error> = .failure(Failure.unreachable(name))
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { target in
            result = Result {
                let contents = try FileWrapper(url: target, options: .immediate)
                return Snapshot(presentation: try read(contents, type: type), type: type, contents: contents)
            }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }

    /// Writes a changed presentation back, or returns false if the file has been opened or is no longer as it was read.
    static func write(_ presentation: Presentation, over snapshot: Snapshot, at url: URL, name: String) throws -> Bool {
        if presentation.keynoteSource != nil, !KeynoteEditor.canSave(presentation) { throw Failure.keynoteChange(name) }
        let wrapper = try fileWrapper(for: presentation, type: snapshot.type)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var result: Result<Bool, Error> = .failure(Failure.unreachable(name))
        NSFileCoordinator().coordinate(
            readingItemAt: url, options: [], writingItemAt: url, options: .forReplacing, error: &coordinationError
        ) { readURL, writeURL in
            result = Result {
                guard hasSameContents(try FileWrapper(url: readURL, options: .immediate), snapshot.contents) else { return false }
                return try OpenFiles.whileClosed(url) {
                    try wrapper.write(to: writeURL, options: .atomic, originalContentsURL: readURL)
                }
            }
        }
        if let coordinationError { throw coordinationError }
        guard try result.get() else { return false }
        let isKnown = records.contains { $0.id == identifier(for: url) }
        if isKnown, let record = record(for: presentation, at: url), store(record) {
            Task.detached { await index([record]) }
        }
        return true
    }

    /// Writes a file no document has open, or returns false. Quitting partway leaves whatever was there before, never half a file.
    static func write(_ data: Data, to url: URL, replacing: Bool) throws -> Bool {
        try OpenFiles.whileClosed(url) {
            guard !replacing else { return try data.write(to: url, options: .atomic) }
            let files = FileManager.default
            let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
            defer { try? files.removeItem(at: folder) }
            let file = folder.appending(path: url.lastPathComponent)
            try data.write(to: file)
            try files.moveItem(at: file, to: url)
        }
    }

    private static func hasSameContents(_ first: FileWrapper, _ second: FileWrapper) -> Bool {
        guard first.isDirectory, second.isDirectory else {
            return first.isRegularFile && second.isRegularFile && first.regularFileContents == second.regularFileContents
        }
        let (first, second) = (first.fileWrappers ?? [:], second.fileWrappers ?? [:])
        return first.count == second.count && first.allSatisfy { name, file in
            second[name].map { hasSameContents(file, $0) } ?? false
        }
    }

    static func create(_ presentation: Presentation, named name: String, in chosen: URL? = nil) throws -> Record {
        let folder = chosen ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let unsafe = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let stem = name.components(separatedBy: unsafe).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? String(localized: "Document.DefaultName")
        var url = folder.appendingPathComponent(stem).appendingPathExtension("pptx")
        var number = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(stem) \(number)").appendingPathExtension("pptx")
            number += 1
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try fileWrapper(for: presentation, type: .openXMLPresentation).write(to: url, options: .atomic, originalContentsURL: nil)
        guard let record = record(for: presentation, at: url) else { throw Failure.unreachable(stem) }
        store(record)
        Task.detached { await index([record]) }
        return record
    }
}
