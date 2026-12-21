import Foundation

public enum PresentationWriteError: LocalizedError {
    case unwritablePart(String)

    public var errorDescription: String? {
        switch self {
        case .unwritablePart(let part):
            String(format: String(localized: "Error.UnwritablePart", bundle: .engine), part)
        }
    }
}

/// Writes a presentation back into its package.
///
/// Starts from every part as it was read and replaces only what changed:
/// edited slides, notes, the slide list, and the bookkeeping that ties
/// them together. Untouched slides are written back byte for byte.
public enum PPTXWriter {
    public static func data(from presentation: Presentation) throws -> Data {
        // Saved from master view, the masters and layouts are written as they stand.
        var package = PackageBuilder(presentation: try presentation.leavingMasterView())
        try package.build()
        return try package.archive()
    }
}

private struct PackageBuilder {
    let presentation: Presentation
    var parts: PackageParts
    var contentTypes: ContentTypes
    var mainRelationships: [Relationship]
    var slides: [Slide]
    /// Set when a notes master had to be made for new notes.
    var createdNotesMasterRelationship: String?
    var commentAuthors: [CommentAuthor]
    var modernCommentAuthors: [ModernCommentAuthor]

    init(presentation: Presentation) {
        self.presentation = presentation
        parts = presentation.package.parts.merging(presentation.addedParts)
        contentTypes = ContentTypes(data: parts["[Content_Types].xml"])
        for path in presentation.removedParts {
            parts[path] = nil
            contentTypes.removeOverride(for: path)
        }
        mainRelationships = Relationship.parse(parts[PackagePath.relationships(of: presentation.package.mainPart)])
        slides = presentation.slides
        commentAuthors = presentation.commentAuthors
        modernCommentAuthors = presentation.modernCommentAuthors
    }

    private var mainPart: String { presentation.package.mainPart }

    mutating func build() throws {
        for path in presentation.addedParts.keys {
            if let type = presentation.addedContentTypes[path] {
                contentTypes.setOverride(type, for: path)
            } else {
                contentTypes.ensureDefault(for: path)
            }
        }
        assignPartNames()
        removeDeletedSlides()
        for index in slides.indices {
            try writeSlide(at: index)
        }
        if slides.contains(where: \.areCommentsModified) {
            writeCommentAuthors()
        }
        if presentation.isStructureModified || presentation.areSectionsModified || presentation.areCustomShowsModified || createdNotesMasterRelationship != nil {
            try writePresentationPart()
        }
        if presentation.isShowSettingsModified {
            try writeShowSettings()
        }
        if presentation.arePropertiesModified {
            try writeDocumentProperties()
        }
        parts[PackagePath.relationships(of: mainPart)] = Relationship.xml(mainRelationships)
        parts["[Content_Types].xml"] = contentTypes.data
    }

    func archive() throws -> Data {
        // Content types first: some readers insist on it.
        let order = ["[Content_Types].xml", "_rels/.rels"]
        let rest = parts.keys.filter { !order.contains($0) }.sorted()
        // A matching CRC alone could hide an edit, so only byte-identical parts keep their payload.
        let original = presentation.package
        let reusable = original.reusableEntries.filter { parts[$0.key] == original.parts[$0.key] }
        return try ZipArchive.archive(
            contents: (order + rest).compactMap { path in
                parts.content(at: path).map { (path: path, content: $0) }
            },
            reusing: reusable
        )
    }

    // MARK: - Slide list

    private mutating func assignPartNames() {
        var taken = Set(parts.keys)
        for index in slides.indices where slides[index].partName == nil {
            let name = PackagePath.unused(prefix: "ppt/slides/slide", suffix: ".xml", taken: taken)
            taken.insert(name)
            slides[index].partName = name
        }
    }

    private var originalSlidePaths: [String] {
        mainRelationships.filter { $0.type == OOXML.RelationshipType.slide }
            .map { PackagePath.resolve($0.target, from: mainPart) }
    }

    private mutating func removeDeletedSlides() {
        let kept = Set(slides.compactMap(\.partName))
        for path in originalSlidePaths where !kept.contains(path) {
            let relationships = Relationship.parse(parts[PackagePath.relationships(of: path)])
            // A slide's notes belong to it alone and go with it.
            for owned in relationships where [
                OOXML.RelationshipType.notesSlide, OOXML.RelationshipType.comments, OOXML.RelationshipType.modernComments,
            ].contains(owned.type) {
                removePart(PackagePath.resolve(owned.target, from: path))
            }
            removePart(path)
            let mainPart = mainPart
            mainRelationships.removeAll {
                $0.type == OOXML.RelationshipType.slide && PackagePath.resolve($0.target, from: mainPart) == path
            }
        }
    }

    private mutating func removePart(_ path: String) {
        parts[path] = nil
        parts[PackagePath.relationships(of: path)] = nil
        contentTypes.removeOverride(for: path)
    }

    // MARK: - Slides

