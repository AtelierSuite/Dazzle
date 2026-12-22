import AppKit
import AVFoundation
import DazzleEngine
import QuartzCore
import SwiftUI

/// The slide a slideshow is on, fitted and centred on black, its
/// animations playing as it is clicked through and its videos playing
/// where their pictures are.
@MainActor
final class SlideshowView: NSView {
    enum Role {
        /// Fills a screen; a click moves the show on.
        case audience
        /// The presenter's copy of the slide; a click only follows links and plays media.
        case presenter
    }

    private var camera: NSHostingView<LiveCamera>?
    private let session: PresentationSession
    private let role: Role
    private var observing: Observing?
    private var displayLink: CADisplayLink?
    private var playerViews: [SlideShape.ID: PlayerView] = [:]
    /// Pictures of the two slides of the transition playing, at the size shown.
    private var transitionPictures: (id: UUID, width: Int, outgoing: CGImage?, incoming: CGImage?, fromBackground: CGImage?, toBackground: CGImage?)?
    /// The ScreenTip of each link on the slide, by the tooltip rectangle over it.
    private var linkTooltips: [NSView.ToolTipTag: String] = [:]

    init(session: PresentationSession, role: Role) {
        self.session = session
        self.role = role
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        setAccessibilityRole(.image)
        observing = Observing { [weak self] in self?.refresh() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not built from a nib") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if role == .audience { window?.makeFirstResponder(self) }
    }

    private var slideSize: CGSize { session.presentation?.slideSize.points ?? CGSize(width: 16, height: 9) }

    /// Where the slide sits in the view, fitted and centred.
    private var slideRect: CGRect {
        let size = slideSize
        guard size.width > 0, size.height > 0 else { return bounds }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let shown = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(x: (bounds.width - shown.width) / 2, y: (bounds.height - shown.height) / 2,
                      width: shown.width, height: shown.height)
    }

    // MARK: - Keeping current

    private func refresh() {
        if role == .audience, session.showsCamera, session.isPresenting, !session.isBlanked {
            needsLayout = true
            if camera == nil {
                let preview = NSHostingView(rootView: LiveCamera())
                addSubview(preview)
                camera = preview
                needsLayout = true
            }
        } else {
            camera?.removeFromSuperview()
            camera = nil
        }
        _ = (session.strokes, session.pointer)
        _ = (session.position, session.builds, session.isBlanked, session.currentSlide, session.transition?.id)
        if session.isAnimating {
            if displayLink == nil {
                let link = displayLink(target: self, selector: #selector(frame(_:)))
                link.add(to: .main, forMode: .common)
                displayLink = link
            }
        } else {
            displayLink?.invalidate()
            displayLink = nil
        }
        updatePlayers()
        updateLinkTooltips()
        setAccessibilityLabel(session.currentSlide?.title ?? String(localized: "Slide.Untitled"))
        setAccessibilityValue(session.currentSlide?.accessibilitySummary)
        needsDisplay = true
    }

    @objc private func frame(_ link: CADisplayLink) {
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let width = bounds.width * 0.23
        if let box = session.currentSlide?.cameraFrame, let size = session.presentation?.slideSize.points, size.width > 0 {
            let rect = slideRect
            let scale = rect.width / size.width
            camera?.frame = CGRect(x: rect.minX + box.minX * scale, y: rect.minY + box.minY * scale, width: box.width * scale, height: box.height * scale)
        } else {
            camera?.frame = CGRect(x: bounds.width - width - 18, y: bounds.height - width * 0.65 - 18, width: width, height: width * 0.65)
        }
        updatePlayers()
        updateLinkTooltips()
    }

    /// Pointing at a link with a ScreenTip shows it, the topmost link's
    /// where they overlap.
    private func updateLinkTooltips() {
        removeAllToolTips()
        linkTooltips = [:]
        let rect = slideRect
        let scale = rect.width / max(slideSize.width, 1)
        for (area, tooltip) in session.linkTooltips().reversed() {
            let frame = CGRect(x: rect.minX + area.minX * scale, y: rect.minY + area.minY * scale,
                               width: area.width * scale, height: area.height * scale)
            linkTooltips[addToolTip(frame, owner: self, userData: nil)] = tooltip
        }
    }

    /// A view for each video on the slide, over its picture once it has played.
    private func updatePlayers() {
        let media = session.media
        let slide = session.isBlanked ? nil : session.currentSlide
        let videos = slide.map { MediaPlayback.media(on: $0).filter { $0.media.kind == .video } } ?? []
        let ids = Set(videos.map(\.shape.id))
        for (id, view) in playerViews where !ids.contains(id) || media.players[id] !== view.player {
            view.removeFromSuperview()
            playerViews[id] = nil
        }
        let rect = slideRect
        let scale = rect.width / max(slideSize.width, 1)
        for (shape, _) in videos {
            guard let player = media.players[shape.id] else { continue }
            let view = playerViews[shape.id] ?? {
                let view = PlayerView(player: player)
                addSubview(view)
                playerViews[shape.id] = view
                return view
            }()
            let frame = shape.frame.points
            // A video set to play full screen fills the screen, on black, while it plays.
            let isFullScreen = media.fullScreenVideo == shape.id
            view.layer?.setAffineTransform(.identity)
            view.frame = isFullScreen ? bounds : CGRect(
                x: rect.minX + frame.minX * scale, y: rect.minY + frame.minY * scale,
                width: frame.width * scale, height: frame.height * scale
            )
            if !isFullScreen, let layer = view.layer {
                let x = (0.5 - layer.anchorPoint.x) * layer.bounds.width
                let y = (0.5 - layer.anchorPoint.y) * layer.bounds.height
                layer.setAffineTransform(CGAffineTransform(translationX: x, y: y)
                    .rotated(by: shape.rotation * .pi / 180)
                    .scaledBy(x: shape.flipsHorizontally ? -1 : 1, y: shape.flipsVertically ? -1 : 1)
                    .translatedBy(x: -x, y: -y))
            }
            view.layer?.backgroundColor = isFullScreen ? NSColor.black.cgColor : nil
            if isFullScreen, subviews.last !== view { addSubview(view, positioned: .above, relativeTo: nil) }
            view.isHidden = !media.started.contains(shape.id)
            view.alphaValue = media.opacity(of: shape.id)
        }
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setFillColor(NSColor.black.cgColor)
        context.fill(bounds)
        guard !session.isBlanked, let presentation = session.presentation, let slide = session.currentSlide else {
            if role == .presenter, session.isBlanked { drawBlankedNotice() }
            return
        }
        let rect = slideRect
        if let showing = session.transition {
            drawTransition(showing, to: slide, in: presentation, rect: rect, context: context)
        } else {
            var options = SlideRenderer.Options.slideshow
            options.animation = session.animationFrame(at: Date())
            context.saveGState()
            context.translateBy(x: rect.minX, y: rect.minY)
            SlideRenderer(presentation: presentation, slide: slide, options: options).draw(in: context, size: rect.size)
            context.restoreGState()
        }
        context.saveGState()
        context.clip(to: rect)
        context.setStrokeColor(NSColor.systemRed.cgColor)
        context.setFillColor(NSColor.systemRed.cgColor)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineWidth(rect.width / 240)
        func point(_ p: CGPoint) -> CGPoint { CGPoint(x: rect.minX + p.x * rect.width, y: rect.minY + p.y * rect.height) }
        for stroke in session.strokes {
            context.addLines(between: stroke.map(point))
            context.strokePath()
        }
        if let pointer = session.pointer {
            let radius = rect.width / 110
            context.fillEllipse(in: CGRect(origin: point(pointer), size: .zero).insetBy(dx: -radius, dy: -radius))
        }
        context.restoreGState()
        if role == .presenter { drawMediaButtons(on: slide, in: rect) }
    }

    /// A moment of the slide's transition, from pictures of both slides drawn once.
    private func drawTransition(
        _ showing: PresentationSession.ShowingTransition, to slide: Slide, in presentation: Presentation,
        rect: CGRect, context: CGContext
    ) {
        let slideSize = presentation.slideSize.points
        guard slideSize.width > 0, slideSize.height > 0, rect.width > 0 else { return }
        let pixels = Int((rect.width * (window?.backingScaleFactor ?? 2)).rounded())
        if transitionPictures?.id != showing.id || transitionPictures?.width != pixels {
            let separate = showing.transition.separatesBackground
            func picture(_ slide: Slide, _ frame: AnimationFrame?, background: Bool = false) -> CGImage? {
                var options = SlideRenderer.Options.slideshow
                options.animation = frame
                var source = slide
                if background { source.shapes = [] }
                options.drawsBackground = !separate || background
                return SlideExporter.cgImage(of: source, in: presentation, width: pixels, opaque: options.drawsBackground, options: options)
            }
            // A Morph draws the shapes the slides share itself.
            transitionPictures = (
                showing.id, pixels,
                picture(showing.outgoing, showing.morph.map { $0.rest(of: .outgoing) } ?? showing.outgoingFrame),
                picture(slide, showing.morph.map { $0.rest(of: .incoming) } ?? showing.incomingFrame),
                separate ? picture(showing.outgoing, nil, background: true) : nil,
                separate ? picture(slide, nil, background: true) : nil
            )
        }
        let frame = showing.transition.frame(progress: showing.progress(at: Date()), size: slideSize)
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / slideSize.width, y: rect.height / slideSize.height)
        frame.draw(in: context, size: slideSize, outgoing: transitionPictures?.outgoing, incoming: transitionPictures?.incoming,
                   outgoingBackground: transitionPictures?.fromBackground, incomingBackground: transitionPictures?.toBackground)
        showing.morph?.draw(progress: showing.progress(at: Date()), in: context, size: slideSize, presentation: presentation)
        context.restoreGState()
    }

    private func drawBlankedNotice() {
        let text = NSAttributedString(string: String(localized: "Presenter.Blanked"), attributes: [
            .font: NSFont.systemFont(ofSize: 17, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor,
        ])
        let size = text.size()
        text.draw(at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
    }

    /// A play button over each paused video or sound, for the presenter to click.
    private func drawMediaButtons(on slide: Slide, in rect: CGRect) {
        let scale = rect.width / max(slideSize.width, 1)
        for (shape, media) in MediaPlayback.media(on: slide)
        where !session.media.isPlaying(shape.id) && !media.hidesWhenNotPlaying {
            let frame = shape.frame.points
            let side = min(max(min(frame.width, frame.height) * scale * 0.3, 24), 64)
            let symbol = media.kind == .video ? "play.circle.fill" : "speaker.wave.2.circle.fill"
            guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(paletteColors: [.white, NSColor.black.withAlphaComponent(0.45)])) else { continue }
            let center = CGPoint(x: rect.minX + frame.midX * scale, y: rect.minY + frame.midY * scale)
            image.draw(in: CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    // MARK: - Input

    override func keyDown(with event: NSEvent) {
        if !SlideshowKeys.handle(event, in: session) { super.keyDown(with: event) }
    }

    override func cancelOperation(_ sender: Any?) {
        session.end()
    }

    private func mark(_ event: NSEvent, starting: Bool) {
        let rect = slideRect
        let location = convert(event.locationInWindow, from: nil)
        guard rect.contains(location), !session.isBlanked else { session.pointer = nil; return }
        session.mark(CGPoint(x: (location.x - rect.minX) / rect.width, y: (location.y - rect.minY) / rect.height), starting: starting)
    }

    override func mouseDown(with event: NSEvent) { mark(event, starting: true) }
    override func mouseDragged(with event: NSEvent) { mark(event, starting: false) }

    override func mouseUp(with event: NSEvent) {
        if session.tool != .off { session.pointer = nil; return }
        let location = convert(event.locationInWindow, from: nil)
        let rect = slideRect
        if rect.contains(location), rect.width > 0 {
            let scale = slideSize.width / rect.width
            let point = CGPoint(x: (location.x - rect.minX) * scale, y: (location.y - rect.minY) * scale)
            // A video or sound plays or pauses.
            if let media = session.mediaShape(at: point) {
                session.media.toggle(media)
                return
            }
            if session.trigger(at: point) { return }
            // A link on the slide goes where it leads.
            if let link = session.link(at: point) {
                if let url = session.follow(link) { NSWorkspace.shared.open(url) }
                return
            }
        }
        guard role == .audience else { return }
        if session.advancesOnTap { session.next() } else { session.noteActivity() }
    }

    override func rightMouseUp(with event: NSEvent) {
        guard role == .audience else { return super.rightMouseUp(with: event) }
        session.previous()
    }
}

extension SlideshowView: NSViewToolTipOwner {
    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        linkTooltips[tag] ?? ""
    }
}

/// A player's picture, filling its frame as the shape's does. Clicks go
/// through it to the slide.
final class PlayerView: NSView {
    let player: AVPlayer

    init(player: AVPlayer) {
        self.player = player
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not built from a nib") }

    override func makeBackingLayer() -> CALayer {
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspect
        return layer
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
