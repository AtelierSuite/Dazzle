import DazzleEngine
import PhotosUI
import SwiftUI

/// How the selected shape's text looks: all of it, or while typing, the
/// part selected.
struct TextPanel: View {
    @Binding var presentation: Presentation
    @Bindable var state: EditorState

    private var style: RunProperties { state.effectiveRunProperties(in: presentation) }
    private var paragraph: ParagraphProperties { state.effectiveParagraphProperties(in: presentation) }
    private var styleContext: SlideStyleContext? {
        state.selectedSlide(in: presentation).map { SlideStyleContext(presentation: presentation, slide: $0) }
    }
    private var themeChoices: [ColorChoice] {
        styleContext.map(ColorChoice.themeChoices(in:)) ?? []
    }

    var body: some View {
        Form {
            Section("Format.Section.Font") {
                NavigationLink {
                    FontPicker(theme: styleContext?.theme ?? .office, selected: style.latinFont) { family in
                        state.setFontFamily(family, in: &presentation)
                    }
                } label: {
                    LabeledContent("Format.Font", value: fontName)
                }
                .accessibilityIdentifier("fontFamily")

                HStack(spacing: 12) {
                    StyleToggle(symbol: "bold", label: "Format.Bold", isOn: style.isBold ?? false) {
                        state.toggleBold(in: &presentation)
                    }
                    StyleToggle(symbol: "italic", label: "Format.Italic", isOn: style.isItalic ?? false) {
                        state.toggleItalic(in: &presentation)
                    }
                    StyleToggle(symbol: "underline", label: "Format.Underline", isOn: style.isUnderlined ?? false) {
                        state.toggleUnderline(in: &presentation)
                    }
                    StyleToggle(symbol: "strikethrough", label: "Format.Strikethrough", isOn: style.isStruckThrough ?? false) {
                        state.toggleStrikethrough(in: &presentation)
                    }
                    StyleToggle(symbol: "textformat.superscript", label: "Format.Superscript", isOn: (style.baseline ?? 0) > 0) {
                        state.toggleBaseline(superscript: true, in: &presentation)
                    }
                    StyleToggle(symbol: "textformat.subscript", label: "Format.Subscript", isOn: (style.baseline ?? 0) < 0) {
                        state.toggleBaseline(superscript: false, in: &presentation)
                    }
                }

                LabeledContent("Format.Text.Size") {
                    Stepper(
                        value: Binding(
                            get: { Double(style.size ?? 1_800) / 100 },
                            set: { state.stepFontSize(by: Int(($0 - Double(style.size ?? 1_800) / 100).rounded()), in: &presentation) }
                        ),
                        in: 6...400, step: 2
                    ) {
                        Text(verbatim: "\(Int((Double(style.size ?? 1_800) / 100).rounded())) pt")
                            .monospacedDigit()
                    }
                    .fixedSize()
                    .accessibilityIdentifier("fontSize")
                }
            }

            Section("Format.Section.TextColor") {
                ColorSwatches(
                    identifier: "textColor", choices: themeChoices + ColorChoice.system, selected: style.color
                ) { color in
                    if let color { state.setTextColor(color, in: &presentation) }
                }
            }

            Section("Format.Section.Highlight") {
                ColorSwatches(
                    identifier: "highlightColor", choices: themeChoices + ColorChoice.system, selected: style.highlight?.color,
                    allowsNone: true, isNoneSelected: style.highlight?.color == nil
                ) { color in
                    state.setTextHighlight(color, in: &presentation)
                }
            }

            Section("Format.Section.Paragraph") {
                Picker("Format.Alignment", selection: Binding(
                    get: { state.effectiveAlignment(in: presentation) },
                    set: { state.setAlignment($0, in: &presentation) }
                )) {
                    ForEach(ParagraphAlignment.allCases, id: \.self) { alignment in
                        Image(systemName: alignment.symbolName).tag(alignment)
                    }
                }
                .pickerStyle(.segmented)

                if !state.isEditingCell {
                    Picker("Format.Alignment", selection: Binding(
                        get: { state.effectiveAnchor(in: presentation) },
                        set: { state.setAnchor($0, in: &presentation) }
                    )) {
                        Label("Align.Top", systemImage: "align.vertical.top").tag(BodyProperties.Anchor.top)
                        Label("Align.Middle", systemImage: "align.vertical.center").tag(BodyProperties.Anchor.center)
                        Label("Align.Bottom", systemImage: "align.vertical.bottom").tag(BodyProperties.Anchor.bottom)
                    }
                    .labelStyle(.iconOnly)
                    .pickerStyle(.segmented)
                }

                Picker("Format.List", selection: Binding(
                    get: { state.listStyle(in: presentation) },
                    set: { state.setListStyle($0, in: &presentation) }
                )) {
                    Text("Format.List.None").tag(EditorState.ListStyleChoice.none)
                    Text("Format.List.Bullets").tag(EditorState.ListStyleChoice.bullets)
                    Text("Format.List.Numbers").tag(EditorState.ListStyleChoice.numbers)
                }
                .accessibilityIdentifier("listStyle")

                LabeledContent("Format.Indent.Level") {
                    HStack(spacing: 12) {
                        StyleToggle(symbol: "decrease.indent", label: "Format.Outdent", isOn: false) {
                            state.changeIndent(by: -1, in: &presentation)
                        }
                        .disabled((paragraph.level ?? 0) == 0)
                        StyleToggle(symbol: "increase.indent", label: "Format.Indent", isOn: false) {
                            state.changeIndent(by: 1, in: &presentation)
                        }
                    }
                }

                Picker("Format.LineSpacing", selection: Binding(
                    get: { lineSpacing },
                    set: { state.setLineSpacing($0, in: &presentation) }
                )) {
                    ForEach([1.0, 1.15, 1.5, 2.0, 2.5, 3.0], id: \.self) { multiple in
                        Text(verbatim: multiple.formatted(.number.precision(.fractionLength(0...2)))).tag(multiple)
                    }
                }
                .accessibilityIdentifier("lineSpacing")
            }

            Section {
                LinkEditor(
                    link: style.link, tooltip: style.linkTooltip, presentation: presentation,
                    onTooltipChange: { state.setTextLinkTooltip($0, in: &presentation) }
                ) { state.setTextLink($0, in: &presentation) }
            } header: {
                Text("Format.Section.Link")
            } footer: {
                Text(state.activeTextRange.map { $0.length > 0 } == true ? "Format.Link.Selection" : "Format.Link.AllText")
            }
        }
    }

