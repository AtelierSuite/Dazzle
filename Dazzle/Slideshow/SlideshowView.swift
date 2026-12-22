import DazzleEngine
import SwiftUI

/// The slideshow, full screen.
///
/// Alone, the device shows the audience the slides. With an external
/// display connected, the display shows the slides and the device becomes
/// the presenter's view: the slide now and next, the notes, and the time.
struct SlideshowView: View {
    var session: PresentationSession

    var body: some View {
        Group {
            if session.hasExternalDisplay {
                PresenterView(session: session)
            } else {
                AudienceControls(session: session)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if session.isRehearsing, !session.hasExternalDisplay, let start = session.startedAt {
                Text(start, style: .timer).monospacedDigit().fixedSize().padding(8)
                    .background(.ultraThinMaterial, in: Capsule()).padding().allowsHitTesting(false)
            }
        }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(action: handleKey)
        .statusBarHidden()
        .preferredColorScheme(.dark)
        .modifier(MacroAlerts(session: session))
    }

    /// Arrows, space and return step through, as presentation clickers send.
    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        switch press.key {
        case .rightArrow, .downArrow, .space, .return, .pageDown:
            session.next()
        case .leftArrow, .upArrow, .pageUp, .delete:
            session.previous()
        case .escape:
            session.end()
        case .home:
            session.go(toPosition: 0)
        case .end:
            session.go(toPosition: session.slideCount - 1)
        default:
            guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
            switch press.characters.lowercased() {
            case "c": session.showsCamera.toggle()
            case "n": session.next()
            case "p": session.previous()
            case "q": session.end()
            case "b", ".", "w": session.toggleBlank()
            default: return .ignored
            }
        }
        return .handled
    }
}

/// What a macro asks, and why one failed.
private struct MacroAlerts: ViewModifier {
    var session: PresentationSession
    @State private var text = ""
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        content
            .alert(session.macroPrompt?.title ?? "", isPresented: .constant(session.macroPrompt != nil), presenting: session.macroPrompt) { prompt in
                if prompt.defaultText != nil {
                    TextField("", text: $text)
                }
                ForEach(prompt.buttons, id: \.self) { button in
                    Button(button.title, role: button == .cancel ? .cancel : nil) {
                        if button == .ok, let link = prompt.link { openURL(link) }
                        session.answerMacro(button: button.rawValue, text: button == .ok ? text : nil)
                    }
                }
            } message: { prompt in
                Text(prompt.text)
            }
            .onChange(of: session.macroPrompt) { text = session.macroPrompt?.defaultText ?? "" }
            .alert(
                MacroExecutionResult.failureTitle,
                isPresented: Binding(get: { session.macroFailure != nil }, set: { if !$0 { session.dismissMacroFailure() } }),
                presenting: session.macroFailure
            ) { _ in
                Button("Common.OK") { session.dismissMacroFailure() }
            } message: { failure in
                Text(failure)
            }
    }
}

/// The audience's view on the device itself, with touch controls: tap to
/// move on, tap the left edge or swipe to go back.
private struct AudienceControls: View {
    var session: PresentationSession
    @State private var showsControls = true
    @State private var hideTask: Task<Void, Never>?
    @State private var size = CGSize.zero
    @Environment(\.openURL) private var openURL

