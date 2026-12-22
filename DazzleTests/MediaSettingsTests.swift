import AVFoundation
@testable import Dazzle
@testable import DazzleEngine
import Foundation
import Testing

@Suite("Media settings")
@MainActor
struct MediaSettingsTests {
    @Test func cameraPlacement() throws {
        var deck = Presentation.blank
        let editor = EditorState()
        editor.selectSlide(deck.slides[0].id)
        editor.insertShape("dazzleCamera", in: &deck)
        let shape = try #require(deck.slides[0].shapes.last)
        let box = CGRect(x: 25, y: 33, width: 180, height: 120)
        editor.setTransform(frame: box, rotation: 0, of: shape.id, in: &deck)
        let reopened = try PPTXReader.presentation(from: PPTXWriter.data(from: deck))
        #expect(reopened.slides[0].cameraFrame == box)
        let data = try #require(try KeynoteWriter.fileWrapper(for: deck).regularFileContents)
        let keynote = try KeynoteImporter.presentation(from: data)
        #expect(keynote.slides[0].cameraFrame == box)
    }

    @Test("Grouped narration retains its settings and respects the slideshow sound switch")
    func groupedNarration() throws {
        var deck = Presentation.blank
        let editor = EditorState()
        editor.selectSlide(deck.slides[0].id)
        editor.insertShape("rect", in: &deck)
        try #require(editor.insertAudio(Data([1, 2, 3]), fileExtension: "m4a", narration: true, in: &deck))
        editor.setMedia(in: &deck) { $0.volume = 0.375 }
        editor.selectedShapeIDs = deck.slides[0].shapes.suffix(2).map(\.id)
        editor.groupSelectedShapes(in: &deck)
        let saved = try PPTXReader.presentation(from: PPTXWriter.data(from: deck))
        let player = try #require(MediaPlayback.media(on: saved.slides[0]).first)
        #expect(player.media.isNarration)
        #expect(player.media.playsAutomatically)
        #expect(player.media.hidesWhenNotPlaying)
        #expect(player.media.volume == 0.375)
        var silent = saved
        editor.updateShowSettings(in: &silent) { $0.playsNarration = false }
        let playback = MediaPlayback()
        playback.show(silent.slides[0], in: silent)
        #expect(playback.players[player.shape.id] != nil)
        #expect(!playback.started.contains(player.shape.id))
        playback.show(nil, in: nil)
    }

    @Test("Click and automatic commands address media inside a rotated group")
    func groupedAudioCommands() throws {
        var deck = Presentation.blank
        let editor = EditorState()
        editor.selectSlide(deck.slides[0].id)
        try #require(editor.insertAudio(Data("ID3".utf8), fileExtension: "mp3", in: &deck))
        var sound = try #require(deck.slides[0].shapes.last)
        sound.frame = EMURect(points: CGRect(x: 0, y: 0, width: 80, height: 20))
        var group = SlideShape(shapeID: deck.slides[0].nextShapeID, name: "Playback",
                               kind: .group(.init(childFrame: sound.frame, children: [sound])),
                               frame: EMURect(points: CGRect(x: 100, y: 100, width: 160, height: 40)))
        group.rotation = 90
        deck.slides[0].shapes = [group]
        deck.slides[0].animations = [.playingMedia(shapeID: sound.shapeID, trigger: .afterPrevious)]
        deck.slides[0].areAnimationsModified = true
        let saved = try PPTXReader.presentation(from: PPTXWriter.data(from: deck))
        let slide = saved.slides[0]
        let player = try #require(MediaPlayback.media(on: slide).first)
        #expect(player.media.playsAutomatically)
        #expect(slide.playableAnimations.first?.shapeID == player.shape.shapeID)
        let session = PresentationSession()
        session.start(saved, title: "Grouped audio", fromSlide: 0, owner: UUID())
        defer { session.end() }
        #expect(session.media.started.contains(player.shape.id))
        #expect(session.mediaShape(at: CGPoint(x: 180, y: 180)) == player.shape.id)
        #expect(session.mediaShape(at: CGPoint(x: 120, y: 120)) == nil)
    }

