#if canImport(CoreText)
#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if canImport(CoreImage)
import CoreImage
#endif
#if canImport(CoreText)
import CoreText
#endif
import Foundation

/// Draws slides with CoreGraphics, for every place a slide appears: the
/// editor, thumbnails, the slideshow, an external display, and exports.
public struct SlideRenderer {
    public struct Options: Sendable {
        /// Show "Tap to add title" in empty placeholders, as the editor does.
        public var showsPlaceholderPrompts = false
        /// Leave this shape out, while it is being edited somewhere else.
        public var hiddenShapeID: SlideShape.ID?
        /// Draw only this shape's bullets and numbers, leaving its text out,
        /// while the text is being typed over the slide.
        public var bulletsOnlyShapeID: SlideShape.ID?
        /// Leave out the text of the table cell being typed into.
        public var editingCell: TableEditingCell?
        /// Draw the background and the master's and layout's artwork. Off,
        /// the slide's own shapes are drawn on nothing, for a picture of them alone.
        public var drawsBackground = true
        /// How far through their animations the slide's shapes are, in a
        /// slideshow. Without one, every shape is drawn as it sits.
        public var animation: AnimationFrame?
        var textMoves: [(rect: CGRect, delta: CGPoint)] = []
        /// Zooms show the slide they lead to as it is now. Off inside such a
        /// picture, so a zoom to its own slide does not go on forever.
        public var drawsZoomPreviews = true
        /// Leave out videos and sounds set to be hidden while not playing, as
        /// a slideshow does; its player shows them while they play.
        public var hidesStoppedMedia = false

        public static let presentation = Options()
        public static let editing = Options(showsPlaceholderPrompts: true)
        /// The slide as the audience sees it during a show.
        public static let slideshow = Options(hidesStoppedMedia: true)
    }

    public let presentation: Presentation
    public let slide: Slide
    public var options = Options.presentation

    private var style: SlideStyleContext { SlideStyleContext(presentation: presentation, slide: slide) }

    private var slideNumber: Int { (presentation.index(of: slide.id) ?? 0) + 1 }

    /// Draws the slide filling `size`, in a context whose y axis points down.
    public func draw(in context: CGContext, size: CGSize) {
        let slideSize = presentation.slideSize.points
        guard slideSize.width > 0, slideSize.height > 0 else { return }
        let style = style
        context.saveGState()
        context.scaleBy(x: size.width / slideSize.width, y: size.height / slideSize.height)
        let bounds = CGRect(origin: .zero, size: slideSize)
        context.clip(to: bounds)

        if options.drawsBackground {
            let background = style.background(of: slide)
            context.setFillColor(RGBAColor.white.cgColor)
            context.fill(bounds)
            paint(background.fill, in: CGPath(rect: bounds, transform: nil), bounds: bounds,
                  placeholderColor: background.placeholderColor, style: style, context: context)
        }

        // Master and layout artwork sits under the slide's own shapes.
        // Their placeholders are only templates, so are not drawn.
        if slide.showsMasterShapes, options.drawsBackground {
            if style.layout?.showsMasterShapes ?? true {
                for shape in style.master?.shapes ?? [] where shape.placeholder == nil {
                    draw(shape, sources: [], style: style, context: context)
                }
            }
            for shape in style.layout?.shapes ?? [] where shape.placeholder == nil {
                draw(shape, sources: [], style: style, context: context)
            }
        }
        for shape in slide.shapes where shape.id != options.hiddenShapeID {
            draw(
                shape, sources: style.sources(for: shape), style: style, context: context,
                appearance: options.animation?.shapes[shape.shapeID],
                paragraphAppearances: options.animation?.paragraphs[shape.shapeID] ?? [:]
            )
        }
        context.restoreGState()
    }

    // MARK: - Links

    /// Every link on the slide and where it can be tapped, in slide points,
    /// topmost first. A shape's link covers it; a link in its text covers
    /// that text, and is found before the shape's.
    public func linkAreas() -> [(CGRect, Hyperlink)] {
        linkAreasWithTooltips().map { ($0.0, $0.1) }
    }

    /// Where pointing at a link on the slide shows its ScreenTip, in slide
    /// points, topmost first, as `linkAreas` finds them.
    public func linkTooltips() -> [(CGRect, String)] {
        linkAreasWithTooltips().compactMap { area in area.2.map { (area.0, $0) } }
    }

    public func link(at point: CGPoint, tolerance: CGFloat = 0) -> Hyperlink? {
        linkAreasWithTooltips(at: point, tolerance: tolerance).first?.1
    }

    private func linkAreasWithTooltips(at point: CGPoint? = nil, tolerance: CGFloat = 0) -> [(CGRect, Hyperlink, String?)] {
        let style = style
        let renderer = TextRenderer(style: style, slideNumber: slideNumber, presentation: presentation)
        var areas: [(CGRect, Hyperlink, String?)] = []
        func visit(_ shape: SlideShape, parent: CGAffineTransform = .identity) {
            guard !shape.isHidden else { return }
            let frame = shape.frame.points
            let transform = parent.translatedBy(x: frame.midX, y: frame.midY)
                .rotated(by: shape.rotation * .pi / 180)
                .translatedBy(x: -frame.midX, y: -frame.midY)
            func add(_ rect: CGRect, _ link: Hyperlink, _ tooltip: String?) {
                if let point, !rect.insetBy(dx: -tolerance, dy: -tolerance).contains(point.applying(transform.inverted())) { return }
                areas.append((rect.applying(transform), link, tooltip))
            }
            if case .group(let group) = shape.kind {
                for member in group.children.reversed() {
                    visit(.ungrouped(member, from: shape, childFrame: group.childFrame), parent: transform)
                }
            }
            let sources = style.sources(for: shape)
            if let text = shape.text, case .shape = shape.kind {
                let textFrame = shape.textFrame?.points ?? shape.geometry.presetName.map {
                    PresetGeometry.textRect($0, adjustments: shape.geometry.adjustments, in: shape.frame.points)
                } ?? shape.frame.points
                for (rect, link, tooltip) in renderer.linkAreas(text, shape: shape, sources: sources, in: textFrame) {
                    add(rect, link, tooltip)
                }
            }
            if let link = shape.link { add(frame, link, shape.linkTooltip) }
        }
        for shape in slide.shapes.reversed() { visit(shape) }
        return areas
    }

    // MARK: - Shapes