    private mutating func writeSlide(at index: Int) throws {
        var slide = slides[index]
        guard let path = slide.partName else { return }
        let isNewPart = path != slide.sourcePart

        if !mainRelationships.contains(where: {
            $0.type == OOXML.RelationshipType.slide && PackagePath.resolve($0.target, from: mainPart) == path
        }) {
            mainRelationships.append(Relationship(
                id: Relationship.unusedID(in: mainRelationships), type: OOXML.RelationshipType.slide,
                target: PackagePath.relativeTarget(to: path, from: mainPart)
            ))
            contentTypes.setOverride(OOXML.ContentType.slide, for: path)
        }

        if slide.areNotesModified {
            try writeNotes(for: &slide, slidePath: path)
        }
        if slide.areCommentsModified {
            writeComments(for: &slide, slidePath: path)
        }

        if slide.isModified || isNewPart {
            if slide.canEditShapes || slide.sourcePart == nil {
                parts[path] = try slideXML(for: &slide, path: path)
            } else if let source = slide.sourcePart {
                parts[path] = try settingsPatched(presentation.package.parts[source], for: slide, path: path)
            }
        }

        let original = Relationship.parse(presentation.package.parts[PackagePath.relationships(of: path)])
        if isNewPart || slide.relationships != original {
            parts[PackagePath.relationships(of: path)] = Relationship.xml(slide.relationships)
        }
        slides[index] = slide
    }

    private func slideXML(for slide: inout Slide, path: String) throws -> Data {
        let base = slide.sourcePart.flatMap { presentation.package.parts[$0] } ?? Data(SlideSkeleton.slide.utf8)
        guard let root = try? XMLLite.parse(base),
              let common = root.firstChild(named: "cSld"),
              let tree = common.firstChild(named: "spTree") else {
            throw PresentationWriteError.unwritablePart(path)
        }
        let scope = PPTXReader.namespacesInScope(of: tree)
        let paths = Dictionary(slides.compactMap { slide in slide.partName.map { (slide.id, $0) } }) { first, _ in first }
        var writer = ShapeWriter(partPath: path, namespaces: scope, relationships: slide.relationships) { paths[$0] }
        for child in tree.children where !["nvGrpSpPr", "grpSpPr"].contains(child.name) {
            tree.removeChild(child)
        }
        for shape in slide.shapes {
            guard let xml = writer.xml(for: shape),
                  let element = XMLLite.fragment(xml, namespaces: scope.filter { !$0.key.isEmpty }) else {
                throw PresentationWriteError.unwritablePart(path)
            }
            tree.insertChild(element, at: tree.children.count)
        }
        root.setAttribute("show", slide.isHidden ? "0" : nil)
        // A slide from another presentation brings its colour mapping.
        if slide.sourcePart.flatMap({ presentation.package.parts[$0] }) == nil, let map = slide.colorMapOverride,
           let mapping = root.firstChild(named: "clrMapOvr") {
            let attributes = map.sorted { $0.key < $1.key }.map { "\($0.key)=\"\(XMLLite.escape($0.value))\"" }.joined(separator: " ")
            if let created = XMLLite.fragment(
                "<p:clrMapOvr><a:overrideClrMapping \(attributes)/></p:clrMapOvr>", namespaces: OOXML.namespaces
            ), let index = root.children.firstIndex(where: { $0 === mapping }) {
                root.removeChild(mapping)
                root.insertChild(created, at: index)
            }
        }
        if slide.isTransitionModified { writeTransition(of: slide, into: root) }
        if slide.isBackgroundModified {
            if let existing = common.firstChild(named: "bg") { common.removeChild(existing) }
            if case .fill(let fill) = slide.background,
               let background = XMLLite.fragment(
                "<p:bg><p:bgPr>\(writer.fillXML(fill))<a:effectLst/></p:bgPr></p:bg>", namespaces: writer.fragmentNamespaces
               ) {
                common.insertChild(background, at: 0)
            }
        }
        slide.relationships = writer.relationships
        if slide.areAnimationsModified || slide.hasRemovedShapes {
            // Animations name shapes by id; with one gone, some point at nothing.
            AnimationXML.write(slide.animations, opaqueSteps: slide.opaqueAnimationSteps,
                               triggered: slide.triggeredAnimations, triggeredSteps: slide.triggeredSteps,
                               changedTriggers: slide.changedTriggers, shapes: slide.shapes, slideSize: presentation.slideSize.points, into: root)
        }
        let mediaEdited = slide.shapes.flatMap(\.flattened).filter { $0.edits.contains(.media) }
        if !mediaEdited.isEmpty { MediaXML.write(mediaEdited, changed: Set(mediaEdited.map(\.shapeID)), into: root) }
        guard let xml = XMLLite.serialize(root) else { throw PresentationWriteError.unwritablePart(path) }
        return Data((PackagePath.declaration + xml).utf8)
    }

    /// A slide whose shapes cannot be rewritten, with only whether it is
    /// hidden and how it advances changed.
    private func settingsPatched(_ data: Data?, for slide: Slide, path: String) throws -> Data? {
        guard let data, let root = try? XMLLite.parse(data) else { throw PresentationWriteError.unwritablePart(path) }
        root.setAttribute("show", slide.isHidden ? "0" : nil)
        if slide.isTransitionModified { writeTransition(of: slide, into: root) }
        guard let xml = XMLLite.serialize(root) else { throw PresentationWriteError.unwritablePart(path) }
        return Data((PackagePath.declaration + xml).utf8)
    }