    @Test @MainActor func narration() throws {
        var deck = Presentation.blank
        let editor = EditorState()
        editor.selectSlide(deck.slides[0].id)
        #expect(editor.insertAudio(Data([1, 2, 3]), fileExtension: "m4a", narration: true, in: &deck))
        let reopened = try PPTXReader.presentation(from: PPTXWriter.data(from: deck))
        let voice = try #require(reopened.slides[0].shapes.last)
        guard case .picture(let picture) = voice.kind else { Issue.record("Missing recording"); return }
        #expect(picture.media?.isNarration == true)
        #expect(picture.media?.playsAutomatically == true)
        #expect(voice.frame.x + voice.frame.width <= 0)
        let data = try #require(try KeynoteWriter.fileWrapper(for: deck).regularFileContents)
        let saved = try KeynoteImporter.presentation(from: data)
        guard case .picture(let audio) = saved.slides[0].shapes.last?.kind else { Issue.record("Missing audio"); return }
        #expect(audio.media?.isNarration == true)
        #expect(audio.media?.playsAutomatically == true)
        #expect(audio.media?.hidesWhenNotPlaying == true)
    }

    /// A blank deck with a two-second video inserted on its first slide, saved.
    private func deckWithVideo() async throws -> (data: Data, video: PreparedVideo) {
        let blank = Presentation.blank
        let source = FileManager.default.temporaryDirectory.appending(path: "dazzle-settings-source.mp4")
        try? FileManager.default.removeItem(at: source)
        try await VideoExporter.export(blank.slides, of: blank, width: 320, durations: [2], to: source) { _ in }
        let video = try await PreparedVideo.prepare(from: source)
        var presentation = Presentation.blank
        let state = EditorState()
        state.selectSlide(presentation.slides[0].id)
        state.insertVideo(video, in: &presentation)
        return (try PPTXWriter.data(from: presentation), video)
    }

    @Test("Inserted audio retains its media and poster relationships")
    func insertedAudio() throws {
        var presentation = Presentation.blank
        let state = EditorState()
        state.selectSlide(presentation.slides[0].id)
        let bytes = Data("ID3".utf8)
        #expect(state.insertAudio(bytes, fileExtension: "MP3", in: &presentation))
        let saved = try PPTXReader.presentation(from: PPTXWriter.data(from: presentation))
        let shape = try #require(saved.slides[0].shapes.last)
        let sound = try #require(media(of: shape))
        #expect(sound.kind == .audio)
        let path = try #require(sound.path)
        #expect(saved.package.parts[path] == bytes)
        guard case .picture(let picture) = shape.kind else { Issue.record("Missing poster"); return }
        let image = try #require(picture.imagePath)
        #expect(saved.package.parts[image]?.starts(with: [137, 80, 78, 71]) == true)
    }

    private func media(of shape: SlideShape?) -> SlideShape.Media? {
        guard case .picture(let picture)? = shape?.kind else { return nil }
        return picture.media
    }

