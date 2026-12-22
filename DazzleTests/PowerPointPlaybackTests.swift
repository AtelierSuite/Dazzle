import CoreGraphics
@testable import Dazzle
@testable import DazzleEngine
import Foundation
import Testing

@Suite("Broader PowerPoint playback")
struct PowerPointPlaybackTests {
    @Test @MainActor func visibilityButtons() throws {
        var deck = Presentation.blank
        let frame = EMURect(x: 0, y: 0, width: 1_270_000, height: 635_000)
        var button = SlideShape(shapeID: 2, name: "Reveal", kind: .shape, frame: frame)
        button.link = .other
        button.source = #"<p:sp><p:nvSpPr><p:cNvPr id="2" name="Reveal"><a:hlinkClick action="ppaction://macro?name=Reveal"/></p:cNvPr></p:nvSpPr></p:sp>"#
        var answer = SlideShape(shapeID: 3, name: "Answer", kind: .shape, frame: frame)
        answer.isHidden = true
        answer.link = .lastSlide
        let hint = SlideShape(shapeID: 4, name: "Hint", kind: .shape, frame: frame)
        deck.slides[0].shapes = [button, answer, hint]
        let body = """
            With SlideShowWindows(1).View.Slide.Shapes("Answer")
                .Visible = Not .Visible
            End With
            ActivePresentation.Slides(1).Shapes("Hint").Visible = msoFalse
        """
        for extra in ["OtherAction", "ActivePresentation.Slides(2).Shapes(\"Hint\").Visible = True",
                      "SlideShowWindows(1).View.Slide.Shapes(\"Missing\").Visible = True"] {
            SlideNavigation.apply(SlideNavigation.routines("Sub Reveal()\n\(body)\n\(extra)\nEnd Sub"), in: &deck.slides)
            #expect(deck.slides[0].visibilityButtons.isEmpty)
        }
        SlideNavigation.apply(SlideNavigation.routines("Sub Reveal()\n\(body)\nEnd Sub"), in: &deck.slides)
        #expect(deck.slides[0].visibilityButtons[2] == [3: .toggle, 4: .hide])
        #expect(deck.slides[0].editableAnimations.isEmpty)
        let session = PresentationSession()
        session.start(deck, title: "Quiz", fromSlide: 0, owner: UUID())
        defer { session.end() }
        #expect(!session.trigger(at: CGPoint(x: 200, y: 30)))
        #expect(session.trigger(at: CGPoint(x: 50, y: 30)))
        let first = try #require(session.animationFrame(at: Date()))
        #expect(first.revealed == [3])
        #expect(session.link(at: CGPoint(x: 50, y: 30)) == .lastSlide)
        #expect(first.shapes[4]?.opacity == 0)
        #expect(session.trigger(at: CGPoint(x: 50, y: 30)))
        let second = try #require(session.animationFrame(at: Date()))
        #expect(second.shapes[3]?.opacity == 0)
        #expect(session.link(at: CGPoint(x: 50, y: 30)) != .lastSlide)
        #expect(second.shapes[4]?.opacity == 0)
        #expect(session.currentSlide?.shapes[1].isHidden == true)
        #expect(session.currentSlide?.shapes[2].isHidden == false)
    }

    @Test @MainActor func macrosAskAndUndoFailures() async throws {
        let url = try #require(Bundle(for: MacroFixtureBundle.self).url(forResource: "Macros", withExtension: "pptm"))
        let deck = try PPTXReader.presentation(from: Data(contentsOf: url))
        let session = PresentationSession()
        session.start(deck, title: "Quiz.pptm", fromSlide: 0, owner: UUID())
        defer { session.end() }
        func click(_ index: Int) throws {
            let frame = try #require(session.currentSlide?.shapes[index].frame)
            #expect(session.trigger(at: CGPoint(x: frame.points.midX, y: frame.points.midY)))
        }
        func wait(_ condition: () -> Bool) async throws {
            for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
            try #require(condition())
        }

        try click(0)
        try await wait { session.macroPrompt != nil }
        #expect(session.macroPrompt?.defaultText == "Me")
        session.answerMacro(button: 1, text: "Neon")
        try await wait { session.macroPrompt != nil }
        #expect(session.macroPrompt?.text == "Hi Neon")
        session.answerMacro(button: 6)
        try await wait { session.currentSlide?.shapes[0].text?.plainText == "Hello, Neon" }
        #expect(session.macroPrompt == nil && session.macroFailure == nil)

        try click(1)
        try await wait { session.macroFailure != nil }
        #expect(session.currentSlide?.shapes[0].text?.plainText == "Hello, Neon")
        #expect(deck.slides[0].shapes[0].text?.plainText != "Hello, Neon")
    }