    /// Sets how the slide advances on its transition, every version of it,
    /// making one if it has none.
    private func writeTransition(of slide: Slide, into root: XMLElement) {
        if slide.isTransitionEffectModified { return replaceTransition(of: slide, in: root) }
        let advance = slide.autoAdvanceAfter.map { String(Int(($0 * 1_000).rounded())) }
        var transitions = PPTXReader.transitions(in: root)
        if transitions.isEmpty {
            guard advance != nil || !slide.advancesOnClick,
                  let created = XMLLite.fragment("<p:transition/>", namespaces: OOXML.namespaces) else { return }
            // After the slide's colour mapping; before its timing and extensions.
            let after = root.children.lastIndex { ["cSld", "clrMapOvr"].contains($0.name) }
            root.insertChild(created, at: (after ?? 0) + 1)
            transitions = [created]
        }
        for transition in transitions {
            transition.setAttribute("advTm", advance)
            transition.setAttribute("advClick", slide.advancesOnClick ? nil : "0")
        }
    }

    /// Writes the slide's transition anew, in place of every version it had.
    private func replaceTransition(of slide: Slide, in root: XMLElement) {
        var index: Int?
        let versions = PPTXReader.transitions(in: root)
        // The sound as the file had it, or for a slide from elsewhere, as read.
        let sound = versions.lazy.compactMap { $0.firstChild(named: "sndAc") }.first.flatMap { XMLLite.serialize($0) }
            ?? slide.transitionSound?.xml
        for transition in versions {
            // A version offered by an `mc:AlternateContent` goes with it.
            var element = transition
            while let parent = element.parent, parent !== root { element = parent }
            guard element.parent === root else { continue }
            index = min(index ?? .max, root.children.firstIndex { $0 === element } ?? .max)
            root.removeChild(element)
        }
        guard let xml = TransitionXML.xml(
            for: slide.transition, advanceAfter: slide.autoAdvanceAfter, advancesOnClick: slide.advancesOnClick, sound: sound
        ), let created = XMLLite.fragment(xml, namespaces: OOXML.namespaces) else { return }
        // After the slide's colour mapping; before its timing and extensions.
        let after = root.children.lastIndex { ["cSld", "clrMapOvr"].contains($0.name) }
        root.insertChild(created, at: min(index ?? .max, (after ?? 0) + 1))
    }

    // MARK: - Show settings

    /// Whether the slideshow loops, in the presentation's properties.
    private mutating func writeShowSettings() throws {
        let existing = mainRelationships.first { $0.type == OOXML.RelationshipType.presProps }
            .map { PackagePath.resolve($0.target, from: mainPart) }
        let path = existing ?? "ppt/presProps.xml"
        let base = existing.flatMap { parts[$0] } ?? Data("""
            <p:presentationPr xmlns:a="\(OOXML.drawingML)" xmlns:r="\(OOXML.relationshipsNS)" xmlns:p="\(OOXML.presentationML)"/>
            """.utf8)
        guard let root = try? XMLLite.parse(base) else { throw PresentationWriteError.unwritablePart(path) }
        let settings = root.firstChild(named: "showPr") ?? {
            let created = XMLLite.fragment("<p:showPr showNarration=\"1\"/>", namespaces: OOXML.namespaces)
            // After the publishing and printing settings, before colours and extensions.
            let after = root.children.lastIndex { ["htmlPubPr", "webPr", "prnPr"].contains($0.name) }
            if let created { root.insertChild(created, at: (after ?? -1) + 1) }
            return created
        }()
        if let settings { Self.write(presentation.showSettings, into: settings) }
        guard let xml = XMLLite.serialize(root) else { throw PresentationWriteError.unwritablePart(path) }
        parts[path] = Data((PackagePath.declaration + xml).utf8)
        if existing == nil {
            contentTypes.setOverride("application/vnd.openxmlformats-officedocument.presentationml.presProps+xml", for: path)
            mainRelationships.append(Relationship(
                id: Relationship.unusedID(in: mainRelationships), type: OOXML.RelationshipType.presProps,
                target: PackagePath.relativeTarget(to: path, from: mainPart)
            ))
        }
    }

    /// The settings into a `p:showPr`, keeping its pen colour and extensions.
    static func write(_ show: SlideshowSettings, into settings: XMLElement) {
        settings.setAttribute("loop", show.loops ? "1" : nil)
        settings.setAttribute("useTimings", show.usesTimings ? nil : "0")
        settings.setAttribute("showAnimation", show.showsAnimations ? nil : "0")
        settings.setAttribute("showNarration", show.playsNarration ? "1" : nil)
        // How it is shown: by a speaker, browsed in a window, or at a kiosk.
        let kinds = ["present", "browse", "kiosk"]
        let current = settings.children.first { kinds.contains($0.name) }
        if show.isKiosk {
            let restart = Int((show.kioskRestartAfter * 1_000).rounded())
            if let current, current.name == "kiosk" {
                current.setAttribute("restart", restart == 300_000 ? nil : String(restart))
            } else if let kiosk = XMLLite.fragment("<p:kiosk/>", namespaces: OOXML.namespaces) {
                kiosk.setAttribute("restart", restart == 300_000 ? nil : String(restart))
                if let current { settings.removeChild(current) }
                settings.insertChild(kiosk, at: 0)
            }
        } else if current?.name == "kiosk", let current {
            settings.removeChild(current)
            if let present = XMLLite.fragment("<p:present/>", namespaces: OOXML.namespaces) { settings.insertChild(present, at: 0) }
        }
        // Which slides: after how it is shown.
        let ranges = ["sldAll", "sldRg", "custShow"]
        let xml: String? = switch show.range {
        case .all: settings.children.contains { ranges.contains($0.name) } ? "<p:sldAll/>" : nil
        case .slides(let from, let to): "<p:sldRg st=\"\(min(from, to))\" end=\"\(max(from, to))\"/>"
        case .customShow(let id): "<p:custShow id=\"\(id)\"/>"
        }
        for element in settings.children where ranges.contains(element.name) { settings.removeChild(element) }
        if let xml, let range = XMLLite.fragment(xml, namespaces: OOXML.namespaces) {
            let after = settings.children.lastIndex { kinds.contains($0.name) }
            settings.insertChild(range, at: (after ?? -1) + 1)
        }
    }