    @Test("Trim, fades and the timing's playback settings are read from PowerPoint's XML")
    func reads() async throws {
        let (data, _) = try await deckWithVideo()
        let copy = try PPTXReader.presentation(from: data)
        let shape = try #require(copy.slides[0].shapes.last)
        var parts = try ZipArchive.entries(in: data)
        let slidePath = try #require(copy.slides[0].partName)
        var xml = String(decoding: try #require(parts[slidePath]), as: UTF8.self)
        let element = try #require(xml.range(of: #"<p14:media [^>]*/>"#, options: .regularExpression))
        let opening = xml[element].dropLast(2)
        xml.replaceSubrange(element, with: "\(opening)><p14:trim st=\"1500\" end=\"250.5\"/><p14:fade in=\"500\" out=\"0:00:01.25\"/></p14:media>")
        xml = xml.replacingOccurrences(of: "</p:sld>", with: """
            <p:timing><p:tnLst><p:par><p:cTn id="1" dur="indefinite" restart="never" nodeType="tmRoot"><p:childTnLst>\
            <p:video fullScrn="1"><p:cMediaNode vol="40000" mute="1" showWhenStopped="0"><p:cTn id="2" repeatCount="indefinite" \
            fill="remove" display="0"><p:stCondLst><p:cond delay="indefinite"/></p:stCondLst></p:cTn><p:tgtEl>\
            <p:spTgt spid="\(shape.shapeID)"/></p:tgtEl></p:cMediaNode></p:video></p:childTnLst></p:cTn></p:par></p:tnLst>\
            </p:timing></p:sld>
            """)
        parts[slidePath] = Data(xml.utf8)
        let read = try #require(media(of: try PPTXReader.presentation(fromParts: parts).slides[0].shapes.last))
        #expect(read.trimStart == 1.5)
        #expect(read.trimEnd == 0.2505)
        #expect(read.fadeIn == 0.5)
        #expect(read.fadeOut == 1.25)
        #expect(read.volume == 0.4)
        #expect(read.isMuted)
        #expect(read.effectiveVolume == 0)
        #expect(read.loops)
        #expect(read.rewinds)
        #expect(read.playsFullScreen)
        #expect(read.hidesWhenNotPlaying)
        #expect(!read.playsAcrossSlides)

        // With no node in the timing, it plays as PowerPoint's defaults have it.
        let plain = try #require(media(of: copy.slides[0].shapes.last))
        #expect(plain.volume == 1)
        #expect(!plain.loops && !plain.rewinds && !plain.playsFullScreen && !plain.hidesWhenNotPlaying)
        #expect(plain.trimStart == 0 && plain.trimEnd == 0 && plain.fadeIn == 0 && plain.fadeOut == 0)
    }

    @Test("Settings changed in Dazzle are saved where PowerPoint keeps them, and read back")
    func writes() async throws {
        let (data, _) = try await deckWithVideo()
        var presentation = try PPTXReader.presentation(from: data)
        let state = EditorState()
        state.selectSlide(presentation.slides[0].id)
        let shape = try #require(presentation.slides[0].shapes.last)
        state.selectedShapeID = shape.id
        state.setMedia(in: &presentation) { media in
            media.trimStart = 0.5
            media.trimEnd = 0.25
            media.fadeIn = 1
            media.fadeOut = 0.75
            media.volume = 0.6
            media.loops = true
            media.rewinds = true
            media.playsFullScreen = true
            media.hidesWhenNotPlaying = true
            // Only a sound plays across slides.
            media.playsAcrossSlides = true
        }
        let saved = try PPTXWriter.data(from: presentation)
        let slidePath = try #require(presentation.slides[0].partName)
        let xml = String(decoding: try #require(try ZipArchive.entries(in: saved)[slidePath]), as: UTF8.self)
        #expect(xml.contains(#"<p14:trim end="250" st="500"/>"#))
        #expect(xml.contains(#"<p14:fade in="1000" out="750"/>"#))
        #expect(xml.contains(#"<p:video fullScrn="1">"#))
        #expect(xml.contains(#"vol="60000""#))
        #expect(xml.contains(#"showWhenStopped="0""#))
        #expect(xml.contains(#"repeatCount="indefinite""#))
        #expect(xml.contains(#"fill="remove""#))
        #expect(!xml.contains("numSld"))

        let read = try #require(media(of: try PPTXReader.presentation(from: saved).slides[0].shapes.last))
        #expect(read.trimStart == 0.5 && read.trimEnd == 0.25)
        #expect(read.fadeIn == 1 && read.fadeOut == 0.75)
        #expect(read.volume == 0.6 && !read.isMuted)
        #expect(read.loops && read.rewinds && read.playsFullScreen && read.hidesWhenNotPlaying)
        #expect(!read.playsAcrossSlides)

        // Back to the defaults: the node stays, saying so, and the trim and fades go.
        var reread = try PPTXReader.presentation(from: saved)
        state.selectSlide(reread.slides[0].id)
        state.selectedShapeID = try #require(reread.slides[0].shapes.last).id
        state.setMedia(in: &reread) { $0 = SlideShape.Media(kind: .video, path: $0.path) }
        let reset = try PPTXWriter.data(from: reread)
        let resetXML = String(decoding: try #require(try ZipArchive.entries(in: reset)[slidePath]), as: UTF8.self)
        #expect(!resetXML.contains("p14:trim") && !resetXML.contains("p14:fade"))
        #expect(!resetXML.contains("fullScrn") && !resetXML.contains("showWhenStopped") && !resetXML.contains("repeatCount"))
        #expect(resetXML.contains(#"vol="100000""#))
    }

    @Test("A sound set to play across slides is saved with the slides it plays across")
    func acrossSlides() throws {
        var media = SlideShape.Media(kind: .audio, path: "ppt/media/media1.m4a")
        media.playsAcrossSlides = true
        media.playsFullScreen = true
        var shape = SlideShape(shapeID: 4, name: "Sound", kind: .picture(SlideShape.Picture(media: media)), frame: .zero)
        shape.edits = [.media]
        let root = try XMLLite.parse(Data(#"<p:sld xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"><p:cSld/></p:sld>"#.utf8))
        MediaXML.write([shape], changed: [4], into: root)
        let xml = try #require(XMLLite.serialize(root))
        #expect(xml.contains(#"<p:audio><p:cMediaNode numSld="999" vol="100000">"#))
        #expect(!xml.contains("fullScrn"))
        var read = [shape]
        MediaXML.read(try #require(root.firstChild(named: "timing")), into: &read)
        #expect(self.media(of: read.first)?.playsAcrossSlides == true)
    }

    @Test("The trimmed range and fades are worked out from the file's length")
    func ranges() {
        var media = SlideShape.Media(kind: .video)
        media.trimStart = 1
        media.trimEnd = 2
        media.fadeIn = 1
        media.fadeOut = 2
        #expect(media.playedRange(duration: 10) == 1...8)
        #expect(media.fadeLevel(at: 1, duration: 10) == 0)
        #expect(media.fadeLevel(at: 1.5, duration: 10) == 0.5)
        #expect(media.fadeLevel(at: 4, duration: 10) == 1)
        #expect(media.fadeLevel(at: 7, duration: 10) == 0.5)
        #expect(media.fadeLevel(at: 8, duration: 10) == 0)
        // Trimmed past its length, nothing plays.
        media.trimStart = 12
        #expect(media.playedRange(duration: 10) == 10...10)
    }

    @Test("In a slideshow, trimmed media starts at its trim, hidden media is not drawn or found, and volume is set")
    func playback() async throws {
        let (data, _) = try await deckWithVideo()
        var presentation = try PPTXReader.presentation(from: data)
        let state = EditorState()
        state.selectSlide(presentation.slides[0].id)
        let shape = try #require(presentation.slides[0].shapes.last)
        state.selectedShapeID = shape.id
        state.setMedia(in: &presentation) { media in
            media.trimStart = 1
            media.volume = 0.3
            media.hidesWhenNotPlaying = true
        }
        let slide = presentation.slides[0]

        // Hidden in the show, drawn everywhere else.
        let shown = try #require(SlideExporter.cgImage(of: slide, in: presentation, width: 320, options: .presentation))
        let hidden = try #require(SlideExporter.cgImage(of: slide, in: presentation, width: 320, options: .slideshow))
        #expect(pixels(of: shown) != pixels(of: hidden))

        let playback = MediaPlayback()
        playback.show(slide, in: presentation)
        let player = try #require(playback.players[shape.id])
        #expect(abs(player.volume - 0.3) < 0.001)
        let deadline = Date().addingTimeInterval(3)
        while abs(player.currentTime().seconds - 1) > 0.05, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(abs(player.currentTime().seconds - 1) <= 0.05)
        playback.stopAll()

        let session = PresentationSession()
        session.start(presentation, title: "Test", fromSlide: 0, owner: UUID())
        let point = CGPoint(x: shape.frame.points.midX, y: shape.frame.points.midY)
        #expect(session.mediaShape(at: point) == nil)
        session.media.play(shape.id)
        #expect(session.mediaShape(at: point) == shape.id)
        session.end()
    }

    @Test("A sound set to play across slides keeps playing as the show moves on")
    func keepsPlaying() async throws {
        let (data, _) = try await deckWithVideo()
        var presentation = try PPTXReader.presentation(from: data)
        let state = EditorState()
        state.selectSlide(presentation.slides[0].id)
        let shape = try #require(presentation.slides[0].shapes.last)
        state.selectedShapeID = shape.id
        state.setMedia(in: &presentation) { $0.kind = .audio }
        state.setMedia(in: &presentation) { $0.playsAcrossSlides = true }
        let layout = try #require(presentation.resources.orderedLayouts.last)
        state.addSlide(using: layout, in: &presentation)

        let playback = MediaPlayback()
        playback.show(presentation.slides[0], in: presentation)
        playback.play(shape.id)
        playback.show(presentation.slides[1], in: presentation)
        #expect(playback.isPlaying(shape.id))
        playback.show(nil, in: presentation)
        #expect(!playback.isPlaying(shape.id))
        #expect(playback.players.isEmpty)
    }

    private func pixels(of image: CGImage) -> Data? {
        image.dataProvider?.data as Data?
    }
}