    @Test func navigationOnly() {
        let source = """
        Public Sub Forward()
        SlideShowWindows(1).View.Next
        End Sub
        Sub Home()
        ActivePresentation.SlideShowWindow.View.GotoSlide 1
        End Sub
        Sub Mixed()
        OtherAction
        SlideShowWindows(1).View.Exit
        End Sub
        """
        let slides = Presentation.blank.slides
        let links = SlideNavigation.links(source, slides: slides)
        #expect(links["forward"] == .nextSlide)
        #expect(links["home"] == .slide(slides[0].id))
        #expect(links["mixed"] == nil)
        let bytes: [UInt8] = [1, 5, 0xb0, 8, 65, 66, 67, 0, 32]
        #expect(SlideNavigation.expand(bytes[...], limit: 6) == Array("ABCABC".utf8))
        #expect(SlideNavigation.expand(bytes[...], limit: 5) == nil)
        #expect(SlideNavigation.expand(bytes.dropLast(), limit: 10) == nil)
    }

    @Test func groupedNavigationButton() throws {
        let space = EMURect(points: CGRect(x: 0, y: 0, width: 100, height: 50))
        var button = SlideShape(shapeID: 3, name: "Next", kind: .shape, frame: space)
        button.link = .other
        button.source = #"<p:sp><p:nvSpPr><p:cNvPr id="3" name="Next"><a:hlinkClick action="ppaction://macro?name=Module1.Forward"/></p:cNvPr></p:nvSpPr></p:sp>"#
        let box = EMURect(points: CGRect(x: 25, y: 40, width: 200, height: 100))
        var group = SlideShape(shapeID: 2, name: "Controls", kind: .group(.init(childFrame: space, children: [button])), frame: box)
        group.link = .lastSlide
        var deck = Presentation.blank
        deck.slides[0].shapes = [group]
        SlideNavigation.resolve(["module1.forward": .nextSlide], in: &deck.slides[0].shapes)
        let areas = SlideRenderer(presentation: deck, slide: deck.slides[0]).linkAreas()
        #expect(areas.map { $0.1 } == [.nextSlide, .lastSlide])
        #expect(areas.first?.0 == box.points)
    }

    @Test func navigationForms() {
        let slides = Presentation.blank.slides
        let shows = [CustomShow(id: 7, name: "What's Next", slideIDs: slides.map(\.id))]
        let source = """
        Public Sub BeginShow()
            With Application.SlideShowWindows(1).View
                .GotoSlide Index:=1, _
                    ResetSlide:=msoTrue
            End With
        End Sub
        Sub Section()
            Call ActivePresentation.SlideShowWindow.View.GotoNamedShow("What's Next") ' open section
        End Sub
        Sub Finish()
            Application.SlideShowWindows(1).View.GotoSlide ActivePresentation.Slides.Count
        End Sub
        Sub More()
            With SlideShowWindows(1).View
                .Next
                .Last
            End With
        End Sub
        Sub Incomplete()
            SlideShowWindows(1).View.First
        """
        let links = SlideNavigation.links(source, slides: slides, shows: shows)
        #expect(links == ["beginshow": .slide(slides[0].id), "section": .customShow(7, returns: false), "finish": .lastSlide])
    }