    // MARK: - Document properties

    /// `docProps/core.xml` and `docProps/app.xml`, made if the file had none.
    private mutating func writeDocumentProperties() throws {
        var rootRelationships = Relationship.parse(parts["_rels/.rels"])
        let (existingCore, existingApp) = DocumentPropertiesXML.paths(in: parts)
        func write(_ data: Data?, existing: String?, defaultPath: String, type: String, contentType: String) throws {
            let path = existing ?? defaultPath
            guard let data else { throw PresentationWriteError.unwritablePart(path) }
            parts[path] = data
            guard existing == nil else { return }
            contentTypes.setOverride(contentType, for: path)
            rootRelationships.append(Relationship(id: Relationship.unusedID(in: rootRelationships), type: type, target: path))
        }
        try write(
            DocumentPropertiesXML.coreXML(presentation.properties, existing: existingCore.flatMap { parts[$0] }),
            existing: existingCore, defaultPath: "docProps/core.xml",
            type: DocumentPropertiesXML.coreRelationship, contentType: DocumentPropertiesXML.coreContentType
        )
        // A file without extended properties only gets them for a company.
        if existingApp != nil || !presentation.properties.company.isEmpty {
            try write(
                DocumentPropertiesXML.appXML(presentation.properties, slides: slides, existing: existingApp.flatMap { parts[$0] }),
                existing: existingApp, defaultPath: "docProps/app.xml",
                type: DocumentPropertiesXML.extendedRelationship, contentType: DocumentPropertiesXML.extendedContentType
            )
        }
        if existingCore == nil || existingApp == nil {
            parts["_rels/.rels"] = Relationship.xml(rootRelationships)
        }
    }

    // MARK: - Comments

    /// Writes a slide's comments into a part for each format it uses, and
    /// removes a part whose comments are all gone.
    private mutating func writeComments(for slide: inout Slide, slidePath: String) {
        let legacy = slide.comments.filter { $0.format == .legacy }
        let modern = slide.comments.filter { $0.format == .modern }
        slide.legacyCommentsPart = writeCommentPart(
            legacy.isEmpty ? nil : CommentXML.legacyXML(
                legacy, authors: &commentAuthors, existing: slide.legacyCommentsPart.flatMap { parts[$0] }
            ),
            existing: slide.legacyCommentsPart, prefix: "ppt/comments/comment",
            type: OOXML.RelationshipType.comments, contentType: CommentXML.legacyContentType,
            slide: &slide, slidePath: slidePath
        )
        slide.modernCommentsPart = writeCommentPart(
            modern.isEmpty ? nil : CommentXML.modernXML(
                modern, authors: &modernCommentAuthors, existing: slide.modernCommentsPart.flatMap { parts[$0] }
            ),
            existing: slide.modernCommentsPart, prefix: "ppt/comments/modernComment_",
            type: OOXML.RelationshipType.modernComments, contentType: CommentXML.modernContentType,
            slide: &slide, slidePath: slidePath
        )
    }

    private mutating func writeCommentPart(
        _ xml: String?, existing: String?, prefix: String, type: String, contentType: String,
        slide: inout Slide, slidePath: String
    ) -> String? {
        guard let xml else {
            if let existing {
                removePart(existing)
                slide.relationships.removeAll { $0.type == type && PackagePath.resolve($0.target, from: slidePath) == existing }
            }
            return nil
        }
        let path = existing ?? PackagePath.unused(prefix: prefix, suffix: ".xml", taken: Set(parts.keys))
        parts[path] = Data((PackagePath.declaration + xml).utf8)
        contentTypes.setOverride(contentType, for: path)
        if !slide.relationships.contains(where: { $0.type == type && PackagePath.resolve($0.target, from: slidePath) == path }) {
            slide.relationships.append(Relationship(
                id: Relationship.unusedID(in: slide.relationships), type: type,
                target: PackagePath.relativeTarget(to: path, from: slidePath)
            ))
        }
        return path
    }

    /// The lists of who has commented, made or rewritten.
    private mutating func writeCommentAuthors() {
        func write(_ xml: (Data?) -> String?, type: String, contentType: String, name: String) {
            let path = mainRelationships.first { $0.type == type }.map { PackagePath.resolve($0.target, from: mainPart) }
                ?? name
            guard let xml = xml(parts[path]) else { return }
            parts[path] = Data((PackagePath.declaration + xml).utf8)
            contentTypes.setOverride(contentType, for: path)
            if !mainRelationships.contains(where: { $0.type == type }) {
                mainRelationships.append(Relationship(
                    id: Relationship.unusedID(in: mainRelationships), type: type,
                    target: PackagePath.relativeTarget(to: path, from: mainPart)
                ))
            }
        }
        if !commentAuthors.isEmpty {
            write({ CommentXML.legacyAuthorsXML(commentAuthors, existing: $0) }, type: OOXML.RelationshipType.commentAuthors,
                  contentType: CommentXML.legacyAuthorsContentType, name: "ppt/commentAuthors.xml")
        }
        if !modernCommentAuthors.isEmpty {
            write({ CommentXML.modernAuthorsXML(modernCommentAuthors, existing: $0) }, type: OOXML.RelationshipType.authors,
                  contentType: CommentXML.modernAuthorsContentType, name: "ppt/authors.xml")
        }
    }

