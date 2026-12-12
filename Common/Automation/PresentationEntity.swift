import AppIntents
import CoreSpotlight
import CoreTransferable
import DazzleEngine
import Foundation
import UniformTypeIdentifiers

@available(iOS 27.3, macOS 27.3, *)
struct PresentationEntity: IndexedEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Intent.Presentation.Type")
    static let defaultQuery = PresentationQuery()

    let id: String

    @Property(title: "Intent.Presentation.Name", description: "Intent.Presentation.Name.Description")
    var name: String

    @Property(title: "Intent.Presentation.SlideTitles", description: "Intent.Presentation.SlideTitles.Description")
    var slideTitles: [String]

    @Property(title: "Intent.Presentation.SlideCount", description: "Intent.Presentation.SlideCount.Description")
    var slideCount: Int

    let text: String

    init(_ record: PresentationLibrary.Record) {
        id = record.id
        text = record.text
        name = record.name
        slideTitles = record.slideTitles
        slideCount = record.slideTitles.count
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(name)",
            subtitle: "Intent.Presentation.Subtitle \(slideCount)",
            image: .init(systemName: "rectangle.on.rectangle")
        )
    }

    var attributeSet: CSSearchableItemAttributeSet {
        let attributes = defaultAttributeSet
        attributes.contentType = UTType.presentation.identifier
        attributes.displayName = name
        attributes.textContent = text
        attributes.contentDescription = slideTitles.filter { !$0.isEmpty }.joined(separator: "\n")
        attributes.keywords = slideTitles.filter { !$0.isEmpty }
        return attributes
    }

    static func target(_ entity: PresentationEntity?, else ask: @autoclosure () -> Error) throws -> PresentationEntity {
        if let entity { return entity }
        guard let record = PresentationLibrary.currentRecord else { throw ask() }
        return PresentationEntity(record)
    }

    func slide(_ number: Int?) -> Int? {
        number ?? PresentationLibrary.currentSlide(in: id)
    }

    func open() throws -> Presentation { try PresentationLibrary.open(id, name: name) }

    @discardableResult
    func change<T>(_ change: (inout Presentation) throws -> T) throws -> T {
        try PresentationLibrary.change(id, name: name, change)
    }

    static func entityIdentifier(for url: URL) -> EntityIdentifier {
        EntityIdentifier(for: PresentationEntity.self, identifier: PresentationLibrary.identifier(for: url))
    }
}

@available(iOS 27.3, macOS 27.3, *)
struct PresentationQuery: EntityStringQuery, IndexedEntityQuery {
    func entities(for identifiers: [PresentationEntity.ID]) async throws -> [PresentationEntity] {
        let records = PresentationLibrary.records
        return identifiers.compactMap { id in records.first { $0.id == id }.map(PresentationEntity.init) }
    }

    func entities(matching string: String) async throws -> [PresentationEntity] {
        let needle = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return PresentationLibrary.records.filter { record in
            record.name.localizedCaseInsensitiveContains(needle)
                || record.slideTitles.contains { $0.localizedCaseInsensitiveContains(needle) }
                || record.text.localizedCaseInsensitiveContains(needle)
        }.map(PresentationEntity.init)
    }

    func suggestedEntities() async throws -> [PresentationEntity] {
        PresentationLibrary.records.map(PresentationEntity.init)
    }

    func reindexEntities(for identifiers: [PresentationEntity.ID], indexDescription: CSSearchableIndexDescription) async throws {
        let wanted = Set(identifiers)
        await PresentationLibrary.index(PresentationLibrary.records.filter { wanted.contains($0.id) })
    }

    func reindexAllEntities(indexDescription: CSSearchableIndexDescription) async throws {
        await PresentationLibrary.index(PresentationLibrary.records)
    }
}

@available(iOS 27.3, macOS 27.3, *)
extension PresentationEntity: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: UTType(importedAs: "org.openxmlformats.presentationml.presentation")) { entity in
            try PPTXWriter.data(from: try entity.open())
        }
        DataRepresentation(exportedContentType: .pdf) { entity in
            let presentation = try entity.open()
            let slides = presentation.visibleSlideIndices.map { presentation.slides[$0] }
            return SlideExporter.pdf(of: slides, in: presentation, title: entity.name)
        }
    }
}