    private var fontName: String {
        guard let font = style.latinFont else { return styleContext?.theme.minorFont ?? "" }
        switch font {
        case "+mj-lt", "+mj-ea": return String(format: String(localized: "Format.Font.Headings"), styleContext?.theme.majorFont ?? "")
        case "+mn-lt", "+mn-ea": return String(format: String(localized: "Format.Font.Body"), styleContext?.theme.minorFont ?? "")
        default: return font
        }
    }

    private var lineSpacing: Double {
        if case .percent(let value) = paragraph.lineSpacing {
            return [1.0, 1.15, 1.5, 2.0, 2.5, 3.0].min { abs($0 - value) < abs($1 - value) } ?? 1
        }
        return 1
    }
}

/// Every typeface the device has, led by the theme's own two when there
/// is a theme to refer to.
struct FontPicker: View {
    let theme: Theme?
    let selected: String?
    let onSelect: (String) -> Void

    @State private var search = ""
    @Environment(\.dismiss) private var dismiss

    private static let families = UIFont.familyNames.sorted()

    var body: some View {
        List {
            if search.isEmpty, let theme {
                Section("Format.Font.Theme") {
                    row(value: "+mj-lt", display: theme.majorFont,
                        label: String(format: String(localized: "Format.Font.Headings"), theme.majorFont))
                    row(value: "+mn-lt", display: theme.minorFont,
                        label: String(format: String(localized: "Format.Font.Body"), theme.minorFont))
                }
            }
            Section("Format.Font.All") {
                ForEach(Self.families.filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }, id: \.self) { family in
                    row(value: family, display: family, label: family)
                }
            }
        }
        .searchable(text: $search)
        .navigationTitle("Format.Font")
    }

    private func row(value: String, display: String, label: String) -> some View {
        Button {
            onSelect(value)
            dismiss()
        } label: {
            HStack {
                Text(verbatim: label)
                    .font(Font(FontResolver.shared.font(family: display, size: 17, bold: false, italic: false) as UIFont))
                    .foregroundStyle(.primary)
                Spacer()
                if selected == value {
                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                }
            }
        }
    }
}

/// A shape's fill, outline and stacking; or, with nothing selected, the slide's.
struct FormatPanel: View {
    @Binding var presentation: Presentation
    @Bindable var state: EditorState

    @State private var replacement: PhotosPickerItem?
    /// A slide size picked, waiting on how to scale to it.
    @State private var pendingSize: SlideSizeConverter.Preset?
    /// Whether the size fields keep the shape's proportions.
    @State private var keepProportions = false

    private var slide: Slide? { state.selectedSlide(in: presentation) }
    private var shape: SlideShape? { state.selectedShape(in: presentation) }
    private var themeChoices: [ColorChoice] {
        slide.map { ColorChoice.themeChoices(in: SlideStyleContext(presentation: presentation, slide: $0)) } ?? []
    }

    var body: some View {
        Form {
            if let shape, shape.isEditable {
                shapeSections(shape)
            } else {
                slideSections
            }
        }
    }

    @ViewBuilder
    private func shapeSections(_ shape: SlideShape) -> some View {
        if !shape.isPicture, case .shape = shape.kind, !PresetGeometry.isOpen(shape.geometry.presetName ?? "") {
            Section("Format.Section.Fill") {
                FillEditor(
                    identifier: "fillColor", fill: shape.fill ?? inheritedFill(of: shape), choices: themeChoices + ColorChoice.system,
                    onChange: { state.setFill($0 ?? .none, in: &presentation) },
                    onPicture: { state.setFillPicture($0, tiled: $1, in: &presentation) }
                )
            }
        }
        if case .table(let table) = shape.kind {
            tableSections(table)
        }
        if case .picture(let picture) = shape.kind, !state.hasMultipleSelection {
            pictureSection(shape, picture: picture)
            if let media = picture.media { playbackSection(media) }
        }
        if case .shape = shape.kind {
            outlineSection(shape)
        } else if case .connector = shape.kind {
            outlineSection(shape)
        } else if shape.isPicture {
            outlineSection(shape)
        }
        switch shape.kind {
        case .shape, .connector, .picture:
            shadowSection(shape)
            reflectionSection(shape)
            effectsSection(shape)
        default: EmptyView()
        }
        switch shape.kind {
        case .shape, .picture: threeDSection(shape)
        default: EmptyView()
        }
        if case .shape = shape.kind, shape.text != nil {
            textWarpSection(shape)
        }
        Section("Format.Section.Arrange") {
            Button("Arrange.Front", systemImage: "square.3.layers.3d.top.filled") {
                state.arrangeSelectedShape(.front, in: &presentation)
            }
            Button("Arrange.Back", systemImage: "square.3.layers.3d.bottom.filled") {
                state.arrangeSelectedShape(.back, in: &presentation)
            }
            if !state.hasMultipleSelection {
                frameFields(shape)
            }
        }
        AlignButtons(presentation: $presentation, state: state)
        GroupButtons(presentation: $presentation, state: state)
        if !state.hasMultipleSelection {
            Section {
                LinkEditor(
                    link: shape.link, tooltip: shape.linkTooltip, presentation: presentation,
                    onTooltipChange: { state.setShapeLinkTooltip($0, in: &presentation) }
                ) { state.setShapeLink($0, in: &presentation) }
            } header: {
                Text("Format.Section.Link")
            } footer: {
                Text("Format.Link.Footer")
            }
            descriptionSection(shape)
        }
        if shape.canRotate, !state.hasMultipleSelection {
            Section("Format.Section.Rotate") {
                LabeledContent("Format.Rotation") {
                    Stepper(
                        value: Binding(
                            get: { shape.rotation.rounded() },
                            set: { value in
                                state.setTransform(frame: shape.frame.points, rotation: value, of: shape.id, in: &presentation)
                            }
                        ),
                        in: -360...720, step: 1
                    ) {
                        Text(verbatim: "\(Int(shape.rotation.rounded()))°")
                            .monospacedDigit()
                    }
                    .fixedSize()
                    .accessibilityIdentifier("rotation")
                }
                RotateAndFlipButtons(presentation: $presentation, state: state)
            }
        }
    }