    // MARK: - Notes

    private mutating func writeNotes(for slide: inout Slide, slidePath: String) throws {
        let paragraphs = slide.notes.components(separatedBy: "\n").map { line in
            Paragraph(runs: line.isEmpty ? [] : [TextRun(text: line)])
        }
        var writer = ShapeWriter(partPath: "", namespaces: [:], relationships: [])
        let paragraphXML = paragraphs.map { writer.paragraphXML($0) }.joined()

        if let notesPath = slide.notesPart, let data = parts[notesPath],
           let root = try? XMLLite.parse(data),
           let tree = root.firstChild(named: "cSld")?.firstChild(named: "spTree") {
            let body = tree.children(named: "sp").first {
                $0.firstChild(named: "nvSpPr")?.firstChild(named: "nvPr")?.firstChild(named: "ph")?.attribute("type") == "body"
            }
            if let body, let text = body.firstChild(named: "txBody") {
                try patchNotes(text, lines: slide.notes.components(separatedBy: "\n"), notesPath: notesPath)
            } else if let body {
                if let wrapper = XMLLite.fragment("<p:txBody><a:bodyPr/><a:lstStyle/>\(paragraphXML)</p:txBody>", namespaces: OOXML.namespaces) {
                    let before = body.children.firstIndex { $0.name == "extLst" } ?? body.children.count
                    body.insertChild(wrapper, at: before)
                }
            } else if let shape = XMLLite.fragment(SlideSkeleton.notesBody(paragraphXML, id: 99), namespaces: OOXML.namespaces) {
                tree.insertChild(shape, at: tree.children.count)
            }
            guard let xml = XMLLite.serialize(root) else { throw PresentationWriteError.unwritablePart(notesPath) }
            parts[notesPath] = Data((PackagePath.declaration + xml).utf8)
            return
        }

        guard !slide.notes.isEmpty else { return }
        let masterPath = notesMasterPath()
        let notesPath = PackagePath.unused(prefix: "ppt/notesSlides/notesSlide", suffix: ".xml", taken: Set(parts.keys))
        parts[notesPath] = Data((PackagePath.declaration + SlideSkeleton.notes(paragraphXML)).utf8)
        parts[PackagePath.relationships(of: notesPath)] = Relationship.xml([
            Relationship(id: "rId1", type: OOXML.RelationshipType.notesMaster,
                         target: PackagePath.relativeTarget(to: masterPath, from: notesPath)),
            Relationship(id: "rId2", type: OOXML.RelationshipType.slide,
                         target: PackagePath.relativeTarget(to: slidePath, from: notesPath)),
        ])
        contentTypes.setOverride(OOXML.ContentType.notesSlide, for: notesPath)
        slide.relationships.append(Relationship(
            id: Relationship.unusedID(in: slide.relationships), type: OOXML.RelationshipType.notesSlide,
            target: PackagePath.relativeTarget(to: notesPath, from: slidePath)
        ))
        slide.notesPart = notesPath
    }

    /// Rewrites only the notes paragraphs whose text changed, so the others
    /// keep their bullets, colours and links exactly as the file had them.
    private mutating func patchNotes(_ text: XMLElement, lines: [String], notesPath: String) throws {
        let relationshipsPath = PackagePath.relationships(of: notesPath)
        let relationships = Relationship.parse(parts[relationshipsPath])
        let namespaces = PPTXReader.namespacesInScope(of: text)
        let parser = ShapeParser(partPath: notesPath, relationships: relationships, namespaces: namespaces,
                                 parts: [:], capturesSource: true)
        let elements = text.children(named: "p")
        let old = parser.textBody(text).paragraphs
        var writer = ShapeWriter(partPath: notesPath, namespaces: namespaces, relationships: relationships)
        let paragraphs: [XMLElement] = lines.enumerated().compactMap { index, line in
            if old.indices.contains(index), old[index].plainText == line { return elements[index] }
            let template = old.isEmpty ? Paragraph(runs: []) : old[min(index, old.count - 1)]
            return XMLLite.fragment(writer.paragraphXML(template.replacingText(line)), namespaces: writer.fragmentNamespaces)
        }
        let position = elements.first.flatMap { first in text.children.firstIndex { $0 === first } }
            ?? (text.children.firstIndex { $0.name == "extLst" } ?? text.children.count)
        for element in elements { text.removeChild(element) }
        for (offset, element) in paragraphs.enumerated() { text.insertChild(element, at: position + offset) }
        if writer.relationships != relationships {
            parts[relationshipsPath] = Relationship.xml(writer.relationships)
        }
    }