    private func imported(_ behavior: String, category: String = "emph", attributes: String = "", preset: Int = 999) throws -> ShapeAnimation {
        let timing = try XMLLite.parse(Data("""
            <p:timing xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
            <p:tnLst><p:par><p:cTn id="1" nodeType="tmRoot"><p:childTnLst><p:seq><p:cTn id="2" nodeType="mainSeq"><p:childTnLst>
            <p:par><p:cTn id="3"><p:stCondLst><p:cond evt="onBegin" delay="0"/></p:stCondLst><p:childTnLst>
            <p:par><p:cTn id="4"><p:stCondLst><p:cond delay="0"/></p:stCondLst><p:childTnLst>
            <p:par><p:cTn id="5" presetClass="\(category)" presetID="\(preset)" nodeType="withEffect" \(attributes)><p:stCondLst><p:cond delay="0"/></p:stCondLst><p:childTnLst>
            \(behavior)
            </p:childTnLst></p:cTn></p:par></p:childTnLst></p:cTn></p:par></p:childTnLst></p:cTn></p:par>
            </p:childTnLst></p:cTn></p:seq></p:childTnLst></p:cTn></p:par></p:tnLst></p:timing>
            """.utf8))
        return try #require(AnimationXML.animations(in: timing).first)
    }
    private func behavior(_ name: String, attributes: String = "", content: String = "", property: String = "", timing: String = "") -> String {
        "<p:\(name) \(attributes)><p:cBhvr><p:cTn id=\"6\" dur=\"1000\" \(timing)/><p:tgtEl><p:spTgt spid=\"2\"/></p:tgtEl>"
        + (property.isEmpty ? "" : "<p:attrNameLst><p:attrName>\(property)</p:attrName></p:attrNameLst>")
        + "</p:cBhvr>\(content)</p:\(name)>"
    }
    private var shape: SlideShape {
        SlideShape(shapeID: 2, name: "", kind: .shape, frame: EMURect(x: 0, y: 0, width: 1_270_000, height: 1_270_000))
    }
    private func appearance(_ animation: ShapeAnimation, time: Double) -> AnimatedAppearance {
        AnimationTimeline(animations: [animation]).frame(begun: 1, elapsed: time, shapes: [shape], slideSize: CGSize(width: 100, height: 100)).shapes[2] ?? AnimatedAppearance()
    }

    @Test func animatedBuildGeometry() throws {
        var deck = Presentation.blank
        deck.slides[0].shapes = [shape]
        deck.slides[0].areAnimationsModified = true
        deck.slides[0].isModified = true
        let effects: [ShapeAnimation.Effect] = [.twirl, .compress, .pop]
        var actions = effects.flatMap { effect in
            [ShapeAnimation.Category.entrance, .exit].map {
                ShapeAnimation(shapeID: 2, category: $0, effect: effect, duration: 1)
            }
        }
        actions.append(ShapeAnimation(shapeID: 2, category: .emphasis, effect: .flip, duration: 1))
        deck.slides[0].animations = actions
        let key = try #require(KeynoteWriter.fileWrapper(for: deck).regularFileContents)
        let pptx = try PPTXWriter.data(from: deck)
        let office = try PPTXReader.presentation(from: pptx)
        let converted = try #require(KeynoteWriter.fileWrapper(for: office).regularFileContents)
        for saved in [try KeynoteImporter.presentation(from: key), office, try KeynoteImporter.presentation(from: converted)] {
            let builds = saved.slides[0].animations
            try #require(builds.map(\.effect) == actions.map(\.effect))
            #expect(builds.map(\.category) == actions.map(\.category))
            for (index, build) in builds.enumerated() {
                let pose = appearance(build, time: 0.5)
                let end = appearance(build, time: 1)
                #expect(end.opacity == (build.category == .exit ? 0 : 1))
                switch index {
                case 0, 1:
                    #expect(pose.rotation == 180)
                    #expect(pose.scale == 0.5)
                    #expect(pose.opacity == 0.5)
                    #expect(appearance(build, time: 0.25).rotation == (index == 0 ? 270 : 90))
                case 2, 3:
                    #expect(pose.axisScale == CGSize(width: 1.15, height: 1))
                    #expect(pose.scale == 1)
                case 4, 5:
                    #expect(abs(pose.scale - 1.1) < 0.001)
                    #expect(pose.rotation == 0)
                default:
                    #expect(pose.axisScale == CGSize(width: 0, height: 1))
                    #expect(end.axisScale.width == 1)
                    #expect(pose.rotation == 0)
                }
            }
        }
    }

