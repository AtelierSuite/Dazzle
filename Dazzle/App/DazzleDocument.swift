import DazzleEngine
import SwiftUI
import UniformTypeIdentifiers

/// The app's document: one presentation.
struct DazzleDocument: FileDocument {
    /// Keynote presentations open converted, and are saved by writing what
    /// was changed back into the Keynote document itself.
    static let readableContentTypes: [UTType] = [
        .openXMLPresentation, .macroEnabledPresentation, .openXMLSlideShow, .keynote, .keynotePackage,
    ]
    static let writableContentTypes: [UTType] = [
        .openXMLPresentation, .macroEnabledPresentation, .openXMLSlideShow, .keynote, .keynotePackage,
    ]

    var presentation: Presentation
    var protectedData: Data?
    var needsDesign = false
    // The document browser writes and reopens a new file before presenting its editor.
    private static let creationComment = Data(UUID().uuidString.utf8)

    init() {
        presentation = .blank
        needsDesign = true
    }

    init(presentation: Presentation) {
        self.presentation = presentation
    }

    init(configuration: ReadConfiguration) throws {
        if Self.isKeynote(configuration.contentType) {
            presentation = try KeynoteImporter.presentation(from: configuration.file)
            return
        }
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if ProtectedPresentation.requiresPassword(data) {
            protectedData = data
            presentation = .blank
        } else {
            presentation = try PPTXReader.presentation(from: data)
            needsDesign = data.suffix(Self.creationComment.count) == Self.creationComment
        }
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        if let protectedData { return FileWrapper(regularFileWithContents: protectedData) }
        // A Keynote file is written back as Keynote, never as PowerPoint.
        if Self.isKeynote(configuration.contentType) {
            return try KeynoteWriter.fileWrapper(for: presentation)
        }
        // Saved as by the name comments are signed with, if one was given.
        let author = UserDefaults.standard.string(forKey: "commentAuthorName")
        var data = try PPTXWriter.data(from: presentation.stampedForSaving(by: author))
        if needsDesign, data.suffix(2) == Data([0, 0]) {
            data.replaceSubrange((data.count - 2)..., with: [UInt8(Self.creationComment.count), 0])
            data.append(Self.creationComment)
        }
        return FileWrapper(regularFileWithContents: data)
    }

    private static func isKeynote(_ type: UTType) -> Bool {
        type.conforms(to: .keynote) || type.conforms(to: .keynotePackage)
    }
}