    /// The presentation's notes master, made if it has none: notes pages
    /// cannot exist without one.
    private mutating func notesMasterPath() -> String {
        if let existing = presentation.resources.notesMasterPath ?? mainRelationships
            .first(where: { $0.type == OOXML.RelationshipType.notesMaster })
            .map({ PackagePath.resolve($0.target, from: mainPart) }) {
            return existing
        }
        let taken = Set(parts.keys)
        let masterPath = PackagePath.unused(prefix: "ppt/notesMasters/notesMaster", suffix: ".xml", taken: taken)
        let themePath = PackagePath.unused(prefix: "ppt/theme/theme", suffix: ".xml", taken: taken)
        // The notes master gets a theme of its own: a copy of the slides'.
        let slideTheme = presentation.resources.masters.values.first.flatMap { master in
            Relationship.parse(parts[PackagePath.relationships(of: master.path)])
                .first { $0.type == OOXML.RelationshipType.theme }
                .flatMap { parts[PackagePath.resolve($0.target, from: master.path)] }
        }
        parts[themePath] = slideTheme ?? Data(PresentationTemplate.parts()["ppt/theme/theme1.xml"] ?? Data())
        contentTypes.setOverride(OOXML.ContentType.theme, for: themePath)
        parts[masterPath] = Data((PackagePath.declaration + SlideSkeleton.notesMaster).utf8)
        parts[PackagePath.relationships(of: masterPath)] = Relationship.xml([
            Relationship(id: "rId1", type: OOXML.RelationshipType.theme,
                         target: PackagePath.relativeTarget(to: themePath, from: masterPath)),
        ])
        contentTypes.setOverride(OOXML.ContentType.notesMaster, for: masterPath)
        let id = Relationship.unusedID(in: mainRelationships)
        mainRelationships.append(Relationship(
            id: id, type: OOXML.RelationshipType.notesMaster,
            target: PackagePath.relativeTarget(to: masterPath, from: mainPart)
        ))
        createdNotesMasterRelationship = id
        return masterPath
    }

    // MARK: - Presentation part

    private mutating func writePresentationPart() throws {
        guard let data = parts[mainPart], let root = try? XMLLite.parse(data) else {
            throw PresentationWriteError.unwritablePart(mainPart)
        }
        let scope = PPTXReader.namespacesInScope(of: root)
        let namespaces = OOXML.namespaces.merging(scope.filter { !$0.key.isEmpty }) { _, inScope in inScope }
        func insert(_ xml: String, into parent: XMLElement, at index: Int) {
            if let element = XMLLite.fragment(xml, namespaces: namespaces) {
                parent.insertChild(element, at: index)
            }
        }

        if presentation.isStructureModified || presentation.areSectionsModified,
           let list = root.firstChild(named: "sldIdLst") ?? {
            let created = XMLLite.fragment("<p:sldIdLst/>", namespaces: namespaces)
            let after = root.children.lastIndex { ["sldMasterIdLst", "notesMasterIdLst", "handoutMasterIdLst"].contains($0.name) }
            if let created { root.insertChild(created, at: (after ?? 0) + 1) }
            return created
        }() {
            var listIDs: [String: Int] = [:]
            for entry in list.children(named: "sldId") {
                if let relationship = entry.relationshipID, let id = entry.unprefixedID.flatMap(Int.init) {
                    listIDs[relationship] = id
                }
            }
            for entry in list.children { list.removeChild(entry) }
            var nextID = max(256, (listIDs.values.max() ?? 255) + 1)
            var keptIDs: Set<Int> = []
            var numbers: [Slide.ID: Int] = [:]
            for slide in slides {
                guard let path = slide.partName, let relationship = mainRelationships.first(where: {
                    $0.type == OOXML.RelationshipType.slide && PackagePath.resolve($0.target, from: mainPart) == path
                }) else { continue }
                let id = listIDs[relationship.id] ?? {
                    defer { nextID += 1 }
                    return nextID
                }()
                keptIDs.insert(id)
                numbers[slide.id] = id
                insert("<p:sldId id=\"\(id)\" r:id=\"\(relationship.id)\"/>", into: list, at: list.children.count)
            }
            pruneSlideReferences(in: root, keeping: keptIDs)
            writeSections(into: root, numbers: numbers)
        }

        if presentation.isStructureModified || presentation.areCustomShowsModified {
            writeCustomShows(in: root, namespaces: namespaces)
        }

        if let notesMaster = createdNotesMasterRelationship, root.firstChild(named: "notesMasterIdLst") == nil {
            let after = root.children.firstIndex { $0.name == "sldMasterIdLst" } ?? -1
            insert(
                "<p:notesMasterIdLst><p:notesMasterId r:id=\"\(notesMaster)\"/></p:notesMasterIdLst>",
                into: root, at: after + 1
            )
        }

        guard let xml = XMLLite.serialize(root) else { throw PresentationWriteError.unwritablePart(mainPart) }
        parts[mainPart] = Data((PackagePath.declaration + xml).utf8)
    }