    @Test func shakeAndSwingMotion() throws {
        var deck = Presentation.blank
        deck.slides[0].shapes = [shape]
        deck.slides[0].areAnimationsModified = true
        deck.slides[0].isModified = true
        let actions: [ShapeAnimation.Effect] = [.shake, .swing]
        deck.slides[0].animations = actions.map { effect in
            var action = ShapeAnimation(shapeID: 2, category: .emphasis, effect: effect, duration: 1)
            action.repetition = AnimationRepetition(count: 2)
            return action
        }
        let pptx = try PPTXWriter.data(from: deck)
        let xml = try #require(ZipArchive.entries(in: pptx)["ppt/slides/slide1.xml"])
        let timing = String(decoding: xml, as: UTF8.self)
        #expect(timing.contains("#ppt_x+#ppt_w*"))
        #expect(timing.contains("#ppt_x-#ppt_h*"))
        #expect(timing.contains("#ppt_y-#ppt_h*"))
        #expect(timing.components(separatedBy: "<p:animRot ").count == 51)
        let native = try #require(KeynoteWriter.fileWrapper(for: deck).regularFileContents)
        for saved in [try PPTXReader.presentation(from: pptx), try KeynoteImporter.presentation(from: native)] {
            let effects = saved.slides[0].animations
            try #require(effects.map(\.effect) == actions)
            for action in effects {
                #expect(action.repetition?.count == 2)
                #expect(action.duration == 1)
                #expect(action.rotationBehavior == nil)
                let end = appearance(action, time: 2)
                #expect(end.rotation == 0)
                #expect(end.offset == .zero)
            }
            let right = appearance(effects[0], time: 0.0625)
            #expect(abs(right.offset.width - 11.25) < 0.001)
            #expect(right.rotation == 0)
            #expect(right.offset.height == 0)
            #expect(appearance(effects[0], time: 0.1875).offset.width < 0)
            for time in [0.125, 0.375, 0.625, 1.125] {
                let pose = appearance(effects[1], time: time)
                let radians = pose.rotation * .pi / 180
                #expect(abs(pose.rotation) > 1)
                #expect(abs(pose.offset.width + 50 * sin(radians)) < 0.001)
                #expect(abs(pose.offset.height + 50 - 50 * cos(radians)) < 0.001)
            }
        }
    }

