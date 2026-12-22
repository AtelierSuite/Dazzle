import Foundation
#if canImport(ImageIO)
import ImageIO
#endif

/// A Keynote document as it was opened: every entry, and its objects, kept
/// so that the presentation can be written back over it.
public final class KeynoteSource: Equatable, Sendable {
    /// Every file, in the order the document has them.
    public let entries: [(path: String, data: Data)]
    /// Whether the document is a package directory rather than one file.
    public let isPackage: Bool
    public let archive: KeynoteArchive
    /// The presentation as it was converted, which edits are measured against.
    public let original: Presentation
    /// The objects each slide was converted from.
    public let slides: [Slide.ID: KeynoteSlideOrigin]

    public init(
        entries: [(path: String, data: Data)], isPackage: Bool, archive: KeynoteArchive,
        original: Presentation, slides: [Slide.ID: KeynoteSlideOrigin]
    ) {
        self.entries = entries
        self.isPackage = isPackage
        self.archive = archive
        self.original = original
        self.slides = slides
    }

    public static func == (lhs: KeynoteSource, rhs: KeynoteSource) -> Bool { lhs === rhs }
}

/// The Keynote objects one slide was converted from.
public struct KeynoteSlideOrigin: Sendable {
    /// The `KN.SlideNodeArchive` that places the slide in the show.
    public let node: UInt64
    public let slide: UInt64
    /// Each shape's drawable, by shape id.
    public let drawables: [Int: UInt64]
    /// The storage each shape's text came from, by shape id.
    public let textStorages: [Int: UInt64]
    /// The storage the speaker notes came from, if the slide has one.
    public let notesStorage: UInt64?
    var chunks: [UUID: UInt64] = [:]
}

/// Writes a presentation back into the Keynote document it was opened from.
///
/// Keynote's objects are changed where they are, field by field, and only
/// the index files holding a changed object are written again. Media,
/// styles and everything Dazzle doesn't read are written back untouched.
public enum KeynoteWriter {
    public static func fileWrapper(for presentation: Presentation) throws -> FileWrapper {
        guard let source = presentation.keynoteSource else { return FileWrapper(regularFileWithContents: try KeynoteEditor.create(presentation)) }
        let archive = try KeynoteEditor.archive(for: presentation)

        var entries = source.entries
        let nested = archive.changedFiles.intersection(archive.nestedIndexPaths)
        var pending = archive.changedFiles
        for index in entries.indices {
            let path = entries[index].path
            if path == "Index.zip", !nested.isEmpty {
                let inner = try ZipArchive.storedEntries(in: entries[index].data)
                let contents = try inner.map { item -> (path: String, content: ZipArchive.Content) in
                    guard nested.contains(item.path) else { return (item.path, .stored(item.entry)) }
                    guard pending.remove(item.path) != nil, let data = archive.iwaData(item.path) else {
                        throw KeynoteSaveError.unsupportedChange
                    }
                    return (item.path, .data(data))
                }
                entries[index].data = try ZipArchive.archive(contents: contents, compresses: false)
            } else if archive.changedFiles.contains(path), !nested.contains(path) {
                guard pending.remove(path) != nil, let data = archive.iwaData(path) else { throw KeynoteSaveError.unsupportedChange }
                entries[index].data = data
            } else if path == propertiesPath, let data = newVersion(of: entries[index].data) {
                entries[index].data = data
            } else if !archive.changedFiles.isEmpty, isPreview(path),
                      let data = preview(of: presentation, like: entries[index].data) {
                entries[index].data = data
            }
        }
        guard pending.isEmpty else { throw KeynoteSaveError.unsupportedChange }
        for media in archive.addedMedia {
            guard !entries.contains(where: { $0.path == media.path }) else { throw KeynoteSaveError.unsupportedChange }
            entries.append(media)
        }
        return source.isPackage ? package(entries) : FileWrapper(regularFileWithContents: try ZipArchive.archive(entries: entries, compresses: false))
    }

    private static let propertiesPath = "Metadata/Properties.plist"

    /// The document's properties with a new version, as each save makes one.
    private static func newVersion(of data: Data) -> Data? {
        var format = PropertyListSerialization.PropertyListFormat.binary
        guard var properties = try? PropertyListSerialization.propertyList(from: data, format: &format) as? [String: Any]
        else { return nil }
        let version = UUID().uuidString
        properties["versionUUID"] = version
        if let revision = properties["revision"] as? String, let separator = revision.range(of: "::") {
            properties["revision"] = String(revision[..<separator.upperBound]) + version
        }
        return try? PropertyListSerialization.data(fromPropertyList: properties, format: format, options: 0)
    }

    /// The pictures of the first slide that Finder and Keynote show for
    /// the document, at the top of the package beside its index.
    private static func isPreview(_ path: String) -> Bool {
        !path.contains("/") && path.hasPrefix("preview") && path.hasSuffix(".jpg")
    }

    /// The first slide shown, drawn as it is now at the size the preview it
    /// replaces was.
    private static func preview(of presentation: Presentation, like data: Data) -> Data? {
        #if canImport(ImageIO)
        guard let image = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              let index = presentation.visibleSlideIndices.first,
              presentation.slideSize.height > 0 else { return nil }
        let aspect = Double(presentation.slideSize.width) / Double(presentation.slideSize.height)
        let fitted = min(width, Int((Double(height) * aspect).rounded()))
        guard fitted > 0 else { return nil }
        return SlideExporter.image(of: presentation.slides[index], in: presentation, width: fitted, format: .jpeg)
        #else
        // Nothing here draws slides as pictures; the preview is left as it was.
        return nil
        #endif
    }

    private static func package(_ entries: [(path: String, data: Data)]) -> FileWrapper {
        final class Directory {
            var files: [String: Data] = [:]
            var directories: [String: Directory] = [:]
        }
        let root = Directory()
        for (path, data) in entries {
            var components = path.split(separator: "/").map(String.init)
            let name = components.removeLast()
            var directory = root
            for component in components {
                if let existing = directory.directories[component] {
                    directory = existing
                } else {
                    let created = Directory()
                    directory.directories[component] = created
                    directory = created
                }
            }
            directory.files[name] = data
        }
        func wrapper(_ directory: Directory) -> FileWrapper {
            var children = directory.files.mapValues { FileWrapper(regularFileWithContents: $0) }
            for (name, child) in directory.directories { children[name] = wrapper(child) }
            for (name, child) in children { child.preferredFilename = name }
            return FileWrapper(directoryWithFileWrappers: children)
        }
        return wrapper(root)
    }
}

public enum KeynoteSaveError: LocalizedError {
    case notFromKeynote
    /// The document keeps its index the way versions before Keynote 6 did.
    case olderFormat
    /// Something was changed that Keynote's objects can't be given.
    case unsupportedChange

    public var errorDescription: String? {
        String(localized: "Error.KeynoteNotWritable", bundle: .engine)
    }
}