    /// Numeric position (X, Y) and size (W, H) fields for the selected shape,
    /// as in the Mac's Arrange section. `frame` is in points.
    private func frameFields(_ shape: SlideShape) -> some View {
        let frame = shape.frame.points
        func setFrame(x: CGFloat? = nil, y: CGFloat? = nil, width: CGFloat? = nil, height: CGFloat? = nil) {
            var frame = frame
            if let x { frame.origin.x = min(max(x, -10_000), 10_000) }
            if let y { frame.origin.y = min(max(y, -10_000), 10_000) }
            if var width {
                width = min(max(width, 0), 10_000)
                if keepProportions, frame.size.width > 0, width != frame.size.width {
                    let ratio = frame.size.height / frame.size.width
                    if ratio > 0 { width = min(width, 10_000 / ratio) }
                    frame.size.height = width * ratio
                }
                frame.size.width = width
            }
            if var height {
                height = min(max(height, 0), 10_000)
                if keepProportions, frame.size.height > 0, height != frame.size.height {
                    let ratio = frame.size.width / frame.size.height
                    if ratio > 0 { height = min(height, 10_000 / ratio) }
                    frame.size.width = height * ratio
                }
                frame.size.height = height
            }
            guard EMURect(points: frame) != shape.frame else { return }
            state.setFrame(frame, of: shape.id, in: &presentation)
        }
        return Group {
            LabeledContent("Mac.Inspector.Position") {
                HStack(spacing: 8) {
                    FrameNumberField("X", value: frame.origin.x) { setFrame(x: $0) }
                        .accessibilityIdentifier("frameX")
                    FrameNumberField("Y", value: frame.origin.y) { setFrame(y: $0) }
                        .accessibilityIdentifier("frameY")
                }
                .id(shape.id)
            }
            LabeledContent("Mac.Inspector.Size") {
                HStack(spacing: 8) {
                    FrameNumberField("Mac.Inspector.Width.Short", value: frame.size.width) { setFrame(width: $0) }
                        .accessibilityIdentifier("frameW")
                    FrameNumberField("Mac.Inspector.Height.Short", value: frame.size.height) { setFrame(height: $0) }
                        .accessibilityIdentifier("frameH")
                }
                .id(shape.id)
            }
            Toggle("Arrange.KeepProportions", isOn: $keepProportions)
                .accessibilityIdentifier("keepProportions")
        }
    }

    /// The fill a shape with none of its own gets from its style or layout.
    private func inheritedFill(of shape: SlideShape) -> Fill? {
        guard let slide else { return nil }
        let style = SlideStyleContext(presentation: presentation, slide: slide)
        return style.fill(for: shape, sources: style.sources(for: shape))?.fill
    }

    private func pictureSection(_ shape: SlideShape, picture: SlideShape.Picture) -> some View {
        Section("Format.Section.Picture") {
            PhotosPicker(selection: $replacement, matching: .images) {
                Label("Picture.Replace", systemImage: "photo.badge.arrow.down")
            }
            .accessibilityIdentifier("replacePicture")
            .onChange(of: replacement) { _, item in
                guard let item else { return }
                replacement = nil
                Task {
                    guard let data = try? await item.loadTransferable(type: Data.self),
                          let media = await Task.detached(operation: { PreparedMedia(data: data) }).value else {
                        state.errorMessage = String(localized: "Error.UnreadablePicture")
                        return
                    }
                    guard state.selectedShapeID == shape.id else { return }
                    state.replacePicture(with: media, in: &presentation)
                }
            }
            if shape.rotation == 0 {
                Button(state.croppingShapeID == shape.id ? "Picture.DoneCropping" : "Picture.Crop", systemImage: "crop") {
                    state.croppingShapeID = state.croppingShapeID == shape.id ? nil : shape.id
                    if state.croppingShapeID != nil { state.presentedPanel = nil }
                }
            }
            Button("Picture.ResetCrop", systemImage: "arrow.counterclockwise") {
                state.resetCrop(in: &presentation)
            }
            .disabled(picture.cropLeft == 0 && picture.cropTop == 0 && picture.cropRight == 0 && picture.cropBottom == 0)
        }
    }