    var body: some View {
        AudienceView(session: session, showsMediaControls: true)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 30).onEnded { value in
                    guard session.tool == .off, abs(value.translation.width) > abs(value.translation.height) else { return }
                    if value.translation.width < 0 { session.next() } else { session.previous() }
                }
            )
            .simultaneousGesture(
                SpatialTapGesture().onEnded { value in
                    defer { revealControls() }
                    guard session.tool == .off else { return }
                    if let presentation = session.presentation,
                       let point = SlideGeometry.slidePoint(value.location, in: size, slideSize: presentation.slideSize.points) {
                        // A video or sound plays or pauses.
                        if let media = session.mediaShape(at: point) {
                            session.media.toggle(media)
                            return
                        }
                        if session.trigger(at: point) { return }
                        // A link on the slide goes where it leads.
                        if let link = session.link(at: point) {
                            if let url = session.follow(link) { openURL(url) }
                            return
                        }
                    }
                    // The left fifth goes back; anywhere else goes on, unless the slide only moves on by itself.
                    if value.location.x < 120 {
                        session.previous()
                    } else if session.advancesOnTap {
                        session.next()
                    } else {
                        // A kiosk show doesn't move on by a tap, but notices it.
                        session.noteActivity()
                    }
                }
            )
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("slideshow")
            .overlay(alignment: .top) {
                if showsControls || session.tool != .off { controls.transition(.opacity) }
            }
            .animation(.easeInOut(duration: 0.25), value: showsControls)
            .onAppear(perform: revealControls)
            .onDisappear { hideTask?.cancel() }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Button("Slideshow.End", systemImage: "xmark") { session.end() }
                .labelStyle(.iconOnly)
                .frame(width: 44, height: 44)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityIdentifier("endSlideshow")
            Spacer()
            Button("Play.Camera", systemImage: session.showsCamera ? "video.slash" : "video") { session.showsCamera.toggle() }
                .labelStyle(.iconOnly).frame(width: 44, height: 44).glassEffect(.regular.interactive(), in: .circle)
            MarkTools(session: session)
            Text(String(format: String(localized: "Slideshow.Position"), session.position + 1, session.slideCount))
                .font(.subheadline.monospacedDigit().weight(.medium))
                .padding(.horizontal, 14)
                .frame(height: 44)
                .glassEffect(.regular, in: .capsule)
            Spacer()
            Button(
                session.isBlanked ? "Slideshow.Unblank" : "Slideshow.Blank",
                systemImage: session.isBlanked ? "eye" : "eye.slash"
            ) {
                session.toggleBlank()
            }
            .labelStyle(.iconOnly)
            .frame(width: 44, height: 44)
            .glassEffect(.regular.interactive(), in: .circle)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private func revealControls() {
        showsControls = true
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            showsControls = false
        }
    }
}

/// The presenter's view, while the audience watches an external display.
struct PresenterView: View {
    var session: PresentationSession
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.openURL) private var openURL
    @State private var currentSize = CGSize.zero

    var body: some View {
        VStack(spacing: 12) {
            header
            if horizontalSizeClass == .compact {
                VStack(spacing: 12) {
                    currentSlide
                    HStack(alignment: .top, spacing: 12) {
                        nextSlide.frame(maxWidth: 160)
                        notes
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 16) {
                    currentSlide
                        .frame(maxWidth: .infinity)
                    VStack(alignment: .leading, spacing: 12) {
                        nextSlide
                        notes
                    }
                    .frame(width: 320)
                }
            }
            Spacer(minLength: 0)
            controls
        }
        .padding(16)
        .background(Color(white: 0.07).ignoresSafeArea())
        .foregroundStyle(.white)
        .accessibilityIdentifier("presenterView")
    }

    private var header: some View {
        HStack {
            MarkTools(session: session)
            Label("Presenter.Connected", systemImage: "display")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
            Spacer()
            if let startedAt = session.startedAt {
                Text(startedAt, style: .timer)
                    .font(.title3.monospacedDigit().weight(.semibold))
                    .accessibilityLabel("Presenter.Elapsed")
            }
            Spacer()
            Button("Slideshow.End", systemImage: "xmark") { session.end() }
                .buttonStyle(.plain)
                .padding(.horizontal, 14)
                .frame(height: 36)
                .glassEffect(.regular.interactive(), in: .capsule)
                .accessibilityIdentifier("endSlideshow")
        }
    }

    @ViewBuilder
    private var currentSlide: some View {
        if let presentation = session.presentation, let slide = session.currentSlide {
            ShowingSlideView(session: session, presentation: presentation, slide: slide)
                .aspectRatio(presentation.slideSize.aspectRatio, contentMode: .fit)
                // The presenter can follow the slide's links from here.
                .onGeometryChange(for: CGSize.self) { $0.size } action: { currentSize = $0 }
                .overlay {
                    MediaOverlay(slide: slide, slideSize: presentation.slideSize.points, playback: session.media, showsControls: true)
                }
                .overlay { SlideMarks(session: session, interactive: true) }
                .onTapGesture { location in
                    guard session.tool == .off, let point = SlideGeometry.slidePoint(location, in: currentSize, slideSize: presentation.slideSize.points) else {
                        return
                    }
                    if let media = session.mediaShape(at: point) {
                        session.media.toggle(media)
                    } else if !session.trigger(at: point), let link = session.link(at: point), let url = session.follow(link) {
                        openURL(url)
                    }
                }
                .clipShape(.rect(cornerRadius: 8))
                .overlay {
                    if session.isBlanked {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(.black.opacity(0.7))
                            .overlay(Label("Presenter.Blanked", systemImage: "eye.slash").font(.headline))
                    }
                }
        }
    }

    @ViewBuilder
    private var nextSlide: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Presenter.Next")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if let presentation = session.presentation, let slide = session.nextSlide {
                SlideView(presentation: presentation, slide: slide)
                    .aspectRatio(presentation.slideSize.aspectRatio, contentMode: .fit)
                    .clipShape(.rect(cornerRadius: 6))
                    .opacity(0.9)
            } else {
                RoundedRectangle(cornerRadius: 6)
                    .fill(.white.opacity(0.08))
                    .aspectRatio(session.presentation?.slideSize.aspectRatio ?? 16 / 9, contentMode: .fit)
                    .overlay(Text("Presenter.End").font(.caption).foregroundStyle(.secondary))
            }
        }
    }

    private var notes: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Presenter.Notes")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ScrollView {
                Text(session.currentSlide?.notes.nilIfEmpty ?? String(localized: "Presenter.NoNotes"))
                    .font(.title3)
                    .foregroundStyle(session.currentSlide?.notes.isEmpty ?? true ? .secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var controls: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                Button("Slideshow.Previous", systemImage: "chevron.backward") { session.previous() }
                    .labelStyle(.iconOnly)
                    .font(.title2.weight(.semibold))
                    .frame(width: 72, height: 56)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .disabled(session.position == 0)
                Text(String(format: String(localized: "Slideshow.Position"), session.position + 1, session.slideCount))
                    .font(.headline.monospacedDigit())
                    .frame(minWidth: 90)
                Button(
                    session.isBlanked ? "Slideshow.Unblank" : "Slideshow.Blank",
                    systemImage: session.isBlanked ? "eye" : "eye.slash"
                ) {
                    session.toggleBlank()
                }
                .labelStyle(.iconOnly)
                .frame(width: 56, height: 56)
                .glassEffect(.regular.interactive(), in: .circle)
                Button("Play.Camera", systemImage: session.showsCamera ? "video.slash" : "video") { session.showsCamera.toggle() }
                    .labelStyle(.iconOnly).frame(width: 48, height: 48).glassEffect(.regular.interactive(), in: .circle)
                Button("Slideshow.Next", systemImage: "chevron.forward") { session.next() }
                    .labelStyle(.iconOnly)
                    .font(.title2.weight(.semibold))
                    .frame(width: 120, height: 56)
                    .glassEffect(.regular.tint(Color.accentColor.opacity(0.5)).interactive(), in: .capsule)
                    .accessibilityIdentifier("nextSlide")
            }
            .buttonStyle(.plain)
        }
    }
}