    private func draw(
        _ shape: SlideShape, sources: [SlideShape], style: SlideStyleContext, context: CGContext,
        groupFill: SlideStyleContext.ResolvedFill? = nil, appearance: AnimatedAppearance? = nil,
        paragraphAppearances: [Int: AnimatedAppearance] = [:]
    ) {
        guard !shape.isHidden || options.animation?.revealed.contains(shape.shapeID) == true else { return }
        // In a show, a video or sound hidden while not playing is left to the player.
        if options.hidesStoppedMedia, case .picture(let picture) = shape.kind, picture.media?.hidesWhenNotPlaying == true {
            return
        }
        // Effects its style gives it, drawn as though its own.
        let shape = style.resolvingEffects(of: shape, sources: sources)
        if let appearance, appearance.opacity <= 0.001 || appearance.axisScale.width == 0 || appearance.axisScale.height == 0 { return }
        if let reflection = shape.reflection {
            // The reflection goes wherever an animation moves, sizes or turns
            // the shape, so that much is applied to both; fades and wipes
            // apply to each, the reflection's mirrored.
            context.saveGState()
            defer { context.restoreGState() }
            var rest = appearance
            if let appearance {
                let motion = AnimatedAppearance(
                    offset: appearance.offset, scale: appearance.scale, axisScale: appearance.axisScale, rotation: appearance.rotation
                )
                _ = Self.apply(motion, to: shape.frame.points, context: context)
                rest = AnimatedAppearance(
                    colors: appearance.colors, mask: appearance.mask, opacity: appearance.opacity, reveal: appearance.reveal
                )
            }
            var plain = shape
            plain.reflection = nil
            draw(
                plain, sources: sources, style: style, context: context, groupFill: groupFill,
                appearance: rest, paragraphAppearances: paragraphAppearances
            )
            plain.shadow = nil
            drawReflection(reflection, of: plain, sources: sources, style: style, context: context, groupFill: groupFill,
                           appearance: rest, paragraphAppearances: paragraphAppearances)
            return
        }
        let frame = shape.frame.points
        context.saveGState()
        defer { context.restoreGState() }
        let isFaded = appearance.map { Self.apply($0, to: frame, context: context) } ?? false
        defer { if isFaded { context.endTransparencyLayer() } }
        if shape.rotation != 0 || shape.flipsHorizontally || shape.flipsVertically {
            context.translateBy(x: frame.midX, y: frame.midY)
            context.rotate(by: shape.rotation * .pi / 180)
            context.scaleBy(x: shape.flipsHorizontally ? -1 : 1, y: shape.flipsVertically ? -1 : 1)
            context.translateBy(x: -frame.midX, y: -frame.midY)
        }

        func content(_ context: CGContext) {
            drawContent(
                of: shape, sources: sources, frame: frame, style: style, context: context, groupFill: groupFill,
                appearance: appearance, paragraphAppearances: paragraphAppearances
            )
        }
        // A glow, soft edges, inner, preset shadows and blur are worked from
        // a picture of the shape; without them, it is drawn as it is.
        if !shape.effects.isEmpty,
           drawWithEffects(
               shape.effects, shadow: shape.shadow, frame: frame, style: style, context: context,
               depth: EMU.points(shape.shape3D?.extrusionHeight ?? 0) + EMU.points(shape.shape3D?.contourWidth ?? 0),
               content: content
           ) {
            return
        }

        // A shadow falls from everything the shape draws, taken as one.
        if let shadow = shape.shadow {
            Self.setShadow(shadow, color: style.color(shadow.color).cgColor, space: context.ctm, context: context)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        defer { if shape.shadow != nil { context.endTransparencyLayer() } }
        content(context)
    }

    /// What the shape itself draws: its fill, outline, text or picture, its
    /// members, table or chart.
    private func drawContent(
        of shape: SlideShape, sources: [SlideShape], frame: CGRect, style: SlideStyleContext, context: CGContext,
        groupFill: SlideStyleContext.ResolvedFill?, appearance: AnimatedAppearance?,
        paragraphAppearances: [Int: AnimatedAppearance]
    ) {
        switch shape.kind {
        case .group(let group):
            // Children are placed in slide space rather than by scaling the
            // context: a group's transform moves and sizes its members, but
            // leaves line widths and text sizes as they are.
            let fill = style.fill(for: shape, sources: [])
            for member in group.children {
                draw(
                    Self.placed(member, from: group.childFrame, into: shape.frame), sources: [], style: style,
                    context: context, groupFill: fill ?? groupFill,
                    appearance: options.animation?.shapes[member.shapeID] ?? appearance.map { AnimatedAppearance(colors: $0.colors) },
                    paragraphAppearances: options.animation?.paragraphs[member.shapeID] ?? [:]
                )
            }
        case .diagram(let shapes):
            for member in shapes {
                draw(member, sources: [], style: style, context: context)
            }
        case .picture(let picture):
            drawPicture(picture, shape: shape, frame: frame, style: style, context: context)
        case .table(let table):
            drawTable(table, shape: shape, frame: frame, style: style, context: context)
        case .chart(let chart?):
            ChartRenderer(chart: chart, style: style).draw(in: frame, context: context)
        case .chart(nil):
            drawStandIn(String(localized: "Object.Chart", bundle: .engine), frame: frame, context: context, isChart: true)
        case .unsupported(let label):
            if frame.width > 0, frame.height > 0 {
                drawStandIn(label, frame: frame, context: context, isChart: false)
            }
        case .shape, .connector:
            drawAutoShape(
                shape, sources: sources, frame: frame, style: style, context: context, groupFill: groupFill,
                paragraphAppearances: paragraphAppearances, colorChanges: appearance?.colors ?? [:]
            )
        }
    }

    /// Casts `shadow` from what is drawn next, as it falls in `space`, the
    /// slide's coordinates as the context had them. `displacement`, in
    /// device space, is taken off the offset, for drawing displaced that far.
    public static func setShadow(
        _ shadow: Shadow, color: CGColor, space: CGAffineTransform, context: CGContext, displacement: CGSize = .zero
    ) {
        let radians = shadow.direction * .pi / 180
        let distance = EMU.points(shadow.distance)
        // Shadow offsets and blur are in device space, untouched by the
        // context's scaling and flipping; carry them across by hand.
        let offset = CGSize(width: cos(radians) * distance, height: sin(radians) * distance)
            .applying(CGAffineTransform(a: space.a, b: space.b, c: space.c, d: space.d, tx: 0, ty: 0))
        let scale = hypot(space.a, space.b)
        context.setShadow(
            offset: CGSize(width: offset.width - displacement.width, height: offset.height - displacement.height),
            blur: EMU.points(shadow.blur) * scale, color: color
        )
    }

    // MARK: - Effects

    /// Draws what `content` draws with a glow, soft edges, an inner or
    /// preset shadow or a blur, as PowerPoint does: preset shadows beneath,
    /// then the outer shadow, cast by the glow and the shape as one; the glow
    /// round the shape; the shape, its edges feathered or blurred; and the
    /// inner shadow over it. Works from a picture of the shape, as fine as the
    /// context draws, with room round it for the effects, and `depth` points
    /// more for the shape's sides, to spread. Returns
    /// `false`, having drawn nothing, if there is no room for the picture.
    private func drawWithEffects(
        _ effects: ShapeEffects, shadow: Shadow?, frame: CGRect, style: SlideStyleContext, context: CGContext,
        depth: CGFloat = 0, content: (CGContext) -> Void
    ) -> Bool {
        let glowRadius = effects.glow.map { EMU.points($0.radius) } ?? 0
        let blurRadius = effects.blur.map { EMU.points($0.radius) } ?? 0
        let presetCast = effects.presetShadow?.cast
        var innerShadow: (blur: CGFloat, offset: CGSize, color: CGColor)?
        if let inner = effects.innerShadow {
            let radians = inner.direction * .pi / 180, distance = EMU.points(inner.distance)
            let offset = CGSize(width: cos(radians) * distance, height: sin(radians) * distance)
            innerShadow = (blur: EMU.points(inner.blur), offset: offset, color: style.color(inner.color).cgColor)
        }
        // The inner box preset is a hard inner shadow.
        if let preset = effects.presetShadow, presetCast?.isInner == true, innerShadow == nil {
            innerShadow = (blur: 0, offset: preset.offset, color: style.color(preset.color).cgColor)
        }
        let innerReach = innerShadow.map { hypot($0.offset.width, $0.offset.height) + $0.blur * 2 } ?? 0
        // Outlines, arrowheads and text can stand out past the frame.
        // So can a shape's sides and contour, `depth` at most.
        let margin = max(glowRadius * 1.5, blurRadius * 2, innerReach) + 12 + max(frame.width, frame.height) * 0.1 + depth
        let region = frame.insetBy(dx: -margin, dy: -margin)
        let ctm = context.ctm
        // A context drawing to the screen in points, as SwiftUI's canvas does, is
        // shown up to three pixels to the point; the picture is drawn as finely.
        let resolution = sqrt(abs(ctm.a * ctm.d - ctm.b * ctm.c))
        let scale = min(max(resolution, min(resolution * 3, 3)), 4_096 / max(region.width, region.height, 1))
        let width = Int((region.width * scale).rounded(.up)), height = Int((region.height * scale).rounded(.up))
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard scale > 0, width > 0, height > 0, let layer = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }
        layer.translateBy(x: 0, y: CGFloat(height))
        layer.scaleBy(x: scale, y: -scale)
        layer.translateBy(x: -region.minX, y: -region.minY)
        content(layer)
        guard let picture = layer.makeImage() else { return false }

        // Core Image works in pixels, with y pointing up.
        let source = CIImage(cgImage: picture)
        let extent = source.extent
        func pixels(_ size: CGSize) -> CGSize { CGSize(width: size.width * scale, height: -size.height * scale) }
        func tinted(_ mask: CIImage, _ color: CGColor) -> CIImage {
            CIImage(color: CIColor(cgColor: color)).cropped(to: extent)
                .applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: mask])
        }
        func spread(_ image: CIImage, by radius: CGFloat, growing: Bool) -> CIImage {
            guard radius >= 0.5 else { return image }
            return image.applyingFilter(
                growing ? "CIMorphologyMaximum" : "CIMorphologyMinimum", parameters: [kCIInputRadiusKey: radius]
            ).cropped(to: extent)
        }
        func blurred(_ image: CIImage, sigma: CGFloat) -> CIImage {
            sigma >= 0.25 ? image.applyingGaussianBlur(sigma: Double(sigma)).cropped(to: extent) : image
        }
        func render(_ image: CIImage) -> CGImage? { Self.blurContext.createCGImage(image, from: extent) }
        func place(_ image: CGImage, in target: CGContext) {
            // Images are drawn bottom row first; the region's top is its smallest y.
            target.saveGState()
            target.translateBy(x: 0, y: region.minY + region.maxY)
            target.scaleBy(x: 1, y: -1)
            target.interpolationQuality = .high
            target.draw(image, in: region)
            target.restoreGState()
        }

        // Preset shadows: the shape's silhouette, hard-edged, cast and shaped by the preset.
        if let preset = effects.presetShadow, let cast = presetCast, !cast.isInner,
           let silhouette = render(tinted(source, style.color(preset.color).cgColor)) {
            for transform in preset.transforms(in: frame, stepsPerPoint: scale) {
                context.saveGState()
                context.concatenate(transform)
                place(silhouette, in: context)
                context.restoreGState()
            }
        }

        // The glow: the silhouette grown by half the radius and softened over the rest.
        var glow: CGImage?
        if let effect = effects.glow, glowRadius > 0 {
            let radius = glowRadius * scale
            let halo = blurred(spread(source, by: radius / 2, growing: true), sigma: radius / 4)
            glow = render(tinted(halo, style.color(effect.color).cgColor))
        }

        // The shape: soft edges fade it out from a little in from its edge to
        // its edge; a blur blurs all of it; an inner shadow falls on what is left.
        var body: CGImage?
        if effects.softEdge != nil || effects.blur != nil || innerShadow != nil {
            var image = source
            if let softEdge = effects.softEdge {
                let radius = EMU.points(softEdge) * scale
                let mask = blurred(spread(source, by: radius / 2, growing: false), sigma: radius / 4)
                image = image.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: mask])
            }
            if let blur = effects.blur {
                image = blurred(image, sigma: blurRadius * scale / 2)
                if !blur.grows {
                    let bounds = CGRect(
                        x: (frame.minX - region.minX) * scale, y: (region.maxY - frame.maxY) * scale,
                        width: frame.width * scale, height: frame.height * scale
                    )
                    image = image.cropped(to: bounds)
                }
            }
            if let inner = innerShadow {
                // What lies outside the shape, set off and softened, falls inside it.
                let outside = source.applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: -1),
                    "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                ]).cropped(to: extent)
                let shift = pixels(inner.offset)
                let cast = blurred(
                    outside.clampedToExtent().transformed(by: CGAffineTransform(translationX: shift.width, y: shift.height))
                        .cropped(to: extent),
                    sigma: inner.blur * scale / 2
                )
                let shadow = tinted(cast, inner.color)
                    .applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: image])
                image = shadow.composited(over: image)
            }
            body = render(image)
        }

        if let shadow {
            Self.setShadow(shadow, color: style.color(shadow.color).cgColor, space: context.ctm, context: context)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        if let glow { place(glow, in: context) }
        if let body {
            place(body, in: context)
        } else {
            content(context)
        }
        if shadow != nil { context.endTransparencyLayer() }
        return true
    }

    /// The shape again, turned upside down below its bottom edge and faded
    /// out from where it meets the shape. A turned shape's reflection turns
    /// with it, along the shape's own bottom edge, or stands upright below
    /// the space the turned shape covers.
    private func drawReflection(
        _ reflection: Reflection, of shape: SlideShape, sources: [SlideShape], style: SlideStyleContext, context: CGContext,
        groupFill: SlideStyleContext.ResolvedFill?, appearance: AnimatedAppearance?, paragraphAppearances: [Int: AnimatedAppearance]
    ) {
        let frame = shape.frame.points
        guard frame.height > 0, reflection.startOpacity > 0 || reflection.endOpacity > 0 else { return }
        context.saveGState()
        defer { context.restoreGState() }
        var reflected = shape
        var bounds = frame
        if shape.rotation != 0 {
            let turn = CGAffineTransform(translationX: frame.midX, y: frame.midY)
                .rotated(by: shape.rotation * .pi / 180)
                .translatedBy(x: -frame.midX, y: -frame.midY)
            if reflection.rotatesWithShape {
                context.concatenate(turn)
                reflected.rotation = 0
            } else {
                bounds = frame.applying(turn)
            }
        }
        context.translateBy(x: 0, y: 2 * bounds.maxY + EMU.points(reflection.distance))
        context.scaleBy(x: 1, y: -1)

        func paint(_ target: CGContext) {
            target.beginTransparencyLayer(auxiliaryInfo: nil)
            draw(
                reflected, sources: sources, style: style, context: target, groupFill: groupFill,
                appearance: appearance, paragraphAppearances: paragraphAppearances
            )
            // Upside down, the shape's bottom edge is the one nearest the reflection's start.
            let colors = [
                CGColor(gray: 0, alpha: reflection.startOpacity), CGColor(gray: 0, alpha: reflection.endOpacity),
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(), colors: colors, locations: [0, 1]) {
                target.setBlendMode(.destinationIn)
                target.drawLinearGradient(
                    gradient, start: CGPoint(x: bounds.midX, y: bounds.maxY),
                    end: CGPoint(x: bounds.midX, y: bounds.maxY - bounds.height * max(reflection.endPosition, 0.001)),
                    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                )
            }
            target.endTransparencyLayer()
        }
        let blur = EMU.points(reflection.blur)
        guard blur > 0 else {
            paint(context)
            return
        }
        // Blurred, the reflection is drawn apart, with room around it for the
        // blur and for outlines and shadows to spread. Only as fine as the
        // blur leaves detail to see: never more than the context's resolution,
        // nor so fine that the blur spans more than a few pixels.
        let region = bounds.insetBy(dx: -(blur * 2 + 20), dy: -(blur * 2 + 20))
        let ctm = context.ctm
        var scale = sqrt(abs(ctm.a * ctm.d - ctm.b * ctm.c))
        scale = min(scale, 8 / blur, 4_096 / max(region.width, region.height))
        let width = Int((region.width * scale).rounded(.up)), height = Int((region.height * scale).rounded(.up))
        guard width > 0, height > 0, let layer = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }
        layer.translateBy(x: 0, y: CGFloat(height))
        layer.scaleBy(x: scale, y: -scale)
        layer.translateBy(x: -region.minX, y: -region.minY)
        paint(layer)
        guard let image = layer.makeImage(), let blurred = Self.blurred(image, radius: blur * scale) else { return }
        // Images are drawn bottom row first; the region's top is its smallest y.
        context.translateBy(x: 0, y: region.minY + region.maxY)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        context.draw(blurred, in: region)
    }

    private static let blurContext = CIContext()

    /// `image` blurred by `radius` pixels, the same size.
    private static func blurred(_ image: CGImage, radius: CGFloat) -> CGImage? {
        let input = CIImage(cgImage: image)
        let output = input.applyingGaussianBlur(sigma: Double(radius) / 2).cropped(to: input.extent)
        return blurContext.createCGImage(output, from: input.extent)
    }

    /// Moves, sizes, turns, wipes and fades what is drawn next as an
    /// animation has left the shape. Returns whether it began a transparency
    /// layer, for the caller to end.
    public static func apply(_ appearance: AnimatedAppearance, to frame: CGRect, context: CGContext) -> Bool {
        context.translateBy(x: appearance.offset.width, y: appearance.offset.height)
        if appearance.scale != 1 || appearance.axisScale != CGSize(width: 1, height: 1) || appearance.rotation != 0 {
            let scaleX = max(appearance.scale * appearance.axisScale.width, 0.0001)
            let scaleY = max(appearance.scale * appearance.axisScale.height, 0.0001)
            context.translateBy(x: frame.midX, y: frame.midY)
            context.rotate(by: appearance.rotation * .pi / 180)
            context.scaleBy(x: scaleX, y: scaleY)
            context.translateBy(x: -frame.midX, y: -frame.midY)
        }
        if let mask = appearance.mask {
            context.addPath(mask.filter.path(progress: mask.progress, frame: frame))
            context.clip(using: .evenOdd)
        }
        if let reveal = appearance.reveal {
            // Open on every side but the one the wipe is moving, so outlines
            // and shadows there are not cut off.
            let far: CGFloat = 100_000
            let fraction = CGFloat(min(max(reveal.fraction, 0), 1))
            let shown = switch reveal.edge {
            case .top, .topLeft, .topRight: CGRect(x: -far, y: frame.minY + frame.height * fraction - far, width: 2 * far, height: far)
            case .bottom, .bottomLeft, .bottomRight: CGRect(x: -far, y: frame.maxY - frame.height * fraction, width: 2 * far, height: far)
            case .left: CGRect(x: frame.minX + frame.width * fraction - far, y: -far, width: far, height: 2 * far)
            case .right: CGRect(x: frame.maxX - frame.width * fraction, y: -far, width: far, height: 2 * far)
            }
            context.clip(to: shown)
        }
        guard appearance.opacity < 1 else { return false }
        // Faded as one, so overlapping parts of the shape do not show through each other.
        context.setAlpha(appearance.opacity)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        return true
    }

    /// A group member moved from the group's child space into its frame.
    public static func placed(_ shape: SlideShape, from child: EMURect, into frame: EMURect) -> SlideShape {
        shape.placed(from: child, into: frame)
    }

    private func outline(
        of shape: SlideShape, in frame: CGRect
    ) -> (fill: CGPath, stroke: CGPath, isOpen: Bool, shades: [PresetGeometry.Shade]) {
        switch shape.geometry {
        case .preset(let name, let adjustments):
            // The stroke may add lines over the fill (a ribbon's folds) or leave out parts only filled.
            let outline = PresetGeometry.outline(name, adjustments: adjustments, in: frame)
            return (outline.fill, outline.stroke, PresetGeometry.isOpen(name) || shape.kind == .connector, outline.shades)
        case .custom(let paths):
            let (fill, stroke) = PresetGeometry.path(paths, in: frame)
            return (fill, stroke, false, [])
        }
    }

    private func drawAutoShape(
        _ shape: SlideShape, sources: [SlideShape], frame: CGRect, style: SlideStyleContext, context: CGContext,
        groupFill: SlideStyleContext.ResolvedFill?, paragraphAppearances: [Int: AnimatedAppearance] = [:],
        colorChanges: [AnimationColorChange.Target: [AnimationColorChange.Value]] = [:]
    ) {
        let (fillPath, strokePath, isOpen, shades) = outline(of: shape, in: frame)
        var resolvedFill = isOpen ? nil : style.fill(for: shape, sources: sources)
        if resolvedFill?.fill == .group, let groupFill { resolvedFill = groupFill }
        // Its sides and contour behind it, its bevel over its fill.
        let look = style.threeDLook(for: shape, bounds: frame, fill: resolvedFill, isOpen: isOpen)
        if let look { drawDepth(look, of: fillPath, context: context) }
        if var fill = resolvedFill {
            if let changes = colorChanges[.fill], !changes.isEmpty {
                let base: RGBAColor = if case .solid(let color) = fill.fill { style.color(color, placeholder: fill.placeholderColor) } else { .black }
                let color = changes.reduce(base) { base, value in value.color(base: base) { style.color($0, placeholder: fill.placeholderColor) } }
                fill.fill = .solid(DrawingColor(base: .rgb(color.hexValue), transforms: [.init(name: "alpha", value: Int(color.alpha*100_000))]))
            }
            paint(fill.fill, in: fillPath, bounds: frame, placeholderColor: fill.placeholderColor, style: style, context: context)
            // A cube's sides and a scroll's curls: the fill, darkened or lightened.
            if fill.fill != .none {
                for shade in shades {
                    paint(fill.fill, in: shade.path, bounds: frame, placeholderColor: fill.placeholderColor, style: style, context: context)
                    context.addPath(shade.path)
                    context.setFillColor(CGColor(gray: shade.tone.isLighter ? 1 : 0, alpha: shade.tone.opacity))
                    context.fillPath(using: .evenOdd)
                }
            }
        }
        if let look { drawBevel(look, on: fillPath, context: context) }
        if let (original, placeholderColor) = style.line(for: shape, sources: sources) {
            var line = original
            if let changes = colorChanges[.stroke], !changes.isEmpty {
                let base: RGBAColor = if case .solid(let color) = line.fill { style.color(color, placeholder: placeholderColor) } else { .black }
                let color = changes.reduce(base) { base, value in value.color(base: base) { style.color($0, placeholder: placeholderColor) } }
                line.fill = .solid(DrawingColor(base: .rgb(color.hexValue), transforms: [.init(name: "alpha", value: Int(color.alpha*100_000))]))
            }
            stroke(strokePath, line: line, placeholderColor: placeholderColor, style: style, context: context)
        }

        let textFrame = shape.textFrame?.points ?? shape.geometry.presetName.map {
            PresetGeometry.textRect($0, adjustments: shape.geometry.adjustments, in: frame)
        } ?? frame
        let renderer = TextRenderer(style: style, slideNumber: slideNumber, presentation: presentation)
        let bulletsOnly = shape.id == options.bulletsOnlyShapeID
        if let text = shape.text, !text.isEmpty {
            func drawText() {
                renderer.draw(
                    text, shape: shape, sources: sources, in: textFrame, context: context, hidesText: bulletsOnly,
                    paragraphAppearances: paragraphAppearances, colorChanges: colorChanges[.text] ?? []
                )
            }
            if options.textMoves.isEmpty {
                drawText()
            } else {
                let bounds = options.textMoves.reduce(textFrame) { $0.union($1.rect) }.insetBy(dx: -32, dy: -32).integral
                guard bounds.width * bounds.height < 16_000_000,
                      let layer = CGLayer(context, size: bounds.size, auxiliaryInfo: nil), let canvas = layer.context else {
                    drawText()
                    return
                }
                canvas.translateBy(x: -bounds.minX, y: -bounds.minY)
                renderer.draw(text, shape: shape, sources: sources, in: textFrame, context: canvas)
                context.saveGState()
                context.addRect(bounds)
                for move in options.textMoves { context.addRect(move.rect) }
                context.clip(using: .evenOdd)
                context.draw(layer, at: bounds.origin)
                context.restoreGState()
                for move in options.textMoves {
                    context.saveGState()
                    context.translateBy(x: move.delta.x, y: move.delta.y)
                    context.clip(to: move.rect)
                    context.draw(layer, at: bounds.origin)
                    context.restoreGState()
                }
            }
        } else if bulletsOnly {
            return
        } else if options.showsPlaceholderPrompts, let placeholder = shape.placeholder, !placeholder.isFurniture {
            drawPrompt(for: shape, placeholder: placeholder, sources: sources, frame: textFrame, renderer: renderer, context: context)
        }
    }

    // MARK: - 3D

    /// A shape's sides, as copies of its outline set off behind it, and its
    /// contour round its edge, drawn before the shape itself.
    private func drawDepth(_ look: Shape3DLook, of path: CGPath, context: CGContext) {
        if let extrusion = look.extrusion {
            for (transform, color) in zip(extrusion.transforms, extrusion.colors) {
                var transform = transform
                guard let copy = path.copy(using: &transform) else { continue }
                context.addPath(copy)
                context.setFillColor(color.cgColor)
                context.fillPath(using: .evenOdd)
            }
        }
        if let contour = look.contour {
            context.saveGState()
            context.addPath(path)
            context.setStrokeColor(contour.color.cgColor)
            context.setLineWidth(contour.width)
            context.setLineJoin(.round)
            context.strokePath()
            context.restoreGState()
        }
    }

    /// A shape's bevel, as bands of light and shade over its face, each
    /// what stays inside the outline set off one way but not another.
    private func drawBevel(_ look: Shape3DLook, on path: CGPath, context: CGContext) {
        guard !look.bands.isEmpty else { return }
        let reach = look.bands.map { max(abs($0.cut.width), abs($0.cut.height)) }.max() ?? 0
        let far = path.boundingBoxOfPath.insetBy(dx: -reach - 1, dy: -reach - 1)
        func moved(_ offset: CGSize) -> CGPath {
            var transform = CGAffineTransform(translationX: offset.width, y: offset.height)
            return path.copy(using: &transform) ?? path
        }
        for band in look.bands {
            context.saveGState()
            context.addPath(path)
            context.clip(using: .evenOdd)
            if band.kept != .zero {
                context.addPath(moved(band.kept))
                context.clip(using: .evenOdd)
            }
            context.addRect(far)
            context.addPath(moved(band.cut))
            context.clip(using: .evenOdd)
            context.setFillColor(CGColor(gray: band.isLight ? 1 : 0, alpha: band.opacity))
            context.fill(far)
            context.restoreGState()
        }
    }

    /// An empty placeholder, in the editor: a dashed outline and a prompt.
    private func drawPrompt(
        for shape: SlideShape, placeholder: Placeholder, sources: [SlideShape], frame: CGRect,
        renderer: TextRenderer, context: CGContext
    ) {
        context.saveGState()
        context.setStrokeColor(RGBAColor(red: 0.55, green: 0.55, blue: 0.58, alpha: 0.8).cgColor)
        context.setLineWidth(1)
        context.setLineDash(phase: 0, lengths: [4, 3])
        context.stroke(frame)
        context.restoreGState()

        let prompt = switch placeholder.type {
        case "title", "ctrTitle": String(localized: "Placeholder.Title", bundle: .engine)
        case "subTitle": String(localized: "Placeholder.Subtitle", bundle: .engine)
        case "pic": String(localized: "Placeholder.Picture", bundle: .engine)
        default: String(localized: "Placeholder.Text", bundle: .engine)
        }
        var body = shape.text ?? TextBody(paragraphs: [])
        let paragraph = body.paragraphs.first ?? Paragraph(runs: [])
        var run = TextRun(text: prompt, properties: paragraph.endProperties ?? RunProperties())
        run.kind = .text
        body.paragraphs = [Paragraph(properties: paragraph.properties, runs: [run])]
        renderer.draw(
            body, shape: shape, sources: sources, in: frame, context: context,
            colorOverride: RGBAColor(red: 0.55, green: 0.55, blue: 0.58)
        )
    }

    // MARK: - Fills and lines

    private func paint(
        _ fill: Fill, in path: CGPath, bounds: CGRect, placeholderColor: RGBAColor?,
        style: SlideStyleContext, context: CGContext, rule: CGPathFillRule = .evenOdd
    ) {
        switch fill {
        case .none, .group:
            return
        case .solid(let color):
            context.addPath(path)
            context.setFillColor(style.color(color, placeholder: placeholderColor).cgColor)
            context.fillPath(using: rule)
        case .gradient(let gradient):
            let colors = gradient.stops.map { style.color($0.color, placeholder: placeholderColor).cgColor } as CFArray
            let locations = gradient.stops.map { CGFloat($0.position) }
            guard let cgGradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: locations) else { return }
            context.saveGState()
            context.addPath(path)
            context.clip(using: rule)
            Self.drawGradient(
                gradient, cgGradient, outline: path, rule: rule, bounds: bounds, context: context,
                color: { style.color($0, placeholder: placeholderColor) }
            )
            context.restoreGState()
        case .pattern(let pattern):
            context.saveGState()
            context.addPath(path)
            context.clip(using: rule)
            PatternFill.draw(
                pattern, foreground: style.color(pattern.foreground, placeholder: placeholderColor),
                background: style.color(pattern.background, placeholder: placeholderColor), in: bounds, context: context
            )
            context.restoreGState()
        case .picture(let imagePath, let effects):
            guard let image = image(at: imagePath, effects: effects, maxPixelSize: pixelSize(of: bounds, in: context),
                                    placeholderColor: placeholderColor, style: style) else {
                return
            }
            context.saveGState()
            context.setAlpha(effects.opacity)
            context.addPath(path)
            context.clip(using: rule)
            drawImage(image, in: bounds, context: context)
            context.restoreGState()
        case .tiledPicture(let imagePath, let effects, let layout):
            // The tile's size comes from the picture's pixels, so it is decoded at the usual size.
            guard let image = image(at: imagePath, effects: effects, maxPixelSize: ImageCache.fallbackMaxPixelSize,
                                    placeholderColor: placeholderColor, style: style) else {
                return
            }
            // At 100% a tile is the picture's own size: pixels at 96 to the inch.
            let tile = CGSize(
                width: CGFloat(image.width) * 0.75 * abs(layout.scaleX), height: CGFloat(image.height) * 0.75 * abs(layout.scaleY)
            )
            guard tile.width >= 1, tile.height >= 1 else { return }
            // One tile sits against the alignment point, moved by the offset; the rest repeat from it both ways.
            let anchor = layout.alignment.fractions
            let origin = CGPoint(
                x: bounds.minX + (bounds.width - tile.width) * anchor.x + EMU.points(layout.offsetX),
                y: bounds.minY + (bounds.height - tile.height) * anchor.y + EMU.points(layout.offsetY)
            )
            let columns = Int(((bounds.minX - origin.x) / tile.width).rounded(.down))..<Int(((bounds.maxX - origin.x) / tile.width).rounded(.up))
            let rows = Int(((bounds.minY - origin.y) / tile.height).rounded(.down))..<Int(((bounds.maxY - origin.y) / tile.height).rounded(.up))
            context.saveGState()
            context.setAlpha(effects.opacity)
            context.addPath(path)
            context.clip(using: rule)
            if columns.count * rows.count > 4_000 {
                // Too fine a tile to lay one by one: stretching looks the same.
                drawImage(image, in: bounds, context: context)
            } else {
                // Flipping mirrors every other tile; a negative scale mirrors them all.
                let flipsAcross = layout.flip == .x || layout.flip == .xy
                let flipsDown = layout.flip == .y || layout.flip == .xy
                // Tiles meet at fractions of a point; softened edges would show as seams between them.
                context.setShouldAntialias(false)
                for row in rows {
                    for column in columns {
                        let rect = CGRect(
                            origin: CGPoint(x: origin.x + CGFloat(column) * tile.width, y: origin.y + CGFloat(row) * tile.height),
                            size: tile
                        )
                        let mirrorsX = (flipsAcross && !column.isMultiple(of: 2)) != (layout.scaleX < 0)
                        let mirrorsY = (flipsDown && !row.isMultiple(of: 2)) != (layout.scaleY < 0)
                        context.saveGState()
                        if mirrorsX || mirrorsY {
                            context.translateBy(x: rect.midX, y: rect.midY)
                            context.scaleBy(x: mirrorsX ? -1 : 1, y: mirrorsY ? -1 : 1)
                            context.translateBy(x: -rect.midX, y: -rect.midY)
                        }
                        drawImage(image, in: rect, context: context)
                        context.restoreGState()
                    }
                }
            }
            context.restoreGState()
        }
    }

    /// Draws a gradient over `bounds`, already clipped to the area it fills,
    /// the way PowerPoint does: along a line, or outward from `fillToRect`
    /// in circles, rectangles or copies of `outline`. Beyond its tile, it
    /// carries on in its end colours.
    static func drawGradient(
        _ gradient: Fill.Gradient, _ cgGradient: CGGradient, outline: CGPath, rule: CGPathFillRule, bounds: CGRect,
        context: CGContext,
        color: (DrawingColor) -> RGBAColor
    ) {
        switch gradient.path {
        case nil:
            let axis = gradient.linearAxis(in: bounds)
            guard axis.scaleX != 0, axis.scaleY != 0 else { return }
            context.translateBy(x: axis.center.x, y: axis.center.y)
            context.scaleBy(x: axis.scaleX, y: axis.scaleY)
            context.drawLinearGradient(
                cgGradient, start: axis.start, end: axis.end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        case .circle:
            let circles = gradient.circles(in: bounds)
            context.drawRadialGradient(
                cgGradient, startCenter: circles.start, startRadius: circles.startRadius,
                endCenter: circles.end, endRadius: max(circles.endRadius, circles.startRadius),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        case .rect:
            // The bands meet each other and `fillToRect`; softened edges would show there as seams.
            context.setShouldAntialias(false)
            context.setFillColor(gradient.color(at: 1, resolve: color).cgColor)
            context.fill(bounds.union(gradient.tileRect.rect(in: bounds)))
            context.setFillColor(gradient.color(at: 0, resolve: color).cgColor)
            context.fill(gradient.fillToRect.rect(in: bounds))
            for band in gradient.rectangleBands(in: bounds) {
                context.saveGState()
                context.addLines(between: band.outline)
                context.closePath()
                context.clip()
                context.drawLinearGradient(cgGradient, start: band.start, end: band.end, options: [])
                context.restoreGState()
            }
        case .shape:
            // Copies of the outline from the tile in to `fillToRect`, each
            // in its colour, replacing what is under it rather than showing
            // through: drawn on a layer of their own, then laid down at once.
            let steps = gradient.outlineSteps(in: bounds)
            guard bounds.width > 0, bounds.height > 0 else { return }
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            context.setBlendMode(.copy)
            context.setFillColor(gradient.color(at: 1, resolve: color).cgColor)
            context.fill(bounds.union(gradient.tileRect.rect(in: bounds)))
            for step in stride(from: steps, through: 0, by: -1) {
                let position = Double(step) / Double(steps)
                let box = gradient.outlineBox(at: position, in: bounds)
                var transform = CGAffineTransform(translationX: box.minX, y: box.minY)
                    .scaledBy(x: box.width / bounds.width, y: box.height / bounds.height)
                    .translatedBy(x: -bounds.minX, y: -bounds.minY)
                guard let copy = outline.copy(using: &transform) else { continue }
                context.addPath(copy)
                context.setFillColor(gradient.color(at: position, resolve: color).cgColor)
                context.fillPath(using: rule)
            }
            context.endTransparencyLayer()
        }
    }

    private func stroke(
        _ path: CGPath, line: LineStyle, placeholderColor: RGBAColor?, style: SlideStyleContext, context: CGContext
    ) {
        let fill = line.fill ?? .none
        if fill == .none || fill == .group { return }
        let width = max(EMU.points(line.width ?? 9_525), 0.25)
        let dashes: [CGFloat]? = switch line.dash {
        case "dash", "sysDash": [width * 4, width * 3]
        case "lgDash": [width * 8, width * 3]
        case "dot", "sysDot": [width, width * 2]
        case "dashDot", "sysDashDot": [width * 4, width * 2, width, width * 2]
        case "lgDashDot", "lgDashDotDot", "sysDashDotDot": [width * 8, width * 3, width, width * 3]
        default: nil
        }
        let points = line.head != nil || line.tail != nil ? endpoints(of: path) : nil

        guard case .solid(let color) = fill else {
            // A gradient or picture is laid over the line's outline, its
            // dashes and arrowheads included, as over a filled area. Each
            // part is painted on its own, as their windings would cancel
            // where they overlap, but all across the same bounds.
            var parts = line.compoundStrokes(of: path, width: width).map { band in
                let dashed = dashes.map { band.path.copy(dashingWithPhase: 0, lengths: $0) } ?? band.path
                return dashed.copy(strokingWithWidth: band.width, lineCap: line.cgLineCap, lineJoin: line.cgLineJoin, miterLimit: line.miterLimit)
            }
            if let points {
                if let tail = line.tail { parts.append(arrowhead(tail, at: points.end, from: points.beforeEnd, width: width)) }
                if let head = line.head { parts.append(arrowhead(head, at: points.start, from: points.afterStart, width: width)) }
            }
            let bounds = parts.reduce(CGRect.null) { $0.union($1.boundingBoxOfPath) }
            for part in parts {
                paint(fill, in: part, bounds: bounds, placeholderColor: placeholderColor, style: style, context: context, rule: .winding)
            }
            return
        }

        let resolved = style.color(color, placeholder: placeholderColor)
        context.saveGState()
        context.setStrokeColor(resolved.cgColor)
        context.setLineWidth(width)
        line.applyCapAndJoin(to: context)
        if let dashes { context.setLineDash(phase: 0, lengths: dashes) }
        for band in line.compoundStrokes(of: path, width: width) {
            context.setLineWidth(band.width)
            context.addPath(band.path)
            context.strokePath()
        }
        context.restoreGState()

        // Arrowheads, at either end of an open line.
        guard let points else { return }
        context.saveGState()
        context.setFillColor(resolved.cgColor)
        if let tail = line.tail {
            context.addPath(arrowhead(tail, at: points.end, from: points.beforeEnd, width: width))
            context.fillPath()
        }
        if let head = line.head {
            context.addPath(arrowhead(head, at: points.start, from: points.afterStart, width: width))
            context.fillPath()
        }
        context.restoreGState()
    }

    private func endpoints(of path: CGPath) -> (start: CGPoint, afterStart: CGPoint, beforeEnd: CGPoint, end: CGPoint)? {
        var points: [CGPoint] = []
        path.applyWithBlock { element in
            let element = element.pointee
            switch element.type {
            case .moveToPoint, .addLineToPoint: points.append(element.points[0])
            case .addQuadCurveToPoint: points += [element.points[0], element.points[1]]
            case .addCurveToPoint: points += [element.points[0], element.points[1], element.points[2]]
            default: break
            }
        }
        guard points.count >= 2 else { return nil }
        return (points[0], points[1], points[points.count - 2], points[points.count - 1])
    }

    /// A line end of `type`: `triangle`, `stealth`, `arrow` (open), `oval` or
    /// `diamond`, as an area to fill.
    private func arrowhead(_ type: String, at tip: CGPoint, from tail: CGPoint, width: CGFloat) -> CGPath {
        let angle = atan2(tip.y - tail.y, tip.x - tail.x)
        let length = max(width * 4, 6)
        let spread: CGFloat = .pi / 7
        func point(_ distance: CGFloat, _ turn: CGFloat) -> CGPoint {
            CGPoint(x: tip.x - distance * cos(angle + turn), y: tip.y - distance * sin(angle + turn))
        }
        let path = CGMutablePath()
        switch type {
        case "oval":
            let radius = length / 2.5
            path.addEllipse(in: CGRect(x: tip.x - radius, y: tip.y - radius, width: radius * 2, height: radius * 2))
        case "diamond":
            let half = length / 2.5
            path.move(to: CGPoint(x: tip.x + half * cos(angle), y: tip.y + half * sin(angle)))
            path.addLine(to: CGPoint(x: tip.x - half * sin(angle), y: tip.y + half * cos(angle)))
            path.addLine(to: CGPoint(x: tip.x - half * cos(angle), y: tip.y - half * sin(angle)))
            path.addLine(to: CGPoint(x: tip.x + half * sin(angle), y: tip.y - half * cos(angle)))
            path.closeSubpath()
        case "arrow":
            let open = CGMutablePath()
            open.move(to: point(length, -spread))
            open.addLine(to: tip)
            open.addLine(to: point(length, spread))
            return open.copy(strokingWithWidth: width, lineCap: .butt, lineJoin: .miter, miterLimit: 10)
        case "stealth":
            path.move(to: tip)
            path.addLine(to: point(length, -spread))
            path.addLine(to: point(length * 0.6, 0))
            path.addLine(to: point(length, spread))
            path.closeSubpath()
        default:
            path.move(to: tip)
            path.addLine(to: point(length, -spread))
            path.addLine(to: point(length, spread))
            path.closeSubpath()
        }
        return path
    }

    // MARK: - Pictures

    private func drawPicture(
        _ picture: SlideShape.Picture, shape: SlideShape, frame: CGRect, style: SlideStyleContext, context: CGContext
    ) {
        // The crop says which part of the picture fills the frame. Cut from
        // an edge, the picture is larger than the frame and clipped to it;
        // negative, it is smaller and the frame shows round it.
        let visibleWidth = 1 - picture.cropLeft - picture.cropRight
        let visibleHeight = 1 - picture.cropTop - picture.cropBottom
        var imageRect = frame
        if visibleWidth > 0.001, visibleHeight > 0.001 {
            imageRect.size = CGSize(width: frame.width / visibleWidth, height: frame.height / visibleHeight)
            imageRect.origin = CGPoint(
                x: frame.minX - imageRect.width * picture.cropLeft,
                y: frame.minY - imageRect.height * picture.cropTop
            )
        }
        guard let path = picture.imagePath,
              let image = image(at: path, effects: picture.effects, maxPixelSize: pixelSize(of: imageRect, in: context),
                                placeholderColor: nil, style: style) else {
            drawStandIn(picture.standInLabel, frame: frame, context: context, isChart: false)
            return
        }
        let (outlinePath, _, _, _) = outline(of: shape, in: frame)
        let look = style.threeDLook(for: shape, bounds: frame, fill: nil)
        if let look { drawDepth(look, of: outlinePath, context: context) }
        context.saveGState()
        context.setAlpha(picture.effects.opacity)
        context.addPath(outlinePath)
        context.clip()
        if case .zoom(let zoom)? = shape.link, zoom.showsPreview, options.drawsZoomPreviews,
           let target = zoom.previewSlide(in: presentation) {
            // A zoom shows the slide it leads to as it is now, in place of the picture saved with it.
            var preview = SlideRenderer(presentation: presentation, slide: target)
            preview.options.drawsZoomPreviews = false
            preview.options.drawsBackground = zoom.showsBackground
            context.translateBy(x: frame.minX, y: frame.minY)
            preview.draw(in: context, size: frame.size)
        } else {
            drawImage(image, in: imageRect, context: context)
        }
        context.restoreGState()
        if let look { drawBevel(look, on: outlinePath, context: context) }
        if let (line, placeholderColor) = style.line(for: shape, sources: []) {
            stroke(outlinePath, line: line, placeholderColor: placeholderColor, style: style, context: context)
        }
        // In the editor, a video or sound is marked as one.
        if picture.media != nil, options.showsPlaceholderPrompts {
            let size = min(max(min(frame.width, frame.height) * 0.18, 10), 28)
            let badge = CGRect(x: frame.minX + size * 0.4, y: frame.maxY - size * 1.4, width: size, height: size)
            context.saveGState()
            context.setFillColor(RGBAColor(red: 0, green: 0, blue: 0, alpha: 0.55).cgColor)
            context.fillEllipse(in: badge)
            context.setFillColor(RGBAColor.white.cgColor)
            context.move(to: CGPoint(x: badge.minX + size * 0.38, y: badge.minY + size * 0.27))
            context.addLine(to: CGPoint(x: badge.minX + size * 0.38, y: badge.maxY - size * 0.27))
            context.addLine(to: CGPoint(x: badge.maxX - size * 0.25, y: badge.midY))
            context.closePath()
            context.fillPath()
            context.restoreGState()
        }
    }

    /// The larger side of `rect` in pixels at the context's resolution, the
    /// size a picture drawn in `rect` actually needs.
    private func pixelSize(of rect: CGRect, in context: CGContext) -> Int {
        let ctm = context.ctm
        let resolution = sqrt(abs(ctm.a * ctm.d - ctm.b * ctm.c))
        // A context in points, as SwiftUI's canvas and PDF pages are, is shown at up to three pixels a point.
        return Int((max(rect.width, rect.height) * max(resolution, min(resolution * 3, 3))).rounded(.up))
    }

    /// A picture from the package, with its colour effects applied. Decoded
    /// no larger than `maxPixelSize` pixels a side, the size it is drawn at.
    private func image(
        at path: String, effects: BlipEffects, maxPixelSize: Int, placeholderColor: RGBAColor?, style: SlideStyleContext
    ) -> CGImage? {
        guard let data = presentation.data(at: path),
              let image = ImageCache.shared.image(for: data, path: path, maxPixelSize: maxPixelSize) else {
            return nil
        }
        guard effects.altersColor else { return image }
        let resolved = effects.resolved { style.color($0, placeholder: placeholderColor) }
        return ImageCache.shared.processed(image, key: "\(path)#\(data.count)#\(image.width)x\(image.height)", effects: resolved)
    }

    /// CoreGraphics draws images bottom-up; the slide is drawn top-down.
    private func drawImage(_ image: CGImage, in rect: CGRect, context: CGContext) {
        context.saveGState()
        context.translateBy(x: 0, y: rect.minY + rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        context.draw(image, in: rect)
        context.restoreGState()
    }

    // MARK: - Tables

    private func drawTable(_ table: SlideTable, shape: SlideShape, frame: CGRect, style: SlideStyleContext, context: CGContext) {
        let renderer = TextRenderer(style: style, slideNumber: slideNumber, presentation: presentation)
        let layout = TableLayout(table: table, frame: frame, style: style, presentation: presentation, slideNumber: slideNumber)
        let accent = style.color(.scheme("accent1"))
        let cells = options.animation?.cells[shape.shapeID]

        for (rowIndex, row) in table.rows.enumerated() {
            for (columnIndex, cell) in row.cells.enumerated() where !cell.isMerged && columnIndex < layout.columnCount {
                let position = TableCellPosition(row: rowIndex, column: columnIndex)
                let rect = layout.rect(of: position)
                let look = cells?[position]
                if let look, look.opacity <= 0 { continue }
                if look != nil { context.saveGState() }
                let layer = look.map { Self.apply($0, to: rect, context: context) } ?? false
                defer {
                    if layer { context.endTransparencyLayer() }
                    if look != nil { context.restoreGState() }
                }
                let path = CGPath(rect: rect, transform: nil)
                let regions = table.regions(row: rowIndex, column: columnIndex)

                if let fill = cell.fill ?? layout.tableStyle?.fill(for: regions) {
                    paint(fill, in: path, bounds: rect, placeholderColor: nil, style: style, context: context)
                } else if layout.usesBuiltInLook {
                    let tint = regions.builtInTint.map { accent.applying(.init(name: "tint", value: $0)) } ?? accent
                    context.setFillColor(tint.cgColor)
                    context.fill(rect)
                }

                if options.editingCell != TableEditingCell(shapeID: shape.id, position: position),
                   let body = layout.body(for: cell, row: rowIndex, column: columnIndex) {
                    renderer.draw(body, shape: TableLayout.cellShape(body, rect), sources: [], in: rect, context: context)
                }

                // The style's border for an edge: the outer edges of the table
                // use its own, those between cells its inside lines, and the
                // borders of the parts the cell is in override the whole table's.
                let lastRow = min(rowIndex + cell.rowSpan, table.rows.count)
                let lastColumn = columnIndex + cell.columnSpan >= layout.columnCount
                let edgeNames = [
                    rowIndex == 0 ? "top" : "insideH", lastRow >= table.rows.count ? "bottom" : "insideH",
                    columnIndex == 0 ? "left" : "insideV", lastColumn ? "right" : "insideV",
                ]
                func styleBorder(_ name: String) -> LineStyle? {
                    if let tableStyle = layout.tableStyle { return tableStyle.border(name, for: regions) }
                    return layout.usesBuiltInLook && !["tl2br", "tr2bl"].contains(name)
                        ? LineStyle(fill: .solid(.scheme("lt1")), width: 12_700) : nil
                }
                let edges: [(LineStyle?, String, CGPoint, CGPoint)] = [
                    (cell.borderTop, edgeNames[0], CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY)),
                    (cell.borderBottom, edgeNames[1], CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)),
                    (cell.borderLeft, edgeNames[2], CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.minX, y: rect.maxY)),
                    (cell.borderRight, edgeNames[3], CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY)),
                    (cell.borderDiagonalDown, "tl2br", CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY)),
                    (cell.borderDiagonalUp, "tr2bl", CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.minY)),
                ]
                for (border, name, start, end) in edges {
                    let fallback = styleBorder(name)
                    guard let line = border.map({ $0.merged(over: fallback) }) ?? fallback else { continue }
                    let edge = CGMutablePath()
                    edge.move(to: start)
                    edge.addLine(to: end)
                    stroke(edge, line: line, placeholderColor: nil, style: style, context: context)
                }
            }
        }
    }

    // MARK: - Stand-ins

    /// What is drawn in place of something Dazzle keeps but cannot show.
    private func drawStandIn(_ label: String, frame: CGRect, context: CGContext, isChart: Bool) {
        context.saveGState()
        let path = CGPath(roundedRect: frame, cornerWidth: 8, cornerHeight: 8, transform: nil)
        context.addPath(path)
        context.setFillColor(RGBAColor(red: 0.5, green: 0.5, blue: 0.55, alpha: 0.12).cgColor)
        context.fillPath()
        context.addPath(path)
        context.setStrokeColor(RGBAColor(red: 0.5, green: 0.5, blue: 0.55, alpha: 0.4).cgColor)
        context.setLineWidth(1)
        context.strokePath()

        let glyph = min(frame.width, frame.height) * 0.28
        if isChart, glyph > 8 {
            // Three bars, the universal sign for "a chart was here".
            let barWidth = glyph / 4
            let base = CGPoint(x: frame.midX - glyph / 2, y: frame.midY + glyph / 2)
            context.setFillColor(RGBAColor(red: 0.5, green: 0.5, blue: 0.55, alpha: 0.55).cgColor)
            for (index, height) in [0.5, 1.0, 0.75].enumerated() {
                context.fill(CGRect(
                    x: base.x + CGFloat(index) * barWidth * 1.5, y: base.y - glyph * height,
                    width: barWidth, height: glyph * height
                ))
            }
        }
        context.restoreGState()

        let fontSize = max(min(frame.height * 0.08, 18), 7)
        let font = FontResolver.shared.font(family: nil, size: fontSize, bold: false, italic: false)
        let string = NSAttributedString(string: label, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): RGBAColor(red: 0.4, green: 0.4, blue: 0.45).cgColor,
        ])
        let line = CTLineCreateWithAttributedString(string)
        let bounds = CTLineGetBoundsWithOptions(line, [])
        let y = isChart && glyph > 8 ? frame.midY + glyph / 2 + fontSize * 1.4 : frame.midY + fontSize / 3
        context.saveGState()
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: frame.midX - bounds.width / 2, y: y)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    public init(presentation: Presentation, slide: Slide, options: Options = Options.presentation) {
        self.presentation = presentation
        self.slide = slide
        self.options = options
    }
}