    /// `p:custShowLst`, from the custom shows as they are now. A show keeps
    /// whatever else its element held.
    private func writeCustomShows(in root: XMLElement, namespaces: [String: String]) {
        let existing = root.firstChild(named: "custShowLst")
        let elements = Dictionary(
            (existing?.children(named: "custShow") ?? []).compactMap { show in show.attribute("id").map { ($0, show) } }
        ) { first, _ in first }
        if let existing { root.removeChild(existing) }
        guard !presentation.customShows.isEmpty,
              let list = XMLLite.fragment("<p:custShowLst/>", namespaces: namespaces) else { return }
        let mainPart = mainPart
        for show in presentation.customShows {
            let entries = show.slideIDs.compactMap { id -> String? in
                guard let path = slides.first(where: { $0.id == id })?.partName, let relationship = mainRelationships.first(where: {
                    $0.type == OOXML.RelationshipType.slide && PackagePath.resolve($0.target, from: mainPart) == path
                }) else { return nil }
                return "<p:sld r:id=\"\(relationship.id)\"/>"
            }
            let fresh = "<p:custShow name=\"\(XMLLite.escape(show.name))\" id=\"\(show.id)\"><p:sldLst>\(entries.joined())</p:sldLst></p:custShow>"
            guard let created = XMLLite.fragment(fresh, namespaces: namespaces) else { continue }
            if let kept = elements[String(show.id)] {
                kept.setAttribute("name", show.name)
                if let slideList = kept.firstChild(named: "sldLst") { kept.removeChild(slideList) }
                if let slideList = created.firstChild(named: "sldLst") { kept.insertChild(slideList, at: 0) }
                list.insertChild(kept, at: list.children.count)
            } else {
                list.insertChild(created, at: list.children.count)
            }
        }
        // After the slide list, sizes, tags and fonts; before the rest.
        let after = root.children.lastIndex {
            ["sldMasterIdLst", "notesMasterIdLst", "handoutMasterIdLst", "sldIdLst", "sldSz", "notesSz", "smartTags", "embeddedFontLst"]
                .contains($0.name)
        }
        root.insertChild(list, at: (after ?? -1) + 1)
    }

    /// Custom shows list slides too. Entries for slides that are gone are dropped.
    private func pruneSlideReferences(in root: XMLElement, keeping keptIDs: Set<Int>) {
        let livingRelationships = Set(mainRelationships.map(\.id))
        for show in root.firstChild(named: "custShowLst")?.children(named: "custShow") ?? [] {
            guard let list = show.firstChild(named: "sldLst") else { continue }
            for entry in list.children where !livingRelationships.contains(entry.relationshipID ?? "") {
                list.removeChild(entry)
            }
        }
    }

    static let sectionsExtension = "{521415D9-36F7-43E2-AB2F-B90AF26B5E84}"
    static let sectionsNamespace = "http://schemas.microsoft.com/office/powerpoint/2010/main"

    /// `p14:sectionLst`, in the presentation's extensions, in place of the
    /// one read; removed when there are no sections. Sections name slides by
    /// their `p:sldId` number.
    private func writeSections(into root: XMLElement, numbers: [Slide.ID: Int]) {
        var settled = presentation
        settled.slides = slides
        settled.settleSections()
        let existing = root.firstChild(named: "extLst")
        let old = existing?.children.first { $0.firstChild(named: "sectionLst") != nil }
        let index = old.flatMap { item in existing?.children.firstIndex { $0 === item } } ?? 0
        if let old { existing?.removeChild(old) }
        if settled.sections.isEmpty {
            if let existing, existing.children.isEmpty { root.removeChild(existing) }
            return
        }
        let sections = settled.sections.map { section in
            let entries = section.slideIDs.compactMap { numbers[$0] }.map { "<p14:sldId id=\"\($0)\"/>" }.joined()
            return "<p14:section name=\"\(XMLLite.escape(section.name))\" id=\"\(XMLLite.escape(section.id))\">"
                + "<p14:sldIdLst>\(entries)</p14:sldIdLst></p14:section>"
        }.joined()
        let xml = "<p:ext uri=\"\(Self.sectionsExtension)\"><p14:sectionLst>\(sections)</p14:sectionLst></p:ext>"
        guard let item = XMLLite.fragment(xml, namespaces: ["p": OOXML.presentationML, "p14": Self.sectionsNamespace])
        else { return }
        let extensions = existing ?? {
            let created = XMLLite.fragment("<p:extLst/>", namespaces: ["p": OOXML.presentationML])
            // The extensions come last.
            if let created { root.insertChild(created, at: root.children.count) }
            return created
        }()
        extensions?.insertChild(item, at: index)
    }
}

/// `[Content_Types].xml`.
private struct ContentTypes {
    var defaults: [(extension: String, type: String)] = []
    var overrides: [String: String] = [:]

    init(data: Data?) {
        guard let data, let root = try? XMLLite.parse(data) else { return }
        defaults = root.children(named: "Default").compactMap { element in
            guard let ext = element.attribute("Extension"), let type = element.attribute("ContentType") else { return nil }
            return (ext, type)
        }
        for element in root.children(named: "Override") {
            if let part = element.attribute("PartName"), let type = element.attribute("ContentType") {
                overrides[part] = type
            }
        }
    }

    mutating func setOverride(_ type: String, for path: String) {
        overrides["/" + path] = type
    }

    mutating func removeOverride(for path: String) {
        overrides["/" + path] = nil
    }

    mutating func ensureDefault(for path: String) {
        let ext = (path as NSString).pathExtension.lowercased()
        guard !ext.isEmpty, !defaults.contains(where: { $0.extension.lowercased() == ext }) else { return }
        let type = switch ext {
        case "png": "image/png"
        case "jpg", "jpeg": "image/jpeg"
        case "gif": "image/gif"
        case "xml": "application/xml"
        case "rels": "application/vnd.openxmlformats-package.relationships+xml"
        case "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        case "mp4", "m4v": "video/mp4"
        case "mov": "video/quicktime"
        case "m4a": "audio/mp4"
        case "mp3": "audio/mpeg"
        case "wav": "audio/wav"
        default: "application/octet-stream"
        }
        defaults.append((ext, type))
    }

