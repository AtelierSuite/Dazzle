import DazzleEngine
import Foundation
import Observation
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// The slideshow in progress, if any.
///
/// One for the whole app: the device showing the presenter's controls, an
/// external display showing the audience the slide, and the watch acting
/// as a remote all follow the same session.
@MainActor
@Observable
final class PresentationSession {
    static let shared = PresentationSession()

    private(set) var presentation: Presentation?
    private(set) var title = ""
    /// Indices into the presentation's slides, in showing order.
    private(set) var order: [Int] = []
    /// Where in `order` the slideshow is.
    private(set) var position = 0
    /// Where to come back to as each custom show a link started ends, the
    /// latest last.
    private var returnPoints: [(order: [Int], position: Int)] = []
    private(set) var isPresenting = false
    private(set) var startedAt: Date?
    enum Tool { case off, laser, pen }
    var tool = Tool.off { didSet { pointer = nil } }
    var pointer: CGPoint?
    private(set) var strokes: [[CGPoint]] = []

    func mark(_ point: CGPoint, starting: Bool) {
        switch tool {
        case .off: break
        case .laser: pointer = point
        case .pen:
            if starting || strokes.isEmpty { strokes.append([point]) }
            strokes[strokes.count - 1].append(point)
        }
    }

    func clearMarks() {
        pointer = nil
        strokes.removeAll()
    }

    private(set) var isRehearsing = false
    private(set) var timings: [Slide.ID: Double] = [:]
    private var recording: (id: Slide.ID, start: TimeInterval)?

    private func record(until next: Slide.ID?) {
        guard isRehearsing else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let recording { timings[recording.id] = now - recording.start }
        recording = next.map { ($0, now) }
    }
    /// The audience sees black, while the presenter keeps their place.
    var showsCamera = false
    private(set) var isBlanked = false
    /// The editor window the slideshow was started from.
    private(set) var ownerID: UUID?
    /// The slide on screen when the last slideshow ended, so the editor can
    /// pick up where the presenter left off.
    private(set) var lastShownSlideID: Slide.ID?
    /// External displays currently showing the audience view.
    private(set) var externalDisplayCount = 0
    /// The current slide's videos and sounds.
    let media = MediaPlayback()
    /// Whether the show starts over after its last slide.
    private(set) var loops = false
    /// How the presentation asks to be played.
    private(set) var settings = SlideshowSettings()
    /// The order the show started in, which a kiosk show goes back to when left alone.
    private var startingOrder: [Int] = []
    /// Starting a kiosk show over, once it has been left alone long enough.
    @ObservationIgnored private var restartTask: Task<Void, Never>?
    /// How many of the current slide's animation steps have begun.
    @ObservationIgnored private var mediaTasks: [UUID: Task<Void, Never>] = [:]
    private var buttonVisibility: [Int: Bool] = [:]
    @ObservationIgnored private var macroRun: (run: MacroRun, slideIndex: Int, slideID: Slide.ID)?
    @ObservationIgnored private var macroTask: Task<Void, Never>?
    private(set) var macroPrompt: MacroPrompt?
    private(set) var macroFailure: String?
    private var clicks: [Int: (count: Int, start: Date, duration: Double)] = [:]
    private(set) var builds = 0
    /// When the latest of them began.
    private(set) var buildStartedAt = Date.distantPast
    /// Whether an animation is running, so views showing the slide redraw
    /// every frame only while there is something to see.
    private(set) var isAnimating = false
    @ObservationIgnored private var animatingTask: Task<Void, Never>?
    /// The transition onto the current slide, while it plays.
    private(set) var transition: ShowingTransition?
    @ObservationIgnored private var transitionTask: Task<Void, Never>?
    /// Zooms followed that come back to their slide, the latest last.
    private(set) var zoomReturns: [ZoomReturn] = []
    /// Moving on by itself, after the current slide's time.
    @ObservationIgnored private var advanceTask: Task<Void, Never>?
    /// What the running wait is for, so publishing again does not restart it.
    @ObservationIgnored private var advanceFor: (position: Int, builds: Int, blanked: Bool, presenting: Bool)?

    var hasExternalDisplay: Bool { externalDisplayCount > 0 }

    var currentSlide: Slide? { slide(atPosition: position) }
    var nextSlide: Slide? { slide(atPosition: position + 1) }
    var slideCount: Int { order.count }
    var isAtEnd: Bool { position >= order.count - 1 }

