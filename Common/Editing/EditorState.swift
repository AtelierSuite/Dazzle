import DazzleEngine
import Foundation
import Observation

/// The bottom-sheet panels the editor can raise.
enum EditorPanel: String, Identifiable, Hashable {
    case text
    case format
    case notes
    case export
    case find
    case chart
    case comments
    case headerFooter
    case theme
    case animations
    case properties

    var id: String { rawValue }

    var title: String {
        switch self {
        case .find: String(localized: "Panel.Find.Title")
        case .chart: String(localized: "Panel.Chart.Title")
        case .comments: String(localized: "Panel.Comments.Title")
        case .headerFooter: String(localized: "Panel.HeaderFooter.Title")
        case .theme: String(localized: "Panel.Theme.Title")
        case .animations: String(localized: "Panel.Animations.Title")
        case .properties: String(localized: "Panel.Properties.Title")
        case .text: String(localized: "Panel.Text.Title")
        case .format: String(localized: "Panel.Format.Title")
        case .notes: String(localized: "Panel.Notes.Title")
        case .export: String(localized: "Panel.Export.Title")
        }
    }
}

/// Everything about the editing session that isn't part of the document
/// itself, and every change the editor makes to the document.
@MainActor
@Observable
final class EditorState {
    var selectedSlideID: Slide.ID? {
        didSet { if oldValue != selectedSlideID { additionalSlides.removeAll() } }
    }
    private(set) var additionalSlides: Set<Slide.ID> = []

    func selectSlides(_ ids: Set<Slide.ID>, primary: Slide.ID) {
        selectSlide(primary)
        selectedShapeID = nil
        additionalSlides = ids.subtracting([primary])
    }

    func slideIDs(for id: Slide.ID, in presentation: Presentation) -> [Slide.ID] {
        guard !presentation.isInMasterView, !additionalSlides.isEmpty,
              id == selectedSlideID || additionalSlides.contains(id) else { return [id] }
        return presentation.slides.compactMap { $0.id == selectedSlideID || additionalSlides.contains($0.id) ? $0.id : nil }
    }

    func duplicateSlides(at id: Slide.ID, in presentation: inout Presentation) {
        for item in slideIDs(for: id, in: presentation).reversed() { duplicateSlide(item, in: &presentation) }
    }

    func deleteSlides(at id: Slide.ID, in presentation: inout Presentation) {
        let ids = slideIDs(for: id, in: presentation)
        guard ids.count < presentation.slides.count else { return }
        for item in ids { deleteSlide(item, in: &presentation) }
        additionalSlides.removeAll()
    }

    func toggleSlidesHidden(at id: Slide.ID, in presentation: inout Presentation) {
        guard let index = presentation.index(of: id) else { return }
        let hidden = presentation.slides[index].isHidden
        for item in slideIDs(for: id, in: presentation) {
            if let i = presentation.index(of: item), presentation.slides[i].isHidden == hidden { toggleHidden(item, in: &presentation) }
        }
    }

    func canStepSlides(at id: Slide.ID, forward: Bool, in presentation: Presentation) -> Bool {
        guard !presentation.isInMasterView, presentation.index(of: id) != nil else { return false }
        let edge = forward ? presentation.slides.last : presentation.slides.first
        return !slideIDs(for: id, in: presentation).contains { $0 == edge?.id }
    }

    func stepSlides(at id: Slide.ID, forward: Bool, in presentation: inout Presentation) {
        guard canStepSlides(at: id, forward: forward, in: presentation) else { return }
        var ids = slideIDs(for: id, in: presentation)
        if forward { ids.reverse() }
        for item in ids {
            if let index = presentation.index(of: item) {
                moveSlide(item, to: index + (forward ? 1 : -1), in: &presentation)
            }
        }
    }

    func moveSelection(at id: Slide.ID, before gap: Int, in presentation: inout Presentation) {
        let ids = slideIDs(for: id, in: presentation)
        let moving = Set(ids)
        let preceding = presentation.slides.prefix(gap).filter { !moving.contains($0.id) }.count
        let rest = presentation.slides.filter { !moving.contains($0.id) }
        guard !presentation.isInMasterView, !rest.isEmpty else { return }
        let slides = presentation.slides.filter { moving.contains($0.id) }
        presentation.slides = rest
        presentation.slides.insert(contentsOf: slides, at: preceding)
        let neighbour = rest[min(preceding, rest.count - 1)].id
        for item in ids { presentation.placeSlide(item, inSectionOf: neighbour) }
        presentation.isStructureModified = true
        presentation.settleSections()
    }

    /// The shapes selected on the current slide, in the order they were
    /// picked. The last is the one panels act on when only one can be.
    var selectedShapeIDs: [SlideShape.ID] = []
    /// Taps add shapes to the selection, or take them out, instead of
    /// replacing it.
    var isSelectingMultiple = false
    /// The groups opened to pick their members, outermost first. Their
    /// members stand on the slide in their place while open.
    var openGroupIDs: [SlideShape.ID] = []
    /// The shape being typed into over the slide, if any.
    var editingTextShapeID: SlideShape.ID?
    /// What is selected in the text being typed, as UTF-16 offsets.
    var textSelection: NSRange?
    /// The cell picked in the selected table.
    var selectedCell: TableCellPosition?
    /// Whether the picked cell's text is being typed into.
    var isEditingCell = false
    /// The picture whose crop is being adjusted.
    var croppingShapeID: SlideShape.ID?
    var presentedPanel: EditorPanel?
    /// Freehand drawing over the slide, which becomes a picture when done.
    var isDrawing = false
    var errorMessage: String?
    var isShowingUnsupportedFeatureNotice = false
    #if canImport(CoreTransferable)
    /// What the export panel opens on.
    var exportFormat: ExportOptions.Format = .pdf
    #else
    /// How far the text being typed reaches across its lines, as the page
    /// measured it: how tall it lays out, or how wide when it runs
    /// vertically, for a shape that grows to fit its text. Where there is no
    /// text layout engine, the text is laid out by whatever shows it.
    var measuredTextExtent: Double?
    #endif
    /// When the canvas began playing the slide's animations through, while it is.
    private(set) var animationPreviewStartedAt: Date?
    @ObservationIgnored private var animationPreviewTask: Task<Void, Never>?

    // MARK: - Selection

    func selectedIndex(in presentation: Presentation) -> Int {
        presentation.index(of: selectedSlideID) ?? 0
    }

    /// The slide being edited, with any group opened to pick its members
    /// standing open.
    func selectedSlide(in presentation: Presentation) -> Slide? {
        storedSlide(in: presentation).map(opened)
    }

    /// The slide being edited, as the document holds it.
    func storedSlide(in presentation: Presentation) -> Slide? {
        guard !presentation.slides.isEmpty else { return nil }
        return presentation.slides[min(selectedIndex(in: presentation), presentation.slides.count - 1)]
    }

    /// `slide` with the open groups opened, as far as they can be.
    func opened(_ slide: Slide) -> Slide {
        openGroupIDs.reduce(slide) { $0.opening($1) ?? $0 }
    }

    /// `edited`, a change to the slide with the open groups opened, gathered
    /// back into the groups of `slide`, as the document holds it.
    func closed(_ edited: Slide, from slide: Slide) -> Slide {
        var levels = [slide]
        for id in openGroupIDs {
            guard let next = levels[levels.count - 1].opening(id) else { break }
            levels.append(next)
        }
        var result = edited
        for (level, id) in zip(levels, openGroupIDs).reversed() { result = level.closing(id, from: result) }
        return result
    }

    /// The innermost open group, where it stands on the slide.
    func openGroup(in presentation: Presentation) -> SlideShape? {
        guard let id = openGroupIDs.last, let slide = storedSlide(in: presentation) else { return nil }
        let outer = openGroupIDs.dropLast().reduce(slide) { $0.opening($1) ?? $0 }
        return outer.shapes.first { $0.id == id }
    }

    /// What a click or tap picks, given `hit`, which finds the shape under
    /// it on a slide. A group is picked whole; picked again, the member under
    /// the click is picked inside it, and the group stays open while its
    /// members are picked. With `entering` false, as for a drag, a picked
    /// group is not opened.
    func pick(
        in presentation: Presentation, entering: Bool = true, hit: (Slide) -> SlideShape?
    ) -> (shape: SlideShape?, openGroups: [SlideShape.ID]) {
        guard let stored = storedSlide(in: presentation) else { return (nil, []) }
        var groups = openGroupIDs
        while !groups.isEmpty {
            let outer = groups.dropLast().reduce(stored) { $0.opening($1) ?? $0 }
            if case .group(let contents) = outer.shapes.first(where: { $0.id == groups.last })?.kind,
               let opened = outer.opening(groups[groups.count - 1]) {
                let members = Set(contents.children.map(\.id))
                if let shape = hit(opened), members.contains(shape.id) {
                    return entering ? enter(shape, on: opened, groups: groups, hit: hit) : (shape, groups)
                }
            }
            groups.removeLast()
        }
        guard let shape = hit(stored) else { return (nil, []) }
        return entering ? enter(shape, on: stored, groups: [], hit: hit) : (shape, [])
    }

    /// A group alone picked already is opened on the member under the click.
    private func enter(
        _ shape: SlideShape, on slide: Slide, groups: [SlideShape.ID], hit: (Slide) -> SlideShape?
    ) -> (shape: SlideShape?, openGroups: [SlideShape.ID]) {
        guard case .group(let contents) = shape.kind, selectedShapeIDs == [shape.id], shape.isEditable,
              let opened = slide.opening(shape.id), let member = hit(opened),
              contents.children.contains(where: { $0.id == member.id }) else { return (shape, groups) }
        return (member, groups + [shape.id])
    }

    /// Picks what `pick` found, opening or closing groups to reach it.
    func select(_ picked: (shape: SlideShape?, openGroups: [SlideShape.ID]), adding: Bool = false) {
        if adding {
            guard let shape = picked.shape else { return }
            if picked.openGroups != openGroupIDs {
                selectedShapeIDs = []
                openGroupIDs = picked.openGroups
            }
            toggleSelection(shape.id)
        } else {
            openGroupIDs = picked.openGroups
            selectedShapeID = picked.shape?.id
        }
    }

    /// Steps out of the innermost open group, picking it whole.
    func closeGroup() {
        guard let id = openGroupIDs.popLast() else { return }
        selectedShapeID = id
    }

    /// The one selected shape, or the last picked of several.
    var selectedShapeID: SlideShape.ID? {
        get { selectedShapeIDs.last }
        set {
            if newValue != selectedShapeIDs.last {
                selectedCell = nil
                isEditingCell = false
                croppingShapeID = nil
            }
            selectedShapeIDs = newValue.map { [$0] } ?? []
            if newValue == nil {
                isSelectingMultiple = false
                openGroupIDs = []
            }
            if newValue != editingTextShapeID { endEditingText() }
        }
    }

    var hasMultipleSelection: Bool { selectedShapeIDs.count > 1 }

    func isSelected(_ id: SlideShape.ID) -> Bool { selectedShapeIDs.contains(id) }

    func selectedShape(in presentation: Presentation) -> SlideShape? {
        guard let selectedShapeID else { return nil }
        return selectedSlide(in: presentation)?.shapes.first { $0.id == selectedShapeID }
    }

    /// Every selected shape, in the slide's stacking order.
    func selectedShapes(in presentation: Presentation) -> [SlideShape] {
        selectedSlide(in: presentation)?.shapes.filter { selectedShapeIDs.contains($0.id) } ?? []
    }

    /// Adds a shape to the selection, or takes it out if it is already in.
    func toggleSelection(_ id: SlideShape.ID) {
        endEditingText()
        if let index = selectedShapeIDs.firstIndex(of: id) {
            selectedShapeIDs.remove(at: index)
        } else {
            selectedShapeIDs.append(id)
        }
        if presentedPanel == .text, hasMultipleSelection { presentedPanel = nil }
    }

    func selectAllShapes(in presentation: Presentation) {
        openGroupIDs = []
        selectedShapeIDs = selectedSlide(in: presentation)?.shapes.filter { !$0.isHidden }.map(\.id) ?? []
        isSelectingMultiple = selectedShapeIDs.count > 1
        if presentedPanel == .text { presentedPanel = nil }
    }