/// The slide a slideshow is on, its animations playing as it is tapped through.
struct ShowingSlideView: View {
    var session: PresentationSession
    var presentation: Presentation
    var slide: Slide

    var body: some View {
        if let showing = session.transition {
            TransitionPlayer(showing: showing, presentation: presentation, incoming: slide)
                .id(showing.id)
        } else {
            TimelineView(.animation(paused: !session.isAnimating)) { timeline in
                SlideView(presentation: presentation, slide: slide, options: options(at: timeline.date))
            }
        }
    }

    private func options(at date: Date) -> SlideRenderer.Options {
        var options = SlideRenderer.Options.slideshow
        options.animation = session.animationFrame(at: date)
        return options
    }
}

/// A slide's transition playing: the slide left and the slide arriving,
/// drawn as pictures for each moment of the effect.
private struct TransitionPlayer: View {
    var showing: PresentationSession.ShowingTransition
    var presentation: Presentation
    var incoming: Slide
    @State private var pictures: (width: Int, outgoing: CGImage?, incoming: CGImage?, fromBackground: CGImage?, toBackground: CGImage?)?
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas(rendersAsynchronously: false) { context, size in
                let slideSize = presentation.slideSize.points
                guard slideSize.width > 0, slideSize.height > 0 else { return }
                let frame = showing.transition.frame(progress: showing.progress(at: timeline.date), size: slideSize)
                context.withCGContext { cgContext in
                    cgContext.scaleBy(x: size.width / slideSize.width, y: size.height / slideSize.height)
                    if let pictures {
                        frame.draw(in: cgContext, size: slideSize, outgoing: pictures.outgoing, incoming: pictures.incoming,
                                   outgoingBackground: pictures.fromBackground, incomingBackground: pictures.toBackground)
                    } else {
                        frame.draw(in: cgContext, size: slideSize) { content, cgContext in
                            renderer(for: content).draw(in: cgContext, size: slideSize)
                        }
                    }
                    // A Morph's shared shapes, on their way, over the rest cross-fading.
                    showing.morph?.draw(
                        progress: showing.progress(at: timeline.date), in: cgContext, size: slideSize, presentation: presentation
                    )
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { draw(width: $0) }
        .accessibilityElement()
        .accessibilityLabel(incoming.title ?? String(localized: "Slide.Untitled"))
        .accessibilityValue(incoming.accessibilitySummary)
    }

    private func renderer(for content: TransitionFrame.Content) -> SlideRenderer {
        var options = SlideRenderer.Options.slideshow
        options.animation = content.isOutgoing ? showing.outgoingFrame : showing.incomingFrame
        options.drawsBackground = !showing.transition.separatesBackground || content.isBackground
        // A Morph draws the shapes the slides share itself.
        if let morph = showing.morph { options.animation = morph.rest(of: content) }
        var slide = content.isOutgoing ? showing.outgoing : incoming
        if content.isBackground { slide.shapes = [] }
        return SlideRenderer(presentation: presentation, slide: slide, options: options)
    }

    /// Pictures of both slides at the size they show, drawn once.
    private func draw(width: CGFloat) {
        let pixels = Int((width * displayScale).rounded())
        guard pixels > 0, pictures?.width != pixels else { return }
        func picture(_ content: TransitionFrame.Content) -> CGImage? {
            let renderer = renderer(for: content)
            return SlideExporter.cgImage(of: renderer.slide, in: presentation, width: pixels, opaque: renderer.options.drawsBackground, options: renderer.options)
        }
        let separate = showing.transition.separatesBackground
        pictures = (pixels, picture(.outgoing), picture(.incoming),
                    separate ? picture(.outgoingBackground) : nil, separate ? picture(.incomingBackground) : nil)
    }
}

/// Turning a point in a view that shows a slide, fitted and centred, into
/// a point on the slide.
enum SlideGeometry {
    static func slidePoint(_ location: CGPoint, in size: CGSize, slideSize: CGSize) -> CGPoint? {
        guard size.width > 0, size.height > 0, slideSize.width > 0, slideSize.height > 0 else { return nil }
        let scale = min(size.width / slideSize.width, size.height / slideSize.height)
        let shown = CGSize(width: slideSize.width * scale, height: slideSize.height * scale)
        let origin = CGPoint(x: (size.width - shown.width) / 2, y: (size.height - shown.height) / 2)
        let point = CGPoint(x: (location.x - origin.x) / scale, y: (location.y - origin.y) / scale)
        guard point.x >= 0, point.y >= 0, point.x <= slideSize.width, point.y <= slideSize.height else { return nil }
        return point
    }
}


private struct MarkTools: View {
    let session: PresentationSession