    func slide(atPosition index: Int) -> Slide? {
        guard let presentation, order.indices.contains(index) else { return nil }
        return presentation.slides[order[index]]
    }

    // MARK: - Starting and stopping

    /// Starts the slideshow from a slide, or a custom show from its start.
    func start(_ presentation: Presentation, title: String, fromSlide slideIndex: Int, customShow: CustomShow.ID? = nil, owner: UUID, rehearse: Bool = false) {
        self.presentation = presentation
        self.title = title
        endMacro()
        order = presentation.slideshowOrder(customShow: customShow)
        returnPoints = []
        // Starting on a hidden slide starts on the next one that shows.
        position = customShow != nil ? 0 : order.firstIndex { $0 >= slideIndex } ?? 0
        isBlanked = false
        startedAt = Date()
        ownerID = owner
        settings = presentation.showSettings
        isRehearsing = rehearse
        timings.removeAll()
        recording = nil
        if rehearse {
            settings.isKiosk = false
            settings.usesTimings = false
            settings.loops = false
        }
        loops = settings.playsInLoop
        startingOrder = order
        zoomReturns = []
        isPresenting = true
        beginSlide()
        if let slide = currentSlide { media.playTransitionSound(of: slide, in: presentation) }
        noteActivity()
        publish()
    }

    func end() {
        showsCamera = false
        guard isPresenting else { return }
        clearMarks()
        tool = .off
        record(until: nil)
        isRehearsing = false
        lastShownSlideID = currentSlide?.id
        isPresenting = false
        isBlanked = false
        startedAt = nil
        ownerID = nil
        presentation = nil
        endMacro()
        order = []
        returnPoints = []
        position = 0
        zoomReturns = []
        builds = 0
        cancelMediaTasks()
        isAnimating = false
        animatingTask?.cancel()
        restartTask?.cancel()
        restartTask = nil
        finishTransition()
        publish()
    }

    // MARK: - Moving

    /// A kiosk show moves on only by its timings and links, never by a tap or key.
    var isKiosk: Bool { settings.isKiosk }

    /// Plays the slide's next animation step, or with none left, moves on,
    /// as a tap or key asks.
    func next() {
        noteActivity()
        guard !isKiosk else { return }
        advance()
    }

    /// Plays the slide's next animation step, or with none left, moves on.
    private func advance() {
        guard isPresenting else { return }
        if transition != nil {
            // A tap while the slide arrives finishes its arrival.
            finishTransition()
            buildStartedAt = min(buildStartedAt, Date())
            trackAnimation()
            advanceFor = nil
        } else if isBlanked {
            isBlanked = false
        } else if hasStepsLeft {
            builds += 1
            buildStartedAt = Date()
            trackAnimation()
            playMedia(inStep: builds - 1)
        } else if let back = zoomReturns.last, order.indices.contains(position), order[position] == back.lastSlide {
            // The zoom's slides are done: back out to the slide it is on.
            zoomReturns.removeLast()
            returnFromZoom(back)
        } else if position < order.count - 1 {
            move(to: position + 1)
        } else if let back = returnPoints.popLast() {
            // A custom show played from a link comes back to the link's slide, as it was left.
            move(to: back.position, in: back.order, fullyBuilt: true)
        } else if loops {
            move(to: 0)
        } else {
            // Moving on from the last slide ends the show, as in Keynote.
            return end()
        }
        publish()
    }

    /// Whether a tap on the slide moves the show on: as the slide says, but
    /// always while animations wait for one.
    var advancesOnTap: Bool { !isKiosk && (isRehearsing || hasStepsLeft || (currentSlide?.advancesOnClick ?? true)) }

    /// Whether the current slide has animations still to play.
    var hasStepsLeft: Bool { builds < (currentSlide?.animationTimeline.steps.count ?? 0) }