    func selectSlide(_ id: Slide.ID?) {
        additionalSlides.removeAll()
        guard id != selectedSlideID else { return }
        selectedSlideID = id
        selectedShapeID = nil
        stopPreviewingAnimations()
        if presentedPanel == .text { presentedPanel = nil }
    }

    /// Keeps the selection pointing at something that exists, after an
    /// undo or a slide's removal.
    func reconcile(with presentation: Presentation) {
        if !additionalSlides.isEmpty { additionalSlides.formIntersection(presentation.slides.map(\.id)) }
        if presentation.index(of: selectedSlideID) == nil {
            selectedSlideID = presentation.slides.first?.id
        }
        if !openGroupIDs.isEmpty, let slide = storedSlide(in: presentation) {
            var reached = slide
            var kept: [SlideShape.ID] = []
            for id in openGroupIDs {
                guard let next = reached.opening(id) else { break }
                kept.append(id)
                reached = next
            }
            if kept != openGroupIDs { openGroupIDs = kept }
        }
        if !selectedShapeIDs.isEmpty {
            let existing = Set(selectedSlide(in: presentation)?.shapes.map(\.id) ?? [])
            let kept = selectedShapeIDs.filter(existing.contains)
            if kept != selectedShapeIDs { selectedShapeIDs = kept }
            if kept.isEmpty {
                isSelectingMultiple = false
                if presentedPanel == .text { presentedPanel = nil }
            }
        }
        if let editingTextShapeID, !selectedShapeIDs.contains(editingTextShapeID) { endEditingText() }
    }

    // MARK: - Master view

    /// Shows the masters and layouts in place of the slides, to be edited as
    /// slides are, opening on the layout the slide being edited is built on.
    func enterMasterView(in presentation: inout Presentation) {
        guard presentation.canEditMasters, !presentation.isInMasterView else { return }
        let current = selectedSlide(in: presentation)
        var entered = presentation
        entered.enterMasterView(selectedSlideID: current?.id)
        guard entered.isInMasterView else { return }
        presentedPanel = nil
        isDrawing = false
        stopPreviewingAnimations()
        presentation = entered
        selectedSlideID = nil
        selectSlide((entered.slides.first { $0.partName == current?.layoutPath } ?? entered.slides.first)?.id)
    }