    var data: Data {
        let defaultEntries = defaults.map {
            "<Default Extension=\"\(XMLLite.escape($0.extension))\" ContentType=\"\(XMLLite.escape($0.type))\"/>"
        }
        let overrideEntries = overrides.sorted { $0.key < $1.key }.map {
            "<Override PartName=\"\(XMLLite.escape($0.key))\" ContentType=\"\(XMLLite.escape($0.value))\"/>"
        }
        return Data((PackagePath.declaration + "<Types xmlns=\"\(OOXML.contentTypesNS)\">"
            + defaultEntries.joined() + overrideEntries.joined() + "</Types>").utf8)
    }
}

/// XML for parts Dazzle makes from nothing.
public enum SlideSkeleton {
    private static let namespaces = OOXML.namespaces.sorted { $0.key < $1.key }
        .map { "xmlns:\($0.key)=\"\($0.value)\"" }.joined(separator: " ")

    static let groupProperties = """
        <p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm>\
        <a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>
        """

    public static let slide = """
        <p:sld \(namespaces)><p:cSld><p:spTree>\(groupProperties)</p:spTree></p:cSld>\
        <p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>
        """

    /// A layout with nothing on it yet.
    public static func layout(name: String) -> String {
        """
        <p:sldLayout \(namespaces) preserve="1" userDrawn="1"><p:cSld name="\(XMLLite.escape(name))"><p:spTree>\(groupProperties)\
        </p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>
        """
    }

    public static func notesBody(_ paragraphs: String, id: Int) -> String {
        """
        <p:sp><p:nvSpPr><p:cNvPr id="\(id)" name="Notes Placeholder \(id - 1)"/><p:cNvSpPr><a:spLocks noGrp="1"/>\
        </p:cNvSpPr><p:nvPr><p:ph type="body" idx="1"/></p:nvPr></p:nvSpPr><p:spPr/><p:txBody><a:bodyPr/>\
        <a:lstStyle/>\(paragraphs)</p:txBody></p:sp>
        """
    }

    public static func notes(_ paragraphs: String) -> String {
        """
        <p:notes \(namespaces)><p:cSld><p:spTree>\(groupProperties)\
        <p:sp><p:nvSpPr><p:cNvPr id="2" name="Slide Image Placeholder 1"/><p:cNvSpPr><a:spLocks noGrp="1" \
        noRot="1" noChangeAspect="1"/></p:cNvSpPr><p:nvPr><p:ph type="sldImg"/></p:nvPr></p:nvSpPr><p:spPr/></p:sp>\
        \(notesBody(paragraphs, id: 3))</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:notes>
        """
    }

    public static let notesMaster = """
        <p:notesMaster \(namespaces)><p:cSld><p:bg><p:bgRef idx="1001"><a:schemeClr val="bg1"/></p:bgRef></p:bg>\
        <p:spTree>\(groupProperties)\
        <p:sp><p:nvSpPr><p:cNvPr id="2" name="Slide Image Placeholder 1"/><p:cNvSpPr><a:spLocks noGrp="1" \
        noRot="1" noChangeAspect="1"/></p:cNvSpPr><p:nvPr><p:ph type="sldImg" idx="2"/></p:nvPr></p:nvSpPr>\
        <p:spPr><a:xfrm><a:off x="685800" y="1143000"/><a:ext cx="5486400" cy="3086100"/></a:xfrm>\
        <a:prstGeom prst="rect"><a:avLst/></a:prstGeom><a:noFill/><a:ln w="12700"><a:solidFill>\
        <a:prstClr val="black"/></a:solidFill></a:ln></p:spPr></p:sp>\
        <p:sp><p:nvSpPr><p:cNvPr id="3" name="Notes Placeholder 2"/><p:cNvSpPr><a:spLocks noGrp="1"/></p:cNvSpPr>\
        <p:nvPr><p:ph type="body" sz="quarter" idx="3"/></p:nvPr></p:nvSpPr><p:spPr><a:xfrm>\
        <a:off x="685800" y="4400550"/><a:ext cx="5486400" cy="3600450"/></a:xfrm><a:prstGeom prst="rect">\
        <a:avLst/></a:prstGeom></p:spPr><p:txBody><a:bodyPr vert="horz" lIns="91440" tIns="45720" rIns="91440" \
        bIns="45720" rtlCol="0"/><a:lstStyle/><a:p><a:endParaRPr lang="en-US"/></a:p></p:txBody></p:sp>\
        </p:spTree></p:cSld><p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" \
        accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" \
        folHlink="folHlink"/><p:notesStyle><a:lvl1pPr marL="0" algn="l" defTabSz="914400" rtl="0" eaLnBrk="1" \
        latinLnBrk="0" hangingPunct="1"><a:defRPr sz="1200" kern="1200"><a:solidFill><a:schemeClr val="tx1"/>\
        </a:solidFill><a:latin typeface="+mn-lt"/><a:ea typeface="+mn-ea"/><a:cs typeface="+mn-cs"/></a:defRPr>\
        </a:lvl1pPr></p:notesStyle></p:notesMaster>
        """
}