/// A table cell being typed into, for the renderer to leave blank.
public struct TableEditingCell: Equatable, Hashable, Sendable {
    public var shapeID: SlideShape.ID
    public var position: TableCellPosition

    public init(shapeID: SlideShape.ID, position: TableCellPosition) {
        self.shapeID = shapeID
        self.position = position
    }
}

/// Where a table's cells fall, and what their text looks like: rows as tall
/// as the file says or as their text needs, columns as wide as the grid says.
public struct TableLayout {
    public let table: SlideTable
    public let frame: CGRect
    public let style: SlideStyleContext
    /// A style the file defines is drawn as defined. One it only names is
    /// one of Office's built-in styles, drawn as their common look: an
    /// accent header and banded tints. A table naming none has no style.
    public let tableStyle: TableStyle?
    public let usesBuiltInLook: Bool
    public let columnStarts: [CGFloat]
    public private(set) var rowStarts: [CGFloat] = []

    public var columnCount: Int { table.columnCount }

    public init(table: SlideTable, frame: CGRect, style: SlideStyleContext, presentation: Presentation, slideNumber: Int) {
        self.table = table
        self.frame = frame
        self.style = style
        tableStyle = table.styleID.flatMap { presentation.resources.tableStyles[$0] }
        usesBuiltInLook = table.styleID != nil && tableStyle == nil
        var columns: [CGFloat] = [frame.minX]
        for width in table.columnWidths { columns.append((columns.last ?? frame.minX) + CGFloat(EMU.points(width))) }
        columnStarts = columns

        let renderer = TextRenderer(style: style, slideNumber: slideNumber, presentation: presentation)
        var heights = table.rows.map { CGFloat(EMU.points($0.height)) }
        for (rowIndex, row) in table.rows.enumerated() {
            for (columnIndex, cell) in row.cells.enumerated()
            where !cell.isMerged && cell.rowSpan == 1 && columnIndex < table.columnCount {
                guard let body = body(for: cell, row: rowIndex, column: columnIndex) else { continue }
                let width = spanWidth(columnIndex, cell.columnSpan)
                let needed = renderer.height(
                    of: body, shape: Self.cellShape(body, CGRect(x: 0, y: 0, width: width, height: 1)), width: width
                )
                heights[rowIndex] = max(heights[rowIndex], needed)
            }
        }
        var rows: [CGFloat] = [frame.minY]
        for height in heights { rows.append((rows.last ?? frame.minY) + height) }
        rowStarts = rows
    }

