import DazzleEngine
import PhotosUI
import UniformTypeIdentifiers
import SwiftUI

/// The Liquid Glass bar that floats over the slide, keeping what is added
/// and changed most within thumb reach.
struct FloatingActionBar: View {
    @Binding var presentation: Presentation
    @Bindable var state: EditorState
    @Bindable var menu: DeckMenuState
    @State private var replacement: PhotosPickerItem?
    /// Lets the panels this bar opens zoom out of the button that opened them.
    var namespace: Namespace.ID

    @State private var photo: PhotosPickerItem?
    /// A video being made ready, which takes a moment.
    @State private var isPreparingVideo = false

    private static let selectionActionsID = "selectionActions"

    private var selectedShape: SlideShape? { state.selectedShape(in: presentation) }
    private var canEdit: Bool { state.selectedSlide(in: presentation)?.canEditShapes ?? false }

    var body: some View {
        // The full set of groups is wider than an iPhone, so the bar scrolls
        // sideways rather than clipping its end groups.
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                GlassEffectContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        insertGroup
                        slideGroup
                        if let selectedShape {
                            selectionGroup(for: selectedShape)
                                .id(Self.selectionActionsID)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .animation(.snappy(duration: 0.2), value: state.selectedShapeID)
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: state.selectedShapeID) { _, selected in
                guard selected != nil else { return }
                withAnimation(.snappy(duration: 0.3)) { proxy.scrollTo(Self.selectionActionsID, anchor: .trailing) }
            }
        }
        .frame(height: 60)
        .sheet(isPresented: $menu.viewingModel) {
            ModelViewer(data: state.selectedModel(in: presentation), close: { menu.viewingModel = false })
        }
        .sheet(isPresented: $menu.recordingNarration) {
            NarrationRecorder(save: { data in
                state.insertAudio(data, fileExtension: "m4a", narration: true, in: &presentation)
            }, close: { menu.recordingNarration = false })
        }
        .sheet(isPresented: $menu.editingWorkbook, onDismiss: { menu.workbook = nil }) {
            WorkbookEditor(workbook: menu.workbook, save: { changes in
                menu.workbook?.applying(changes, to: &presentation) == true
            }, close: { menu.editingWorkbook = false })
        }
        .sheet(isPresented: $menu.editingDiagram) {
            DiagramOutlineEditor(draft: menu.diagram, save: { state.setDiagram($0, in: &presentation) },
                                 close: { menu.editingDiagram = false })
        }
        .sheet(isPresented: $menu.editingEquation) {
            NavigationStack {
                VStack {
                    TextField("a^2 + b^2 = c^2", text: $menu.equation).textFieldStyle(.roundedBorder)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Text(verbatim: "sum(i=1,n,i^2)    int(0,1,x)    matrix(a,b;c,d)    root(3,x)    frac(x,y)    vec(v)").font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    EquationPreview(input: menu.equation)
                }
                .padding()
                .navigationTitle("Insert.Equation")
                .navigationBarTitleDisplayMode(.inline)
                .navigationBarBackButtonHidden()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(role: .cancel) { menu.editingEquation = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(role: .confirm) {
                            state.setEquation(menu.equation, in: &presentation)
                            menu.editingEquation = false
                        }.disabled(menu.equation.isEmpty)
                    }
                }
            }.presentationDetents([.medium])
        }
        .fileImporter(isPresented: $menu.choosingFile, allowedContentTypes: [.image, .movie, .mp3, .wav, .mpeg4Audio]) { result in
            do {
                let url = try result.get()
                Task {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    await state.insertFile(url, at: nil, into: $presentation)
                }
            } catch { state.errorMessage = error.localizedDescription }
        }
        .photosPicker(isPresented: $menu.choosingReplacement, selection: $replacement, matching: .images)
        .onChange(of: replacement) { _, item in
            guard let item, let id = state.selectedShapeID else { return }
            replacement = nil
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self),
                      let media = await Task.detached(operation: { PreparedMedia(data: data) }).value else {
                    state.errorMessage = String(localized: "Error.UnreadablePicture")
                    return
                }
                guard state.selectedShapeID == id else { return }
                state.replacePicture(with: media, in: &presentation)
            }
        }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            photo = nil
            Task { await insert(item) }
        }
    }

    // MARK: - Groups

    private var insertGroup: some View {
        group {
            action("character.textbox", label: "ActionBar.TextBox") {
                state.insertTextBox(in: &presentation)
            }
            .accessibilityIdentifier("insertTextBox")
            action("cube", label: "Model.View") { menu.viewingModel = true }
            action("mic", label: "Record.Narration") { menu.recordingNarration = true }
            action("tablecells", label: "Workbook.Title") {
                menu.workbook = state.selectedWorkbook(in: presentation)
                menu.editingWorkbook = true
            }
            action("point.3.connected.trianglepath.dotted", label: "Insert.Diagram") {
                menu.diagram = state.selectedDiagram(in: presentation) ?? DiagramOutline()
                menu.editingDiagram = true
            }
            action("function", label: "Insert.Equation") {
                menu.equation = state.selectedEquation(in: presentation)?.editingText ?? ""
                menu.editingEquation = true
            }
            shapeMenu
            tableButton
            chartMenu
            let isPreparing = isPreparingVideo
            PhotosPicker(selection: $photo, matching: .any(of: [.images, .videos])) {
                ActionSymbol(name: isPreparing ? "hourglass" : "photo", isOn: isPreparing)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("insertPhoto")
            .accessibilityLabel("ActionBar.Photo")
            action("folder", label: "Menu.Insert.Choose") { menu.choosingFile = true }
                .accessibilityIdentifier("insertFile")
            action("pencil.tip.crop.circle", isOn: state.isDrawing, label: "ActionBar.Draw") {
                state.selectedShapeID = nil
                state.presentedPanel = nil
                state.isDrawing = true
            }
            .accessibilityIdentifier("draw")
        }
        .disabled(!canEdit)
    }

    private var slideGroup: some View {
        group {
            editMenu
            // Masters and layouts have no notes, comments or animations of their own.
            if !presentation.isInMasterView {
                panelAction("note.text", label: "ActionBar.Notes", panel: .notes)
                    .accessibilityIdentifier("notes")
                panelAction(
                    (state.selectedSlide(in: presentation)?.comments.isEmpty ?? true) ? "text.bubble" : "text.bubble.fill",
                    label: "ActionBar.Comments", panel: .comments
                )
                .accessibilityIdentifier("comments")
            }
            panelAction("paintpalette", label: "ActionBar.Format", panel: .format)
                .accessibilityIdentifier("format")
            if !presentation.isInMasterView {
                panelAction("sparkles", label: "ActionBar.Animations", panel: .animations)
                    .accessibilityIdentifier("animations")
            }
        }
    }

    private func selectionGroup(for shape: SlideShape) -> some View {
        group {
            action(
                "checkmark.circle", isOn: state.isSelectingMultiple, label: "ActionBar.SelectMultiple"
            ) {
                state.isSelectingMultiple.toggle()
            }
            .accessibilityIdentifier("selectMultiple")
            if shape.canHoldText, shape.isEditable, !state.hasMultipleSelection {
                action("character.cursor.ibeam", isOn: state.editingTextShapeID == shape.id, label: "ActionBar.EditText") {
                    if state.editingTextShapeID == shape.id {
                        state.endEditingText()
                    } else {
                        state.beginEditingText(shape.id)
                    }
                }
                .accessibilityIdentifier("editText")
                panelAction("textformat", label: "ActionBar.TextFormat", panel: .text)
                    .accessibilityIdentifier("textFormat")
            }
            if shape.isPicture, shape.isEditable, shape.rotation == 0, !state.hasMultipleSelection {
                action("crop", isOn: state.croppingShapeID == shape.id, label: "ActionBar.Crop") {
                    state.croppingShapeID = state.croppingShapeID == shape.id ? nil : shape.id
                }
                .accessibilityIdentifier("crop")
            }
            if case .chart(_?) = shape.kind, shape.isEditable, !state.hasMultipleSelection {
                panelAction("chart.bar.doc.horizontal", label: "ActionBar.ChartData", panel: .chart)
                    .accessibilityIdentifier("chartData")
            }
            if case .table = shape.kind, shape.isEditable, !state.hasMultipleSelection {
                TableMenu(presentation: $presentation, state: state) {
                    ActionSymbol(name: "tablecells", isOn: false)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .accessibilityIdentifier("tableActions")
                .accessibilityLabel("ActionBar.Table")
            }
            if shape.isEditable {
                AlignMenu(presentation: $presentation, state: state) {
                    ActionSymbol(name: "align.horizontal.left", isOn: false)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .accessibilityIdentifier("align")
                .accessibilityLabel("ActionBar.Align")
                arrangeMenu(for: shape)
                action("plus.square.on.square", label: "ActionBar.Duplicate") {
                    state.duplicateSelectedShape(in: &presentation)
                }
                .accessibilityIdentifier("duplicateShape")
            }
            action("trash", label: "ActionBar.Delete") {
                state.deleteSelectedShape(in: &presentation)
            }
            .accessibilityIdentifier("deleteShape")
        }
        .transition(.scale.combined(with: .opacity))
    }

    // MARK: - Menus

    private var shapeMenu: some View {
        Menu {
            Button("Play.Camera", systemImage: "video") { state.insertShape("dazzleCamera", in: &presentation) }
            ForEach(ShapeChoice.all) { choice in
                Button(choice.label, systemImage: choice.symbol) {
                    state.insertShape(choice.preset, in: &presentation)
                }
            }
        } label: {
            ActionSymbol(name: "square.on.circle", isOn: false)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityIdentifier("insertShape")
        .accessibilityLabel("ActionBar.Shape")
    }

    /// A new table, of the size picked in a popover.
    private var tableButton: some View {
        Button {
            menu.isPickingTableSize = true
        } label: {
            ActionSymbol(name: "tablecells", isOn: menu.isPickingTableSize)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("insertTable")
        .accessibilityLabel("ActionBar.Table")
        .popover(isPresented: $menu.isPickingTableSize) {
            TableSizePicker { rows, columns in
                menu.isPickingTableSize = false
                state.insertTable(rows: rows, columns: columns, in: &presentation)
            }
            .presentationCompactAdaptation(.popover)
        }
    }

    /// A new chart, by kind.
    private var chartMenu: some View {
        Menu {
            ForEach(Chart.Kind.insertable, id: \.self) { kind in
                Button {
                    state.insertChart(kind, in: &presentation)
                } label: {
                    Label(kind.label, systemImage: kind.symbol)
                }
            }
        } label: {
            ActionSymbol(name: "chart.bar", isOn: false)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityIdentifier("insertChart")
        .accessibilityLabel("ActionBar.Chart")
    }

    /// Copy, cut and paste: the selected shapes, or with none, the slide.
    private var editMenu: some View {
        Menu {
            let hasSelection = !state.selectedShapeIDs.isEmpty
            Button(hasSelection ? "Edit.Copy" : "Edit.CopySlide", systemImage: "doc.on.doc") {
                state.copySelection(in: presentation)
            }
            Button(hasSelection ? "Edit.Cut" : "Edit.CutSlide", systemImage: "scissors") {
                state.cutSelection(in: &presentation)
            }
            .disabled(!hasSelection && presentation.slides.count < 2)
            Button("Edit.Paste", systemImage: "doc.on.clipboard") {
                state.paste(in: &presentation)
            }
        } label: {
            ActionSymbol(name: "doc.on.clipboard", isOn: false)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityIdentifier("edit")
        .accessibilityLabel("ActionBar.Edit")
    }

    private func arrangeMenu(for shape: SlideShape) -> some View {
        Menu {
            Button("Arrange.Front", systemImage: "square.3.layers.3d.top.filled") {
                state.arrangeSelectedShape(.front, in: &presentation)
            }
            Button("Arrange.Forward", systemImage: "square.2.layers.3d.top.filled") {
                state.arrangeSelectedShape(.forward, in: &presentation)
            }
            Button("Arrange.Backward", systemImage: "square.2.layers.3d.bottom.filled") {
                state.arrangeSelectedShape(.backward, in: &presentation)
            }
            Button("Arrange.Back", systemImage: "square.3.layers.3d.bottom.filled") {
                state.arrangeSelectedShape(.back, in: &presentation)
            }
            GroupButtons(presentation: $presentation, state: state)
            if shape.canRotate, !state.hasMultipleSelection {
                RotateAndFlipButtons(presentation: $presentation, state: state)
            }
        } label: {
            ActionSymbol(name: "square.3.layers.3d", isOn: false)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityIdentifier("arrange")
        .accessibilityLabel("ActionBar.Arrange")
    }

    // MARK: - Building blocks

    private func group<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 8) {
            content()
        }
        .glassEffect(.regular.interactive(), in: .capsule)
    }


    private func action(
        _ name: String, isOn: Bool = false, label: LocalizedStringKey, perform: @escaping () -> Void
    ) -> some View {
        Button(action: perform) {
            ActionSymbol(name: name, isOn: isOn)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// A button that opens a panel and acts as that panel's zoom source.
    private func panelAction(_ name: String, label: LocalizedStringKey, panel: EditorPanel) -> some View {
        action(name, isOn: state.presentedPanel == panel, label: label) {
            state.presentedPanel = panel
        }
        .matchedTransitionSource(id: panel, in: namespace)
    }

    private func insert(_ item: PhotosPickerItem) async {
        if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
            isPreparingVideo = true
            defer { isPreparingVideo = false }
            do {
                guard let movie = try await item.loadTransferable(type: PickedMovie.self) else { return }
                defer { try? FileManager.default.removeItem(at: movie.url) }
                state.insertVideo(try await PreparedVideo.prepare(from: movie.url), in: &presentation)
            } catch {
                state.errorMessage = String(localized: "Error.UnreadableVideo")
            }
            return
        }
        guard let data = try? await item.loadTransferable(type: Data.self) else { return }
        let media = await Task.detached { PreparedMedia(data: data) }.value
        guard let media else {
            state.errorMessage = String(localized: "Error.UnreadablePicture")
            return
        }
        state.insertPicture(media, in: &presentation)
    }
}

/// Rows and columns added and removed around the picked cell, and the
/// table's header and banding.
struct TableMenu<Label: View>: View {
    @Binding var presentation: Presentation
    @Bindable var state: EditorState
    @ViewBuilder var label: () -> Label

    var body: some View {
        Menu {
            TableButtons(presentation: $presentation, state: state)
        } label: {
            label()
        }
    }
}

struct TableButtons: View {
    @Binding var presentation: Presentation
    @Bindable var state: EditorState

    var body: some View {
        let table = state.selectedTable(in: presentation)
        Section {
            Button("Table.RowAbove", systemImage: "arrow.up.to.line") { state.changeTable(.rowAbove, in: &presentation) }
            Button("Table.RowBelow", systemImage: "arrow.down.to.line") { state.changeTable(.rowBelow, in: &presentation) }
            Button("Table.ColumnLeft", systemImage: "arrow.left.to.line") { state.changeTable(.columnLeft, in: &presentation) }
            Button("Table.ColumnRight", systemImage: "arrow.right.to.line") { state.changeTable(.columnRight, in: &presentation) }
        }
        Section {
            Button("Table.DeleteRow", systemImage: "minus.rectangle", role: .destructive) {
                state.changeTable(.deleteRow, in: &presentation)
            }
            .disabled((table?.rows.count ?? 0) < 2)
            Button("Table.DeleteColumn", systemImage: "minus.rectangle.portrait", role: .destructive) {
                state.changeTable(.deleteColumn, in: &presentation)
            }
            .disabled((table?.columnCount ?? 0) < 2)
        }
        Section {
            ForEach(SlideTable.StyleOption.allCases, id: \.self) { option in
                Toggle(option.label, isOn: Binding(
                    get: { table?[option] ?? false },
                    set: { state.setTableOption(option, $0, in: &presentation) }
                ))
            }
        }
    }
}

/// Lining shapes up: with each other when several are selected, with the
/// slide when one is.
struct AlignMenu<Label: View>: View {
    @Binding var presentation: Presentation
    @Bindable var state: EditorState
    @ViewBuilder var label: () -> Label

    var body: some View {
        Menu {
            AlignButtons(presentation: $presentation, state: state)
        } label: {
            label()
        }
    }
}

struct AlignButtons: View {
    @Binding var presentation: Presentation
    @Bindable var state: EditorState

    private static let choices: [(EditorState.Alignment, LocalizedStringKey, String)] = [
        (.left, "Align.Left", "align.horizontal.left"),
        (.center, "Align.Center", "align.horizontal.center"),
        (.right, "Align.Right", "align.horizontal.right"),
        (.top, "Align.Top", "align.vertical.top"),
        (.middle, "Align.Middle", "align.vertical.center"),
        (.bottom, "Align.Bottom", "align.vertical.bottom"),
    ]

    var body: some View {
        Section(state.hasMultipleSelection ? "Align.ToEachOther" : "Align.ToSlide") {
            ForEach(Self.choices, id: \.2) { alignment, label, symbol in
                Button(label, systemImage: symbol) {
                    state.alignSelectedShapes(alignment, in: &presentation)
                }
            }
        }
        if state.selectedShapeIDs.count > 2 {
            Section {
                Button("Align.DistributeHorizontally", systemImage: "distribute.horizontal.center") {
                    state.distributeSelectedShapes(horizontally: true, in: &presentation)
                }
                Button("Align.DistributeVertically", systemImage: "distribute.vertical.center") {
                    state.distributeSelectedShapes(horizontally: false, in: &presentation)
                }
            }
        }
    }
}

/// Group, for several shapes; Ungroup, for a group.
struct GroupButtons: View {
    @Binding var presentation: Presentation
    @Bindable var state: EditorState

    var body: some View {
        if state.canGroupSelection {
            Section {
                Button("Arrange.Group", systemImage: "square.on.square.squareshape.controlhandles") {
                    state.groupSelectedShapes(in: &presentation)
                }
            }
        } else if let shape = state.selectedShape(in: presentation), case .group = shape.kind {
            Section {
                Button("Arrange.Ungroup", systemImage: "square.on.square.dashed") {
                    state.ungroupSelectedShape(in: &presentation)
                }
            }
        }
    }
}

/// Quarter turns and flips, for the arrange menu and the format panel.
struct RotateAndFlipButtons: View {
    @Binding var presentation: Presentation
    @Bindable var state: EditorState

    var body: some View {
        Section {
            Button("Arrange.RotateLeft", systemImage: "rotate.left") {
                state.rotateSelectedShape(clockwise: false, in: &presentation)
            }
            Button("Arrange.RotateRight", systemImage: "rotate.right") {
                state.rotateSelectedShape(clockwise: true, in: &presentation)
            }
            Button("Arrange.FlipHorizontal", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") {
                state.flipSelectedShape(horizontally: true, in: &presentation)
            }
            Button("Arrange.FlipVertical", systemImage: "arrow.up.and.down.righttriangle.up.righttriangle.down") {
                state.flipSelectedShape(horizontally: false, in: &presentation)
            }
        }
    }
}

/// A glyph in the action bar.
private struct ActionSymbol: View {
    let name: String
    let isOn: Bool

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 17))
            .frame(width: 44, height: 44)
            .foregroundStyle(isOn ? Color.accentColor : .primary)
            // A round highlight, so an active control reads as a lit key.
            .background(isOn ? Color.accentColor.opacity(0.2) : .clear, in: .circle)
            .contentShape(.circle)
    }
}