    var body: some View {
        Menu {
            Button("Play.Pointer", systemImage: "laser.burst") { session.tool = .laser }
            Button("ActionBar.Draw", systemImage: "pencil.tip") { session.tool = .pen }
            Button("Play.Clear", systemImage: "eraser") { session.clearMarks() }
            Button("Common.Done", systemImage: "checkmark") { session.tool = .off }
        } label: {
            Image(systemName: session.tool == .laser ? "laser.burst" : "pencil.tip")
                .foregroundStyle(session.tool == .off ? Color.white : .red)
                .frame(width: 44, height: 44)
                .glassEffect(.regular.interactive(), in: .circle)
        }.accessibilityLabel("ActionBar.Draw")
    }
}

struct SlideMarks: View {
    let session: PresentationSession
    let interactive: Bool
    @State private var marking = false

    var body: some View {
        let strokes = session.strokes
        let pointer = session.pointer
        GeometryReader { proxy in
            Canvas { context, size in
                func point(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * size.width, y: p.y * size.height) }
                for stroke in strokes {
                    var path = Path()
                    path.addLines(stroke.map(point))
                    context.stroke(path, with: .color(.red), style: StrokeStyle(lineWidth: size.width / 240, lineCap: .round, lineJoin: .round))
                }
                if let pointer {
                    let p = point(pointer)
                    let radius = size.width / 110
                    context.fill(Path(ellipseIn: CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2)), with: .color(.red))
                }
            }
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                let p = CGPoint(x: value.location.x / max(proxy.size.width, 1), y: value.location.y / max(proxy.size.height, 1))
                session.mark(p, starting: !marking)
                marking = true
            }.onEnded { _ in
                session.pointer = nil
                marking = false
            })
        }
        .clipped()
        .allowsHitTesting(interactive && session.tool != .off)
    }
}