    @Test func bounceMotion() throws {
        var deck = Presentation.blank
        deck.slides[0].shapes = [shape]
        deck.slides[0].areAnimationsModified = true
        deck.slides[0].isModified = true
        let categories: [ShapeAnimation.Category] = [.entrance, .emphasis, .exit]
        deck.slides[0].animations = categories.map { ShapeAnimation(shapeID: 2, category: $0, effect: .bounce, duration: 1) }
        let data = try PPTXWriter.data(from: deck)
        let xml = try #require(ZipArchive.entries(in: data)["ppt/slides/slide1.xml"])
        let timing = String(decoding: xml, as: UTF8.self)
        let nodes = timing.components(separatedBy: "<p:cTn ").dropFirst().map { $0.prefix { $0 != ">" } }
        for category in ["entr", "exit"] {
            let matches = nodes.filter { $0.contains(#"presetID="26""#) && $0.contains("presetClass=\"\(category)\"") }
            #expect(matches.count == 1)
        }
        #expect(timing.contains("#ppt_y-#ppt_h*0.45"))
        #expect(timing.contains(#"mc:Ignorable="dz""#))
        #expect(!timing.contains("</p:childTnLst><p:extLst>"))
        let native = try #require(KeynoteWriter.fileWrapper(for: deck).regularFileContents)
        for saved in [try PPTXReader.presentation(from: data), try KeynoteImporter.presentation(from: native)] {
            let effects = saved.slides[0].animations
            try #require(effects.count == 3)
            #expect(effects.map(\.category) == categories)
            #expect(effects.allSatisfy { $0.effect == .bounce })
            #expect(appearance(effects[0], time: 0).offset.height == -100)
            #expect(appearance(effects[0], time: 0.4).offset.height == 0)
            #expect(abs(appearance(effects[0], time: 0.56).offset.height + 16) < 0.001)
            #expect(abs(appearance(effects[1], time: 0.3).offset.height + 45) < 0.001)
            #expect(appearance(effects[1], time: 0.3).rotation == 0)
            #expect(appearance(effects[1], time: 1).offset.height == 0)
            #expect(abs(appearance(effects[2], time: 0.44).offset.height + 16) < 0.001)
            #expect(appearance(effects[2], time: 1).opacity == 0)
        }
    }

    @Test @MainActor func retimedBlink() throws {
        let keys = """
        <p:tavLst><p:tav tm="0"><p:val><p:strVal val="hidden"/></p:val></p:tav>
        <p:tav tm="75000"><p:val><p:strVal val="visible"/></p:val></p:tav></p:tavLst>
        """
        var action = try imported(behavior("anim", attributes: "calcmode=\"discrete\" valueType=\"str\"",
                                           content: keys, property: "style.visibility"), preset: 35)
        #expect(action.effect == .blink)
        #expect(appearance(action, time: 0.6).opacity == 0)
        #expect(appearance(action, time: 0.75).opacity == 1)
        var deck = Presentation.blank
        deck.slides[0].shapes = [shape]
        deck.slides[0].animations = [action]
        let state = EditorState()
        state.selectSlide(deck.slides[0].id)
        state.updateAnimation(action.id, in: &deck) { $0.duration = 2 }
        #expect(deck.slides[0].animations.first?.source == nil)
        let saved = try PPTXReader.presentation(from: PPTXWriter.data(from: deck))
        let restored = try #require(saved.slides[0].animations.first)
        #expect(appearance(restored, time: 1.4).opacity == 0)
        #expect(appearance(restored, time: 1.5).opacity == 1)
        #expect(ShapeAnimation(copying: action).blinkKeys == action.blinkKeys)
        action.effect = .pulse
        #expect(action.blinkKeys.isEmpty)
    }

    @Test("Imported repeat counts and auto-reverse replay cycles rather than stretching one")
    func repeatedMotion() throws {
        let motion = behavior("animMotion", attributes: "origin=\"layout\" path=\"M 0 0 L 0.5 0 E\"")
        let repeated = try imported(motion, category: "path", attributes: "repeatCount=\"2500\"")
        #expect(repeated.duration == 1)
        #expect(repeated.activeDuration == 2.5)
        #expect(appearance(repeated, time: 1.5).offset.width == 25)
        #expect(appearance(repeated, time: 3).offset.width == 25)
        let reversed = try imported(motion, category: "path", attributes: "autoRev=\"1\" repeatCount=\"2000\"")
        #expect(reversed.activeDuration == 4)
        #expect(appearance(reversed, time: 1.25).offset.width == 37.5)
        #expect(appearance(reversed, time: 3.75).offset.width == 12.5)
        #expect(appearance(reversed, time: 4).offset == .zero)
        let bounded = try imported(motion, category: "path", attributes: "repeatCount=\"indefinite\" repeatDur=\"2500\"")
        #expect(bounded.activeDuration == 2.5)
        #expect(appearance(bounded, time: 3).offset.width == 25)
        let forever = try imported(motion, category: "path", attributes: "repeatCount=\"indefinite\"")
        #expect(forever.activeDuration.isInfinite)
        #expect(appearance(forever, time: 100.5).offset.width == 25)
    }

    @Test("All supported named filters import and produce deterministic reveal masks")
    func transitionFilters() throws {
        let rect = CGRect(x: 0, y: 0, width: 100, height: 100)
        for name in AnimationFilter.names {
            let animation = try imported(behavior("animEffect", attributes: "transition=\"in\" filter=\"\(name)\""), category: "entr")
            guard case .filter(let filter, _, _) = animation.effect else { Issue.record("Filter \(name) was flattened"); continue }
            #expect(filter.name == name)
            #expect(appearance(animation, time: 0.5).mask?.filter == filter)
            #expect(filter.path(progress: 0, frame: rect).isEmpty)
            #expect(filter.path(progress: 1, frame: rect).contains(CGPoint(x: 50, y: 50)))
            let mask = filter.path(progress: 0.5, frame: rect)
            let points = (0..<10).flatMap { y in (0..<10).map { x in CGPoint(x: Double(x)*10+5, y: Double(y)*10+5) } }
            let count = points.filter { mask.contains($0, using: .evenOdd) }.count
            #expect(count > 0 && count < 100)
            #expect(mask == filter.path(progress: 0.5, frame: rect))
        }
        #expect(AnimationFilter("wheel(9999999)") == nil)
        let exit = try imported(behavior("animEffect", attributes: "transition=\"out\" filter=\"blinds(horizontal)\""), category: "exit")
        #expect(appearance(exit, time: 1).opacity == 0)
    }

    @Test("Transparency keyframes and custom spin angles are played")
    func numericEmphasis() throws {
        let opacity = try imported(behavior("anim", attributes: "calcmode=\"lin\" from=\"1\" to=\"0.2\"", property: "style.opacity"))
        #expect(abs(appearance(opacity, time: 0.5).opacity - 0.6) < 0.001)
        let keys = "<p:tavLst><p:tav tm=\"0\"><p:val><p:fltVal val=\"1\"/></p:val></p:tav><p:tav tm=\"50000\"><p:val><p:fltVal val=\"0\"/></p:val></p:tav><p:tav tm=\"100000\"><p:val><p:fltVal val=\"1\"/></p:val></p:tav></p:tavLst>"
        let blink = try imported(behavior("anim", attributes: "calcmode=\"discrete\"", content: keys, property: "style.opacity"), attributes: "repeatCount=\"3000\"")
        #expect(appearance(blink, time: 1.25).opacity == 1)
        #expect(appearance(blink, time: 1.75).opacity == 0)
        let spin = try imported(behavior("animRot", attributes: "by=\"5400000\"", property: "r"), preset: 8)
        #expect(appearance(spin, time: 0.5).rotation == 45)
        #expect(appearance(spin, time: 1).rotation == 90)
    }

    @Test("Colour emphasis resolves theme colours and can animate paragraph text")
    func colorEmphasis() throws {
        let animation = try imported(behavior("animClr", attributes: "clrSpc=\"rgb\"", content: "<p:from><a:srgbClr val=\"FF0000\"/></p:from><p:to><a:schemeClr val=\"accent1\"/></p:to>", property: "fillcolor"))
        let value = try #require(appearance(animation, time: 0.5).colors[.fill]?.first)
        let color = value.color(base: .black) { drawing in drawing == .scheme("accent1") ? RGBAColor(hex: 0x0000FF) : RGBAColor(hex: 0xFF0000) }
        #expect(color.red == 0.5 && color.green == 0 && color.blue == 0.5)
        let text = try imported(behavior("animClr", attributes: "clrSpc=\"rgb\"", content: "<p:to><a:srgbClr val=\"FF0000\"/></p:to>", property: "style.color"))
        #expect(appearance(text, time: 1).colors[.text]?.count == 1)
        let from = RGBAColor(hex: 0x0000FF)
        let sequential = [AnimationColorChange.Value(change: .init(target: .text, to: .rgb(0xFF0000)), progress: 1),
                          .init(change: .init(target: .text, to: .rgb(0x00FF00)), progress: 0.5)]
        let result = sequential.reduce(from) { base, value in value.color(base: base) { RGBAColor(hex: { if case .rgb(let hex) = $0.base { return hex }; return 0 }($0)) } }
        #expect(result.red == 0.5 && result.green == 0.5 && result.blue == 0)
    }

    @Test("Repeated custom spins survive duration edits and export") @MainActor
    func repeatRoundTrip() throws {
        let animation = try imported(behavior("animRot", attributes: "by=\"5400000\"", property: "r"), attributes: "repeatCount=\"2000\" autoRev=\"1\"", preset: 8)
        var presentation = Presentation.blank
        var added = animation
        added.shapeID = presentation.slides[0].shapes[0].shapeID
        added.source = nil
        presentation.slides[0].animations = [added]
        presentation.slides[0].areAnimationsModified = true
        presentation.slides[0].isModified = true
        let read = try PPTXReader.presentation(from: PPTXWriter.data(from: presentation)).slides[0].animations[0]
        #expect(read.rotationBehavior?.by == 90)
        #expect(read.activeDuration == 4)
        #expect(read.repetition?.autoReverses == true)
    }
    @Test("Filter masks and colour emphasis reach rendered pixels")
    func renderedEffects() throws {
        var presentation = Presentation.blank
        presentation.slideSize = EMUSize(width: 1_270_000, height: 1_270_000)
        var drawing = shape
        drawing.fill = .solid(.rgb(0xFF0000))
        drawing.line = LineStyle(fill: .none, width: 0)
        presentation.slides[0].shapes = [drawing]
        func pixels(_ animation: ShapeAnimation) throws -> [UInt8] {
            let frame = AnimationTimeline(animations: [animation]).frame(begun: 1, elapsed: 0.5, shapes: [drawing], slideSize: CGSize(width: 100, height: 100))
            let context = try #require(CGContext(data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 400,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.translateBy(x: 0, y: 100); context.scaleBy(x: 1, y: -1)
            SlideRenderer(presentation: presentation, slide: presentation.slides[0], options: .init(drawsBackground: false, animation: frame))
                .draw(in: context, size: CGSize(width: 100, height: 100))
            return Array(try #require(context.makeImage()?.dataProvider?.data as Data?))
        }
        let blinds = try imported(behavior("animEffect", attributes: "transition=\"in\" filter=\"blinds(horizontal)\""), category: "entr")
        let clipped = try pixels(blinds)
        let visible = stride(from: 3, to: clipped.count, by: 4).filter { clipped[$0] > 127 }.count
        #expect(visible >= 4_500 && visible <= 5_500)
        let color = try imported(behavior("animClr", attributes: "clrSpc=\"rgb\"", content: "<p:to><a:srgbClr val=\"0000FF\"/></p:to>", property: "fillcolor"))
        let colored = try pixels(color)
        let center = (50 * 100 + 50) * 4
        #expect(abs(Int(colored[center]) - 128) <= 1)
        #expect(colored[center+1] == 0)
        #expect(abs(Int(colored[center+2]) - 128) <= 1)
        #expect(colored[center+3] == 255)
    }

    @Test("An indefinite animation keeps redrawing and does not auto-advance") @MainActor
    func indefinitePlayback() async throws {
        var presentation = Presentation.blank
        var animation = try imported(behavior("animMotion", attributes: "origin=\"layout\" path=\"M 0 0 L 0.5 0 E\""), category: "path", attributes: "repeatCount=\"indefinite\"")
        animation.shapeID = presentation.slides[0].shapes[0].shapeID
        presentation.slides[0].animations = [animation]
        presentation.slides[0].autoAdvanceAfter = 0.1
        let state = EditorState()
        state.previewAnimations(in: presentation)
        #expect(state.animationPreviewStartedAt != nil)
        state.stopPreviewingAnimations()
        let session = PresentationSession()
        session.start(presentation, title: "Repeat", fromSlide: 0, owner: UUID())
        try await Task.sleep(for: .milliseconds(250))
        #expect(session.isPresenting && session.isAnimating)
        #expect(session.position == 0)
        session.next()
        #expect(!session.isPresenting)
    }

}

private final class MacroFixtureBundle {}