    private func spanWidth(_ column: Int, _ span: Int) -> CGFloat {
        let last = min(column + span, table.columnCount)
        return columnStarts[last] - columnStarts[column]
    }

    /// The rectangle a cell, with whatever it spans, covers.
    public func rect(of position: TableCellPosition) -> CGRect {
        let span = table.cell(at: position).map { ($0.columnSpan, $0.rowSpan) } ?? (1, 1)
        let column = min(position.column, table.columnCount - 1)
        let lastRow = min(position.row + span.1, table.rows.count)
        return CGRect(
            x: columnStarts[column], y: rowStarts[position.row],
            width: spanWidth(column, span.0), height: rowStarts[lastRow] - rowStarts[position.row]
        )
    }

    /// The cell showing at a point in slide space: the anchor of a merge.
    public func cell(at point: CGPoint) -> TableCellPosition? {
        guard let column = columnStarts.indices.dropLast().last(where: { columnStarts[$0] <= point.x }),
              let row = rowStarts.indices.dropLast().last(where: { rowStarts[$0] <= point.y }),
              point.x <= columnStarts.last ?? 0, point.y <= rowStarts.last ?? 0 else { return nil }
        return table.anchor(of: TableCellPosition(row: row, column: column))
    }

    /// A cell's text, with its margins and the style's text colour and weight.
    public func body(for cell: SlideTable.Cell, row: Int, column: Int, includeEmpty: Bool = false) -> TextBody? {
        guard var body = cell.text, includeEmpty || !body.isEmpty else { return nil }
        // A table's rows grow to hold their text, which never shrinks to fit a cell.
        body.properties.autofit = nil
        body.properties.leftInset = cell.marginLeft ?? 91_440
        body.properties.rightInset = cell.marginRight ?? 91_440
        body.properties.topInset = cell.marginTop ?? 45_720
        body.properties.bottomInset = cell.marginBottom ?? 45_720
        if body.properties.anchor == nil { body.properties.anchor = cell.anchor }
        var color: DrawingColor?
        var bold: Bool?
        let regions = table.regions(row: row, column: column)
        if let tableStyle {
            color = tableStyle.textColor(for: regions)
            bold = tableStyle.isBold(for: regions)
        } else if usesBuiltInLook, regions.isEmphasised, cell.fill == nil {
            color = .scheme("lt1")
            bold = true
        }
        if color != nil || bold != nil {
            body.updateRuns { run in
                if run.isBold == nil, let bold { run.isBold = bold }
                if run.color == nil, let color { run.color = color }
            }
        }
        return body
    }

    /// A shape whose text style gives a cell the style's text colour and
    /// weight, for typing into it without writing them into it.
    public func styleSource(for position: TableCellPosition) -> SlideShape {
        var properties = ParagraphProperties()
        let empty = SlideTable.Cell(text: TextBody(paragraphs: [Paragraph(runs: [])]))
        if let styled = body(for: empty, row: position.row, column: position.column, includeEmpty: true)?.paragraphs.first?.endProperties {
            properties.defaultRun = styled
        }
        var list = ListStyle()
        for level in 1...9 { list.levels[level] = properties }
        var shape = SlideShape(shapeID: 0, name: "", kind: .shape, frame: .zero)
        shape.text = TextBody(listStyle: list, paragraphs: [])
        return shape
    }

    /// A stand-in shape holding a cell's text, for laying it out.
    public static func cellShape(_ body: TextBody, _ rect: CGRect) -> SlideShape {
        var shape = SlideShape(shapeID: 0, name: "", kind: .shape, frame: EMURect(points: rect))
        shape.text = body
        return shape
    }
}
#endif