    /// Goes back to the slides, which now follow what was changed.
    func leaveMasterView(in presentation: inout Presentation) {
        guard let view = presentation.masterView else { return }
        do {
            let left = try presentation.leavingMasterView()
            presentedPanel = nil
            presentation = left
            selectedSlideID = nil
            selectSlide(left.index(of: view.selectedSlideID) == nil ? left.slides.first?.id : view.selectedSlideID)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// The master a master or layout shown in master view belongs to.
    private func masterPath(of slide: Slide) -> String? {
        switch slide.role {
        case .slide: nil
        case .master: slide.partName
        case .layout(let masterPath): masterPath
        }
    }

    /// Adds a layout with a title to the master being edited, or the one
    /// the layout being edited belongs to, after that layout.
    func addLayout(in presentation: inout Presentation) {
        guard presentation.isInMasterView, let selected = selectedSlide(in: presentation),
              let masterPath = masterPath(of: selected) else { return }
        let taken = Set(presentation.slides.compactMap(\.layoutName))
        let base = String(localized: "MasterView.NewLayoutName")
        var name = base
        var number = 2
        while taken.contains(name) {
            name = "\(base) \(number)"
            number += 1
        }
        let layout = presentation.newLayout(named: name, masterPath: masterPath)
        presentation.slides.insert(layout, at: min(selectedIndex(in: presentation) + 1, presentation.slides.count))
        presentation.refreshTemplates()
        selectSlide(layout.id)
    }

    func renameLayout(_ id: Slide.ID, to name: String, in presentation: inout Presentation) {
        guard presentation.isInMasterView, let index = presentation.index(of: id), !name.trimmed.isEmpty,
              presentation.slides[index].role != .master, presentation.slides[index].layoutName != name.trimmed else { return }
        presentation.slides[index].layoutName = name.trimmed
        presentation.slides[index].isModified = true
    }

    /// Whether a layout can be deleted: no slide is built on it, and its
    /// master keeps at least one.
    func canDeleteLayout(_ id: Slide.ID, in presentation: Presentation) -> Bool {
        guard presentation.isInMasterView, let index = presentation.index(of: id),
              case .layout(let masterPath) = presentation.slides[index].role else { return false }
        return presentation.slideCount(usingLayoutAt: presentation.slides[index].partName) == 0
            && presentation.slides.filter { $0.role == .layout(masterPath: masterPath) }.count > 1
    }

    // MARK: - Slides

    func addSlide(using layout: SlideLayout, in presentation: inout Presentation) {
        guard !presentation.isInMasterView else { return }
        var slide = Slide(layoutPath: layout.path)
        slide.relationships = [Relationship(
            id: "rId1", type: OOXML.RelationshipType.slideLayout,
            target: "../slideLayouts/" + (layout.path as NSString).lastPathComponent
        )]
        // A new slide starts with the layout's placeholders, empty.
        var nextID = 2
        for template in layout.shapes {
            guard let placeholder = template.placeholder, !placeholder.isFurniture else { continue }
            var shape = SlideShape(shapeID: nextID, name: template.name, kind: .shape, frame: template.frame, hasOwnFrame: false)
            shape.placeholder = placeholder
            shape.text = TextBody(paragraphs: [Paragraph(runs: [])])
            slide.shapes.append(shape)
            nextID += 1
        }
        slide.isModified = true
        let index = min(selectedIndex(in: presentation) + 1, presentation.slides.count)
        presentation.slides.insert(slide, at: index)
        presentation.isStructureModified = true
        presentation.settleSections()
        selectSlide(slide.id)
    }

    /// Moves the selected slide onto another layout, keeping its own shapes:
    /// placeholders the new layout has stay placeholders and take its places.
    func setLayout(_ path: String, in presentation: inout Presentation) {
        let index = selectedIndex(in: presentation)
        guard presentation.slides.indices.contains(index), let layout = presentation.resources.layouts[path] else { return }
        var slide = presentation.slides[index]
        guard slide.layoutPath != path, slide.canEditShapes else { return }
        let part = slide.partName ?? PartImporter.newSlidePart
        slide.layoutPath = path
        for relationship in slide.relationships.indices where slide.relationships[relationship].type == OOXML.RelationshipType.slideLayout {
            slide.relationships[relationship].target = PackagePath.relativeTarget(to: path, from: part)
        }
        for shape in slide.shapes.indices {
            guard let placeholder = slide.shapes[shape].placeholder else { continue }
            if let template = layout.shapes.inheritedPlaceholder(for: placeholder) {
                if !slide.shapes[shape].hasOwnFrame { slide.shapes[shape].frame = template.frame }
            } else {
                // Its place is gone; it keeps where it was as an ordinary shape.
                slide.shapes[shape].hasOwnFrame = true
                slide.shapes[shape].edits.formUnion([.transform])
            }
        }
        // Empty placeholders the new layout has and the slide doesn't come along, as a new slide's do.
        var nextID = slide.nextShapeID
        for template in layout.shapes {
            guard let placeholder = template.placeholder, !placeholder.isFurniture,
                  !slide.shapes.contains(where: { $0.placeholder.map { placeholder.matches($0, byIndex: false) } ?? false }) else { continue }
            var shape = SlideShape(shapeID: nextID, name: template.name, kind: .shape, frame: template.frame, hasOwnFrame: false)
            shape.placeholder = placeholder
            slide.shapes.append(shape)
            nextID += 1
        }
        slide.isModified = true
        presentation.slides[index] = slide
    }

    func duplicateSlide(_ id: Slide.ID, in presentation: inout Presentation) {
        guard let index = presentation.index(of: id) else { return }
        if presentation.isInMasterView {
            // A layout's copy is another layout of the same master; masters stay as they are.
            let original = presentation.slides[index]
            guard original.role != .master else { return }
            var copy = Slide(layoutPath: "", relationships: original.relationships, shapes: original.shapes.map(SlideShape.init(copying:)))
            copy.role = original.role
            copy.sourcePart = original.sourcePart
            copy.background = original.background
            copy.isBackgroundModified = original.isBackgroundModified
            copy.showsMasterShapes = original.showsMasterShapes
            copy.canEditShapes = original.canEditShapes
            copy.layoutName = String(localized: "MasterView.CopyName").replacingOccurrences(of: "%@", with: original.layoutName ?? "")
            copy.isModified = true
            presentation.slides.insert(copy, at: index + 1)
            presentation.refreshTemplates()
            return selectSlide(copy.id)
        }
        let copy = presentation.slides[index].duplicated()
        presentation.slides.insert(copy, at: index + 1)
        presentation.isStructureModified = true
        presentation.settleSections()
        selectSlide(copy.id)
    }

    func deleteSlide(_ id: Slide.ID, in presentation: inout Presentation) {
        // A presentation always keeps at least one slide.
        guard presentation.slides.count > 1, let index = presentation.index(of: id) else { return }
        if presentation.isInMasterView {
            guard canDeleteLayout(id, in: presentation) else { return }
        } else {
            presentation.isStructureModified = true
        }
        presentation.slides.remove(at: index)
        presentation.refreshTemplates()
        presentation.settleSections()
        if selectedSlideID == id {
            selectSlide(presentation.slides[min(index, presentation.slides.count - 1)].id)
        }
    }

    func moveSlide(_ id: Slide.ID, to destination: Int, in presentation: inout Presentation) {
        // Masters and layouts keep the order they are listed in.
        guard !presentation.isInMasterView, let index = presentation.index(of: id) else { return }
        let target = min(max(destination, 0), presentation.slides.count - 1)
        guard target != index else { return }
        let slide = presentation.slides.remove(at: index)
        presentation.slides.insert(slide, at: target)
        presentation.isStructureModified = true
        // It joins the section of the slide it took the place of.
        let neighbour = target > index ? target - 1 : target + 1
        if presentation.slides.indices.contains(neighbour) {
            presentation.placeSlide(id, inSectionOf: presentation.slides[neighbour].id)
        }
        presentation.settleSections()
    }

    // MARK: - Sections

    /// Starts a section at the selected slide.
    @discardableResult
    func addSection(in presentation: inout Presentation) -> SlideSection.ID? {
        guard !presentation.isInMasterView, let slide = selectedSlide(in: presentation) else { return nil }
        return presentation.addSection(at: slide.id)
    }

    func renameSection(_ id: SlideSection.ID, to name: String, in presentation: inout Presentation) {
        guard !presentation.isInMasterView else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        presentation.renameSection(id, to: trimmed.isEmpty ? SlideSection.untitledName : trimmed)
    }

    func removeSection(_ id: SlideSection.ID, in presentation: inout Presentation) {
        guard !presentation.isInMasterView else { return }
        presentation.removeSection(id)
    }

    func removeAllSections(in presentation: inout Presentation) {
        guard !presentation.isInMasterView else { return }
        presentation.removeAllSections()
    }

    func moveSection(_ id: SlideSection.ID, to destination: Int, in presentation: inout Presentation) {
        guard !presentation.isInMasterView else { return }
        presentation.moveSection(id, to: destination)
    }

    func moveSlides(_ ids: [Slide.ID], toSection sectionID: SlideSection.ID, in presentation: inout Presentation) {
        guard !presentation.isInMasterView else { return }
        presentation.moveSlides(ids, toSection: sectionID)
    }

    func toggleHidden(_ id: Slide.ID, in presentation: inout Presentation) {
        guard !presentation.isInMasterView, let index = presentation.index(of: id) else { return }
        presentation.slides[index].isHidden.toggle()
        presentation.slides[index].isModified = true
    }

    func setNotes(_ notes: String, in presentation: inout Presentation) {
        let index = selectedIndex(in: presentation)
        guard presentation.slides.indices.contains(index), presentation.slides[index].notes != notes else { return }
        presentation.slides[index].notes = notes
        presentation.slides[index].areNotesModified = true
    }

    /// Changes the slide size, scaling everything on the slides, layouts
    /// and masters to suit.
    func setSlideSize(
        _ preset: SlideSizeConverter.Preset, scaling: SlideSizeConverter.Scaling, in presentation: inout Presentation
    ) {
        let index = selectedIndex(in: presentation)
        do {
            let converted = try SlideSizeConverter.convert(presentation, to: preset, scaling: scaling)
            presentation = converted
            selectedSlideID = nil
            selectSlide(converted.slides[min(index, converted.slides.count - 1)].id)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Comments

    /// Changes the selected slide's comments.
    private func updateComments(in presentation: inout Presentation, _ change: (inout [SlideComment]) -> Void) {
        let index = selectedIndex(in: presentation)
        guard presentation.slides.indices.contains(index) else { return }
        change(&presentation.slides[index].comments)
        presentation.slides[index].areCommentsModified = true
    }

    /// Starts a thread on the slide being edited. It is written the way the
    /// slide's other comments are, or if it has none, the way every app reads.
    func addComment(_ text: String, author: String, at position: CGPoint? = nil, in presentation: inout Presentation) {
        guard let slide = selectedSlide(in: presentation), !text.trimmed.isEmpty else { return }
        let format: SlideComment.Format = slide.comments.contains { $0.format == .modern && $0.source != nil } ? .modern : .legacy
        let place = position ?? CGPoint(x: 12 + CGFloat(slide.comments.count) * 18, y: 12)
        let comment = SlideComment(
            id: format == .modern ? CommentXML.newID() : UUID().uuidString, author: author,
            initials: Self.initials(of: author), date: Date(), text: text.trimmed, position: place, format: format
        )
        updateComments(in: &presentation) { $0.append(comment) }
    }

    func reply(to threadID: String, with text: String, author: String, in presentation: inout Presentation) {
        guard !text.trimmed.isEmpty else { return }
        updateComments(in: &presentation) { comments in
            guard let index = comments.firstIndex(where: { $0.id == threadID }) else { return }
            comments[index].replies.append(SlideComment(
                id: comments[index].format == .modern ? CommentXML.newID() : UUID().uuidString, author: author,
                initials: Self.initials(of: author), date: Date(), text: text.trimmed, format: comments[index].format
            ))
        }
    }

    /// Deletes a thread, or with `replyID`, one reply in it.
    func deleteComment(_ threadID: String, replyID: String? = nil, in presentation: inout Presentation) {
        updateComments(in: &presentation) { comments in
            guard let index = comments.firstIndex(where: { $0.id == threadID }) else { return }
            if let replyID {
                comments[index].replies.removeAll { $0.id == replyID }
            } else {
                comments.remove(at: index)
            }
        }
    }

    func setCommentResolved(_ threadID: String, _ isResolved: Bool, in presentation: inout Presentation) {
        updateComments(in: &presentation) { comments in
            guard let index = comments.firstIndex(where: { $0.id == threadID }) else { return }
            comments[index].isResolved = isResolved
        }
    }

    /// Moves a thread's pin on the slide. `position` is in points.
    func moveComment(_ threadID: String, to position: CGPoint, in presentation: inout Presentation) {
        updateComments(in: &presentation) { comments in
            guard let index = comments.firstIndex(where: { $0.id == threadID }) else { return }
            comments[index].position = position
        }
    }

    /// "Ada Lovelace" → "AL".
    static func initials(of name: String) -> String {
        let words = name.split(whereSeparator: \.isWhitespace)
        let letters = words.prefix(2).compactMap(\.first).map(String.init).joined()
        return letters.isEmpty ? String(name.prefix(2)) : letters.uppercased()
    }

    // MARK: - Advancing

    /// How long the slide stays before the show moves on by itself, or
    /// with `nil`, until tapped. Applied to every slide with `toAll`.
    func applyTimings(_ timings: [Slide.ID: Double], in presentation: inout Presentation) {
        var changed = false
        for index in presentation.slides.indices {
            guard let seconds = timings[presentation.slides[index].id], seconds.isFinite else { continue }
            presentation.slides[index].autoAdvanceAfter = min(max(seconds, 0.1), 86_400)
            presentation.slides[index].isTransitionModified = true
            presentation.slides[index].isModified = true
            changed = true
        }
        if changed { updateShowSettings(in: &presentation) { $0.usesTimings = true } }
    }

    func setAutoAdvance(_ seconds: Double?, toAll: Bool = false, in presentation: inout Presentation) {
        updateTransitions(toAll: toAll, in: &presentation) { $0.autoAdvanceAfter = seconds }
    }

    func setAdvancesOnClick(_ isOn: Bool, toAll: Bool = false, in presentation: inout Presentation) {
        updateTransitions(toAll: toAll, in: &presentation) { $0.advancesOnClick = isOn }
    }

    /// How the show moves onto the slide; `nil` for straight on. Applied to
    /// every slide with `toAll`.
    func setTransition(_ transition: SlideTransition?, toAll: Bool = false, in presentation: inout Presentation) {
        var updated = transition
        if case .preset(let old) = selectedSlide(in: presentation)?.transition?.effect,
           case .preset(var preset) = updated?.effect, old.kind == preset.kind {
            if preset.kind == .prism { preset.separatesContent = old.separatesContent }
            if preset.kind == .glitter { preset.isAlternatePattern = old.isAlternatePattern }
            updated?.effect = .preset(preset)
        }
        updateTransitions(toAll: toAll, in: &presentation) { slide in
            slide.transition = updated
            slide.isTransitionEffectModified = true
        }
    }

    private func updateTransitions(toAll: Bool, in presentation: inout Presentation, _ change: (inout Slide) -> Void) {
        let indices = toAll ? Array(presentation.slides.indices) : [selectedIndex(in: presentation)]
        for index in indices where presentation.slides.indices.contains(index) {
            change(&presentation.slides[index])
            presentation.slides[index].isTransitionModified = true
            presentation.slides[index].isModified = true
        }
    }

    // MARK: - Animations

    /// Animates each selected shape with `effect`: the first on the next
    /// tap, the rest along with it. Returns the first new animation.
    @discardableResult
    func addAnimation(
        _ effect: ShapeAnimation.Effect, category: ShapeAnimation.Category, in presentation: inout Presentation
    ) -> ShapeAnimation.ID? {
        let shapes = selectedShapes(in: presentation).filter(\.isEditable)
        guard !shapes.isEmpty else { return nil }
        let added = shapes.enumerated().map { index, shape in
            ShapeAnimation(shapeID: shape.shapeID, category: category, effect: effect, trigger: index == 0 ? .onClick : .withPrevious)
        }
        updateAnimations(in: &presentation) { $0 += added }
        return added.first?.id
    }

    func splitTableAnimation(_ id: ShapeAnimation.ID, by selection: Int, in presentation: inout Presentation) {
        guard let slide = selectedSlide(in: presentation),
              let animation = slide.editableAnimations.first(where: { $0.id == id }),
              let shape = slide.shapes.first(where: { $0.shapeID == animation.shapeID }),
              animation.canSplitTable(shape), case .table(let table) = shape.kind else { return }
        let unit: ShapeAnimation.TableBuild.Unit
        let count: Int
        switch selection {
        case 1: (unit, count) = (.row, table.rows.count)
        case 2: (unit, count) = (.column, table.columnWidths.count)
        case 3: (unit, count) = (.cell, table.rows.reduce(0) { $0 + $1.cells.filter { !$0.isMerged }.count })
        default: return
        }
        guard count > 0 else { return }
        updateAnimations(in: &presentation) { animations in
            guard let index = animations.firstIndex(where: { $0.id == id }) else { return }
            let parts = (0..<count).map { part in
                var copy = part == 0 ? animation : ShapeAnimation(copying: animation)
                copy.source = nil
                copy.tableBuild = .init(unit, index: part)
                if part > 0 { copy.trigger = .onClick }
                return copy
            }
            animations.replaceSubrange(index...index, with: parts)
        }
    }

    /// Changes one animation. Changing what it does, rather than when it
    /// starts, means writing it anew, so what was read is let go.
    func updateAnimation(
        _ id: ShapeAnimation.ID, in presentation: inout Presentation, _ change: (inout ShapeAnimation) -> Void
    ) {
        updateAnimations(in: &presentation) { animations in
            guard let index = animations.firstIndex(where: { $0.id == id }) else { return }
            var animation = animations[index]
            change(&animation)
            if animation.effect != animations[index].effect { animation.textDelivery = nil }
            if animation.duration != animations[index].duration { animation.textDelivery?.interval = nil }
            if animation.effect != animations[index].effect || animation.duration != animations[index].duration
                || animation.textDelivery != animations[index].textDelivery {
                animation.source = nil
            }
            animations[index] = animation
        }
    }

    func setEffect(_ effect: ShapeAnimation.Effect, of id: ShapeAnimation.ID, in presentation: inout Presentation) {
        updateAnimation(id, in: &presentation) { animation in
            // Another effect starts at its own length; another edge keeps the one chosen.
            if !animation.effect.isKind(of: effect) { animation.duration = effect.defaultDuration }
            if animation.effect != effect {
                animation.scaling = nil
                animation.opacity = effect == .transparency ? ShapeAnimation.defaultOpacity : nil
                animation.rotationBehavior = nil
                animation.colorChange = nil
            }
            animation.effect = effect
        }
    }

    func deleteAnimations(_ ids: Set<ShapeAnimation.ID>, in presentation: inout Presentation) {
        updateAnimations(in: &presentation) { $0.removeAll { ids.contains($0.id) } }
    }

    func moveAnimations(from offsets: IndexSet, to destination: Int, in presentation: inout Presentation) {
        updateAnimations(in: &presentation) { $0.move(fromOffsets: offsets, toOffset: destination) }
    }

    private func updateAnimations(in presentation: inout Presentation, _ change: (inout [ShapeAnimation]) -> Void) {
        updateSlide(in: &presentation) { slide in
            let before = slide.editableAnimations
            var updated = before
            change(&updated)
            if updated != before {
                slide.editableAnimations = updated
                slide.areAnimationsModified = true
            }
        }
    }

    /// Plays the slide's animations through on the canvas, one step after another.
    func previewAnimations(in presentation: Presentation) {
        guard let slide = selectedSlide(in: presentation), !slide.editableAnimations.isEmpty else { return }
        animationPreviewTask?.cancel()
        animationPreviewStartedAt = Date()
        let duration = AnimationTimeline(animations: slide.editableAnimations).playingThroughDuration + 0.6
        guard duration.isFinite else { animationPreviewTask = nil; return }
        animationPreviewTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            self?.animationPreviewStartedAt = nil
        }
    }

    func stopPreviewingAnimations() {
        animationPreviewTask?.cancel()
        animationPreviewStartedAt = nil
    }

    func setLoopsSlideshow(_ isOn: Bool, in presentation: inout Presentation) {
        presentation.loopsSlideshow = isOn
        presentation.isShowSettingsModified = true
    }

    /// Changes how every slideshow of the presentation plays.
    func updateShowSettings(in presentation: inout Presentation, _ change: (inout SlideshowSettings) -> Void) {
        change(&presentation.showSettings)
        presentation.isShowSettingsModified = true
    }

    func setProperty(_ field: DocumentProperties.Field, to value: String, in presentation: inout Presentation) {
        guard presentation.properties[field] != value else { return }
        presentation.properties[field] = value
        presentation.arePropertiesModified = true
    }

    func setBackground(_ fill: Fill?, in presentation: inout Presentation) {
        let index = selectedIndex(in: presentation)
        guard presentation.slides.indices.contains(index) else { return }
        presentation.slides[index].background = fill.map(Background.fill)
        presentation.slides[index].isBackgroundModified = true
        presentation.slides[index].isModified = true
        presentation.refreshTemplates()
    }

    // MARK: - Shapes

    /// Changes the selected slide's shapes, marking the slide for rewriting.
    private func updateSlide(in presentation: inout Presentation, _ change: (inout Slide) -> Void) {
        let index = selectedIndex(in: presentation)
        guard presentation.slides.indices.contains(index), presentation.slides[index].canEditShapes else { return }
        let slideBefore = presentation.slides[index]
        let before = Set(slideBefore.shapes.flatMap(\.flattened).map(\.shapeID))
        if openGroupIDs.isEmpty {
            change(&presentation.slides[index])
        } else {
            // Members of an open group are changed where they stand, then gathered back.
            var edited = opened(slideBefore)
            change(&edited)
            presentation.slides[index] = closed(edited, from: slideBefore)
        }
        guard presentation.slides[index] != slideBefore else { return }
        presentation.slides[index].isModified = true
        // Connectors go with the shapes they are attached to.
        presentation.slides[index].followConnections(from: slideBefore)
        // Animations go with the shapes they animate.
        let removed = before.subtracting(presentation.slides[index].shapes.flatMap(\.flattened).map(\.shapeID))
        if !removed.isEmpty, presentation.slides[index].editableAnimations.contains(where: { removed.contains($0.shapeID) || $0.clickShapeID.map(removed.contains) == true }) {
            presentation.slides[index].editableAnimations.removeAll { removed.contains($0.shapeID) || $0.clickShapeID.map(removed.contains) == true }
            presentation.slides[index].areAnimationsModified = true
        }
        // A master's layouts follow it as it changes.
        if presentation.slides[index].role == .master { presentation.refreshTemplates() }
    }

    /// Changes one shape, noting which parts of it were changed.
    func updateShape(
        _ id: SlideShape.ID?, edits: Set<SlideShape.Edit>, in presentation: inout Presentation,
        _ change: (inout SlideShape) -> Void
    ) {
        guard let id else { return }
        updateSlide(in: &presentation) { slide in
            guard let index = slide.shapes.firstIndex(where: { $0.id == id }), slide.shapes[index].isEditable else { return }
            change(&slide.shapes[index])
            slide.shapes[index].edits.formUnion(edits)
        }
    }

    private func insert(_ shape: SlideShape, in presentation: inout Presentation) {
        updateSlide(in: &presentation) { $0.shapes.append(shape) }
        selectedShapeID = shape.id
    }

    /// A rectangle of `size` points in the middle of the slide.
    private func centered(_ size: CGSize, in presentation: Presentation) -> EMURect {
        let slide = presentation.slideSize.points
        return EMURect(points: CGRect(
            x: (slide.width - size.width) / 2, y: (slide.height - size.height) / 2,
            width: size.width, height: size.height
        ))
    }

    func selectedEquation(in presentation: Presentation) -> MathEquation? {
        guard !hasMultipleSelection, let paragraphs = selectedShape(in: presentation)?.text?.paragraphs,
              paragraphs.count == 1, paragraphs[0].runs.count == 1,
              case .equation(let equation) = paragraphs[0].runs[0].kind else { return nil }
        return equation
    }

    func setEquation(_ input: String, in presentation: inout Presentation) {
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              selectedSlide(in: presentation)?.canEditShapes == true else { return }
        let current = selectedEquation(in: presentation)
        if current?.editingText == input { return }
        if current == nil { insertTextBox(in: &presentation) }
        endEditingText()
        let equation = MathEquation(linear: input)
        updateSlide(in: &presentation) { slide in
            guard let index = slide.shapes.firstIndex(where: { $0.id == selectedShapeID }),
                  var body = slide.shapes[index].text else { return }
            var properties = body.paragraphs.first?.runs.first?.properties ?? RunProperties()
            if properties.size == nil { properties.size = 2400 }
            let run = TextRun(kind: .equation(equation), text: equation.linearText, properties: properties)
            body.paragraphs[0].runs = [run]
            slide.shapes[index].text = body
            slide.shapes[index].isLocked = true
            slide.shapes[index].edits.insert(.text)
        }
    }

    func insertTextBox(in presentation: inout Presentation) {
        guard let slide = selectedSlide(in: presentation) else { return }
        let width = presentation.slideSize.points.width * 0.4
        var shape = SlideShape(
            shapeID: slide.nextShapeID, name: "TextBox \(slide.nextShapeID - 1)", kind: .shape,
            frame: centered(CGSize(width: width, height: 40), in: presentation)
        )
        shape.isTextBox = true
        shape.fill = Fill.none
        shape.text = TextBody(
            properties: { var body = BodyProperties(); body.wraps = true; body.autofit = .shape; return body }(),
            paragraphs: [Paragraph(runs: [])]
        )
        insert(shape, in: &presentation)
        beginEditingText(shape.id)
    }

    func insertShape(_ preset: String, in presentation: inout Presentation) {
        guard let slide = selectedSlide(in: presentation) else { return }
        let side = presentation.slideSize.points.height * 0.3
        let isLine = preset == "line"
        // A line is a connector, as PowerPoint makes it, so its ends can be attached to shapes.
        let isConnector = isLine || preset.hasSuffix("Connector3")
        let label = isLine ? "Straight Connector" : preset.hasPrefix("bent") ? "Elbow Connector" : "Curved Connector"
        var shape = SlideShape(
            shapeID: slide.nextShapeID, name: "\(isConnector ? label : "Shape") \(slide.nextShapeID - 1)",
            kind: isConnector ? .connector : .shape,
            frame: centered(
                CGSize(width: isConnector ? side * 1.5 : side, height: isLine ? 0 : isConnector ? side * 0.75 : side),
                in: presentation
            )
        )
        let camera = preset == "dazzleCamera"
        if camera { shape.name = "Dazzle.LiveCamera" }
        shape.geometry = .preset(camera ? "rect" : preset, adjustments: [:])
        shape.style = StyleReferences(element: XMLLite.fragment(
            "<p:style><a:lnRef idx=\"2\"><a:schemeClr val=\"accent1\"><a:shade val=\"15000\"/></a:schemeClr></a:lnRef>"
                + "<a:fillRef idx=\"1\"><a:schemeClr val=\"accent1\"/></a:fillRef>"
                + "<a:fontRef idx=\"minor\"><a:schemeClr val=\"lt1\"/></a:fontRef></p:style>",
            namespaces: OOXML.namespaces
        ))
        if isConnector {
            shape.line = LineStyle(fill: .solid(.scheme("accent1")), width: 28_575)
        } else {
            var paragraph = Paragraph(runs: camera ? [TextRun(text: String(localized: "Play.Camera"))] : [])
            paragraph.properties.alignment = .center
            var body = BodyProperties()
            body.anchor = .center
            shape.text = TextBody(properties: body, paragraphs: [paragraph])
        }
        insert(shape, in: &presentation)
    }

    /// Adds a picture to the package and the slide. Without a frame it is
    /// fitted into the middle of the slide.
    func insertPicture(_ media: PreparedMedia, frame: CGRect? = nil, name: String? = nil, in presentation: inout Presentation) {
        guard let slide = selectedSlide(in: presentation) else { return }
        let taken = Set(presentation.package.parts.keys).union(presentation.addedParts.keys)
        let path = PackagePath.unused(prefix: "ppt/media/image", suffix: "." + media.fileExtension, taken: taken)
        presentation.addedParts[path] = media.data

        let rect: EMURect
        if let frame {
            rect = EMURect(points: frame)
        } else {
            let bounds = presentation.slideSize.points
            let scale = min(bounds.width * 0.6 / media.size.width, bounds.height * 0.6 / media.size.height, 1)
            rect = centered(CGSize(width: media.size.width * scale, height: media.size.height * scale), in: presentation)
        }
        let shape = SlideShape(
            shapeID: slide.nextShapeID, name: name ?? "Picture \(slide.nextShapeID - 1)",
            kind: .picture(SlideShape.Picture(imagePath: path)), frame: rect
        )
        insert(shape, in: &presentation)
    }

    @discardableResult
    func insertAudio(_ data: Data, fileExtension: String, narration: Bool = false, in presentation: inout Presentation) -> Bool {
        let ext = fileExtension.lowercased()
        guard let slide = selectedSlide(in: presentation), !data.isEmpty, ["mp3", "m4a", "wav"].contains(ext) else { return false }
        let path = PackagePath.unused(prefix: "ppt/media/media", suffix: "." + ext, taken: presentation.partNames)
        presentation.addedParts[path] = data
        let icon = Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAMAAACdt4HsAAAABlBMVEUAAAA2dtKUOU1lAAAAAnRSTlMA/1uRIrUAAAC2SURBVHja"
            + "7ZdBDoAwCATZ/3/aizGVYoVMYzzARZuUARoLq1lbW91E/SXqXyVoBqgWkuUQbC4R7ntVJrit53se4E7sWmQJugOGVY4gBRkMhKy/"
            + "oiNJpKAAYIUU5AA+8htADjBHXhPkAEHxAUAPFhdfBNiimBzAEim8A0QA1oChu/lnH+J3XyK9C/Q2pvoB7kg7eyLvynwu8MnEZyOf"
            + "zlwfcIXCNRJXaVwncqXKtfJmtc7/F9r+aQexZAQWz/1v9QAAAABJRU5ErkJggg=="
        )!
        let size = CGSize(width: 48, height: 48)
        let poster = addMedia(PreparedMedia(png: icon, size: size), to: &presentation)
        var picture = SlideShape.Picture(imagePath: poster)
        picture.media = SlideShape.Media(kind: .audio, path: path)
        var shape = SlideShape(shapeID: slide.nextShapeID, name: "Audio \(slide.nextShapeID - 1)", kind: .picture(picture),
                               frame: centered(size, in: presentation))
        if narration {
            picture.media?.isNarration = true
            picture.media?.playsAutomatically = true
            picture.media?.hidesWhenNotPlaying = true
            shape.kind = .picture(picture)
            shape.frame.x = -shape.frame.width
            shape.edits.insert(.media)
        }
        shape.link = .other
        insert(shape, in: &presentation)
        return true
    }

    func insertVideo(_ video: PreparedVideo, in presentation: inout Presentation) {
        guard let slide = selectedSlide(in: presentation) else { return }
        let mediaPath = PackagePath.unused(prefix: "ppt/media/media", suffix: ".mp4", taken: presentation.partNames)
        presentation.addedParts[mediaPath] = video.data
        let posterPath = PackagePath.unused(prefix: "ppt/media/image", suffix: ".png", taken: presentation.partNames)
        presentation.addedParts[posterPath] = video.poster.data
        let bounds = presentation.slideSize.points
        let scale = min(bounds.width * 0.6 / max(video.size.width, 1), bounds.height * 0.6 / max(video.size.height, 1))
        var picture = SlideShape.Picture(imagePath: posterPath)
        picture.media = SlideShape.Media(kind: .video, path: mediaPath)
        var shape = SlideShape(
            shapeID: slide.nextShapeID, name: "Video \(slide.nextShapeID - 1)", kind: .picture(picture),
            frame: centered(CGSize(width: video.size.width * scale, height: video.size.height * scale), in: presentation)
        )
        // The click that plays it in PowerPoint, kept as written.
        shape.link = .other
        insert(shape, in: &presentation)
    }

    func deleteSelectedShape(in presentation: inout Presentation) {
        let ids = Set(selectedShapeIDs)
        guard !ids.isEmpty else { return }
        updateSlide(in: &presentation) { slide in
            slide.shapes.removeAll { ids.contains($0.id) }
            slide.hasRemovedShapes = true
        }
        selectedShapeID = nil
        if presentedPanel == .text { presentedPanel = nil }
    }

    func duplicateSelectedShape(in presentation: inout Presentation) {
        let originals = selectedShapes(in: presentation).filter(\.isEditable)
        guard !originals.isEmpty, let slide = selectedSlide(in: presentation) else { return }
        var nextID = slide.nextShapeID
        var relationships = slide.relationships
        var importer = PartImporter(from: presentation, into: presentation)
        var copies: [SlideShape] = []
        for original in originals {
            let source = original.isChart ? importer.transplant(
                original, from: slide, into: &relationships, targetPart: slide.partName ?? PartImporter.newSlidePart
            ) : original
            var shape = SlideShape(copying: source)
            shape.shapeID = nextID
            nextID += 1
            // Offset a little, so the copy is visibly a copy.
            shape.frame.x += 182_880
            shape.frame.y += 182_880
            shape.hasOwnFrame = true
            shape.edits.formUnion([.transform, .identity])
            copies.append(shape)
        }
        // Copied connectors join the copies of the shapes they joined.
        copies.reconnect(Dictionary(zip(originals.map(\.shapeID), copies.map(\.shapeID))) { first, _ in first })
        presentation.addedParts = importer.target.addedParts
        presentation.addedContentTypes = importer.target.addedContentTypes
        updateSlide(in: &presentation) {
            $0.relationships = relationships
            $0.shapes.append(contentsOf: copies)
        }
        selectedShapeIDs = copies.map(\.id)
    }

    enum Arrangement {
        case front
        case forward
        case backward
        case back
    }

    /// Restacks the selection, keeping the selected shapes in the order
    /// they were among themselves.
    func arrangeSelectedShape(_ arrangement: Arrangement, in presentation: inout Presentation) {
        let ids = Set(selectedShapeIDs)
        guard !ids.isEmpty else { return }
        updateSlide(in: &presentation) { slide in
            switch arrangement {
            case .front, .back:
                let moving = slide.shapes.filter { ids.contains($0.id) }
                slide.shapes.removeAll { ids.contains($0.id) }
                slide.shapes.insert(contentsOf: moving, at: arrangement == .front ? slide.shapes.count : 0)
            case .forward:
                // From the top down, so a shape never jumps one just moved.
                for index in slide.shapes.indices.reversed().dropFirst()
                where ids.contains(slide.shapes[index].id) && !ids.contains(slide.shapes[index + 1].id) {
                    slide.shapes.swapAt(index, index + 1)
                }
            case .backward:
                for index in slide.shapes.indices.dropFirst()
                where ids.contains(slide.shapes[index].id) && !ids.contains(slide.shapes[index - 1].id) {
                    slide.shapes.swapAt(index, index - 1)
                }
            }
        }
    }

    enum Alignment: CaseIterable {
        case left
        case center
        case right
        case top
        case middle
        case bottom
    }

    /// Lines the selected shapes up with one another, or a lone shape with
    /// the slide.
    func alignSelectedShapes(_ alignment: Alignment, in presentation: inout Presentation) {
        let shapes = selectedShapes(in: presentation).filter(\.isEditable)
        guard !shapes.isEmpty else { return }
        let bounds = shapes.count == 1
            ? CGRect(origin: .zero, size: presentation.slideSize.points)
            : shapes.map(\.frame.points).reduce(CGRect.null) { $0.union($1) }
        var frames: [SlideShape.ID: CGRect] = [:]
        for shape in shapes {
            var frame = shape.frame.points
            switch alignment {
            case .left: frame.origin.x = bounds.minX
            case .center: frame.origin.x = bounds.midX - frame.width / 2
            case .right: frame.origin.x = bounds.maxX - frame.width
            case .top: frame.origin.y = bounds.minY
            case .middle: frame.origin.y = bounds.midY - frame.height / 2
            case .bottom: frame.origin.y = bounds.maxY - frame.height
            }
            frames[shape.id] = frame
        }
        setFrames(frames, in: &presentation)
    }

    /// Spaces three or more shapes evenly between the outermost two.
    func distributeSelectedShapes(horizontally: Bool, in presentation: inout Presentation) {
        let shapes = selectedShapes(in: presentation).filter(\.isEditable)
            .sorted { horizontally ? $0.frame.x < $1.frame.x : $0.frame.y < $1.frame.y }
        guard shapes.count > 2, let first = shapes.first?.frame.points, let last = shapes.last?.frame.points else { return }
        let total = shapes.map { horizontally ? $0.frame.points.width : $0.frame.points.height }.reduce(0, +)
        let span = horizontally ? last.maxX - first.minX : last.maxY - first.minY
        let gap = (span - total) / CGFloat(shapes.count - 1)
        var position = horizontally ? first.minX : first.minY
        var frames: [SlideShape.ID: CGRect] = [:]
        for shape in shapes {
            var frame = shape.frame.points
            if horizontally { frame.origin.x = position } else { frame.origin.y = position }
            position += (horizontally ? frame.width : frame.height) + gap
            frames[shape.id] = frame
        }
        setFrames(frames, in: &presentation)
    }

    // MARK: - Pictures

    /// Cuts the picture to `frame`, a part of the whole image the crop
    /// fractions describe. `frame` is in points.
    func setCrop(
        frame: CGRect, left: Double, top: Double, right: Double, bottom: Double, of id: SlideShape.ID,
        in presentation: inout Presentation
    ) {
        updateShape(id, edits: [.picture, .transform], in: &presentation) { shape in
            guard case .picture(var picture) = shape.kind else { return }
            picture.cropLeft = left
            picture.cropTop = top
            picture.cropRight = right
            picture.cropBottom = bottom
            shape.kind = .picture(picture)
            shape.frame = EMURect(points: frame)
            shape.hasOwnFrame = true
        }
    }

    /// Shows the whole image again, at the size the visible part was shown.
    func resetCrop(in presentation: inout Presentation) {
        guard let shape = selectedShape(in: presentation), case .picture(let picture) = shape.kind else { return }
        let image = SlideShape.Picture.imageRect(frame: shape.frame.points, picture: picture)
        setCrop(frame: image, left: 0, top: 0, right: 0, bottom: 0, of: shape.id, in: &presentation)
    }

    /// Puts another image in the selected picture: as wide as the old one,
    /// centred where it was, as tall as the new image's proportions make it.
    func replacePicture(with media: PreparedMedia, in presentation: inout Presentation) {
        guard let shape = selectedShape(in: presentation), case .picture = shape.kind else { return }
        let path = PackagePath.unused(prefix: "ppt/media/image", suffix: "." + media.fileExtension, taken: presentation.partNames)
        presentation.addedParts[path] = media.data
        croppingShapeID = nil
        updateShape(shape.id, edits: [.picture, .transform], in: &presentation) { shape in
            let old = shape.frame.points
            let height = media.size.width > 0 ? old.width * media.size.height / media.size.width : old.height
            shape.frame = EMURect(points: CGRect(x: old.minX, y: old.midY - height / 2, width: old.width, height: height))
            shape.hasOwnFrame = true
            shape.kind = .picture(SlideShape.Picture(imagePath: path))
        }
    }

    /// Links the selected shape; taking its link away takes its ScreenTip too.
    func setShapeLink(_ link: Hyperlink?, in presentation: inout Presentation) {
        updateShape(selectedShapeID, edits: [.link], in: &presentation) { shape in
            shape.link = link
            if link == nil { shape.linkTooltip = nil }
        }
    }

    /// The ScreenTip shown when pointing at the selected shape's link.
    func setShapeLinkTooltip(_ tooltip: String, in presentation: inout Presentation) {
        updateShape(selectedShapeID, edits: [.link], in: &presentation) { $0.linkTooltip = tooltip.nilIfEmpty }
    }

    /// Links the selected text, or with none selected, all of the shape's.
    func setTextLink(_ link: Hyperlink?, in presentation: inout Presentation) {
        updateRuns(in: &presentation) { properties in
            properties.link = link
            if link == nil { properties.linkTooltip = nil }
        }
    }

    /// The ScreenTip shown when pointing at the selected text's link.
    func setTextLinkTooltip(_ tooltip: String, in presentation: inout Presentation) {
        updateRuns(in: &presentation) { $0.linkTooltip = tooltip.nilIfEmpty }
    }

    /// Changes how the selected video or sound plays.
    func setMedia(in presentation: inout Presentation, _ change: (inout SlideShape.Media) -> Void) {
        updateShape(selectedShapeID, edits: [.media], in: &presentation) { shape in
            guard case .picture(var picture) = shape.kind, var media = picture.media else { return }
            change(&media)
            media.trimStart = max(media.trimStart, 0)
            media.trimEnd = max(media.trimEnd, 0)
            media.fadeIn = max(media.fadeIn, 0)
            media.fadeOut = max(media.fadeOut, 0)
            media.volume = min(max(media.volume, 0), 1)
            if media.kind == .audio { media.playsFullScreen = false } else { media.playsAcrossSlides = false }
            picture.media = media
            shape.kind = .picture(picture)
        }
    }

    func setAltText(_ text: String, in presentation: inout Presentation) {
        updateShape(selectedShapeID, edits: [.altText], in: &presentation) { shape in
            shape.altText = text.nilIfEmpty
        }
    }

    // MARK: - Tables

    /// Adds a table of empty cells in the middle of the slide.
    func insertTable(rows: Int, columns: Int, in presentation: inout Presentation) {
        guard let slide = selectedSlide(in: presentation) else { return }
        let bounds = presentation.slideSize.points
        let size = CGSize(width: bounds.width * 0.7, height: min(CGFloat(rows) * 37, bounds.height * 0.7))
        let frame = centered(size, in: presentation)
        let table = SlideTable.empty(rows: rows, columns: columns, width: frame.width, height: frame.height)
        let shape = SlideShape(shapeID: slide.nextShapeID, name: "Table \(slide.nextShapeID - 1)", kind: .table(table), frame: frame)
        insert(shape, in: &presentation)
        selectedCell = TableCellPosition(row: 0, column: 0)
    }

    func selectedTable(in presentation: Presentation) -> SlideTable? {
        guard let shape = selectedShape(in: presentation), case .table(let table) = shape.kind else { return nil }
        return table
    }

    /// Picks a cell of the selected table, optionally to type into.
    func show(_ match: FindMatch, in presentation: Presentation) {
        selectSlide(match.slideID)
        let slide = presentation.slides.first { $0.id == match.slideID }
        switch match.place {
        case .shape(let id):
            selectedShapeID = slide?.topLevelShapeID(containing: id) ?? id
        case .cell(let id, let position):
            let selected = slide?.topLevelShapeID(containing: id) ?? id
            selectedShapeID = selected
            if selected == id { selectCell(position) }
        case .notes:
            break
        }
    }

    func selectCell(_ position: TableCellPosition?, editing: Bool = false) {
        selectedCell = position
        isEditingCell = editing && position != nil
        if isEditingCell {
            editingTextShapeID = nil
            textSelection = nil
        }
    }

    enum TableChange {
        case rowAbove
        case rowBelow
        case columnLeft
        case columnRight
        case deleteRow
        case deleteColumn
    }

    func changeTable(_ change: TableChange, in presentation: inout Presentation) {
        guard let shape = selectedShape(in: presentation), case .table(let before) = shape.kind else { return }
        let position = selectedCell ?? TableCellPosition(row: 0, column: 0)
        guard before.cell(at: position) != nil else { return }
        var next = position
        updateTable(in: &presentation, resizes: true) { table in
            switch change {
            case .rowAbove:
                table.insertRow(at: position.row, copying: position.row)
                next.row += 1
            case .rowBelow:
                table.insertRow(at: position.row + 1, copying: position.row)
            case .columnLeft:
                table.insertColumn(at: position.column, copying: position.column)
                next.column += 1
            case .columnRight:
                table.insertColumn(at: position.column + 1, copying: position.column)
            case .deleteRow:
                table.deleteRow(at: position.row)
                next.row = min(position.row, table.rows.count - 1)
            case .deleteColumn:
                table.deleteColumn(at: position.column)
                next.column = min(position.column, table.columnCount - 1)
            }
        }
        selectCell(next)
        guard let after = selectedTable(in: presentation),
              before.rows.count != after.rows.count || before.columnCount != after.columnCount,
              let effects = selectedSlide(in: presentation)?.editableAnimations,
              effects.contains(where: { $0.shapeID == shape.shapeID && $0.tableBuild != nil }) else { return }
        func shift(_ index: Int, row: Bool, span: Int = 1) -> Int? {
            let delta = row ? after.rows.count - before.rows.count : after.columnCount - before.columnCount
            let pivot = row ? position.row : position.column
            if delta == 0 || index < pivot { return index }
            if index == pivot {
                if delta < 0 { return span > 1 ? index : nil }
                if change == .rowBelow || change == .columnRight { return index }
            }
            return index + delta
        }
        var cellMap: [Int: Int] = [:]
        if effects.contains(where: { $0.shapeID == shape.shapeID && $0.tableBuild?.unit == .cell }) {
            var indices: [TableCellPosition: Int] = [:]
            for (r, row) in after.rows.enumerated() {
                for (c, cell) in row.cells.enumerated() where !cell.isMerged {
                    indices[.init(row: r, column: c)] = indices.count
                }
            }
            var index = 0
            for (r, row) in before.rows.enumerated() {
                for (c, cell) in row.cells.enumerated() where !cell.isMerged {
                    if let y = shift(r, row: true, span: cell.rowSpan), let x = shift(c, row: false, span: cell.columnSpan) {
                        cellMap[index] = indices[.init(row: y, column: x)]
                    }
                    index += 1
                }
            }
        }
        updateAnimations(in: &presentation) { animations in
            animations = animations.compactMap { animation in
                guard animation.shapeID == shape.shapeID, let build = animation.tableBuild else { return animation }
                let index = switch build.unit {
                case .row: shift(build.index, row: true)
                case .column: shift(build.index, row: false)
                case .cell: cellMap[build.index]
                }
                guard let index else { return nil }
                guard index != build.index else { return animation }
                var result = animation
                result.tableBuild?.index = index
                result.source = nil
                return result
            }
        }
    }

    /// Turns one of the table style's options, such as its header row or banded columns, on or off.
    func setTableOption(_ option: SlideTable.StyleOption, _ isOn: Bool, in presentation: inout Presentation) {
        updateTable(in: &presentation) { $0[option] = isOn }
    }

    func setCellText(_ body: TextBody, in presentation: inout Presentation) {
        guard let position = selectedCell else { return }
        updateTable(in: &presentation) { table in
            guard table.cell(at: position) != nil, table.rows[position.row].cells[position.column].text != body else { return }
            table.rows[position.row].cells[position.column].text = body
        }
    }

    func setCellFill(_ fill: Fill?, in presentation: inout Presentation) {
        guard let position = selectedCell else { return }
        updateTable(in: &presentation) { table in
            guard table.cell(at: position) != nil else { return }
            table.rows[position.row].cells[position.column].fill = fill
        }
    }

    /// Changes the selected table. After rows or columns come and go, its
    /// frame is made to fit them.
    private func updateTable(in presentation: inout Presentation, resizes: Bool = false, _ change: (inout SlideTable) -> Void) {
        updateShape(selectedShapeID, edits: resizes ? [.table, .transform] : [.table], in: &presentation) { shape in
            guard case .table(var table) = shape.kind else { return }
            change(&table)
            shape.kind = .table(table)
            if resizes {
                let size = table.gridSize
                shape.frame.width = size.width
                shape.frame.height = size.height
                shape.hasOwnFrame = true
            }
        }
    }

    // MARK: - Charts

    func selectedChart(in presentation: Presentation) -> Chart? {
        guard let shape = selectedShape(in: presentation), case .chart(let chart?) = shape.kind else { return nil }
        return chart
    }

    /// Changes the selected chart, writing its part and the cells of its workbook that changed.
    func updateChart(in presentation: inout Presentation, _ change: (inout Chart) -> Void) {
        guard let shape = selectedShape(in: presentation), shape.isEditable, case .chart(var chart?) = shape.kind,
              let slideIndex = presentation.index(of: selectedSlideID ?? presentation.slides.first?.id),
              presentation.slides[slideIndex].canEditShapes else { return }
        let before = chart
        change(&chart)
        if chart.kind.isXY, chart.categories != before.categories {
            let previous = before.categories.map { Double($0) }
            let next = chart.categories.map { Double($0) }
            for p in chart.plots.indices where chart.plots[p].kind.isXY {
                for i in chart.plots[p].series.indices {
                    let xs = chart.plots[p].series[i].xValues
                    if xs.isEmpty || xs == previous { chart.plots[p].series[i].xValues = next }
                }
            }
        }
        guard chart != before else { return }

        // A chart part another slide also shows gets a copy of its own first.
        let isShared = presentation.slides.enumerated().contains { index, slide in
            slide.shapes.contains { other in
                guard other.id != shape.id, case .chart(let otherChart?) = other.kind else { return false }
                return otherChart.path == chart.path
            }
        }
        var source = shape.source
        if isShared {
            var importer = PartImporter(from: presentation, into: presentation)
            let slide = presentation.slides[slideIndex]
            var relationships = slide.relationships
            let copied = importer.transplant(shape, from: slide, into: &relationships, targetPart: slide.partName ?? PartImporter.newSlidePart)
            guard case .chart(let copy?) = copied.kind, copy.path != chart.path else { return }
            presentation.addedParts = importer.target.addedParts
            presentation.addedContentTypes = importer.target.addedContentTypes
            presentation.slides[slideIndex].relationships = relationships
            chart.path = copy.path
            source = copied.source
        }

        let workbook = ChartWriter.workbookPath(of: chart, in: presentation)
        let patched = workbook.flatMap(presentation.data(at:)).flatMap { ChartWriter.workbook(updating: &chart, patching: $0) }
        guard let data = ChartWriter.data(
            for: chart, original: presentation.data(at: chart.path), keepsReferences: patched != nil || workbook == nil
        ) else { return }
        presentation.addedParts[chart.path] = data
        // A workbook whose cells no longer fit the chart's data, or can't be patched safely, is made anew.
        if let workbook, let contents = patched ?? ChartWriter.workbook(for: chart) {
            presentation.addedParts[workbook] = contents
        }
        // Read back, so each plot and series holds the XML it now has.
        let written = Chart(path: chart.path, data: data) ?? chart
        updateShape(shape.id, edits: [], in: &presentation) {
            $0.source = source
            $0.kind = .chart(written)
        }
    }

    /// Adds a chart of `kind`, with PowerPoint's sample data, in the middle of the slide.
    func selectedModel(in presentation: Presentation) -> Data? {
        guard let shape = selectedShape(in: presentation), let slide = selectedSlide(in: presentation) else { return nil }
        return presentation.modelData(for: shape, on: slide)
    }

    func selectedWorkbook(in presentation: Presentation) -> EmbeddedWorkbook? {
        guard !hasMultipleSelection, let shape = selectedShape(in: presentation), let slide = selectedSlide(in: presentation),
              slide.canEditShapes else { return nil }
        return EmbeddedWorkbook(shape: shape, slide: slide, presentation: presentation)
    }

    func selectedDiagram(in presentation: Presentation) -> DiagramOutline? {
        guard !hasMultipleSelection, let shape = selectedShape(in: presentation), let slide = selectedSlide(in: presentation) else { return nil }
        return DiagramOutline(shape: shape, slide: slide, presentation: presentation)
    }

    func setDiagram(_ outline: DiagramOutline, in presentation: inout Presentation) {
        guard var slide = selectedSlide(in: presentation), slide.canEditShapes else { return }
        let current = selectedDiagram(in: presentation)
        if current == outline { return }
        let original = current == nil ? nil : selectedShape(in: presentation)
        guard let shape = outline.apply(to: &slide, replacing: original, in: &presentation) else { return }
        updateSlide(in: &presentation) { edited in
            edited.relationships = slide.relationships
            if let index = edited.shapes.firstIndex(where: { $0.id == shape.id }) {
                edited.shapes[index] = shape
            } else {
                edited.shapes.append(shape)
            }
        }
        selectedShapeID = shape.id
    }

    func insertChart(_ kind: Chart.Kind, in presentation: inout Presentation) {
        guard let slide = selectedSlide(in: presentation) else { return }
        let taken = presentation.partNames
        let path = PackagePath.unused(prefix: kind.isExtended ? "ppt/charts/chartEx" : "ppt/charts/chart", suffix: ".xml", taken: taken)
        let workbook = PackagePath.unused(prefix: "ppt/embeddings/Microsoft_Excel_Worksheet", suffix: ".xlsx", taken: taken)
        var chart = Chart.sample(kind, path: path)
        guard let data = ChartWriter.data(for: chart, original: nil, workbookRelationship: "rId1"),
              let contents = ChartWriter.workbook(for: chart) else { return }
        presentation.addedParts[path] = data
        presentation.addedContentTypes[path] = kind.isExtended ? ChartWriter.extendedContentType : ChartWriter.contentType
        presentation.addedParts[workbook] = contents
        presentation.addedParts[PackagePath.relationships(of: path)] = Relationship.xml([
            Relationship(id: "rId1", type: OOXML.RelationshipType.package, target: PackagePath.relativeTarget(to: workbook, from: path)),
        ])
        chart = Chart(path: path, data: data) ?? chart
        let bounds = presentation.slideSize.points
        let shape = SlideShape(
            shapeID: slide.nextShapeID, name: "Chart \(slide.nextShapeID - 1)", kind: .chart(chart),
            frame: centered(CGSize(width: bounds.width * 0.6, height: bounds.height * 0.6), in: presentation)
        )
        insert(shape, in: &presentation)
    }

    // MARK: - Groups

    var canGroupSelection: Bool { selectedShapeIDs.count > 1 }

    /// Gathers the selected shapes into a group, which takes the place of the
    /// topmost of them.
    func groupSelectedShapes(in presentation: inout Presentation) {
        let members = selectedShapes(in: presentation).filter { $0.isEditable && $0.placeholder == nil }
        guard members.count > 1, let slide = selectedSlide(in: presentation) else { return }
        let bounds = members.map(\.boundingBox).reduce(CGRect.null) { $0.union($1) }
        let frame = EMURect(points: bounds)
        let id = slide.nextShapeID
        let group = SlideShape(
            shapeID: id, name: "Group \(id - 1)",
            kind: .group(SlideShape.ShapeGroup(childFrame: frame, children: members)), frame: frame
        )
        let ids = Set(members.map(\.id))
        updateSlide(in: &presentation) { slide in
            guard let top = slide.shapes.lastIndex(where: { ids.contains($0.id) }) else { return }
            let position = top - slide.shapes[..<top].filter { ids.contains($0.id) }.count
            slide.shapes.removeAll { ids.contains($0.id) }
            slide.shapes.insert(group, at: position)
        }
        selectedShapeIDs = [group.id]
        isSelectingMultiple = false
    }

    /// Breaks the selected group up into its members, placed on the slide
    /// where the group showed them.
    func ungroupSelectedShape(in presentation: inout Presentation) {
        guard let group = selectedShape(in: presentation), group.isEditable,
              case .group(let contents) = group.kind else { return }
        let members = contents.children.map { SlideShape.ungrouped($0, from: group, childFrame: contents.childFrame) }
        updateSlide(in: &presentation) { slide in
            guard let index = slide.shapes.firstIndex(where: { $0.id == group.id }) else { return }
            slide.shapes.replaceSubrange(index...index, with: members)
            // Animations on the group pointed at a shape that is gone.
            slide.hasRemovedShapes = true
        }
        selectedShapeIDs = members.map(\.id)
        isSelectingMultiple = members.count > 1
    }

    /// Moves several shapes at once, as one change. Frames are in points.
    func setFrames(_ frames: [SlideShape.ID: CGRect], in presentation: inout Presentation) {
        updateSlide(in: &presentation) { slide in
            for index in slide.shapes.indices {
                guard let frame = frames[slide.shapes[index].id], slide.shapes[index].isEditable else { continue }
                let rect = EMURect(points: frame)
                guard rect != slide.shapes[index].frame else { continue }
                slide.shapes[index].frame = rect
                slide.shapes[index].hasOwnFrame = true
                slide.shapes[index].edits.insert(.transform)
                slide.shapes[index].fitTableToFrame()
            }
        }
    }

    /// Moves and resizes the selected shape. `frame` is in points.
    func setFrame(_ frame: CGRect, of id: SlideShape.ID, in presentation: inout Presentation) {
        updateShape(id, edits: [.transform], in: &presentation) { shape in
            shape.frame = EMURect(points: frame)
            shape.hasOwnFrame = true
            shape.fitTableToFrame()
        }
    }

    /// Moves, resizes and turns a shape at once. `rotation` is in degrees clockwise.
    func setTransform(frame: CGRect, rotation: Double, of id: SlideShape.ID, in presentation: inout Presentation) {
        updateShape(id, edits: [.transform], in: &presentation) { shape in
            shape.frame = EMURect(points: frame)
            shape.hasOwnFrame = true
            shape.rotation = SlideShape.normalized(rotation)
            shape.fitTableToFrame()
        }
    }

    /// Moves one end of a connector to `point`, in slide points, and
    /// attaches it to the site `connection` names, or to nothing.
    func setConnectorEnd(
        _ end: SlideShape.ConnectorEnd, of id: SlideShape.ID, to point: CGPoint, connection: SlideShape.Connection?,
        in presentation: inout Presentation
    ) {
        updateSlide(in: &presentation) { slide in
            guard slide.shapes.first(where: { $0.id == id })?.isEditable == true else { return }
            slide.setConnectorEnd(end, of: id, to: point, connection: connection)
        }
    }

    /// Turns the selected shape a quarter turn either way.
    func rotateSelectedShape(clockwise: Bool, in presentation: inout Presentation) {
        updateShape(selectedShapeID, edits: [.transform], in: &presentation) { shape in
            guard shape.canRotate else { return }
            shape.rotation = SlideShape.normalized(shape.rotation + (clockwise ? 90 : -90))
            shape.hasOwnFrame = true
        }
    }

    func flipSelectedShape(horizontally: Bool, in presentation: inout Presentation) {
        updateShape(selectedShapeID, edits: [.transform], in: &presentation) { shape in
            guard shape.canRotate else { return }
            if horizontally { shape.flipsHorizontally.toggle() } else { shape.flipsVertically.toggle() }
            shape.hasOwnFrame = true
        }
    }

    // MARK: - Text

    func setText(_ text: String, in presentation: inout Presentation) {
        let style = selectedSlide(in: presentation).map { SlideStyleContext(presentation: presentation, slide: $0) }
        updateShape(selectedShapeID, edits: [.text], in: &presentation) { shape in
            var body = shape.text ?? TextBody(paragraphs: [])
            guard body.plainText != text else { return }
            body.setPlainText(text)
            shape.text = style.map { Self.shrunkToFit(body, shape: shape, style: $0) } ?? body
        }
    }

    /// `body` with how far it shrinks to fit `shape` worked out afresh, when
    /// its text shrinks on overflow, as PowerPoint does after an edit: the file
    /// then says so, and other apps set the text the same size.
    static func shrunkToFit(_ body: TextBody, shape: SlideShape, style: SlideStyleContext) -> TextBody {
        #if canImport(CoreText)
        let renderer = TextRenderer(style: style, slideNumber: 1)
        guard let fit = renderer.shrinkFit(of: body, shape: shape, sources: style.sources(for: shape)) else { return body }
        var body = body
        // Text that fits as it is leaves what it inherits alone.
        if body.properties.autofit != nil || fit != .normal(fontScale: 1, lineSpacingReduction: 0) {
            body.properties.autofit = fit
        }
        return body
        #else
        return body
        #endif
    }

    /// Starts typing into a shape, over the slide.
    func beginEditingText(_ id: SlideShape.ID) {
        selectedShapeID = id
        editingTextShapeID = id
        textSelection = nil
    }

    func endEditingText() {
        editingTextShapeID = nil
        textSelection = nil
        isEditingCell = false
    }

    /// The part of the text being edited that formatting applies to: the
    /// selection while typing, or `nil` for all of it.
    var activeTextRange: NSRange? {
        if isEditingCell { return textSelection }
        guard let editingTextShapeID, editingTextShapeID == selectedShapeID else { return nil }
        return textSelection
    }

    /// The text formatting applies to: the cell being typed into, or the
    /// selected shape's.
    private func formattedText(in presentation: Presentation) -> TextBody? {
        if isEditingCell, let position = selectedCell {
            return selectedTable(in: presentation)?.cell(at: position)?.text
        }
        return selectedShape(in: presentation)?.text
    }

    /// Changes the text formatting applies to.
    private func updateFormattedText(
        in presentation: inout Presentation, edits: Set<SlideShape.Edit> = [.text], _ change: (inout TextBody) -> Void
    ) {
        if isEditingCell, let position = selectedCell {
            updateTable(in: &presentation) { table in
                guard table.cell(at: position) != nil else { return }
                var body = table.rows[position.row].cells[position.column].text ?? TextBody(paragraphs: [Paragraph(runs: [])])
                change(&body)
                table.rows[position.row].cells[position.column].text = body
            }
            return
        }
        let style = selectedSlide(in: presentation).map { SlideStyleContext(presentation: presentation, slide: $0) }
        updateShape(selectedShapeID, edits: edits, in: &presentation) { shape in
            var body = shape.text ?? TextBody(paragraphs: [Paragraph(runs: [])])
            change(&body)
            shape.text = style.map { Self.shrunkToFit(body, shape: shape, style: $0) } ?? body
        }
    }

    /// Replaces the text being typed into. A shape that grows to fit its
    /// text grows, or shrinks, with it: down, or for vertical text across,
    /// away from the side its first line is on. WordArt warped over its box
    /// keeps the box, which its letters are laid over, as PowerPoint does.
    func setTextBody(_ body: TextBody, in presentation: inout Presentation) {
        guard let slide = selectedSlide(in: presentation), let current = selectedShape(in: presentation),
              current.text != body else { return }
        var extent: Double?
        let style = SlideStyleContext(presentation: presentation, slide: slide)
        let properties = style.bodyProperties(for: current, sources: style.sources(for: current)).merged(over: body.properties)
        if case .shape = body.properties.autofit, current.rotation == 0, TextWarpGeometry.isFlat(properties.warp) {
            var measured = current
            measured.text = body
            let frame = measured.frame.points
            #if canImport(CoreText)
            let renderer = TextRenderer(style: style, slideNumber: 1, presentation: presentation)
            extent = properties.runsVertically
                ? renderer.width(of: body, shape: measured, height: frame.height)
                : renderer.height(of: body, shape: measured, width: frame.width)
            #else
            _ = frame
            extent = measuredTextExtent
            #endif
        }
        let body = extent == nil ? Self.shrunkToFit(body, shape: current, style: style) : body
        updateShape(current.id, edits: extent == nil ? [.text] : [.text, .transform], in: &presentation) { shape in
            shape.text = body
            guard let extent else { return }
            if properties.runsVertically {
                guard abs(extent - shape.frame.points.width) > 0.5 else { return }
                let width = EMU.from(points: extent)
                if properties.linesStartAtRight { shape.frame.x -= width - shape.frame.width }
                shape.frame.width = width
            } else {
                guard abs(extent - shape.frame.points.height) > 0.5 else { return }
                shape.frame.height = EMU.from(points: extent)
            }
            shape.hasOwnFrame = true
        }
    }

    /// The text properties as they will be drawn where formatting applies:
    /// at the selection's start while typing, or the first run's otherwise,
    /// with everything inherited folded in.
    func effectiveRunProperties(in presentation: Presentation) -> RunProperties {
        guard let slide = selectedSlide(in: presentation), let shape = selectedShape(in: presentation) else {
            return RunProperties()
        }
        let style = SlideStyleContext(presentation: presentation, slide: slide)
        let body = formattedText(in: presentation) ?? TextBody(paragraphs: [])
        let range = activeTextRange
        let paragraphIndex = range.flatMap { body.paragraphIndices(in: $0).first } ?? 0
        let paragraph = body.paragraphs.indices.contains(paragraphIndex) ? body.paragraphs[paragraphIndex] : nil
        let base = (paragraph?.properties ?? ParagraphProperties())
            .merged(over: style.paragraphBase(for: shape, sources: style.sources(for: shape), level: paragraph?.properties.level ?? 0))
        let run = range.flatMap { body.runProperties(at: $0.location + ($0.length > 0 ? 1 : 0)) }
            ?? paragraph?.runs.first?.properties ?? paragraph?.endProperties ?? RunProperties()
        return run.merged(over: base.defaultRun)
    }

    /// The paragraph properties in force where formatting applies.
    func effectiveParagraphProperties(in presentation: Presentation) -> ParagraphProperties {
        guard let slide = selectedSlide(in: presentation), let shape = selectedShape(in: presentation) else {
            return ParagraphProperties()
        }
        let style = SlideStyleContext(presentation: presentation, slide: slide)
        let body = formattedText(in: presentation) ?? TextBody(paragraphs: [])
        let index = activeTextRange.flatMap { body.paragraphIndices(in: $0).first } ?? 0
        let paragraph = body.paragraphs.indices.contains(index) ? body.paragraphs[index].properties : ParagraphProperties()
        return paragraph.merged(over: style.paragraphBase(for: shape, sources: style.sources(for: shape), level: paragraph.level ?? 0))
    }

    func effectiveAnchor(in presentation: Presentation) -> BodyProperties.Anchor {
        guard let slide = selectedSlide(in: presentation), let shape = selectedShape(in: presentation) else { return .top }
        let style = SlideStyleContext(presentation: presentation, slide: slide)
        return style.bodyProperties(for: shape, sources: style.sources(for: shape)).anchor ?? .top
    }

    func setAnchor(_ anchor: BodyProperties.Anchor, in presentation: inout Presentation) {
        updateSelectedShapes(edits: [.text], in: &presentation) { shape in
            guard shape.text != nil || shape.canHoldText else { return }
            var body = shape.text ?? TextBody(paragraphs: [Paragraph(runs: [])])
            body.properties.anchor = anchor
            shape.text = body
        }
    }

    func effectiveAlignment(in presentation: Presentation) -> ParagraphAlignment {
        effectiveParagraphProperties(in: presentation).effectiveAlignment
    }

    /// Whether formatting the selected shape's text also sets the styles it
    /// hands down: a placeholder of a layout or master, in master view.
    private func handsDownTextStyles(in presentation: Presentation) -> Bool {
        guard !isEditingCell, let slide = selectedSlide(in: presentation), slide.role != .slide else { return false }
        return selectedShape(in: presentation)?.placeholder != nil
    }

    /// The outline levels of the paragraphs formatting applies to.
    private static func levels(of body: TextBody, in range: NSRange?) -> Set<Int> {
        let indices = range.flatMap { $0.length > 0 ? body.paragraphIndices(in: $0) : nil } ?? Array(body.paragraphs.indices)
        let levels = Set(indices.filter(body.paragraphs.indices.contains).map { body.paragraphs[$0].properties.level ?? 0 })
        return levels.isEmpty ? [0] : levels
    }

    func updateRuns(in presentation: inout Presentation, _ change: (inout RunProperties) -> Void) {
        let range = activeTextRange
        let handsDown = handsDownTextStyles(in: presentation)
        updateFormattedText(in: &presentation, edits: handsDown ? [.text, .listStyle] : [.text]) { body in
            if let range, range.length > 0 {
                body.updateRuns(in: range, change)
            } else {
                body.updateRuns(change)
            }
            guard handsDown else { return }
            // The placeholder's own text shows the change; its list style
            // is what slides built on it take it from.
            for level in Self.levels(of: body, in: range) {
                body.listStyle.updateLevel(level) { change(&$0.defaultRun) }
            }
        }
    }

    func updateParagraphs(in presentation: inout Presentation, _ change: (inout ParagraphProperties) -> Void) {
        let range = activeTextRange
        let handsDown = handsDownTextStyles(in: presentation)
        updateFormattedText(in: &presentation, edits: handsDown ? [.text, .listStyle] : [.text]) { body in
            if let range {
                body.updateParagraphs(in: range, change)
            } else {
                body.updateParagraphs(change)
            }
            guard handsDown else { return }
            let levels = range.map { Set(body.paragraphIndices(in: $0).map { body.paragraphs[$0].properties.level ?? 0 }) }
                ?? Self.levels(of: body, in: nil)
            for level in levels { body.listStyle.updateLevel(level, change) }
        }
    }

    func toggleBold(in presentation: inout Presentation) {
        let isOn = effectiveRunProperties(in: presentation).isBold ?? false
        updateRuns(in: &presentation) { $0.isBold = !isOn }
    }

    func toggleItalic(in presentation: inout Presentation) {
        let isOn = effectiveRunProperties(in: presentation).isItalic ?? false
        updateRuns(in: &presentation) { $0.isItalic = !isOn }
    }

    func toggleUnderline(in presentation: inout Presentation) {
        let isOn = effectiveRunProperties(in: presentation).isUnderlined ?? false
        updateRuns(in: &presentation) { $0.isUnderlined = !isOn }
    }

    func toggleStrikethrough(in presentation: inout Presentation) {
        let isOn = effectiveRunProperties(in: presentation).isStruckThrough ?? false
        updateRuns(in: &presentation) { $0.isStruckThrough = !isOn }
    }

    /// Raises or lowers the text off the line: 30% up for superscript,
    /// 25% down for subscript, as PowerPoint does; again to undo.
    func toggleBaseline(superscript: Bool, in presentation: inout Presentation) {
        let current = effectiveRunProperties(in: presentation).baseline ?? 0
        let target = superscript ? 30_000 : -25_000
        updateRuns(in: &presentation) { $0.baseline = (current > 0) == superscript && current != 0 ? 0 : target }
    }

    /// Steps the text size, in points, keeping relative sizes within the shape.
    func stepFontSize(by points: Int, in presentation: inout Presentation) {
        let current = effectiveRunProperties(in: presentation).size ?? 1_800
        updateRuns(in: &presentation) { $0.size = min(max(($0.size ?? current) + points * 100, 600), 40_000) }
    }

    /// A typeface by name, or a theme font such as `+mn-lt`. Arabic, Hebrew
    /// and other complex-script text takes it too, as it does in PowerPoint.
    func setFontFamily(_ family: String, in presentation: inout Presentation) {
        let complexScript = switch family {
        case "+mj-lt": "+mj-cs"
        case "+mn-lt": "+mn-cs"
        default: family
        }
        updateRuns(in: &presentation) {
            $0.latinFont = family
            $0.eastAsianFont = family == "+mj-lt" ? "+mj-ea" : family == "+mn-lt" ? "+mn-ea" : family
            $0.complexScriptFont = complexScript
        }
    }

    func setAlignment(_ alignment: ParagraphAlignment, in presentation: inout Presentation) {
        updateParagraphs(in: &presentation) { $0.alignment = alignment }
    }

    func setTextColor(_ color: DrawingColor, in presentation: inout Presentation) {
        updateRuns(in: &presentation) { $0.color = color }
    }

    /// A colour behind the text, or nil to take it away.
    func setTextHighlight(_ color: DrawingColor?, in presentation: inout Presentation) {
        updateRuns(in: &presentation) { $0.highlight = color.map(TextHighlight.color) ?? TextHighlight.none }
    }

    enum ListStyleChoice: Hashable {
        case none
        case bullets
        case numbers
    }

    func listStyle(in presentation: Presentation) -> ListStyleChoice {
        switch effectiveParagraphProperties(in: presentation).bullet {
        case .character?, .picture?: .bullets
        case .autoNumber?: .numbers
        default: .none
        }
    }

    /// Makes the paragraphs a bulleted or numbered list, or plain. Text
    /// with no hanging indent of its own gets PowerPoint's, so the text
    /// lines up past the bullet.
    func setListStyle(_ choice: ListStyleChoice, in presentation: inout Presentation) {
        let effective = effectiveParagraphProperties(in: presentation)
        let needsIndent = (effective.marginLeft ?? 0) == 0
        updateParagraphs(in: &presentation) { paragraph in
            let level = paragraph.level ?? 0
            switch choice {
            case .none:
                paragraph.bullet = Bullet.none
                if paragraph.indent.map({ $0 < 0 }) == true {
                    paragraph.indent = 0
                    paragraph.marginLeft = level * 457_200
                }
            case .bullets, .numbers:
                if choice == .bullets {
                    paragraph.bullet = .character("•")
                    paragraph.bulletFont = "Arial"
                } else {
                    paragraph.bullet = .autoNumber(scheme: "arabicPeriod", startAt: 1)
                }
                if needsIndent {
                    let hang = choice == .bullets ? 285_750 : 342_900
                    paragraph.marginLeft = level * 457_200 + hang
                    paragraph.indent = -hang
                }
            }
        }
    }

    /// Moves the paragraphs a level in or out, as Tab and Shift-Tab do in a list.
    func changeIndent(by step: Int, in presentation: inout Presentation) {
        updateParagraphs(in: &presentation) { paragraph in
            let level = min(max((paragraph.level ?? 0) + step, 0), 8)
            guard level != paragraph.level ?? 0 else { return }
            paragraph.level = level
            if let margin = paragraph.marginLeft {
                paragraph.marginLeft = max(margin + step * 457_200, 0)
            }
        }
    }

    /// Line spacing as a multiple of single spacing.
    func setLineSpacing(_ multiple: Double, in presentation: inout Presentation) {
        updateParagraphs(in: &presentation) { $0.lineSpacing = .percent(multiple) }
    }

    // MARK: - Fill and outline

    func setFill(_ fill: Fill, in presentation: inout Presentation) {
        updateSelectedShapes(edits: [.fill], in: &presentation) { shape in
            guard case .shape = shape.kind else { return }
            shape.fill = fill
        }
    }

    func setShadow(_ shadow: Shadow?, in presentation: inout Presentation) {
        updateSelectedShapes(edits: [.effects], in: &presentation) { shape in
            switch shape.kind {
            case .shape, .connector, .picture:
                shape.shadow = shadow
                // Saving puts a shadow in place of any preset one.
                if shadow != nil { shape.effects.presetShadow = nil }
            default: break
            }
        }
    }

    func setReflection(_ reflection: Reflection?, in presentation: inout Presentation) {
        updateSelectedShapes(edits: [.effects], in: &presentation) { shape in
            switch shape.kind {
            case .shape, .connector, .picture: shape.reflection = reflection
            default: break
            }
        }
    }

    func setGlow(_ glow: Glow?, in presentation: inout Presentation) {
        updateSelectedEffects(in: &presentation) { $0.effects.glow = glow }
    }

    /// The glow's colour, keeping its size; PowerPoint's glows are 60% see-through.
    func setGlowColor(_ color: DrawingColor, in presentation: inout Presentation) {
        updateSelectedEffects(in: &presentation) { shape in
            guard let glow = shape.effects.glow else { return }
            shape.effects.glow = Glow(radius: glow.radius, color: FormatChoices.glowColor(color))
        }
    }

    /// Soft edges `radius` EMU wide, or none.
    func setSoftEdge(_ radius: Int?, in presentation: inout Presentation) {
        updateSelectedEffects(in: &presentation) { $0.effects.softEdge = radius.flatMap { $0 > 0 ? $0 : nil } }
    }

    func setInnerShadow(_ shadow: InnerShadow?, in presentation: inout Presentation) {
        updateSelectedEffects(in: &presentation) { $0.effects.innerShadow = shadow }
    }

    /// Changes the effects of every selected shape that has them. A shape
    /// whose effects come from its style takes them as its own first, so
    /// adding one keeps the rest.
    private func updateSelectedEffects(in presentation: inout Presentation, _ change: (inout SlideShape) -> Void) {
        let style = selectedSlide(in: presentation).map { SlideStyleContext(presentation: presentation, slide: $0) }
        updateSelectedShapes(edits: [.effects], in: &presentation) { shape in
            switch shape.kind {
            case .shape, .connector, .picture: break
            default: return
            }
            if !shape.hasOwnEffects, !shape.edits.contains(.effects), let style {
                let resolved = style.effects(for: shape, sources: style.sources(for: shape))
                let before = shape
                shape.shadow = resolved.shadow
                shape.reflection = resolved.reflection
                shape.effects = resolved.effects
                change(&shape)
                // Nothing changed after all: the shape stays as its style has it.
                if shape.shadow == resolved.shadow, shape.reflection == resolved.reflection, shape.effects == resolved.effects {
                    shape = before
                }
                return
            }
            change(&shape)
        }
    }

    // MARK: - 3-D

    /// The top bevel, or none.
    func setBevel(_ bevel: Shape3D.Bevel?, in presentation: inout Presentation) {
        updateSelected3D(in: &presentation) { shape3D, _ in shape3D.topBevel = bevel }
    }

    /// How far the shape stands out from the slide, in EMU.
    func setDepth(_ height: Int, in presentation: inout Presentation) {
        updateSelected3D(in: &presentation) { shape3D, _ in shape3D.extrusionHeight = max(height, 0) }
    }

    /// The camera the shape is seen through, by its `prst`; any turn of its own is dropped.
    func setCamera(_ camera: String, in presentation: inout Presentation) {
        updateSelected3D(in: &presentation) { _, scene in
            scene.camera = camera
            scene.cameraRotation = nil
        }
    }

    /// The shape's own 3-D, starting from what it is drawn with now. One
    /// left with nothing to draw goes, unless its style would give it some.
    private func updateSelected3D(in presentation: inout Presentation, _ change: (inout Shape3D, inout Scene3D) -> Void) {
        let style = selectedSlide(in: presentation).map { SlideStyleContext(presentation: presentation, slide: $0) }
        updateSelectedShapes(edits: [.effects], in: &presentation) { shape in
            switch shape.kind {
            case .shape, .picture: break
            default: return
            }
            let themed = style?.themedEffectStyle(for: shape, sources: style?.sources(for: shape) ?? [])
            var shape3D = shape.shape3D ?? themed?.shape3D ?? Shape3D()
            var scene = shape.scene3D ?? themed?.scene3D ?? Scene3D()
            change(&shape3D, &scene)
            let isPlain = shape3D.isEmpty && scene.camera == "orthographicFront" && scene.cameraRotation == nil
            if isPlain, themed?.shape3D == nil, themed?.scene3D == nil {
                shape.shape3D = nil
                shape.scene3D = nil
            } else {
                shape.shape3D = shape3D
                shape.scene3D = scene
            }
        }
    }

    // MARK: - Text warp

    /// Lays the text along a WordArt warp, or flat.
    func setTextWarp(_ warp: TextWarp?, in presentation: inout Presentation) {
        updateSelectedShapes(edits: [.text], in: &presentation) { shape in
            guard case .shape = shape.kind, shape.text != nil else { return }
            // A warp that is changed starts from its own adjust values.
            if shape.text?.properties.warp?.preset != warp?.preset { shape.text?.properties.warp = warp }
        }
    }

    /// Fills the selected shapes with a picture, added to the package.
    func setFillPicture(_ media: PreparedMedia, tiled: Bool, in presentation: inout Presentation) {
        let path = addMedia(media, to: &presentation)
        setFill(tiled ? .tiledPicture(path: path) : .picture(path: path), in: &presentation)
    }

    func setBackgroundPicture(_ media: PreparedMedia, tiled: Bool, in presentation: inout Presentation) {
        let path = addMedia(media, to: &presentation)
        setBackground(tiled ? .tiledPicture(path: path) : .picture(path: path), in: &presentation)
    }

    private func addMedia(_ media: PreparedMedia, to presentation: inout Presentation) -> String {
        let path = PackagePath.unused(prefix: "ppt/media/image", suffix: "." + media.fileExtension, taken: presentation.partNames)
        presentation.addedParts[path] = media.data
        return path
    }

    func setLine(_ change: (inout LineStyle) -> Void, in presentation: inout Presentation) {
        updateSelectedShapes(edits: [.line], in: &presentation) { shape in
            switch shape.kind {
            case .shape, .connector, .picture: break
            default: return
            }
            var line = shape.line ?? LineStyle()
            change(&line)
            shape.line = line
        }
    }

    /// Changes every selected shape that can be changed, as one change.
    func updateSelectedShapes(
        edits: Set<SlideShape.Edit>, in presentation: inout Presentation, _ change: (inout SlideShape) -> Void
    ) {
        let ids = Set(selectedShapeIDs)
        guard !ids.isEmpty else { return }
        updateSlide(in: &presentation) { slide in
            for index in slide.shapes.indices where ids.contains(slide.shapes[index].id) && slide.shapes[index].isEditable {
                let before = slide.shapes[index]
                change(&slide.shapes[index])
                if slide.shapes[index] != before { slide.shapes[index].edits.formUnion(edits) }
            }
        }
    }
}

extension Slide {
    var cameraFrame: CGRect? {
        animationTargets.last { $0.name == "Dazzle.LiveCamera" && !$0.isHidden && !$0.frame.points.isEmpty }?.frame.points
    }
}

#if DEBUG && ATELIER_SCREENSHOTS
extension EditorState {
    static var festivalComments: [SlideComment] {
        let japanese = Locale.preferredLanguages.first?.hasPrefix("ja") == true
        let reply = SlideComment(
            id: "paper", author: japanese ? "ノア" : "Noa", initials: japanese ? "ノ" : "N",
            text: japanese ? "工作部が昨年の分を保管していました。今夜、一緒に数えましょう。" :
                "The craft club saved last year’s set. Let’s count them together tonight.",
            format: .legacy
        )
        return [SlideComment(
            id: "lights", author: japanese ? "ユウカ" : "Yuuka", initials: japanese ? "ユ" : "Y",
            text: japanese ? "中庭の提灯は予算に入っていますか？" : "Did we include the courtyard lanterns in the budget?",
            position: CGPoint(x: 889, y: 38), replies: [reply], format: .legacy
        )]
    }
}
#endif