    /// How a video or sound plays in the slideshow.
    private func playbackSection(_ media: SlideShape.Media) -> some View {
        Section {
            secondsStepper("Media.TrimStart", value: media.trimStart, identifier: "trimStart") { $0.trimStart = $1 }
            secondsStepper("Media.TrimEnd", value: media.trimEnd, identifier: "trimEnd") { $0.trimEnd = $1 }
            secondsStepper("Media.FadeIn", value: media.fadeIn, identifier: "fadeIn") { $0.fadeIn = $1 }
            secondsStepper("Media.FadeOut", value: media.fadeOut, identifier: "fadeOut") { $0.fadeOut = $1 }
            LabeledContent("Media.Volume") {
                HStack {
                    Slider(value: Binding(
                        get: { media.volume },
                        set: { value in state.setMedia(in: &presentation) { $0.volume = value } }
                    ), in: 0...1)
                    .disabled(media.isMuted)
                    Text(media.effectiveVolume, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                        .frame(minWidth: 44, alignment: .trailing)
                }
            }
            .accessibilityIdentifier("mediaVolume")
            mediaToggle("Media.Mute", isOn: media.isMuted, identifier: "mediaMute") { $0.isMuted = $1 }
            mediaToggle("Media.Loop", isOn: media.loops, identifier: "mediaLoop") { $0.loops = $1 }
            mediaToggle("Media.Rewind", isOn: media.rewinds, identifier: "mediaRewind") { $0.rewinds = $1 }
            if media.kind == .video {
                mediaToggle("Media.FullScreen", isOn: media.playsFullScreen, identifier: "mediaFullScreen") {
                    $0.playsFullScreen = $1
                }
            } else {
                mediaToggle("Media.AcrossSlides", isOn: media.playsAcrossSlides, identifier: "mediaAcrossSlides") {
                    $0.playsAcrossSlides = $1
                }
            }
            mediaToggle("Media.HideWhenStopped", isOn: media.hidesWhenNotPlaying, identifier: "mediaHide") {
                $0.hidesWhenNotPlaying = $1
            }
        } header: {
            Text("Format.Section.Playback")
        } footer: {
            Text("Format.Playback.Footer")
        }
    }

    private func secondsStepper(
        _ title: LocalizedStringKey, value: Double, identifier: String,
        set: @escaping (inout SlideShape.Media, Double) -> Void
    ) -> some View {
        LabeledContent(title) {
            Stepper(
                value: Binding(get: { value }, set: { new in state.setMedia(in: &presentation) { set(&$0, new) } }),
                in: 0...3_600, step: 0.5
            ) {
                Text(String(format: String(localized: "Media.Seconds"), value.formatted(.number.precision(.fractionLength(1)))))
                    .monospacedDigit()
            }
            .fixedSize()
            .accessibilityIdentifier(identifier)
        }
    }

    private func mediaToggle(
        _ title: LocalizedStringKey, isOn: Bool, identifier: String, set: @escaping (inout SlideShape.Media, Bool) -> Void
    ) -> some View {
        Toggle(title, isOn: Binding(get: { isOn }, set: { new in state.setMedia(in: &presentation) { set(&$0, new) } }))
            .accessibilityIdentifier(identifier)
    }

    /// What a screen reader says in place of the shape.
    private func descriptionSection(_ shape: SlideShape) -> some View {
        Section {
            TextField("Format.AltText.Placeholder", text: Binding(
                get: { shape.altText ?? "" },
                set: { state.setAltText($0, in: &presentation) }
            ), axis: .vertical)
            .lineLimit(1...4)
            .accessibilityIdentifier("altText")
        } header: {
            Text("Format.Section.AltText")
        } footer: {
            Text("Format.AltText.Footer")
        }
    }

    @ViewBuilder
    private func tableSections(_ table: SlideTable) -> some View {
        Section("Format.Section.Table") {
            ForEach(SlideTable.StyleOption.allCases, id: \.self) { option in
                Toggle(option.label, isOn: Binding(
                    get: { table[option] },
                    set: { state.setTableOption(option, $0, in: &presentation) }
                ))
                .accessibilityIdentifier("table.\(option.rawValue)")
            }
        }
        if let position = state.selectedCell, let cell = table.cell(at: position) {
            Section("Format.Section.CellFill") {
                ColorSwatches(
                    identifier: "cellFill", choices: themeChoices + ColorChoice.system,
                    selected: { if case .solid(let color) = cell.fill { return color } else { return nil } }(),
                    allowsNone: true, isNoneSelected: cell.fill == Fill.none
                ) { color in
                    state.setCellFill(color.map(Fill.solid) ?? Fill.none, in: &presentation)
                }
            }
        }
    }

    private func outlineSection(_ shape: SlideShape) -> some View {
        Section("Format.Section.Outline") {
            ColorSwatches(
                identifier: "lineColor", choices: themeChoices + ColorChoice.system,
                selected: { if case .solid(let color) = shape.line?.fill { return color } else { return nil } }(),
                allowsNone: true, isNoneSelected: shape.line?.fill == Fill.none
            ) { color in
                state.setLine({ $0.fill = color.map(Fill.solid) ?? Fill.none }, in: &presentation)
            }
            LabeledContent("Format.Outline.Width") {
                let width = EMU.points(shape.line?.width ?? 12_700)
                Stepper(
                    value: Binding(
                        get: { width },
                        set: { value in state.setLine({ $0.width = EMU.from(points: max(value, 0.25)) }, in: &presentation) }
                    ),
                    in: 0.25...24, step: 0.75
                ) {
                    Text(verbatim: String(format: "%.2g pt", width))
                        .monospacedDigit()
                }
                .fixedSize()
            }
            Picker("Format.Outline.Dash", selection: Binding(
                get: { shape.line?.dash ?? "solid" },
                set: { dash in state.setLine({ $0.dash = dash }, in: &presentation) }
            )) {
                ForEach(FormatChoices.dashes, id: \.0) { value, label in
                    Text(label).tag(value)
                }
            }
            .accessibilityIdentifier("lineDash")
            // Arrowheads only show on lines that have ends.
            if shape.kind == .connector || PresetGeometry.isOpen(shape.geometry.presetName ?? "") {
                Picker("Format.Outline.Start", selection: Binding(
                    get: { shape.line?.head ?? "none" },
                    set: { head in state.setLine({ $0.head = head == "none" ? nil : head }, in: &presentation) }
                )) {
                    ForEach(FormatChoices.lineEnds, id: \.0) { value, label in Text(label).tag(value) }
                }
                .accessibilityIdentifier("lineStart")
                Picker("Format.Outline.End", selection: Binding(
                    get: { shape.line?.tail ?? "none" },
                    set: { tail in state.setLine({ $0.tail = tail == "none" ? nil : tail }, in: &presentation) }
                )) {
                    ForEach(FormatChoices.lineEnds, id: \.0) { value, label in Text(label).tag(value) }
                }
                .accessibilityIdentifier("lineEnd")
            }
        }
    }

    private func shadowSection(_ shape: SlideShape) -> some View {
        Section("Format.Section.Shadow") {
            Picker("Format.Shadow", selection: Binding(
                get: { FormatChoices.shadows.first { $0.shadow == shape.shadow }?.id ?? (shape.shadow == nil ? "none" : "custom") },
                set: { id in
                    guard let choice = FormatChoices.shadows.first(where: { $0.id == id }) else { return }
                    state.setShadow(choice.shadow, in: &presentation)
                }
            )) {
                ForEach(FormatChoices.shadows, id: \.id) { choice in
                    Text(choice.label).tag(choice.id)
                }
                if shape.shadow != nil, !FormatChoices.shadows.contains(where: { $0.shadow == shape.shadow }) {
                    Text("Shadow.Custom").tag("custom")
                }
            }
            .accessibilityIdentifier("shadow")
        }
    }

    private func reflectionSection(_ shape: SlideShape) -> some View {
        Section("Format.Section.Reflection") {
            Picker("Format.Reflection", selection: Binding(
                get: {
                    FormatChoices.reflections.first { $0.reflection == shape.reflection }?.id
                        ?? (shape.reflection == nil ? "none" : "custom")
                },
                set: { id in
                    guard let choice = FormatChoices.reflections.first(where: { $0.id == id }) else { return }
                    state.setReflection(choice.reflection, in: &presentation)
                }
            )) {
                ForEach(FormatChoices.reflections, id: \.id) { choice in
                    Text(choice.label).tag(choice.id)
                }
                if shape.reflection != nil, !FormatChoices.reflections.contains(where: { $0.reflection == shape.reflection }) {
                    Text("Reflection.Custom").tag("custom")
                }
            }
            .accessibilityIdentifier("reflection")
        }
    }

    /// Glow, soft edges and inner shadow.
    private func effectsSection(_ shape: SlideShape) -> some View {
        Section("Format.Section.Effects") {
            Picker("Format.Glow", selection: Binding(
                get: { shape.effects.glow.map { EMU.points($0.radius) } ?? 0 },
                set: { points in
                    let color = shape.effects.glow?.color ?? FormatChoices.glowColor(.scheme("accent1"))
                    state.setGlow(points > 0 ? Glow(radius: EMU.from(points: points), color: color) : nil, in: &presentation)
                }
            )) {
                Text("Effect.None").tag(0.0)
                ForEach(FormatChoices.glowSizes, id: \.self) { points in
                    Text(verbatim: Self.points(points)).tag(points)
                }
                if let glow = shape.effects.glow, !FormatChoices.glowSizes.contains(EMU.points(glow.radius)) {
                    Text(verbatim: Self.points(EMU.points(glow.radius))).tag(EMU.points(glow.radius))
                }
            }
            .accessibilityIdentifier("glow")
            if let glow = shape.effects.glow {
                Text("Format.Glow.Color").font(.footnote).foregroundStyle(.secondary)
                ColorSwatches(
                    identifier: "glowColor", choices: themeChoices + ColorChoice.system,
                    selected: { var color = glow.color; color.transforms.removeAll { $0.name == "alpha" }; return color }()
                ) { color in
                    if let color { state.setGlowColor(color, in: &presentation) }
                }
            }
            Picker("Format.SoftEdges", selection: Binding(
                get: { shape.effects.softEdge.map(EMU.points) ?? 0 },
                set: { points in state.setSoftEdge(points > 0 ? EMU.from(points: points) : nil, in: &presentation) }
            )) {
                Text("Effect.None").tag(0.0)
                ForEach(FormatChoices.softEdgeSizes, id: \.self) { points in
                    Text(verbatim: Self.points(points)).tag(points)
                }
                if let softEdge = shape.effects.softEdge, !FormatChoices.softEdgeSizes.contains(EMU.points(softEdge)) {
                    Text(verbatim: Self.points(EMU.points(softEdge))).tag(EMU.points(softEdge))
                }
            }
            .accessibilityIdentifier("softEdges")
            Picker("Format.InnerShadow", selection: Binding(
                get: {
                    FormatChoices.innerShadows.first { $0.shadow == shape.effects.innerShadow }?.id
                        ?? (shape.effects.innerShadow == nil ? "none" : "custom")
                },
                set: { id in
                    guard let choice = FormatChoices.innerShadows.first(where: { $0.id == id }) else { return }
                    state.setInnerShadow(choice.shadow, in: &presentation)
                }
            )) {
                ForEach(FormatChoices.innerShadows, id: \.id) { choice in
                    Text(choice.label).tag(choice.id)
                }
                if shape.effects.innerShadow != nil,
                   !FormatChoices.innerShadows.contains(where: { $0.shadow == shape.effects.innerShadow }) {
                    Text("Shadow.Custom").tag("custom")
                }
            }
            .accessibilityIdentifier("innerShadow")
        }
    }

    /// Bevel, depth and the camera that shows the depth.
    private func threeDSection(_ shape: SlideShape) -> some View {
        Section("Format.Section.ThreeD") {
            Picker("Format.Bevel", selection: Binding(
                get: { shape.shape3D?.topBevel?.preset ?? "none" },
                set: { preset in state.setBevel(preset == "none" ? nil : Shape3D.Bevel(preset: preset), in: &presentation) }
            )) {
                Text("Effect.None").tag("none")
                ForEach(FormatChoices.bevels, id: \.0) { value, label in Text(label).tag(value) }
                if let preset = shape.shape3D?.topBevel?.preset, !FormatChoices.bevels.contains(where: { $0.0 == preset }) {
                    Text(verbatim: preset).tag(preset)
                }
            }
            .accessibilityIdentifier("bevel")
            LabeledContent("Format.Depth") {
                let depth = EMU.points(shape.shape3D?.extrusionHeight ?? 0)
                Stepper(
                    value: Binding(
                        get: { depth },
                        set: { value in state.setDepth(EMU.from(points: value), in: &presentation) }
                    ),
                    in: FormatChoices.depthRange, step: 6
                ) {
                    Text(verbatim: Self.points(depth)).monospacedDigit()
                }
                .fixedSize()
                .accessibilityIdentifier("depth")
            }
            Picker("Format.Camera", selection: Binding(
                get: { shape.scene3D?.camera ?? "orthographicFront" },
                set: { state.setCamera($0, in: &presentation) }
            )) {
                ForEach(FormatChoices.cameras, id: \.0) { value, label in Text(label).tag(value) }
                if let camera = shape.scene3D?.camera, !FormatChoices.cameras.contains(where: { $0.0 == camera }) {
                    Text("Shadow.Custom").tag(camera)
                }
            }
            .accessibilityIdentifier("camera")
        }
    }

    /// The WordArt warp the text is laid along.
    private func textWarpSection(_ shape: SlideShape) -> some View {
        Section("Format.Section.TextWarp") {
            Picker("Format.TextWarp", selection: Binding(
                get: { shape.text?.properties.warp?.preset ?? "textNoShape" },
                set: { preset in state.setTextWarp(preset == "textNoShape" ? nil : TextWarp(preset: preset), in: &presentation) }
            )) {
                Text("Effect.None").tag("textNoShape")
                ForEach(FormatChoices.textWarps, id: \.0) { value, label in Text(label).tag(value) }
                if let preset = shape.text?.properties.warp?.preset, preset != "textNoShape",
                   !FormatChoices.textWarps.contains(where: { $0.0 == preset }) {
                    Text(verbatim: preset).tag(preset)
                }
            }
            .accessibilityIdentifier("textWarp")
        }
    }

    private static func points(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...1))) + " pt"
    }

    @ViewBuilder
    private func transitionSection(for slide: Slide) -> some View {
        let transition = slide.shownTransition
        let choice = transition.flatMap(TransitionChoice.init)
        Section("Transition.Title") {
            Picker("Animation.Effect", selection: Binding(
                get: { transition == nil ? "none" : choice?.id ?? "other" },
                set: { id in
                    guard id != "other" else { return }
                    let chosen = TransitionChoice(named: id)?.transition(direction: transition?.travelDirection ?? .left)
                    state.setTransition(chosen, in: &presentation)
                }
            )) {
                Text("Effect.None").tag("none")
                ForEach(TransitionChoice.all) { Text($0.label).tag($0.id) }
                if transition != nil, choice == nil { Text("Transition.Other").tag("other") }
            }
            .accessibilityIdentifier("transitionEffect")
            if let transition, let choice {
                if choice.hasDirection {
                    Picker("Animation.Direction", selection: Binding(
                        get: { transition.travelDirection ?? .left },
                        set: { state.setTransition(choice.transition(direction: $0, duration: transition.duration), in: &presentation) }
                    )) {
                        ForEach(choice.availableDirections, id: \.self) { Text($0.label).tag($0) }
                    }
                    .accessibilityIdentifier("transitionDirection")
                }
                if transition.canMirror {
                    Toggle("Arrange.FlipHorizontal", isOn: Binding(
                        get: { transition.mirroredHorizontally },
                        set: { value in
                            var changed = transition
                            changed.mirroredHorizontally = value
                            state.setTransition(changed, in: &presentation)
                        }
                    ))
                    Toggle("Arrange.FlipVertical", isOn: Binding(
                        get: { transition.mirroredVertically },
                        set: { value in
                            var changed = transition
                            changed.mirroredVertically = value
                            state.setTransition(changed, in: &presentation)
                        }
                    ))
                }
                LabeledContent("Animation.Duration") {
                    Stepper(
                        value: Binding(get: { transition.duration }, set: { seconds in
                            var changed = transition
                            changed.duration = min(max((seconds * 100).rounded() / 100, 0.1), 60)
                            state.setTransition(changed, in: &presentation)
                        }),
                        in: 0.1...60, step: transition.duration < 2 ? 0.25 : 0.5
                    ) {
                        Text(transition.duration.formatted(.number.precision(.fractionLength(0...2))) + " " + String(localized: "Advance.Seconds"))
                            .monospacedDigit()
                    }
                    .fixedSize()
                }
            }
            if transition == nil || choice != nil {
                Button("Advance.ApplyToAll", systemImage: "square.stack.3d.down.right") {
                    state.setTransition(transition, toAll: true, in: &presentation)
                }
                .accessibilityIdentifier("transitionToAll")
            }
        }
    }

    @ViewBuilder
    private var slideSections: some View {
        if let slide {
            Section {
                FillEditor(
                    identifier: "background",
                    fill: { if case .fill(let fill) = slide.background { return fill } else { return nil } }(),
                    choices: themeChoices + ColorChoice.system, noneIsAutomatic: true,
                    onChange: { state.setBackground($0, in: &presentation) },
                    onPicture: { state.setBackgroundPicture($0, tiled: $1, in: &presentation) }
                )
            } header: {
                Text("Format.Section.Background")
            } footer: {
                Text("Format.Background.Footer")
            }

            if presentation.isInMasterView {
                if slide.role != .master {
                    Section("MasterView.Section.Layout") {
                        CommitTextField("MasterView.LayoutName", text: slide.layoutName ?? "") { name in
                            state.renameLayout(slide.id, to: name, in: &presentation)
                        }
                        .accessibilityIdentifier("layoutName")
                    }
                }
            } else {
                Section("Format.Section.Presentation") {
                    Picker("Format.SlideSize", selection: Binding(
                        get: { SlideSizeConverter.Preset.matching(presentation.slideSize) },
                        set: { pendingSize = $0 }
                    )) {
                        ForEach(SlideSizeConverter.Preset.allCases) { preset in
                            Text(preset.label).tag(Optional(preset))
                        }
                        if SlideSizeConverter.Preset.matching(presentation.slideSize) == nil {
                            Text("SlideSize.Custom").tag(SlideSizeConverter.Preset?.none)
                        }
                    }
                    .accessibilityIdentifier("slideSize")
                    NavigationLink {
                        SlideshowSettingsView(presentation: $presentation, state: state)
                    } label: {
                        Text("Show.Title")
                    }
                    .accessibilityIdentifier("slideshowSettings")
                    NavigationLink {
                        CustomShowsView(presentation: $presentation, state: state)
                    } label: {
                        LabeledContent("CustomShow.Title") {
                            if !presentation.customShows.isEmpty { Text(verbatim: "\(presentation.customShows.count)") }
                        }
                    }
                    .accessibilityIdentifier("customShows")
                    .confirmationDialog(
                        "SlideSize.Scaling.Title", isPresented: Binding(get: { pendingSize != nil }, set: { if !$0 { pendingSize = nil } }),
                        titleVisibility: .visible
                    ) {
                        Button("SlideSize.Scaling.EnsureFit") {
                            if let pendingSize { state.setSlideSize(pendingSize, scaling: .ensureFit, in: &presentation) }
                            pendingSize = nil
                        }
                        Button("SlideSize.Scaling.Maximize") {
                            if let pendingSize { state.setSlideSize(pendingSize, scaling: .maximize, in: &presentation) }
                            pendingSize = nil
                        }
                    } message: {
                        Text("SlideSize.Scaling.Message")
                    }
                }

                Section {
                    Toggle("Advance.Automatically", isOn: Binding(
                        get: { slide.autoAdvanceAfter != nil },
                        set: { state.setAutoAdvance($0 ? 5 : nil, in: &presentation) }
                    ))
                    .accessibilityIdentifier("autoAdvance")
                    if let seconds = slide.autoAdvanceAfter {
                        LabeledContent("Advance.After") {
                            Stepper(
                                value: Binding(get: { seconds }, set: { state.setAutoAdvance(max($0, 0.5), in: &presentation) }),
                                in: 0.5...3_600, step: seconds < 5 ? 0.5 : 1
                            ) {
                                Text(seconds.formatted(.number.precision(.fractionLength(0...1))) + " " + String(localized: "Advance.Seconds"))
                                    .monospacedDigit()
                            }
                            .fixedSize()
                        }
                        Toggle("Advance.OnTap", isOn: Binding(
                            get: { slide.advancesOnClick },
                            set: { state.setAdvancesOnClick($0, in: &presentation) }
                        ))
                    }
                    Button("Advance.ApplyToAll", systemImage: "square.stack.3d.down.right") {
                        state.setAutoAdvance(slide.autoAdvanceAfter, toAll: true, in: &presentation)
                        state.setAdvancesOnClick(slide.advancesOnClick, toAll: true, in: &presentation)
                    }
                } header: {
                    Text("Format.Section.Advance")
                } footer: {
                    Text("Advance.Footer")
                }

                transitionSection(for: slide)

                Section("Format.Section.Slide") {
                    Picker("Format.Slide.Layout", selection: Binding(
                        get: { slide.layoutPath },
                        set: { state.setLayout($0, in: &presentation) }
                    )) {
                        ForEach(presentation.resources.orderedLayouts, id: \.path) { layout in
                            Text(verbatim: layout.name).tag(layout.path)
                        }
                    }
                    .disabled(!slide.canEditShapes)
                    .accessibilityIdentifier("slideLayout")
                    Toggle("Format.Slide.Hidden", isOn: Binding(
                        get: { slide.isHidden },
                        set: { _ in state.toggleHidden(slide.id, in: &presentation) }
                    ))
                }
            }
            if let shape, !shape.isEditable {
                Section {
                    Label("Format.Locked", systemImage: "lock")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// The selected slide's speaker notes, as the presenter will see them.
struct NotesPanel: View {
    @Binding var presentation: Presentation
    @Bindable var state: EditorState

    var body: some View {
        TextEditor(text: Binding(
            get: { state.selectedSlide(in: presentation)?.notes ?? "" },
            set: { state.setNotes($0, in: &presentation) }
        ))
        .scrollContentBackground(.hidden)
        .padding(.horizontal, 12)
        .overlay(alignment: .topLeading) {
            if state.selectedSlide(in: presentation)?.notes.isEmpty ?? true {
                Text("Notes.Placeholder")
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 17)
                    .padding(.vertical, 8)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityIdentifier("notesEditor")
    }
}

/// Exporting slides as a PDF or as pictures.
struct ExportPanel: View {
    var presentation: Presentation
    @Bindable var state: EditorState
    var name: String

    @State private var options = ExportOptions()
    /// The movie made for sharing, and how far making it has got.
    @State private var video: URL?
    @State private var videoProgress: Double?
    @State private var renderID = UUID()
    @State private var videoTask: Task<Void, Never>?

    private var slides: [Slide] {
        switch options.scope {
        case .current:
            return state.storedSlide(in: presentation).map { [$0] } ?? []
        case .all:
            return presentation.slides.filter { options.includesHiddenSlides || !$0.isHidden }
        case .chosen:
            return presentation.slides.filter { options.chosenSlideIDs.contains($0.id) }
        }
    }

    var body: some View {
        Form {
            Section {
                Picker("Export.Format", selection: $options.format) {
                    Text("Export.Format.PDF").tag(ExportOptions.Format.pdf)
                    Text("Export.Format.Images").tag(ExportOptions.Format.images)
                    Text("Export.Format.Video").tag(ExportOptions.Format.video)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }

            Section("Export.Section.Slides") {
                Picker("Export.Scope", selection: $options.scope) {
                    Text("Export.Scope.Current").tag(ExportOptions.Scope.current)
                    Text("Export.Scope.All").tag(ExportOptions.Scope.all)
                    Text("Export.Scope.Chosen").tag(ExportOptions.Scope.chosen)
                }
                if options.scope == .all, presentation.slides.contains(where: \.isHidden) {
                    Toggle("Export.IncludeHidden", isOn: $options.includesHiddenSlides)
                }
                if options.scope == .chosen {
                    slidePicker
                }
            }

            if options.format == .pdf {
                Section("Export.Section.Layout") {
                    Picker("Export.Layout", selection: Binding(
                        get: { Self.layoutKind(options.pageLayout) },
                        set: { kind in
                            options.pageLayout = switch kind {
                            case 1: .notes
                            case 2: .handouts(perPage: 3)
                            default: .slides
                            }
                        }
                    )) {
                        Text("Export.Layout.Slides").tag(0)
                        Text("Export.Layout.Notes").tag(1)
                        Text("Export.Layout.Handouts").tag(2)
                    }
                    if case .handouts(let count) = options.pageLayout {
                        Picker("Export.Layout.PerPage", selection: Binding(
                            get: { count }, set: { options.pageLayout = .handouts(perPage: $0) }
                        )) {
                            ForEach(SlideExporter.PageLayout.handoutCounts, id: \.self) { count in
                                Text(verbatim: String(count)).tag(count)
                            }
                        }
                    }
                }
            }

            if options.format == .video {
                Section("Export.Section.Video") {
                    Picker("Export.Resolution", selection: $options.resolution) {
                        Text(verbatim: "720p").tag(ExportOptions.Resolution.standard)
                        Text(verbatim: "1080p").tag(ExportOptions.Resolution.high)
                        Text(verbatim: "4K").tag(ExportOptions.Resolution.ultra)
                    }
                    LabeledContent("Export.SecondsPerSlide") {
                        Stepper(value: $options.secondsPerSlide, in: 1...60, step: 1) {
                            Text(String(format: String(localized: "Export.Seconds"), Int(options.secondsPerSlide)))
                                .monospacedDigit()
                        }
                        .fixedSize()
                    }
                }
            }

            if options.format == .images {
                Section("Export.Section.Images") {
                    Picker("Export.ImageFormat", selection: $options.imageFormat) {
                        Text(verbatim: "PNG").tag(SlideExporter.ImageFormat.png)
                        Text(verbatim: "JPEG").tag(SlideExporter.ImageFormat.jpeg)
                    }
                    Picker("Export.Resolution", selection: $options.resolution) {
                        ForEach(ExportOptions.Resolution.allCases) { resolution in
                            Text(verbatim: "\(resolution.rawValue) × \(Int(Double(resolution.rawValue) / presentation.slideSize.aspectRatio))")
                                .tag(resolution)
                        }
                    }
                }
            }

            Section {
                shareButton
                    .frame(maxWidth: .infinity)
                    .disabled(slides.isEmpty)
                if options.format == .pdf {
                    Button("Export.Print", systemImage: "printer") { print() }
                        .frame(maxWidth: .infinity)
                        .disabled(slides.isEmpty)
                        .accessibilityIdentifier("print")
                }
            } footer: {
                Text(String.localizedStringWithFormat(String(localized: "Export.Count"), slides.count))
                    .frame(maxWidth: .infinity)
            }
        }
        .onChange(of: options) { _, _ in
            cancelVideo()
            video = nil
        }
        .onDisappear { cancelVideo() }
        .onAppear {
            options.format = state.exportFormat
            if let slide = state.selectedSlide(in: presentation) { options.chosenSlideIDs = [slide.id] }
        }
    }

    @ViewBuilder
    private var shareButton: some View {
        let label = Label("Export.Share", systemImage: "square.and.arrow.up").fontWeight(.semibold)
        switch options.format {
        case .pdf:
            ShareLink(
                item: PDFExport(presentation: presentation, slides: slides, name: name, layout: options.pageLayout),
                preview: SharePreview(name, image: Image(systemName: "doc.richtext"))
            ) { label }
            .accessibilityIdentifier("sharePDF")
        case .images:
            let numbered = slides.map { slide in
                let number = (presentation.index(of: slide.id) ?? 0) + 1
                return SlideImageExport(
                    presentation: presentation, slide: slide,
                    name: slides.count == 1 && options.scope == .current
                        ? "\(name) \(number)" : String(format: "%@ %03d", name, number),
                    format: options.imageFormat, width: options.resolution.rawValue
                )
            }
            ShareLink(items: numbered) { export in
                SharePreview(export.name, image: Image(systemName: "photo"))
            } label: {
                label
            }
            .accessibilityIdentifier("shareImages")
        case .video:
            if let video {
                ShareLink(item: video) { label }
                    .accessibilityIdentifier("shareVideo")
            } else if let videoProgress {
                VStack(spacing: 6) {
                    ProgressView(value: videoProgress)
                    Button(role: .cancel) { cancelVideo() }
                }
            } else {
                Button {
                    makeVideo()
                } label: {
                    Label("Export.MakeVideo", systemImage: "film").fontWeight(.semibold)
                }
                .accessibilityIdentifier("makeVideo")
            }
        }
    }

    private static func layoutKind(_ layout: SlideExporter.PageLayout) -> Int {
        switch layout {
        case .slides: 0
        case .notes: 1
        case .handouts: 2
        }
    }

    private func print() {
        let data = SlideExporter.pdf(of: slides, in: presentation, title: name, layout: options.pageLayout)
        let controller = UIPrintInteractionController.shared
        let info = UIPrintInfo.printInfo()
        info.jobName = name
        info.outputType = .general
        controller.printInfo = info
        controller.printingItem = data
        controller.present(animated: true)
    }

    private func cancelVideo() {
        renderID = UUID()
        videoTask?.cancel()
        videoTask = nil
        videoProgress = nil
    }

    /// Renders the movie in the background, then offers it to share.
    private func makeVideo() {
        let slides = slides
        let presentation = presentation
        let width = options.resolution.rawValue
        // Slides that move on by themselves keep their own time.
        let durations = slides.map { $0.autoAdvanceAfter ?? options.secondsPerSlide }
        let name = name
        let id = UUID()
        renderID = id
        videoProgress = 0
        videoTask = Task {
            do {
                let directory = FileManager.default.temporaryDirectory
                    .appending(path: "Share-\(UUID().uuidString)", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let url = directory.appending(path: "\(ExportFile.sanitized(name)).mp4")
                let render = Task.detached(priority: .userInitiated) {
                    try await VideoExporter.export(
                        slides, of: presentation, width: width, durations: durations, to: url
                    ) { fraction in
                        Task { @MainActor in if renderID == id && videoProgress != nil { videoProgress = fraction } }
                    }
                }
                try await withTaskCancellationHandler { try await render.value } onCancel: { render.cancel() }
                try Task.checkCancellation()
                guard renderID == id else { return }
                video = url
            } catch {
                guard renderID == id, !Task.isCancelled else { return }
                state.errorMessage = error.localizedDescription
            }
            videoTask = nil
            videoProgress = nil
        }
    }

    private var slidePicker: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 10)], spacing: 10) {
            ForEach(Array(presentation.slides.enumerated()), id: \.element.id) { index, slide in
                let isChosen = options.chosenSlideIDs.contains(slide.id)
                Button {
                    if isChosen {
                        options.chosenSlideIDs.remove(slide.id)
                    } else {
                        options.chosenSlideIDs.insert(slide.id)
                    }
                } label: {
                    SlideThumbnail(presentation: presentation, slide: slide, number: index + 1, isSelected: isChosen)
                        .overlay(alignment: .topTrailing) {
                            Image(systemName: isChosen ? "checkmark.circle.fill" : "circle")
                                .symbolRenderingMode(.multicolor)
                                .font(.system(size: 18))
                                .foregroundStyle(isChosen ? Color.accentColor : .white)
                                .shadow(radius: 2)
                                .padding(4)
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 6)
    }
}

/// A round toggle for a text style, lit when on.
struct StyleToggle: View {
    let symbol: String
    let label: LocalizedStringKey
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .frame(width: 40, height: 40)
                .foregroundStyle(isOn ? Color.accentColor : .primary)
                .background(isOn ? Color.accentColor.opacity(0.2) : Color.primary.opacity(0.06), in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
    }
}

/// A numeric text field for a shape's frame, in points, that hands its value
/// back when it is left or submitted rather than on every keystroke.
private struct FrameNumberField: View {
    let label: LocalizedStringKey
    let value: Double
    let commit: (Double) -> Void

    @State private var draft = ""
    @State private var committedDraft: String?
    @FocusState private var isFocused: Bool

    init(_ label: LocalizedStringKey, value: Double, commit: @escaping (Double) -> Void) {
        self.label = label
        self.value = value
        self.commit = commit
    }

    var body: some View {
        TextField(label, text: $draft)
            .focused($isFocused)
            .keyboardType(.numbersAndPunctuation)
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            .frame(width: 76)
            .textFieldStyle(.roundedBorder)
            .onAppear { draft = Self.text(value) }
            .onChange(of: value) { _, new in if !isFocused { draft = Self.text(new) } }
            .onChange(of: isFocused) { _, focused in
                if focused {
                    committedDraft = nil
                } else {
                    commitDraft()
                    draft = Self.text(value)
                }
            }
            .onSubmit { commitDraft() }
            .onDisappear { commitDraft() }
    }

    private func commitDraft() {
        let entered = draft.trimmingCharacters(in: .whitespaces)
        guard entered != Self.text(value), entered != committedDraft else { return }
        guard let parsed = Double(entered) ?? (try? Double(entered, format: .number)) else {
            draft = Self.text(value)
            return
        }
        committedDraft = entered
        commit(parsed)
    }

    private static func text(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value.rounded())) : String(format: "%.1f", value)
    }
}