    /// Waits out the current slide's time, if it has one, after its running
    /// animations settle, then moves on.
    private func scheduleAdvance() {
        let now = (position: position, builds: builds, blanked: isBlanked, presenting: isPresenting)
        if let advanceFor, advanceFor == now { return }
        advanceFor = now
        advanceTask?.cancel()
        advanceTask = nil
        guard isPresenting, !isBlanked, settings.followsTimings, let seconds = currentSlide?.autoAdvanceAfter else { return }
        let shown = (position, builds)
        let wait = max(seconds, 0.1) + max(animationTimeLeft, transitionTimeLeft)
        guard wait.isFinite else { return }
        advanceTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self, self.isPresenting, self.position == shown.0, self.builds == shown.1,
                  !self.isBlanked else { return }
            self.advanceFor = nil
            self.advance()
        }
    }

    /// Takes back the last animation step, or with none played, goes back a
    /// slide, as a tap or key asks.
    func previous() {
        noteActivity()
        guard !isKiosk else { return }
        stepBack()
    }

    /// Takes back the last animation step, or with none played, goes back a slide.
    private func stepBack() {
        guard isPresenting else { return }
        // Going back is straight back, without a transition.
        if transition != nil {
            finishTransition()
            buildStartedAt = min(buildStartedAt, Date())
        }
        if settings.showsAnimations, builds > (currentSlide?.animationTimeline.initiallyBegun ?? 0) {
            // Back to how the slide looked before the step, without playing it backwards.
            builds -= 1
            buildStartedAt = .distantPast
            isBlanked = false
            trackAnimation()
            return publish()
        }
        guard position > 0 else { return }
        isBlanked = false
        position -= 1
        // Going back finds a slide as it was left: every animation played.
        beginSlide(fullyBuilt: true)
        publish()
    }

    /// Goes to a slide of the show, as the presenter asks.
    func go(toPosition index: Int) {
        noteActivity()
        guard !isKiosk else { return }
        jump(to: index)
    }

    private func jump(to index: Int) {
        guard isPresenting, order.indices.contains(index) else { return }
        isBlanked = false
        if index == position {
            finishTransition()
            beginSlide()
        } else {
            move(to: index)
        }
        publish()
    }

    // MARK: - Transitions

    /// A slide's transition playing: from how the last slide was left, to
    /// how this one first looks.
    struct ShowingTransition: Identifiable {
        let id = UUID()
        var transition: SlideTransition
        var outgoing: Slide
        var outgoingFrame: AnimationFrame?
        var incomingFrame: AnimationFrame?
        /// The shapes the two slides share, when the transition is a Morph.
        var morph: SlideMorph?
        var startedAt: Date

        /// How far through it is at `date`, from 0 to 1.
        func progress(at date: Date) -> Double {
            guard transition.duration > 0 else { return 1 }
            return min(max(date.timeIntervalSince(startedAt) / transition.duration, 0), 1)
        }
    }

    /// Moves on to another slide, playing its transition, or `transition`
    /// in its place: one in the order given, when the show changes to a
    /// custom show and back. `fullyBuilt`, it shows with every animation played.
    private func move(
        to index: Int, in newOrder: [Int]? = nil, transition replacement: SlideTransition? = nil, fullyBuilt: Bool = false
    ) {
        let outgoing = currentSlide
        let outgoingFrame = animationFrame(at: Date())
        finishTransition()
        if let newOrder { order = newOrder }
        position = index
        // A zoom plays in place of the slide's transition, and so without its sound.
        if replacement == nil, let presentation, let incoming = currentSlide {
            media.playTransitionSound(of: incoming, in: presentation)
        }
        if let outgoing, let incoming = currentSlide, let transition = (replacement ?? incoming.transition)?.played(
            reduceMotion: Self.prefersReducedMotion, seed: position
        ), transition.isAnimated {
            let showing = ShowingTransition(
                transition: transition, outgoing: outgoing, outgoingFrame: outgoingFrame, incomingFrame: nil, startedAt: Date()
            )
            self.transition = showing
            let id = showing.id
            transitionTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(transition.duration))
                guard !Task.isCancelled, let self, self.transition?.id == id else { return }
                self.transition = nil
            }
        }
        beginSlide(fullyBuilt: fullyBuilt)
        if !fullyBuilt, let presentation, let slide = currentSlide, var showing = transition {
            // The slide's first animations wait for it to arrive.
            showing.incomingFrame = slide.animations.isEmpty ? nil : slide.animationTimeline.frame(
                begun: builds, elapsed: 0, shapes: slide.shapes, slideSize: presentation.slideSize.points
            )
            if showing.transition.effect == .morph {
                showing.morph = SlideMorph(
                    from: showing.outgoing, to: slide, outgoingFrame: showing.outgoingFrame, incomingFrame: showing.incomingFrame
                )
            }
            transition = showing
        }
    }

    private func finishTransition() {
        transitionTask?.cancel()
        transitionTask = nil
        transition = nil
    }

    /// Seconds until the transition playing now ends.
    private var transitionTimeLeft: Double {
        guard let transition else { return 0 }
        return max(transition.transition.duration - Date().timeIntervalSince(transition.startedAt), 0)
    }

    /// With Reduce Motion on, transitions that move are played as cross-fades.
    static var prefersReducedMotion: Bool {
        #if os(iOS)
        UIAccessibility.isReduceMotionEnabled
        #elseif os(macOS)
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #else
        false
        #endif
    }

    // MARK: - Animations

    private func contains(_ point: CGPoint, in shape: SlideShape) -> Bool {
        let box = shape.frame.points
        let angle = -shape.rotation * .pi / 180
        let dx = point.x - box.midX, dy = point.y - box.midY
        return abs(dx * cos(angle) - dy * sin(angle)) <= box.width / 2 &&
            abs(dx * sin(angle) + dy * cos(angle)) <= box.height / 2
    }

    private var interactiveSlide: Slide? {
        guard var slide = currentSlide else { return nil }
        if !buttonVisibility.isEmpty {
            for index in slide.shapes.indices {
                if let visible = buttonVisibility[slide.shapes[index].shapeID] {
                    slide.shapes[index].isHidden = !visible
                }
            }
        }
        return slide
    }

    func trigger(at point: CGPoint) -> Bool {
        guard settings.showsAnimations, !isBlanked, let slide = interactiveSlide else { return false }
        let groups = slide.playbackTriggers
        let hasProject = presentation?.hasMacros == true
        guard !groups.isEmpty || !slide.visibilityButtons.isEmpty || hasProject else { return false }
        for shape in slide.animationTargets.reversed() {
            guard contains(point, in: shape) else { continue }
            let actions = slide.visibilityButtons[shape.shapeID]
            if let actions {
                let targets = slide.buttonTargets
                for (id, action) in actions {
                    guard let initial = targets[id] else { continue }
                    buttonVisibility[id] = action == .toggle ? !(buttonVisibility[id] ?? initial) : action == .show
                }
                noteActivity()
            } else if hasProject, let macro = Presentation.macroButtonName(for: shape) {
                startMacro(macro, clickedShapeID: shape.shapeID)
                noteActivity()
                return true
            }
            guard let effects = groups[shape.shapeID] else {
                if actions != nil { return true }
                continue
            }
            let timeline = AnimationTimeline(animations: effects)
            guard !timeline.steps.isEmpty else { return actions != nil }
            let index = (clicks[shape.shapeID]?.count ?? 0) % timeline.steps.count
            playMedia(inStep: index, timeline: timeline)
            clicks[shape.shapeID] = (index + 1, Date(), timeline.duration(ofStep: index))
            noteActivity()
            trackAnimation()
            return true
        }
        return false
    }

    // MARK: - Macros

    private func startMacro(_ name: String, clickedShapeID: Int) {
        guard macroRun == nil, let presentation, let slide = currentSlide, order.indices.contains(position) else { return }
        let run = MacroRun(name, in: presentation, slideIndex: order[position], clickedShapeID: clickedShapeID,
                           visibility: buttonVisibility, name: title)
        macroFailure = nil
        macroRun = (run, order[position], slide.id)
        continueMacro()
    }

    func answerMacro(button: Int, text: String? = nil) {
        guard macroPrompt != nil else { return }
        macroPrompt = nil
        macroRun?.run.answer(MacroAnswer(button: button, text: text))
        noteActivity()
        continueMacro()
    }

    func dismissMacroFailure() { macroFailure = nil }

    private func continueMacro() {
        guard let run = macroRun?.run else { return }
        macroTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { run.execute() }.value
            guard !Task.isCancelled else { return }
            self?.finishMacro(result)
        }
    }

    private func finishMacro(_ result: MacroExecutionResult) {
        guard isPresenting, let (_, slideIndex, slideID) = macroRun else { return }
        if let prompt = result.prompt {
            macroPrompt = prompt
            return
        }
        macroRun = nil
        macroFailure = result.failure
        guard result.failure == nil else { return }
        if result.didModifyPresentation { presentation = result.presentation }
        guard currentSlide?.id == slideID else { return }
        buttonVisibility.merge(result.visibilityChanges[slideIndex] ?? [:]) { $1 }
        if let link = result.navigation { _ = follow(link) }
        noteActivity()
    }

    private func endMacro() {
        macroTask?.cancel()
        macroTask = nil
        macroRun = nil
        macroPrompt = nil
        macroFailure = nil
    }

    func animationFrame(at date: Date) -> AnimationFrame? {
        guard let presentation, let slide = currentSlide,
              !slide.animations.isEmpty || !slide.opaqueAnimationSteps.isEmpty || !slide.triggeredAnimations.isEmpty
              || !slide.triggeredSteps.isEmpty || !buttonVisibility.isEmpty else { return nil }
        var frame = slide.animationTimeline.frame(
            begun: builds, elapsed: date.timeIntervalSince(buildStartedAt), shapes: slide.shapes,
            slideSize: presentation.slideSize.points, triggered: settings.showsAnimations ? slide.playbackTriggers : [:],
            clicks: clicks.mapValues { ($0.count, date.timeIntervalSince($0.start)) }
        )
        slide.applyingVisibility(buttonVisibility, to: &frame)
        return frame
    }

    /// Starts the slide now showing: the animations that run as it appears
    /// begin, the rest wait for taps.
    private func beginSlide(fullyBuilt: Bool = false) {
        cancelMediaTasks()
        clicks.removeAll()
        buttonVisibility.removeAll()
        clearMarks()
        record(until: currentSlide?.id)
        let timeline = currentSlide?.animationTimeline
        // Without animations, every slide shows as it ends up.
        if fullyBuilt || !settings.showsAnimations {
            builds = timeline?.steps.count ?? 0
            buildStartedAt = .distantPast
        } else {
            builds = timeline?.initiallyBegun ?? 0
            buildStartedAt = Date().addingTimeInterval(transitionTimeLeft)
            if builds > 0 {
                media.show(currentSlide, in: presentation)
                playMedia(inStep: 0, opening: true)
            }
        }
        trackAnimation()
    }

    /// Seconds until the step playing now settles.
    private var animationTimeLeft: Double {
        guard builds > 0, let timeline = currentSlide?.animationTimeline else { return 0 }
        return max(timeline.duration(ofStep: builds - 1) - Date().timeIntervalSince(buildStartedAt), 0)
    }

    private func trackAnimation() {
        animatingTask?.cancel()
        let remaining = max(animationTimeLeft, transitionTimeLeft, clicks.values.map { $0.duration + $0.start.timeIntervalSinceNow }.max() ?? 0)
        isAnimating = remaining > 0
        guard isAnimating, remaining.isFinite else { return }
        animatingTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(remaining))
            guard !Task.isCancelled else { return }
            self?.isAnimating = false
        }
    }

    /// Starts the videos and sounds a step plays, as PowerPoint does on the click that reaches them.
    private func playMedia(inStep index: Int, timeline: AnimationTimeline? = nil, opening: Bool = false) {
        guard let slide = currentSlide else { return }
        let steps = (timeline ?? slide.animationTimeline).steps
        guard steps.indices.contains(index) else { return }
        let start = ContinuousClock.now
        for entry in steps[index] {
            if let sound = entry.animation.sound, entry.start.isFinite, entry.start < 2_000_000 {
                let id = entry.animation.id
                mediaTasks.removeValue(forKey: id)?.cancel()
                mediaTasks[id] = Task { [weak self] in
                    if entry.start > 0 { try? await Task.sleep(until: start.advanced(by: .seconds(entry.start)), clock: .continuous) }
                    guard !Task.isCancelled, let self, let presentation else { return }
                    media.playSound(sound, in: presentation)
                    mediaTasks[id] = nil
                }
                continue
            }
            guard let command = entry.animation.mediaCommand, entry.animation.category == .other("mediacall"),
                  let shape = slide.animationTargets.first(where: { $0.shapeID == entry.animation.shapeID }),
                  case .picture(let picture) = shape.kind, let settings = picture.media,
                  !settings.isNarration || self.settings.playsNarration else { continue }
            let id = entry.animation.id, target = shape.id, position = entry.animation.mediaPosition
            mediaTasks.removeValue(forKey: id)?.cancel()
            guard entry.start.isFinite, entry.start < 2_000_000 else { continue }
            if entry.start <= 0 {
                if !opening || command != .play || !settings.playsAutomatically || position > 0 {
                    media.perform(command, on: target, position: position)
                }
            } else {
                mediaTasks[id] = Task { [weak self] in
                    try? await Task.sleep(until: start.advanced(by: .seconds(entry.start)), clock: .continuous)
                    guard !Task.isCancelled else { return }
                    self?.media.perform(command, on: target, position: position)
                    self?.mediaTasks[id] = nil
                }
            }
        }
    }

    private func cancelMediaTasks() {
        for task in mediaTasks.values { task.cancel() }
        mediaTasks.removeAll()
    }

    // MARK: - Media

    /// The video or sound at a point on the current slide, in slide points:
    /// anywhere, for a video playing full screen. One hidden while not
    /// playing cannot be found until it plays.
    func mediaShape(at point: CGPoint) -> SlideShape.ID? {
        guard let slide = interactiveSlide, !isBlanked else { return nil }
        if let id = media.fullScreenVideo { return id }
        return MediaPlayback.media(on: slide).reversed().first { shape, settings in
            contains(point, in: shape) && (!settings.hidesWhenNotPlaying || media.started.contains(shape.id))
        }?.shape.id
    }

    // MARK: - Links

    /// The link at a point on the current slide, in slide points. A little
    /// slack round each makes them easier to hit with a finger.
    func link(at point: CGPoint) -> Hyperlink? {
        guard let presentation, let slide = interactiveSlide, !isBlanked else { return nil }
        return SlideRenderer(presentation: presentation, slide: slide).linkAreas()
            .first { $0.0.insetBy(dx: -6, dy: -6).contains(point) }?.1
    }

    /// Where pointing at a link on the current slide shows its ScreenTip,
    /// in slide points, topmost first.
    func linkTooltips() -> [(CGRect, String)] {
        guard let presentation, let slide = interactiveSlide, !isBlanked else { return [] }
        return SlideRenderer(presentation: presentation, slide: slide).linkTooltips()
    }

    /// Follows a link within the show. A web address is handed back for the
    /// caller to open.
    func follow(_ link: Hyperlink) -> URL? {
        guard isPresenting else { return nil }
        noteActivity()
        switch link {
        case .url(let address):
            return URL(string: address)
        case .slide(let id):
            guard let presentation, let index = presentation.index(of: id) else { return nil }
            if let target = order.firstIndex(of: index) {
                jump(to: target)
            } else {
                // A hidden slide shows when a link leads to it.
                order.insert(index, at: position + 1)
                jump(to: position + 1)
            }
        case .nextSlide: advance()
        case .previousSlide: stepBack()
        case .firstSlide: jump(to: 0)
        case .lastSlide: jump(to: order.count - 1)
        case .endShow: end()
        case .zoom(let zoom): follow(zoom)
        case .customShow(let id, let returns):
            guard let presentation, let show = presentation.customShow(withID: id),
                  case let showOrder = presentation.slideIndices(of: show), !showOrder.isEmpty else { return nil }
            if returns { returnPoints.append((order, position)) }
            isBlanked = false
            move(to: 0, in: showOrder)
            publish()
        case .slidePart, .other: break
        }
        return nil
    }

    // MARK: - Zooms

    /// A zoom followed that comes back: to which slide, after which, and
    /// how to fly back into its picture. Slides are indices into the presentation.
    struct ZoomReturn: Equatable {
        var parentSlide: Int
        var lastSlide: Int
        var frame: SlideTransition.ZoomFrame
        var duration: Double?
        /// Hidden slides put into the show for the zoom, taken out again on the way back.
        var added: [Int] = []
    }

    /// Flies into a zoom's slide or section, showing slides that are hidden
    /// as a link to them does, and remembers to come back if it says to.
    private func follow(_ zoom: SlideZoom) {
        guard let presentation, let slide = currentSlide, order.indices.contains(position) else { return }
        let targets = zoom.slideIndices(in: presentation)
        guard let first = targets.first, let last = targets.last else { return }
        var insertion = position + 1
        var added: [Int] = []
        for index in targets {
            if let existing = order.firstIndex(of: index) {
                insertion = existing + 1
            } else {
                if insertion <= position { position += 1 }
                order.insert(index, at: insertion)
                added.append(index)
                insertion += 1
            }
        }
        let area = SlideRenderer(presentation: presentation, slide: slide).linkAreas().first { $0.1 == .zoom(zoom) }?.0
        let frame = area.map { SlideTransition.ZoomFrame($0, in: presentation.slideSize.points) }
            ?? SlideTransition.ZoomFrame(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        if zoom.returnsToParent {
            zoomReturns.append(ZoomReturn(
                parentSlide: order[position], lastSlide: last, frame: frame, duration: zoom.transitionDuration, added: added
            ))
        }
        guard let target = order.firstIndex(of: first) else { return }
        isBlanked = false
        move(to: target, transition: zoom.transitionDuration.map {
            SlideTransition(effect: .zoomObject(frame, returning: false), duration: $0)
        })
        publish()
    }

    /// Back to the slide a zoom is on, as it was left, flying out of the
    /// zoom's slides into its picture.
    private func returnFromZoom(_ back: ZoomReturn) {
        let target: Int
        if let existing = order.firstIndex(of: back.parentSlide) {
            target = existing
        } else {
            order.insert(back.parentSlide, at: position + 1)
            target = position + 1
        }
        move(to: target, transition: back.duration.map {
            SlideTransition(effect: .zoomObject(back.frame, returning: true), duration: $0)
        }, fullyBuilt: true)
        for index in back.added where index != back.parentSlide {
            guard let at = order.firstIndex(of: index) else { continue }
            order.remove(at: at)
            if at < position { position -= 1 }
        }
    }

    /// Someone touched the show: a kiosk show waits that much longer before starting over.
    func noteActivity() {
        restartTask?.cancel()
        restartTask = nil
        guard isPresenting, isKiosk else { return }
        let wait = max(settings.kioskRestartAfter, 1)
        restartTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self, self.isPresenting else { return }
            self.restartTask = nil
            self.returnPoints = []
            self.zoomReturns = []
            self.isBlanked = false
            if self.position != 0 || self.order != self.startingOrder { self.move(to: 0, in: self.startingOrder) }
            self.noteActivity()
            self.publish()
        }
    }

    func toggleBlank() {
        guard isPresenting else { return }
        isBlanked.toggle()
        publish()
    }

    func handle(_ command: RemoteCommand) {
        switch command {
        case .next: next()
        case .previous: previous()
        case .end: end()
        case .toggleBlank: toggleBlank()
        case .start:
            guard !isPresenting, let candidate = candidates.last else { return }
            candidate.start()
        }
    }

    // MARK: - External displays

    func externalDisplayConnected() {
        externalDisplayCount += 1
    }

    func externalDisplayDisconnected() {
        externalDisplayCount = max(externalDisplayCount - 1, 0)
    }

    // MARK: - Starting from the watch

    /// An open presentation the watch could start.
    struct Candidate {
        var id: UUID
        var title: String
        var start: @MainActor () -> Void
    }

    /// Open presentations, the most recently active last.
    private var candidates: [Candidate] = []

    func offer(_ candidate: Candidate) {
        candidates.removeAll { $0.id == candidate.id }
        candidates.append(candidate)
        publish()
    }

    func withdraw(_ id: UUID) {
        candidates.removeAll { $0.id == id }
        if ownerID == id { end() }
        publish()
    }

    // MARK: - Remote

    private func publish() {
        media.show(isPresenting ? currentSlide : nil, in: presentation)
        scheduleAdvance()
        // The watch remote pairs with an iPhone only.
        #if os(iOS)
        var state = RemoteState()
        state.canStart = !candidates.isEmpty
        state.title = isPresenting ? title : candidates.last?.title ?? ""
        if isPresenting, let presentation, let slide = currentSlide {
            state.isPresenting = true
            state.slideNumber = position + 1
            state.slideCount = order.count
            state.startedAt = startedAt
            state.isBlanked = isBlanked
            state.notes = String(slide.notes.prefix(280))
            state.thumbnail = SlideExporter.image(of: slide, in: presentation, width: 312, format: .jpeg, quality: 0.6)
        }
        RemoteControlServer.shared.publish(state)
        #endif
    }
}
