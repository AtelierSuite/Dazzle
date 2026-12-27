import DazzleEngine
import Foundation

/// Turns JSON requests from the page into editor calls, and the session's
/// state back into JSON.
///
/// Every response carries the session's state: a `version` that counts
/// edits, whether the presentation is edited and can be undone or redone,
/// the slides with a revision each (so the page draws again only what
/// changed), and what is selected.
@MainActor
final class Bridge {
    static let shared = Bridge()
    private var model: EmbeddedModel?
    private var previewDeck: Presentation?

    private var session = WebSession(presentation: .blank, fileName: "Untitled.pptx", format: .pptx)

    /// What Copy last kept, for Paste, within this window.
    private enum Clipboard {
        case shapes([SlideShape], slide: Slide, presentation: Presentation)
        case slides([Slide], presentation: Presentation)
    }

    private var clipboard: Clipboard?

    struct Failure: Error {
        var message: String
    }

    func handle(_ data: Data, payload: Data?) -> (json: Data, payload: Data?) {
        var output: Data?
        var body: [String: Any]
        do {
            guard let request = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let command = request["cmd"] as? String else { throw Failure(message: "Malformed request.") }
            isPlaying = request["playing"] as? Bool ?? false
            defer { isPlaying = false }
            let result = try perform(command, request, payload: payload, output: &output)
            isPlaying = false
            body = ["ok": true, "state": state()]
            if let result { body["result"] = result }
        } catch let failure as Failure {
            body = ["ok": false, "error": failure.message, "state": state()]
        } catch {
            body = ["ok": false, "error": error.localizedDescription, "state": state()]
        }
        let json = (try? JSONSerialization.data(withJSONObject: body)) ?? Data(#"{"ok":false,"error":"Unencodable response."}"#.utf8)
        return (json, output)
    }

    private var presentation: Presentation { isPlaying ? showDeck ?? session.presentation : session.presentation }
    /// The presentation as macros have changed it, which lasts as long as the slideshow does.
    private var showDeck: Presentation?
    private var isPlaying = false
    private var macroRun: (run: MacroRun, slideIndex: Int)?

    private func runMacro() -> [String: Any]? {
        guard let (run, slideIndex) = macroRun else { return nil }
        let result = run.execute()
        if let prompt = result.prompt {
            var json: [String: Any] = [
                "title": prompt.title, "text": prompt.text,
                "buttons": prompt.buttons.map { ["id": $0.rawValue, "title": $0.title] as [String: Any] },
            ]
            json["default"] = prompt.defaultText
            json["link"] = prompt.link?.absoluteString
            return ["prompt": json]
        }
        macroRun = nil
        if let failure = result.failure { return ["failure": failure, "title": MacroExecutionResult.failureTitle] }
        if result.didModifyPresentation { showDeck = result.presentation }
        var json: [String: Any] = ["modified": result.didModifyPresentation, "output": result.output]
        json["visibility"] = Dictionary(
            uniqueKeysWithValues: (result.visibilityChanges[slideIndex] ?? [:]).map { (String($0.key), $0.value) })
        json["navigation"] = result.navigation.flatMap(navigationJSON)
        return json
    }

    private func navigationJSON(_ link: Hyperlink) -> [String: Any]? {
        switch link {
        case .slide(let id): ["slide": id.uuidString]
        case .nextSlide: ["action": "next"]
        case .previousSlide: ["action": "previous"]
        case .firstSlide: ["action": "first"]
        case .lastSlide: ["action": "last"]
        case .endShow: ["action": "end"]
        case .customShow(let id, let returns): ["customShow": id, "return": returns]
        default: nil
        }
    }
    private var editor: EditorState { session.state }

    /// One change, made through the editor state as the Apple apps make it.
    private func edit(coalesce key: String? = nil, _ change: (EditorState, inout Presentation) -> Void) {
        session.edit(coalesce: key, change)
    }

    // MARK: - Commands

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private func perform(_ command: String, _ r: [String: Any], payload: Data?, output: inout Data?) throws -> Any? {
        switch command {
        // The session
        case "init":
            if let strings = r["strings"] as? [String: String] { PortableStrings.load(strings) }
            if let locale = r["locale"] as? String {
                PortableStrings.localeIdentifier = locale.replacingOccurrences(of: "-", with: "_")
            }
            return nil
        case "new":
            let design = (r["design"] as? String).flatMap(PresentationTemplate.Design.init(rawValue:)) ?? .classic
            session = WebSession(presentation: try design.make(standard: r["standard"] as? Bool == true), fileName: r["name"] as? String ?? "Untitled.pptx", format: .pptx)
            return info()
        case "protection":
            return ["password": payload.map(ProtectedPresentation.requiresPassword) ?? false]
        case "open":
            guard let payload else { throw Failure(message: "No file was given.") }
            let data = try (r["password"] as? String).map { try ProtectedPresentation.open(payload, password: $0) } ?? payload
            session = try WebSession(data: data, fileName: r["name"] as? String ?? "Untitled.pptx")
            if r["draft"] as? Bool == true { session.recoverDraft() }
            return info()
        case "protectedCopy":
            guard let password = r["password"] as? String else { throw ProtectedPresentation.Failure.invalid }
            let format: WebSession.Format = session.format == .key ? .pptx : session.format
            let package = try session.data(as: format, savedBy: r["author"] as? String ?? "")
            output = try ProtectedPresentation.protect(package, password: password)
            return ["fileName": session.fileName(for: format), "format": format.rawValue, "mime": format.mimeType]
        case "save":
            var format = (r["format"] as? String).flatMap(WebSession.Format.init(rawValue:)) ?? session.saveFormats[0]
            if format == .key, r["draft"] as? Bool == true, !KeynoteEditor.canSave(presentation) { format = .pptx }
            output = try session.data(as: format, savedBy: r["draft"] as? Bool == true ? nil : r["author"] as? String ?? "")
            let fileName = session.fileName(for: format)
            if r["keep"] as? Bool != true { session.markSaved(as: format) }
            return ["fileName": fileName, "format": format.rawValue, "mime": format.mimeType,
                    "session": session.id, "version": session.contentVersion] as [String: Any]
        case "confirmSave":
            guard r["session"] as? String == session.id, r["version"] as? Int == session.contentVersion,
                  let format = (r["format"] as? String).flatMap(WebSession.Format.init(rawValue:)) else { return false }
            session.markSaved(as: format)
            if let name = r["name"] as? String { session.fileName = name }
            return true
        case "rename":
            if let name = r["name"] as? String { session.fileName = name }
            return info()
        case "info":
            return info()
        case "undo":
            session.undo()
        case "redo":
            session.redo()
        case "scene":
            guard var slide = slide(r["slide"]) else { throw Failure(message: "No such slide.") }
            if r["playback"] as? Bool == true { Self.includeButtonTargets(in: &slide) }
            var renderer = WebRenderer(presentation: presentation, slide: slide)
            renderer.options.editing = r["editing"] as? Bool ?? false
            var scene = renderer.scene()
            if let box = slide.cameraFrame {
                scene["camera"] = ["x": Double(box.minX), "y": Double(box.minY), "w": Double(box.width), "h": Double(box.height)]
            }
            if renderer.options.editing {
                // Open comment threads left at a place on the slide, as pins over it.
                scene["pins"] = slide.comments.filter { $0.position != nil && !$0.isResolved }.map { comment -> [String: Any] in
                    let position = comment.position ?? .zero
                    return ["id": comment.id, "x": Double(position.x), "y": Double(position.y), "initials": comment.initials, "author": comment.author]
                }
            }
            return scene
        case "media", "workbookMedia":
            guard let path = r["path"] as? String,
                  let data = command == "media" ? presentation.data(at: path) : previewDeck?.data(at: path) else { throw Failure(message: "No such part.") }
            if ["wmf", "emf"].contains(String(path.split(separator: ".").last ?? "").lowercased()), let metafile = Metafile(data) {
                if r["drawing"] as? Bool == true {
                    var pixels = Data()
                    let drawing = metafile.drawing(pixels: &pixels)
                    output = pixels
                    return drawing
                }
                output = metafile.svg
                return ["mime": "image/svg+xml"]
            }
            output = data
            return ["mime": Self.mimeType(of: data, path: path)]
        case "fonts":
            // The typefaces the presentation carries, as font files for the page to load.
            let files = presentation.resources.embeddedFonts.fontFiles()
            var bundle = Data()
            var entries: [[String: Any]] = []
            for file in files {
                entries.append(["family": file.family, "bold": file.face.isBold, "italic": file.face.isItalic,
                                "offset": bundle.count, "length": file.data.count])
                bundle.append(file.data)
            }
            output = bundle
            return entries
        case "inspect":
            return inspection()

        // Selecting
        case "select":
            let slideID = (r["slide"] as? String).flatMap(UUID.init(uuidString:))
            let shapeIDs = (r["shapes"] as? [String] ?? []).compactMap(UUID.init(uuidString:))
            session.select { state in
                if let slideID, slideID != state.selectedSlideID {
                    state.endEditingText()
                    state.selectSlide(slideID)
                }
                if let groups = r["groups"] as? [String] { state.openGroupIDs = groups.compactMap(UUID.init(uuidString:)) }
                if r["shapes"] != nil {
                    if state.editingTextShapeID != nil, !shapeIDs.contains(state.editingTextShapeID!) { state.endEditingText() }
                    state.selectedShapeIDs = shapeIDs
                    state.isSelectingMultiple = shapeIDs.count > 1
                    if shapeIDs.count != 1 { state.selectCell(nil) }
                }
            }
        case "selectAll":
            session.select { $0.selectAllShapes(in: presentation) }
        case "beginText":
            guard let id = uuid(r["shape"]) else { throw Failure(message: "No shape.") }
            session.select { state in
                state.beginEditingText(id)
                state.selectCell(nil)
            }
        case "endText":
            session.select { $0.endEditingText() }
        case "textSelection":
            // Where formatting applies while typing, in the text's UTF-16 offsets.
            let location = r["loc"] as? Int ?? 0
            let length = r["len"] as? Int ?? 0
            editor.textSelection = NSRange(location: location, length: length)
            return look()
        case "selectCell":
            let position = (r["r"] as? Int).map { TableCellPosition(row: $0, column: r["c"] as? Int ?? 0) }
            session.select { $0.selectCell(position, editing: r["editing"] as? Bool ?? false) }
            if let location = r["loc"] as? Int { editor.textSelection = NSRange(location: location, length: r["len"] as? Int ?? 0) }

        // Slides
        case "addSlide":
            let layout = (r["layout"] as? String).flatMap { presentation.resources.layouts[$0] }
                ?? presentation.slides.first.flatMap(presentation.layout(for:)) ?? presentation.resources.orderedLayouts.first
            guard let layout else { throw Failure(message: "The presentation has no layouts.") }
            edit { state, presentation in state.addSlide(using: layout, in: &presentation) }
        case "duplicateSlides":
            let ids = uuids(r["ids"])
            edit { state, presentation in
                for id in ids.reversed() { state.duplicateSlide(id, in: &presentation) }
            }
        case "deleteSlides":
            let ids = uuids(r["ids"])
            edit { state, presentation in
                for id in ids where presentation.slides.count > 1 { state.deleteSlide(id, in: &presentation) }
            }
        case "moveSlides":
            let ids = uuids(r["ids"])
            let destination = r["to"] as? Int ?? 0
            edit { state, presentation in
                var target = destination
                for id in ids {
                    guard let from = presentation.index(of: id) else { continue }
                    state.moveSlide(id, to: target, in: &presentation)
                    if from >= target { target += 1 }
                }
            }
        case "masterView":
            let isOn = r["on"] as? Bool ?? !presentation.isInMasterView
            edit { state, presentation in
                if isOn {
                    state.enterMasterView(in: &presentation)
                } else {
                    state.leaveMasterView(in: &presentation)
                }
            }
            if let message = editor.errorMessage {
                editor.errorMessage = nil
                throw Failure(message: message)
            }
        case "addLayout":
            edit { state, presentation in state.addLayout(in: &presentation) }
        case "renameLayout":
            guard let id = uuids(r["ids"]).first, let name = r["name"] as? String else { throw Failure(message: "No layout was given.") }
            edit { state, presentation in state.renameLayout(id, to: name, in: &presentation) }
        case "addSection":
            // Starts a section at a slide; the result is its id, so the page can ask for its name.
            if let id = uuid(r["slide"]) { session.select { $0.selectSlide(id) } }
            var added: SlideSection.ID?
            edit { state, presentation in added = state.addSection(in: &presentation) }
            return added
        case "renameSection":
            guard let id = r["id"] as? String else { throw Failure(message: "No section.") }
            edit { state, presentation in state.renameSection(id, to: r["name"] as? String ?? "", in: &presentation) }
        case "removeSection":
            guard let id = r["id"] as? String else { throw Failure(message: "No section.") }
            edit { state, presentation in state.removeSection(id, in: &presentation) }
        case "removeAllSections":
            edit { state, presentation in state.removeAllSections(in: &presentation) }
        case "moveSection":
            guard let id = r["id"] as? String else { throw Failure(message: "No section.") }
            let destination = r["to"] as? Int ?? 0
            edit { state, presentation in state.moveSection(id, to: destination, in: &presentation) }
        case "moveSlidesToSection":
            guard let section = r["section"] as? String else { throw Failure(message: "No section.") }
            let ids = uuids(r["ids"])
            edit { state, presentation in state.moveSlides(ids, toSection: section, in: &presentation) }
        case "toggleHidden":
            let ids = uuids(r["ids"])
            edit { state, presentation in for id in ids { state.toggleHidden(id, in: &presentation) } }
        case "setNotes":
            let id = r["slide"] == nil ? editor.selectedSlideID : uuid(r["slide"])
            guard let id, let index = presentation.index(of: id) else { return nil }
            edit(coalesce: "notes:\(id)") { _, presentation in
                let text = r["text"] as? String ?? ""
                guard presentation.slides[index].notes != text else { return }
                presentation.slides[index].notes = text
                presentation.slides[index].areNotesModified = true
            }
        case "setLayout":
            guard let path = r["layout"] as? String, presentation.resources.layouts[path] != nil else { throw Failure(message: "No such layout.") }
            edit { state, presentation in state.setLayout(path, in: &presentation) }
        case "setBackground":
            let fill = try fill(r["fill"])
            edit { state, presentation in state.setBackground(fill, in: &presentation) }
        case "setBackgroundPicture":
            guard let payload else { throw Failure(message: "No picture was given.") }
            let media = try prepared(payload, r)
            edit { state, presentation in state.setBackgroundPicture(media, tiled: r["tiled"] as? Bool ?? false, in: &presentation) }
        case "setSlideSize":
            guard let preset = (r["preset"] as? String).flatMap(SlideSizeConverter.Preset.init(rawValue:)) else { throw Failure(message: "No size.") }
            let scaling: SlideSizeConverter.Scaling = r["scaling"] as? String == "maximize" ? .maximize : .ensureFit
            edit { state, presentation in state.setSlideSize(preset, scaling: scaling, in: &presentation) }
            if let message = editor.errorMessage {
                editor.errorMessage = nil
                throw Failure(message: message)
            }
        case "advance":
            let toAll = r["toAll"] as? Bool ?? false
            edit { state, presentation in
                if r.keys.contains("after") { state.setAutoAdvance(r["after"] as? Double, toAll: toAll, in: &presentation) }
                if let onClick = r["onClick"] as? Bool { state.setAdvancesOnClick(onClick, toAll: toAll, in: &presentation) }
            }
        case "setTransition":
            let toAll = r["toAll"] as? Bool ?? false
            let direction = (r["direction"] as? String).flatMap(SlideTransition.Direction.init(rawValue:)) ?? .left
            let choice = TransitionChoice(named: r["effect"] as? String)
            let current = editor.selectedSlide(in: presentation)?.shownTransition
            var transition = choice?.transition(direction: direction, duration: r["duration"] as? Double)
            if transition?.canMirror == true {
                let prior = current.flatMap(TransitionChoice.init) == choice ? current : nil
                transition?.mirroredHorizontally = r["mirrorX"] as? Bool ?? prior?.mirroredHorizontally ?? false
                transition?.mirroredVertically = r["mirrorY"] as? Bool ?? prior?.mirroredVertically ?? false
            }
            edit { state, presentation in state.setTransition(transition, toAll: toAll, in: &presentation) }
        case "loop":
            edit { state, presentation in state.setLoopsSlideshow(r["on"] as? Bool ?? false, in: &presentation) }
        case "showSettings":
            // Any of: range ("all", "slides", "customShow") with from, to and show; kiosk, restart
            // (seconds), timings, animations, narration.
            edit { state, presentation in
                let slideCount = max(presentation.slides.count, 1)
                let firstShow = presentation.customShows.first?.id
                state.updateShowSettings(in: &presentation) { settings in
                    switch r["range"] as? String {
                    case "all": settings.range = .all
                    case "slides":
                        let from = min(max(r["from"] as? Int ?? 1, 1), slideCount)
                        let to = min(max(r["to"] as? Int ?? slideCount, from), slideCount)
                        settings.range = .slides(from: from, to: to)
                    case "customShow":
                        settings.range = (r["show"] as? Int ?? firstShow).map(SlideshowSettings.Range.customShow) ?? .all
                    default: break
                    }
                    if let kiosk = r["kiosk"] as? Bool { settings.isKiosk = kiosk }
                    if let restart = r["restart"] as? Double { settings.kioskRestartAfter = max(restart, 60) }
                    if let timings = r["timings"] as? Bool { settings.usesTimings = timings }
                    if let animations = r["animations"] as? Bool { settings.showsAnimations = animations }
                    if let narration = r["narration"] as? Bool { settings.playsNarration = narration }
                }
            }

        // Custom shows
        case "addCustomShow":
            var id = 0
            edit { state, presentation in id = state.addCustomShow(slides: uuids(r["slides"]), in: &presentation) }
            return id
        case "renameCustomShow":
            guard let id = r["id"] as? Int else { break }
            edit { state, presentation in state.renameCustomShow(id, to: r["name"] as? String ?? "", in: &presentation) }
        case "setCustomShowSlides":
            guard let id = r["id"] as? Int else { break }
            edit { state, presentation in state.setCustomShowSlides(id, to: uuids(r["slides"]), in: &presentation) }
        case "duplicateCustomShow":
            guard let id = r["id"] as? Int else { break }
            edit { state, presentation in state.duplicateCustomShow(id, in: &presentation) }
        case "deleteCustomShow":
            guard let id = r["id"] as? Int else { break }
            edit { state, presentation in state.deleteCustomShow(id, in: &presentation) }
        case "slideshowOrder":
            // The slides a slideshow plays, in order: a custom show's when asked for.
            return presentation.slideshowOrder(customShow: r["customShow"] as? Int).map { presentation.slides[$0].id.uuidString }
        case "properties":
            let properties = presentation.properties
            var json: [String: Any] = Dictionary(uniqueKeysWithValues: DocumentProperties.Field.allCases.map { ($0.rawValue, properties[$0]) })
            json["created"] = properties.created.map(DocumentPropertiesXML.string) as Any
            json["modified"] = properties.modified.map(DocumentPropertiesXML.string) as Any
            json["lastModifiedBy"] = properties.lastModifiedBy
            json["revision"] = properties.revision as Any
            json["application"] = properties.applicationDescription
            json["keynote"] = presentation.keynoteSource != nil
            return json
        case "setProperties":
            let values = DocumentProperties.Field.allCases.compactMap { field in (r[field.rawValue] as? String).map { (field, $0) } }
            guard values.contains(where: { presentation.properties[$0.0] != $0.1 }) else { return nil }
            edit { state, presentation in
                for (field, value) in values { state.setProperty(field, to: value, in: &presentation) }
            }
        case "headerFooter":
            var settings = HeaderFooterSettings()
            settings.showsDate = r["date"] as? Bool ?? false
            settings.updatesDate = r["updates"] as? Bool ?? true
            settings.dateFormat = (r["dateFormat"] as? String).flatMap(DateField.init(rawValue:)) ?? .datetime1
            settings.fixedDate = r["fixedDate"] as? String ?? ""
            settings.showsSlideNumber = r["number"] as? Bool ?? false
            settings.showsFooter = r["footer"] as? Bool ?? false
            settings.footer = r["footerText"] as? String ?? ""
            settings.hidesOnTitleSlide = r["hideOnTitle"] as? Bool ?? false
            edit { state, presentation in state.applyHeaderFooter(settings, toAll: r["toAll"] as? Bool ?? false, in: &presentation) }
        case "setTheme":
            guard editor.canEditTheme(in: presentation) else { throw Failure(message: "The theme can't be changed.") }
            var theme = editor.theme(in: presentation)
            for (slot, value) in r["colors"] as? [String: String] ?? [:] where Theme.colorSlots.contains(slot) {
                if let color = UInt32(value.trimmingPrefix("#"), radix: 16) { theme.colors[slot] = color & 0xFFFFFF }
            }
            if let heading = (r["heading"] as? String)?.trimmingCharacters(in: .whitespaces), !heading.isEmpty { theme.majorFont = heading }
            if let body = (r["body"] as? String)?.trimmingCharacters(in: .whitespaces), !body.isEmpty { theme.minorFont = body }
            edit { state, presentation in state.setTheme(theme, in: &presentation) }

        // Inserting
        case "equationPreview":
            let equation = MathEquation(linear: r["text"] as? String ?? "")
            #if os(Windows)
            return ["math": equation.mathML(), "equationLayout": EquationPreview(equation).drawing]
            #else
            return ["math": equation.mathML()]
            #endif
        case "equation":
            edit { state, presentation in state.setEquation(r["text"] as? String ?? "", in: &presentation) }
        case "insertTextBox":
            edit { state, presentation in state.insertTextBox(in: &presentation) }
        case "insertShape":
            let preset = r["preset"] as? String ?? "rect"
            edit { state, presentation in state.insertShape(preset, in: &presentation) }
        case "insertPicture":
            guard let payload else { throw Failure(message: "No picture was given.") }
            let media = try prepared(payload, r)
            var frame = (r["frame"] as? [String: Any]).map(rect)
            if frame == nil, let point = self.point(r["at"]) {
                // Dropped on the slide: fitted as it would be in the middle, but centred where it was let go, as on the Mac.
                let bounds = presentation.slideSize.points
                let scale = min(bounds.width * 0.6 / max(media.size.width, 1), bounds.height * 0.6 / max(media.size.height, 1), 1)
                frame = Self.placed(CGSize(width: media.size.width * scale, height: media.size.height * scale), at: point, in: bounds)
            }
            edit { state, presentation in state.insertPicture(media, frame: frame, name: r["name"] as? String, in: &presentation) }
        case "applyTimings":
            var timings: [Slide.ID: Double] = [:]
            for (key, value) in r["timings"] as? [String: Double] ?? [:] {
                if let id = UUID(uuidString: key) { timings[id] = value }
            }
            edit { state, presentation in state.applyTimings(timings, in: &presentation) }
        case "insertAudio":
            guard let payload, !payload.isEmpty, let ext = r["ext"] as? String, ["mp3", "m4a", "wav"].contains(ext) else {
                throw Failure(message: String(localized: "Error.UnreadableAudio"))
            }
            edit { state, presentation in
                state.insertAudio(payload, fileExtension: ext, narration: r["narration"] as? Bool == true, in: &presentation)
            }
        case "insertVideo":
            guard let payload, let posterLength = r["posterLength"] as? Int, posterLength < payload.count else {
                throw Failure(message: "No video was given.")
            }
            // The poster's PNG first, then the movie.
            let poster = PreparedMedia(png: payload.prefix(posterLength), size: CGSize(width: r["w"] as? Double ?? 640, height: r["h"] as? Double ?? 360))
            let video = PreparedVideo(data: payload.dropFirst(posterLength), poster: poster, size: poster.size)
            let dropped = self.point(r["at"])
            edit { state, presentation in
                state.insertVideo(video, in: &presentation)
                // Dropped on the slide: centred where it was let go.
                if let dropped, let shape = state.selectedShapes(in: presentation).last {
                    let frame = Self.placed(shape.frame.points.size, at: dropped, in: presentation.slideSize.points)
                    state.setTransform(frame: frame, rotation: 0, of: shape.id, in: &presentation)
                }
                if let ext = r["ext"] as? String, ext != "mp4" { self.renameLastMedia(to: ext, in: &presentation) }
            }
        case "insertTable":
            let rows = min(max(r["rows"] as? Int ?? 3, 1), 50)
            let columns = min(max(r["columns"] as? Int ?? 3, 1), 30)
            edit { state, presentation in state.insertTable(rows: rows, columns: columns, in: &presentation) }
        case "viewModel":
            guard let slide = editor.selectedSlide(in: presentation), let shape = editor.selectedShape(in: presentation),
                  let data = presentation.modelData(for: shape, on: slide), let model = EmbeddedModel(data) else {
                throw Failure(message: String(localized: "Model.Unavailable"))
            }
            self.model = model
            output = model.rgba(yaw: 0, pitch: 0)
            return ["size": 400, "images": model.encodedImages.keys.sorted()]
        case "modelImage":
            guard let id = r["id"] as? Int, let bytes = model?.encodedImages[id] else { throw Failure(message: String(localized: "Model.Unavailable")) }
            output = bytes
            return [:]
        case "modelPixels":
            guard let id = r["id"] as? Int, let width = r["width"] as? Int, let height = r["height"] as? Int,
                  let payload else { return false }
            return model?.setImage(id, width: width, height: height, rgba: payload) ?? false
        case "rotateModel":
            guard let model else { throw Failure(message: String(localized: "Model.Unavailable")) }
            output = model.rgba(yaw: r["yaw"] as? Double ?? 0, pitch: r["pitch"] as? Double ?? 0)
            return ["size": 400]
        case "closeModel":
            model = nil
            return [:]
        case "workbook":
            guard let book = editor.selectedWorkbook(in: presentation) else { throw Failure(message: String(localized: "Workbook.Unavailable")) }
            return ["path": book.path, "cells": book.cells.map { cell -> [String: Any] in
                ["id": cell.id, "sheet": cell.sheet, "address": cell.address, "value": cell.value,
                 "displayValue": cell.displayValue, "readOnly": cell.readOnly,
                 "acceptsFormula": cell.acceptsFormula, "cachedResult": cell.cachedResult ?? ""]
            }]
        case "closeWorkbookPreview":
            previewDeck = nil
            return [:]
        case "workbookPreview", "updateWorkbook":
            guard let book = editor.selectedWorkbook(in: presentation), book.path == r["path"] as? String,
                  let entries = r["changes"] as? [[String: Any]] else { throw Failure(message: String(localized: "Workbook.Unavailable")) }
            var changes: [Int: String] = [:]
            for entry in entries {
                guard let index = entry["id"] as? Int, book.cells.indices.contains(index),
                      book.cells[index].value == entry["original"] as? String else { throw Failure(message: String(localized: "Workbook.Invalid")) }
                changes[index] = entry["text"] as? String
            }
            if command == "workbookPreview" {
                previewDeck = book.preview(after: changes, in: presentation)
                guard let deck = previewDeck, let first = deck.slides.first else { return nil }
                let renderer = WebRenderer(presentation: deck, slide: first)
                return renderer.scene()
            }
            var saved = false
            edit { _, presentation in saved = book.applying(changes, to: &presentation, preview: payload) }
            if !saved { throw Failure(message: String(localized: "Workbook.Invalid")) }
        case "diagramOutline":
            let outline = editor.selectedDiagram(in: presentation) ?? DiagramOutline()
            return ["layout": outline.layout.rawValue, "text": outline.text,
                    "layouts": DiagramOutline.Layout.allCases.map { ["id": $0.rawValue, "label": $0.label] }]
        case "moveDiagramItem", "setDiagram":
            guard let layout = DiagramOutline.Layout(rawValue: r["layout"] as? String ?? ""),
                  let text = r["text"] as? String else { throw Failure(message: "Invalid diagram.") }
            var outline = DiagramOutline(layout: layout, text: text)
            if let previous = r["previous"] as? String {
                outline.trackChanges(from: previous, order: r["order"] as? [Int])
            }
            if command == "moveDiagramItem" {
                guard let move = DiagramOutline.Move(rawValue: r["move"] as? String ?? ""),
                      let offset = r["offset"] as? Int,
                      let range = outline.move(move, at: offset) else { return [:] }
                return ["text": outline.text, "order": outline.sourceOrder ?? [], "start": range.lowerBound, "end": range.upperBound]
            }
            edit { state, presentation in state.setDiagram(outline, in: &presentation) }
        case "insertChart":
            let kind = (r["kind"] as? String).flatMap(Chart.Kind.init(rawValue:)) ?? .column
            edit { state, presentation in state.insertChart(kind, in: &presentation) }

        // Shapes
        case "delete":
            edit { state, presentation in state.deleteSelectedShape(in: &presentation) }
        case "duplicate":
            edit { state, presentation in state.duplicateSelectedShape(in: &presentation) }
        case "arrange":
            let arrangement: EditorState.Arrangement = switch r["how"] as? String {
            case "front": .front
            case "forward": .forward
            case "backward": .backward
            default: .back
            }
            edit { state, presentation in state.arrangeSelectedShape(arrangement, in: &presentation) }
        case "align":
            let alignment: EditorState.Alignment = switch r["how"] as? String {
            case "center": .center
            case "right": .right
            case "top": .top
            case "middle": .middle
            case "bottom": .bottom
            default: .left
            }
            edit { state, presentation in state.alignSelectedShapes(alignment, in: &presentation) }
        case "distribute":
            edit { state, presentation in state.distributeSelectedShapes(horizontally: r["horizontally"] as? Bool ?? true, in: &presentation) }
        case "group":
            edit { state, presentation in state.groupSelectedShapes(in: &presentation) }
        case "ungroup":
            edit { state, presentation in state.ungroupSelectedShape(in: &presentation) }
        case "setFrames":
            // Moving, resizing and turning, as one change: { id: { x, y, w, h, rot? } }.
            let frames = r["frames"] as? [String: [String: Any]] ?? [:]
            edit { state, presentation in
                var plain: [SlideShape.ID: CGRect] = [:]
                for (key, value) in frames {
                    guard let id = UUID(uuidString: key) else { continue }
                    if let rotation = value["rot"] as? Double {
                        state.setTransform(frame: rect(value), rotation: rotation, of: id, in: &presentation)
                    } else {
                        plain[id] = rect(value)
                    }
                }
                if !plain.isEmpty { state.setFrames(plain, in: &presentation) }
            }
        case "connectionSites":
            // Where connectors can be attached on the slide being edited, for an end being dragged.
            return editor.selectedSlide(in: presentation)?.connectableShapes.flatMap(\.connectionSites).map { site in
                ["shape": site.connection.shapeID, "site": site.connection.site, "x": Double(site.point.x), "y": Double(site.point.y)]
            } ?? []
        case "setConnectorEnd":
            // One end of a connector moved, and attached to a shape's site or to nothing.
            guard let id = (r["id"] as? String).flatMap(UUID.init(uuidString:)) else { break }
            let connection = (r["shape"] as? Int).map { SlideShape.Connection(shapeID: $0, site: r["site"] as? Int ?? 0) }
            let point = CGPoint(x: r["x"] as? Double ?? 0, y: r["y"] as? Double ?? 0)
            edit { state, presentation in
                state.setConnectorEnd(r["end"] as? String == "start" ? .start : .end, of: id, to: point, connection: connection, in: &presentation)
            }
        case "rotate":
            edit { state, presentation in state.rotateSelectedShape(clockwise: r["clockwise"] as? Bool ?? true, in: &presentation) }
        case "flip":
            edit { state, presentation in state.flipSelectedShape(horizontally: r["horizontally"] as? Bool ?? true, in: &presentation) }
        case "setFill":
            let fill = try fill(r["fill"]) ?? Fill.none
            edit { state, presentation in state.setFill(fill, in: &presentation) }
        case "setFillPicture":
            guard let payload else { throw Failure(message: "No picture was given.") }
            let media = try prepared(payload, r)
            edit { state, presentation in state.setFillPicture(media, tiled: r["tiled"] as? Bool ?? false, in: &presentation) }
        case "setTiled":
            // The same picture, laid as a tile or stretched.
            let tiled = r["tiled"] as? Bool ?? false
            func retiled(_ fill: Fill?) -> Fill? {
                switch fill {
                case .tiledPicture(let path, let effects, let tile)?:
                    // Already tiled, it keeps how its tiles are laid.
                    tiled ? .tiledPicture(path: path, effects: effects, tile: tile) : .picture(path: path, effects: effects)
                case .picture(let path, let effects)?:
                    tiled ? .tiledPicture(path: path, effects: effects) : .picture(path: path, effects: effects)
                default: nil
                }
            }
            if r["background"] as? Bool == true {
                guard let slide = editor.selectedSlide(in: presentation), case .fill(let fill)? = slide.background,
                      let changed = retiled(fill) else { break }
                edit { state, presentation in state.setBackground(changed, in: &presentation) }
            } else {
                guard let changed = retiled(editor.selectedShape(in: presentation)?.fill) else { break }
                edit { state, presentation in state.setFill(changed, in: &presentation) }
            }
        case "setLine":
            let set = r["set"] as? [String: Any] ?? [:]
            edit { state, presentation in
                state.setLine({ line in
                    if set.keys.contains("color") {
                        line.fill = (set["color"] as? String).flatMap(Self.color).map(Fill.solid) ?? Fill.none
                    }
                    if let width = set["width"] as? Double { line.width = EMU.from(points: width) }
                    if let dash = set["dash"] as? String { line.dash = dash == "solid" ? nil : dash }
                    if let head = set["head"] as? String { line.head = head == "none" ? nil : head }
                    if let tail = set["tail"] as? String { line.tail = tail == "none" ? nil : tail }
                }, in: &presentation)
            }
        case "setShadow":
            let choice = FormatChoices.shadows.first { $0.id == r["id"] as? String }
            edit { state, presentation in state.setShadow(choice?.shadow, in: &presentation) }
        case "setReflection":
            let choice = FormatChoices.reflections.first { $0.id == r["id"] as? String }
            edit { state, presentation in state.setReflection(choice?.reflection, in: &presentation) }
        case "setEffect":
            // One of `glow` and `softEdge` (points, 0 for none), `glowColor`,
            // `innerShadow` (a choice's id), `bevel` (a preset, or "none"),
            // `depth` (points), `camera` (a preset) or `warp` (a preset, or "textNoShape").
            edit { state, presentation in
                if let points = r["glow"] as? Double {
                    let color = state.selectedShape(in: presentation)?.effects.glow?.color ?? FormatChoices.glowColor(.scheme("accent1"))
                    state.setGlow(points > 0 ? Glow(radius: EMU.from(points: points), color: color) : nil, in: &presentation)
                }
                if let color = (r["glowColor"] as? String).flatMap(Self.color) {
                    if state.selectedShape(in: presentation)?.effects.glow == nil {
                        state.setGlow(Glow(radius: EMU.from(points: 8), color: FormatChoices.glowColor(color)), in: &presentation)
                    } else {
                        state.setGlowColor(color, in: &presentation)
                    }
                }
                if let points = r["softEdge"] as? Double {
                    state.setSoftEdge(points > 0 ? EMU.from(points: points) : nil, in: &presentation)
                }
                if let id = r["innerShadow"] as? String, let choice = FormatChoices.innerShadows.first(where: { $0.id == id }) {
                    state.setInnerShadow(choice.shadow, in: &presentation)
                }
                if let preset = r["bevel"] as? String {
                    state.setBevel(preset == "none" ? nil : Shape3D.Bevel(preset: preset), in: &presentation)
                }
                if let points = r["depth"] as? Double { state.setDepth(EMU.from(points: points), in: &presentation) }
                if let camera = r["camera"] as? String { state.setCamera(camera, in: &presentation) }
                if let preset = r["warp"] as? String {
                    state.setTextWarp(preset == "textNoShape" ? nil : TextWarp(preset: preset), in: &presentation)
                }
            }
        case "setLink":
            let link = hyperlink(r["link"])
            edit { state, presentation in
                if r["text"] as? Bool == true { state.setTextLink(link, in: &presentation) } else { state.setShapeLink(link, in: &presentation) }
            }
        case "setLinkTooltip":
            edit(coalesce: "tip:\(editor.selectedShapeID?.uuidString ?? "")") { state, presentation in
                let tooltip = r["tooltip"] as? String ?? ""
                if r["text"] as? Bool == true {
                    state.setTextLinkTooltip(tooltip, in: &presentation)
                } else {
                    state.setShapeLinkTooltip(tooltip, in: &presentation)
                }
            }
        case "setAltText":
            edit(coalesce: "alt:\(editor.selectedShapeID?.uuidString ?? "")") { state, presentation in
                state.setAltText(r["text"] as? String ?? "", in: &presentation)
            }
        case "setName":
            guard let name = r["name"] as? String, !name.isEmpty else { break }
            edit { state, presentation in state.updateShape(state.selectedShapeID, edits: [.identity], in: &presentation) { $0.name = name } }
        case "setCrop":
            guard let id = uuid(r["shape"]), let crop = r["crop"] as? [Double], crop.count == 4,
                  let frame = r["frame"] as? [String: Any] else { throw Failure(message: "No crop.") }
            edit { state, presentation in
                state.setCrop(frame: rect(frame), left: crop[0], top: crop[1], right: crop[2], bottom: crop[3], of: id, in: &presentation)
            }
        case "setMedia":
            // How the selected video or sound plays: only the settings given change.
            guard let set = r["set"] as? [String: Any] else { throw Failure(message: "No settings were given.") }
            edit { state, presentation in
                state.setMedia(in: &presentation) { media in
                    if let value = set["trimStart"] as? Double { media.trimStart = value }
                    if let value = set["trimEnd"] as? Double { media.trimEnd = value }
                    if let value = set["fadeIn"] as? Double { media.fadeIn = value }
                    if let value = set["fadeOut"] as? Double { media.fadeOut = value }
                    if let value = set["volume"] as? Double { media.volume = value }
                    if let value = set["muted"] as? Bool { media.isMuted = value }
                    if let value = set["loops"] as? Bool { media.loops = value }
                    if let value = set["rewinds"] as? Bool { media.rewinds = value }
                    if let value = set["fullScreen"] as? Bool { media.playsFullScreen = value }
                    if let value = set["acrossSlides"] as? Bool { media.playsAcrossSlides = value }
                    if let value = set["hidesWhenStopped"] as? Bool { media.hidesWhenNotPlaying = value }
                }
            }
        case "resetCrop":
            edit { state, presentation in state.resetCrop(in: &presentation) }
        case "replacePicture":
            guard let payload else { throw Failure(message: "No picture was given.") }
            let media = try prepared(payload, r)
            edit { state, presentation in state.replacePicture(with: media, in: &presentation) }

        // Text
        case "setText":
            // The text the page's editor holds, as paragraphs of runs naming the runs they came from.
            // How far it reaches across its lines: its height, or its width when it runs vertically.
            editor.measuredTextExtent = (r["height"] ?? r["width"]) as? Double
            let key = "text:\(editor.selectedShapeID?.uuidString ?? ""):\(editor.selectedCell.map { "\($0.row),\($0.column)" } ?? "")"
            let paragraphs = r["paras"] as? [[String: Any]] ?? []
            edit(coalesce: key) { state, presentation in
                if state.isEditingCell {
                    guard let table = state.selectedTable(in: presentation), let position = state.selectedCell,
                          let cell = table.cell(at: position) else { return }
                    let body = Self.body(from: paragraphs, replacing: cell.text ?? TextBody(paragraphs: [Paragraph(runs: [])]))
                    state.setCellText(body, in: &presentation)
                } else {
                    guard let shape = state.selectedShape(in: presentation) else { return }
                    let body = Self.body(from: paragraphs, replacing: shape.text ?? TextBody(paragraphs: [Paragraph(runs: [])]))
                    state.setTextBody(body, in: &presentation)
                }
            }
            editor.measuredTextExtent = nil
        case "format":
            let set = r["set"] as? [String: Any] ?? [:]
            session.endCoalescing()
            edit { state, presentation in self.format(set, state: state, in: &presentation) }
            return look()
        case "look":
            return look()

        // Tables
        case "table":
            let change: EditorState.TableChange? = switch r["op"] as? String {
            case "rowAbove": .rowAbove
            case "rowBelow": .rowBelow
            case "columnLeft": .columnLeft
            case "columnRight": .columnRight
            case "deleteRow": .deleteRow
            case "deleteColumn": .deleteColumn
            default: nil
            }
            if let change { edit { state, presentation in state.changeTable(change, in: &presentation) } }
            for option in SlideTable.StyleOption.allCases {
                if let isOn = r[option.rawValue] as? Bool { edit { state, presentation in state.setTableOption(option, isOn, in: &presentation) } }
            }
        case "setCellFill":
            let fill = try fill(r["fill"])
            edit { state, presentation in state.setCellFill(fill, in: &presentation) }

        // Charts
        case "chart":
            let set = r["set"] as? [String: Any] ?? [:]
            edit { state, presentation in
                if let kind = (set["kind"] as? String).flatMap(Chart.Kind.init(rawValue:)) {
                    state.setChartKind(kind, in: &presentation)
                }
                state.updateChart(in: &presentation) { chart in Self.change(&chart, set) }
            }

        // Animations
        case "addAnimation":
            guard let effect = effect(r["effect"]) else { throw Failure(message: "No effect.") }
            let category = ShapeAnimation.Category(presetClass: r["category"] as? String)
            var added: ShapeAnimation.ID?
            edit { state, presentation in added = state.addAnimation(effect, category: category, in: &presentation) }
            return added?.uuidString
        case "updateAnimation":
            guard let id = uuid(r["id"]) else { throw Failure(message: "No animation.") }
            let set = r["set"] as? [String: Any] ?? [:]
            edit { state, presentation in
                if let raw = set["tableBuild"] as? String, let index = Int(raw) {
                    state.splitTableAnimation(id, by: index, in: &presentation)
                }
                if let effect = effect(set["effect"]) { state.setEffect(effect, of: id, in: &presentation) }
                let slide = set["points"] == nil ? nil : state.selectedSlide(in: presentation)
                let size = presentation.slideSize.points
                state.updateAnimation(id, in: &presentation) { animation in
                    if case .path(var path) = animation.effect {
                        if let points = set["points"] as? [[Double]], (2...12288).contains(points.count),
                           points.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isFinite) }) {
                            let positions = points.map { CGPoint(x: $0[0], y: $0[1]) }
                            guard let frame = slide?.shapes.lazy.flatMap(\.flattened).first(where: { $0.shapeID == animation.shapeID })?.frame.points,
                                  size.width > 0, size.height > 0 else { return }
                            let origin = CGPoint(x: frame.midX / size.width, y: frame.midY / size.height)
                            var nodes = path.nodes
                            if positions.count >= nodes.count && !nodes.isEmpty {
                                for i in nodes.indices { nodes[i].point = positions[i] }
                                nodes += positions.dropFirst(nodes.count).map(MotionPath.Node.init(lineTo:))
                                path.edit(nodes, slideOrigin: origin)
                            } else if positions.count <= 4096 {
                                path.setPoints(path.usesSlideOrigin ? positions : positions.map {
                                    CGPoint(x: $0.x - origin.x, y: $0.y - origin.y)
                                })
                            }
                        } else if let index = set["removePoint"] as? Int {
                            path.edit(path.nodes, removing: index)
                        } else if let curve = set["curvedPath"] as? Bool {
                            path.edit(path.nodes, curved: curve)
                        }
                        if let align = set["alignToPath"] as? Bool { path.alignsToPath = align }
                        animation.effect = .path(path)
                    }
                    if let amount = set["actionAmount"] as? Double { animation.actionAmount = amount }
                    if let value = set["cycle"] as? String { animation.cycleIndex = Int(value) }
                    if let raw = set["delivery"] as? String, let index = Int(raw) { animation.deliveryIndex = index }
                    if let value = set["curve"] as? String { animation.curveIndex = Int(value) }
                    if let target = set["clickTarget"] as? String { animation.clickShapeID = Int(target) }
                    if let trigger = set["trigger"] as? String {
                        animation.trigger = switch trigger {
                        case "withPrevious": .withPrevious
                        case "afterPrevious": .afterPrevious
                        default: .onClick
                        }
                    }
                    if let duration = set["duration"] as? Double { animation.duration = max(duration, 0) }
                    if let delay = set["delay"] as? Double { animation.delay = max(delay, 0) }
                    if let direction = (set["direction"] as? Int).flatMap(ShapeAnimation.Direction.init(rawValue:)) {
                        animation.effect = animation.effect.with(direction)
                    }
                }
            }
        case "deleteAnimations":
            let ids = Set(uuids(r["ids"]))
            edit { state, presentation in state.deleteAnimations(ids, in: &presentation) }
        case "moveAnimation":
            guard let id = uuid(r["id"]) else { break }
            let step = r["step"] as? Int ?? 1
            edit { state, presentation in
                guard let slide = state.selectedSlide(in: presentation), let index = slide.editableAnimations.firstIndex(where: { $0.id == id }) else { return }
                let destination = step > 0 ? index + 2 : index - 1
                guard destination >= 0, destination <= slide.editableAnimations.count else { return }
                state.moveAnimations(from: IndexSet(integer: index), to: destination, in: &presentation)
            }
        case "timeline":
            guard let slide = slide(r["slide"]) else { throw Failure(message: "No such slide.") }
            let timeline = slide.animationTimeline
            let groups = slide.playbackTriggers
            let initialVisibility = slide.buttonTargets
            let targets = slide.animationTargets
            let byID = Dictionary(targets.map { ($0.shapeID, $0.id.uuidString) }) { first, _ in first }
            func commands(_ sequence: AnimationTimeline) -> [[[String: Any]]] {
                sequence.steps.map { step in
                    step.compactMap { entry -> [String: Any]? in
                        if let sound = entry.animation.sound, entry.start.isFinite, entry.start < 2_000_000 {
                            return ["id": entry.animation.id.uuidString, "key": entry.animation.id.uuidString, "action": "sound",
                                    "delay": max(0, entry.start), "path": sound.path, "volume": sound.volume]
                        }
                        guard entry.animation.category == .other("mediacall"), let command = entry.animation.mediaCommand,
                              entry.start.isFinite, entry.start < 2_000_000,
                              let id = byID[entry.animation.shapeID] else { return nil }
                        return ["id": id, "key": entry.animation.id.uuidString,
                                "action": command.rawValue, "delay": max(0, entry.start), "position": entry.animation.mediaPosition]
                    }
                }
            }
            func mediaIDs(_ sequence: AnimationTimeline) -> [[String]] {
                sequence.steps.map { step in
                    step.filter(\.animation.playsMedia).compactMap { entry in byID[entry.animation.shapeID] }
                }
            }
            return [
                "clickTargets": targets.compactMap { shape -> [String: Any]? in
                    let actions = slide.visibilityButtons[shape.shapeID] ?? [:]
                    let macro = presentation.vbaProjectData != nil ? Presentation.macroButtonName(for: shape) : nil
                    guard groups[shape.shapeID] != nil || !actions.isEmpty || macro != nil else { return nil }
                    let group = AnimationTimeline(animations: groups[shape.shapeID] ?? [])
                    let visibility = actions.compactMap { id, action -> [String: Any]? in
                        guard let initial = initialVisibility[id] else { return nil }
                        return ["key": String(id), "initial": initial, "action": action.rawValue]
                    }
                    let box = shape.frame.points
                    var entry: [String: Any] = ["id": shape.id.uuidString, "key": String(shape.shapeID), "rot": shape.rotation,
                            "members": shape.flattened.dropFirst().map { $0.id.uuidString },
                            "x": Double(box.minX), "y": Double(box.minY), "w": Double(box.width), "h": Double(box.height),
                            "media": mediaIDs(group), "commands": commands(group),
                            "visibility": visibility,
                            "durations": group.steps.isEmpty ? [0.0] : group.steps.indices.map { group.duration(ofStep: $0) }.map { $0.isFinite ? $0 : -1 }]
                    if let macro { entry["macro"] = macro }
                    return entry
                },
                "steps": timeline.steps.count, "initial": timeline.initiallyBegun,
                "durations": timeline.steps.indices.map { timeline.duration(ofStep: $0) }.map { $0.isFinite ? $0 : -1 },
                "media": mediaIDs(timeline), "commands": commands(timeline),
                "through": timeline.playingThroughDuration.isFinite ? timeline.playingThroughDuration : -1,
                "after": slide.autoAdvanceAfter as Any, "onClick": slide.advancesOnClick, "notes": slide.notes,
                "loop": presentation.showSettings.playsInLoop,
                "transition": slide.transition.map { $0.isAnimated ? $0.duration : 0 } ?? 0,
                "sound": transitionSoundJSON(of: slide) as Any,
            ]
        case "transition":
            // The slide's transition as keyframes for each layer, for the
            // browser to animate: Reduce Motion asks for a cross-fade.
            guard let slide = slide(r["slide"]) else { throw Failure(message: "No such slide.") }
            // A zoom flies into its picture, or back out into it, in place of the slide's own.
            var replacement: SlideTransition?
            if let zoom = r["zoom"] as? [String: Any], let duration = zoom["dur"] as? Double,
               let frame = zoom["frame"] as? [Double], frame.count == 4 {
                let size = presentation.slideSize.points
                replacement = SlideTransition(effect: .zoomObject(SlideTransition.ZoomFrame(
                    CGRect(x: frame[0], y: frame[1], width: frame[2], height: frame[3]), in: size
                ), returning: zoom["returning"] as? Bool ?? false), duration: duration)
            }
            guard let transition = (replacement ?? slide.transition)?.played(
                reduceMotion: r["reduceMotion"] as? Bool ?? false, seed: r["seed"] as? Int ?? 0
            ), transition.isAnimated else { return nil }
            var json = transitionJSON(transition, size: presentation.slideSize.points)
            // A Morph also needs the slide being left (`from`, with how many of
            // its animation steps had begun), to find the shapes the two share.
            if transition.effect == .morph, let outgoing = self.slide(r["from"]) {
                let size = presentation.slideSize.points
                let left = outgoing.animations.isEmpty ? nil : outgoing.animationTimeline.frame(
                    begun: r["fromBegun"] as? Int ?? 0, elapsed: 1e6, shapes: outgoing.shapes, slideSize: size
                )
                let timeline = slide.animationTimeline
                let arriving = slide.animations.isEmpty ? nil : timeline.frame(
                    begun: timeline.initiallyBegun, elapsed: 0, shapes: slide.shapes, slideSize: size
                )
                json["morph"] = morphJSON(
                    SlideMorph(from: outgoing, to: slide, outgoingFrame: left, incomingFrame: arriving), duration: transition.duration
                )
            }
            return json
        case "frame":
            // How the slide's animated shapes look `elapsed` seconds into step `begun`.
            guard let slide = slide(r["slide"]) else { throw Failure(message: "No such slide.") }
            let elapsed = r["elapsed"] as? Double ?? 0
            let timeline = slide.animationTimeline
            var clicks: [Int: (count: Int, elapsed: Double)] = [:]
            for item in r["clicks"] as? [[String: Any]] ?? [] {
                if let key = Int(item["key"] as? String ?? ""), let count = item["count"] as? Int {
                    clicks[key] = (count, item["elapsed"] as? Double ?? 0)
                }
            }
            var frame = r["through"] as? Bool == true
                ? timeline.playingThrough(at: elapsed, shapes: slide.shapes, slideSize: presentation.slideSize.points)
                : timeline.frame(begun: r["begun"] as? Int ?? 0, elapsed: elapsed, shapes: slide.shapes, slideSize: presentation.slideSize.points,
                                 triggered: r["animations"] as? Bool == false ? [:] : slide.playbackTriggers, clicks: clicks)
            if !slide.visibilityButtons.isEmpty, r["animations"] as? Bool != false, r["through"] as? Bool != true {
                var drawing = slide
                let initial = Self.includeButtonTargets(in: &drawing)
                let state = r["visibility"] as? [String: Bool] ?? [:]
                var changes: [Int: Bool] = [:]
                for (id, visible) in initial {
                    if let value = state[String(id)] { changes[id] = value }
                    else if !visible { changes[id] = false }
                }
                slide.applyingVisibility(changes, to: &frame)
                return frameJSON(frame, slide: drawing)
            }
            return frameJSON(frame, slide: slide)

        case "macros":
            return presentation.runnableMacros.map { entry in
                ["module": entry.module, "procedure": entry.procedure, "name": entry.qualifiedName]
            }

        case "runMacro":
            guard let name = r["name"] as? String, let id = uuid(r["slide"]), let index = presentation.index(of: id) else {
                throw Failure(message: "Missing macro.")
            }
            var visibility: [Int: Bool] = [:]
            for (key, visible) in r["visibility"] as? [String: Bool] ?? [:] {
                if let shape = Int(key) { visibility[shape] = visible }
            }
            macroRun = (MacroRun(name, in: presentation, slideIndex: index, clickedShapeID: (r["shape"] as? String).flatMap(Int.init),
                                 visibility: visibility, name: session.fileName), index)
            return runMacro()

        case "answerMacro":
            guard macroRun != nil else { throw Failure(message: "No macro is waiting.") }
            macroRun?.run.answer(MacroAnswer(button: r["button"] as? Int, text: r["text"] as? String))
            return runMacro()

        case "beginShow":
            showDeck = nil
            macroRun = nil

        // Comments
        case "addComment":
            edit { state, presentation in
                state.addComment(r["text"] as? String ?? "", author: r["author"] as? String ?? "", in: &presentation)
            }
        case "replyComment":
            edit { state, presentation in
                state.reply(to: r["thread"] as? String ?? "", with: r["text"] as? String ?? "", author: r["author"] as? String ?? "", in: &presentation)
            }
        case "deleteComment":
            edit { state, presentation in state.deleteComment(r["thread"] as? String ?? "", replyID: r["reply"] as? String, in: &presentation) }
        case "moveComment":
            // Moves a thread's pin, in slide points, kept on the slide.
            guard let thread = r["thread"] as? String else { throw Failure(message: "No comment.") }
            let size = presentation.slideSize.points
            let point = CGPoint(x: min(max(r["x"] as? Double ?? 0, 0), Double(size.width)), y: min(max(r["y"] as? Double ?? 0, 0), Double(size.height)))
            edit { state, presentation in state.moveComment(thread, to: point, in: &presentation) }
        case "resolveComment":
            edit { state, presentation in state.setCommentResolved(r["thread"] as? String ?? "", r["resolved"] as? Bool ?? true, in: &presentation) }

        // Find and replace
        case "find":
            let query = findQuery(r)
            guard !query.text.isEmpty else { return [] }
            return presentation.matches(for: query).map { match -> [String: Any] in
                var json: [String: Any] = [
                    "slide": match.slideID.uuidString, "loc": match.range.location, "len": match.range.length,
                    "excerpt": match.excerpt, "excerptLoc": match.excerptRange.location, "excerptLen": match.excerptRange.length,
                ]
                let slide = presentation.slides.first { $0.id == match.slideID }
                switch match.place {
                case .shape(let id):
                    json["shape"] = id.uuidString
                    json["select"] = (slide?.topLevelShapeID(containing: id) ?? id).uuidString
                case .cell(let id, let position):
                    json["shape"] = id.uuidString
                    json["select"] = (slide?.topLevelShapeID(containing: id) ?? id).uuidString
                    json["cell"] = ["r": position.row, "c": position.column]
                case .notes: json["notes"] = true
                }
                return json
            }
        case "replace":
            let query = findQuery(r)
            let replacement = r["with"] as? String ?? ""
            var matches = presentation.matches(for: query)
            if let only = r["only"] as? [String: Any] {
                let cell = only["cell"] as? [String: Any]
                matches = matches.filter { match in
                    guard match.slideID.uuidString == only["slide"] as? String, match.range.location == only["loc"] as? Int else { return false }
                    switch match.place {
                    case .notes: return only["notes"] as? Bool == true
                    case .shape(let id): return cell == nil && id.uuidString == only["shape"] as? String
                    case .cell(let id, let position):
                        return id.uuidString == only["shape"] as? String
                            && position.row == cell?["r"] as? Int && position.column == cell?["c"] as? Int
                    }
                }
            }
            guard !matches.isEmpty else { return 0 }
            edit { _, presentation in presentation.replace(matches, with: replacement) }
            return matches.count

        // Copy and paste, within this window
        case "copy", "cut":
            guard let slide = editor.selectedSlide(in: presentation) else { return nil }
            let shapes = editor.selectedShapes(in: presentation)
            if shapes.isEmpty || r["slides"] != nil {
                // Masters and layouts are not slides to paste among slides.
                guard !presentation.isInMasterView else { return nil }
                let ids = Set(uuids(r["slides"]).isEmpty ? [slide.id] : uuids(r["slides"]))
                let slides = presentation.slides.filter { ids.contains($0.id) }
                guard !slides.isEmpty else { return nil }
                clipboard = .slides(slides, presentation: presentation)
                if command == "cut", slides.count < presentation.slides.count {
                    edit { state, presentation in
                        for slide in slides { state.deleteSlide(slide.id, in: &presentation) }
                    }
                }
                return ["kind": "slides", "text": slides.compactMap(\.title).joined(separator: "\n")]
            }
            clipboard = .shapes(shapes, slide: slide, presentation: presentation)
            if command == "cut" { edit { state, presentation in state.deleteSelectedShape(in: &presentation) } }
            return ["kind": "shapes", "text": shapes.compactMap { $0.text?.plainText.nilIfEmpty }.joined(separator: "\n")]
        case "clipboardPackage":
            var package = Presentation.blank
            let state = EditorState()
            package.slides[0].shapes = []
            state.selectSlide(package.slides[0].id)
            switch clipboard {
            case .shapes(let shapes, let slide, let source)?:
                package.slideSize = source.slideSize
                state.pasteShapes(shapes, from: slide, of: source, into: &package)
            case .slides(let slides, let source)?:
                package.slideSize = source.slideSize
                state.pasteSlides(slides, from: source, into: &package)
                guard package.slides.count > 1 else { return nil }
                package.slides.removeFirst()
            case nil: return nil
            }
            output = try PPTXWriter.data(from: package)
            return true
        case "paste":
            let contents: Clipboard?
            if let payload {
                let package = try PPTXReader.presentation(from: payload)
                guard let first = package.slides.first else { return false }
                contents = r["kind"] as? String == "slides"
                    ? .slides(package.slides, presentation: package)
                    : .shapes(first.shapes, slide: first, presentation: package)
            } else {
                contents = clipboard
            }
            switch contents {
            case .shapes(let shapes, let slide, let source)?:
                edit { state, presentation in state.pasteShapes(shapes, from: slide, of: source, into: &presentation) }
            case .slides(let slides, let source)?:
                edit { state, presentation in state.pasteSlides(slides, from: source, into: &presentation) }
            case nil:
                return false
            }
            return true
        case "pasteRichText":
            let paragraphs = (r["paragraphs"] as? [[String: Any]] ?? []).map { item in
                var paragraph = Paragraph(runs: [])
                if let list = item["list"] as? String {
                    paragraph.properties.bullet = list == "ol" ? .autoNumber(scheme: "arabicPeriod", startAt: 1) : .character("•")
                    paragraph.properties.level = min(8, max(0, item["level"] as? Int ?? 0))
                }
                for span in item["runs"] as? [[String: Any]] ?? [] {
                    guard let text = span["text"] as? String else { continue }
                    var run = RunProperties()
                    run.isBold = span["bold"] as? Bool
                    run.isItalic = span["italic"] as? Bool
                    run.isUnderlined = span["underline"] as? Bool
                    run.latinFont = span["font"] as? String
                    if let size = span["size"] as? Double, size.isFinite { run.size = Int(min(400, max(1, size)) * 100) }
                    run.color = (span["color"] as? String).flatMap(Self.color)
                    if let link = span["link"] as? String, ["https", "http", "mailto"].contains(URL(string: link)?.scheme ?? "") {
                        run.link = .url(link)
                    }
                    paragraph.runs.append(TextRun(text: text, properties: run))
                }
                return paragraph
            }
            guard !paragraphs.isEmpty else { break }
            edit { state, presentation in
                state.insertTextBox(in: &presentation)
                var body = TextBody(paragraphs: paragraphs)
                body.properties.autofit = .shape
                state.setTextBody(body, in: &presentation)
                state.endEditingText()
            }
        case "pasteText":
            let text = r["text"] as? String ?? ""
            guard !text.isEmpty else { break }
            edit { state, presentation in
                state.insertTextBox(in: &presentation)
                state.setText(text, in: &presentation)
                state.endEditingText()
            }
        case "hasClipboard":
            return clipboard != nil

        default:
            throw Failure(message: "Unknown command \(command).")
        }
        return nil
    }

    // MARK: - Reading requests

    private func uuid(_ value: Any?) -> UUID? { (value as? String).flatMap(UUID.init(uuidString:)) }

    private func uuids(_ value: Any?) -> [UUID] { (value as? [String] ?? []).compactMap(UUID.init(uuidString:)) }

    private func slide(_ value: Any?) -> Slide? {
        guard let id = uuid(value) else { return editor.selectedSlide(in: presentation) }
        return presentation.slides.first { $0.id == id }
    }

    /// A point on the slide, `{ x, y }` in points.
    private func point(_ value: Any?) -> CGPoint? {
        guard let json = value as? [String: Any], let x = json["x"] as? Double, let y = json["y"] as? Double else { return nil }
        return CGPoint(x: x, y: y)
    }

    /// A rectangle of `size` centred on `point`, kept on the slide where it fits.
    private static func placed(_ size: CGSize, at point: CGPoint, in bounds: CGSize) -> CGRect {
        let x = min(max(point.x - size.width / 2, 0), max(bounds.width - size.width, 0))
        let y = min(max(point.y - size.height / 2, 0), max(bounds.height - size.height, 0))
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    private func rect(_ json: [String: Any]) -> CGRect {
        CGRect(x: json["x"] as? Double ?? 0, y: json["y"] as? Double ?? 0, width: json["w"] as? Double ?? 0, height: json["h"] as? Double ?? 0)
    }

    /// A picture the page has checked is PNG or JPEG and measured, in pixels.
    private func prepared(_ data: Data, _ r: [String: Any]) throws -> PreparedMedia {
        let ext = (r["ext"] as? String)?.lowercased() ?? "png"
        guard ["png", "jpeg", "jpg", "gif"].contains(ext) else { throw Failure(message: String(localized: "Error.UnreadablePicture")) }
        return PreparedMedia(data: data, fileExtension: ext == "jpg" ? "jpeg" : ext, size: CGSize(width: r["w"] as? Double ?? 100, height: r["h"] as? Double ?? 100))
    }

    /// A movie that isn't MP4 keeps its own extension, so it plays where it is opened.
    private func renameLastMedia(to ext: String, in presentation: inout Presentation) {
        guard let slideIndex = presentation.slides.firstIndex(where: { $0.id == self.editor.selectedSlideID }),
              let shapeIndex = presentation.slides[slideIndex].shapes.lastIndex(where: { $0.id == self.editor.selectedShapeID }),
              case .picture(var picture) = presentation.slides[slideIndex].shapes[shapeIndex].kind,
              let old = picture.media?.path, let data = presentation.addedParts[old] else { return }
        let renamed = PackagePath.unused(prefix: "ppt/media/media", suffix: "." + ext, taken: presentation.partNames)
        presentation.addedParts[old] = nil
        presentation.addedParts[renamed] = data
        picture.media?.path = renamed
        presentation.slides[slideIndex].shapes[shapeIndex].kind = .picture(picture)
    }

    private func inspectorColor(_ color: RGBAColor) -> String {
        let alpha = Int((min(max(color.alpha, 0), 1) * 255).rounded())
        return String(format: "#%06x", color.hexValue) + (alpha == 255 ? "" : String(format: "%02x", alpha))
    }

    static func color(_ hex: String) -> DrawingColor? {
        if hex.hasPrefix("scheme:") { return .scheme(String(hex.dropFirst(7))) }
        let digits = hex.replacingOccurrences(of: "#", with: "")
        guard digits.count >= 6, let value = UInt32(digits.prefix(6), radix: 16) else { return nil }
        let alpha = digits.count == 8 ? UInt32(digits.suffix(2), radix: 16) ?? 255 : 255
        return .rgb(value, opacity: Double(alpha) / 255)
    }

    /// A fill the inspector describes: `{ kind, color, start, end, angle, path, focus, tile, scaled }`,
    /// or for a pattern `{ kind, preset, color, background }`.
    private func fill(_ value: Any?) throws -> Fill? {
        guard let json = value as? [String: Any] else { return nil }
        switch json["kind"] as? String {
        case "none":
            return Fill.none
        case "solid":
            guard let color = (json["color"] as? String).flatMap(Self.color) else { throw Failure(message: "No colour.") }
            return .solid(color)
        case "gradient":
            let start = (json["start"] as? String).flatMap(Self.color) ?? .scheme("accent1")
            let end = (json["end"] as? String).flatMap(Self.color) ?? .scheme("bg1")
            // `path` is "circle", "rect" or "shape", or "linear"; `focus` and
            // `tile` are the fillToRect and tileRect insets, `[l, t, r, b]`.
            func insets(_ value: Any?) -> Fill.Gradient.Insets? {
                guard let values = value as? [Any], values.count == 4 else { return nil }
                let fractions = values.compactMap { ($0 as? NSNumber)?.doubleValue }
                guard fractions.count == 4 else { return nil }
                return .init(left: fractions[0], top: fractions[1], right: fractions[2], bottom: fractions[3])
            }
            let path = (json["path"] as? String).flatMap(Fill.Gradient.Path.init(rawValue:))
                ?? (json["path"] == nil && json["radial"] as? Bool == true ? .circle : nil)
            return .gradient(Fill.Gradient(
                stops: [.init(position: 0, color: start), .init(position: 1, color: end)],
                angle: json["angle"] as? Double ?? 90, path: path, isScaled: json["scaled"] as? Bool ?? false,
                fillToRect: insets(json["focus"]) ?? .center, tileRect: insets(json["tile"]) ?? .zero
            ))
        case "pattern":
            return .pattern(Fill.Pattern(
                preset: json["preset"] as? String ?? "pct50",
                foreground: (json["color"] as? String).flatMap(Self.color) ?? .rgb(0x000000),
                background: (json["background"] as? String).flatMap(Self.color) ?? .rgb(0xFFFFFF)
            ))
        default:
            return nil
        }
    }

    private func showSettingsJSON(_ settings: SlideshowSettings) -> [String: Any] {
        var json: [String: Any] = [
            "kiosk": settings.isKiosk, "restart": settings.kioskRestartAfter, "loop": settings.playsInLoop,
            "timings": settings.followsTimings, "animations": settings.showsAnimations, "narration": settings.playsNarration,
        ]
        switch settings.range {
        case .all: json["range"] = "all"
        case .slides(let from, let to): json["range"] = "slides"; json["from"] = from; json["to"] = to
        case .customShow(let id): json["range"] = "customShow"; json["show"] = id
        }
        return json
    }

    private func hyperlink(_ value: Any?) -> Hyperlink? {
        guard let json = value as? [String: Any] else { return nil }
        if let url = json["url"] as? String, !url.isEmpty { return .url(Hyperlink.normalizedAddress(url)) }
        if let slide = uuid(json["slide"]) { return .slide(slide) }
        if let show = json["customShow"] as? Int { return .customShow(show, returns: json["return"] as? Bool ?? true) }
        switch json["action"] as? String {
        case "next": return .nextSlide
        case "previous": return .previousSlide
        case "first": return .firstSlide
        case "last": return .lastSlide
        case "end": return .endShow
        default: return nil
        }
    }

    private func effect(_ value: Any?) -> ShapeAnimation.Effect? {
        guard let json = value as? [String: Any], let name = json["name"] as? String else { return nil }
        let direction = (json["direction"] as? Int).flatMap(ShapeAnimation.Direction.init(rawValue:)) ?? .bottom
        return switch name {
        case "appear": .appear
        case "fade": .fade
        case "fly": .fly(direction)
        case "wipe": .wipe(.bottom).with(direction)
        case "twirl": .twirl
        case "compress": .compress
        case "pop": .pop
        case "flip": .flip
        case "zoom": .zoom
        case "float": .float
        case "bounce": .bounce
        case "blink": .blink
        case "pulse": .pulse
        case "spin": .spin
        case "growShrink": .growShrink
        case "path": .path(.line)
        case "transparency": .transparency
        case "teeter": .teeter
        case "shake": .shake
        case "swing": .swing
        default: nil
        }
    }

    private func transitionJSON(of slide: Slide) -> [String: Any]? {
        guard let transition = slide.shownTransition else { return nil }
        var result: [String: Any] = [
            "effect": TransitionChoice(transition)?.id ?? "other", "direction": transition.travelDirection?.rawValue as Any,
            "duration": transition.duration,
        ]
        if transition.canMirror {
            result["mirrorX"] = transition.mirroredHorizontally
            result["mirrorY"] = transition.mirroredVertically
        }
        return result
    }

    private func findQuery(_ r: [String: Any]) -> FindQuery {
        var query = FindQuery(text: r["text"] as? String ?? "")
        query.matchesCase = r["matchCase"] as? Bool ?? false
        query.matchesWholeWords = r["wholeWords"] as? Bool ?? false
        return query
    }

    // MARK: - Editing helpers

    /// The text the page sent back, rebuilt from the body it replaces: each
    /// paragraph and run keeps the formatting of the one it came from, and
    /// new text takes the formatting of the text before it.
    static func body(from paragraphs: [[String: Any]], replacing old: TextBody) -> TextBody {
        var body = old
        var rebuilt: [Paragraph] = []
        for json in paragraphs {
            let sourceIndex = json["src"] as? Int
            let source = sourceIndex.flatMap { old.paragraphs.indices.contains($0) ? old.paragraphs[$0] : nil }
                ?? rebuilt.last.map { previous in
                    var paragraph = Paragraph(properties: previous.properties, runs: [])
                    paragraph.endProperties = previous.runs.last?.properties ?? previous.endProperties
                    return paragraph
                }
                ?? old.paragraphs.first
                ?? Paragraph(runs: [])
            var paragraph = source
            paragraph.runs = []
            var previous: RunProperties? = nil
            for runJSON in json["runs"] as? [[String: Any]] ?? [] {
                let text = runJSON["t"] as? String ?? ""
                let origin = runJSON["src"] as? [Int]
                let original: TextRun? = origin.flatMap { pair in
                    guard pair.count == 2, old.paragraphs.indices.contains(pair[0]), old.paragraphs[pair[0]].runs.indices.contains(pair[1]) else { return nil }
                    return old.paragraphs[pair[0]].runs[pair[1]]
                }
                if runJSON["br"] as? Bool == true {
                    var run = TextRun(text: "\u{2028}", properties: original?.properties ?? previous ?? source.endProperties ?? RunProperties())
                    run.kind = .lineBreak
                    paragraph.runs.append(run)
                    continue
                }
                if let original, original.kind != .text, original.kind != .lineBreak, runJSON["field"] as? Bool == true {
                    paragraph.runs.append(original)
                    previous = original.properties
                    continue
                }
                guard !text.isEmpty else { continue }
                var run = original ?? TextRun(text: text, properties: previous ?? source.runs.last?.properties ?? source.endProperties ?? RunProperties())
                if run.kind != .text || run.text != text {
                    run.kind = .text
                    run.fieldID = nil
                    run.text = text
                }
                // Runs side by side with the same look are one run.
                if let last = paragraph.runs.last, last.kind == .text, run.kind == .text, last.properties == run.properties,
                   last.sourceProperties == run.sourceProperties, original == nil || last.text.isEmpty {
                    paragraph.runs[paragraph.runs.count - 1].text += text
                } else {
                    paragraph.runs.append(run)
                }
                previous = run.properties
            }
            if paragraph.runs.isEmpty, paragraph.endProperties == nil {
                paragraph.endProperties = source.runs.first?.properties ?? source.endProperties
            }
            rebuilt.append(paragraph)
        }
        body.paragraphs = rebuilt.isEmpty ? [Paragraph(runs: [])] : rebuilt
        return body
    }

    /// Character and paragraph formatting, on the selection while typing or the whole of the selected text.
    private func format(_ set: [String: Any], state: EditorState, in presentation: inout Presentation) {
        for (key, value) in set {
            switch key {
            case "bold":
                state.toggleBold(in: &presentation)
            case "italic":
                state.toggleItalic(in: &presentation)
            case "underline":
                state.toggleUnderline(in: &presentation)
            case "strike":
                state.toggleStrikethrough(in: &presentation)
            case "superscript":
                state.toggleBaseline(superscript: true, in: &presentation)
            case "subscript":
                state.toggleBaseline(superscript: false, in: &presentation)
            case "sizeStep":
                state.stepFontSize(by: value as? Int ?? 1, in: &presentation)
            case "size":
                guard let points = value as? Double, points > 0 else { continue }
                state.updateRuns(in: &presentation) { $0.size = Int((min(max(points, 1), 4_000) * 100).rounded()) }
            case "font":
                if let family = value as? String { state.setFontFamily(family, in: &presentation) }
            case "color":
                if let color = (value as? String).flatMap(Self.color) { state.setTextColor(color, in: &presentation) }
            case "highlight":
                // "none" takes the highlight away.
                if let color = (value as? String).flatMap(Self.color) {
                    state.setTextHighlight(color, in: &presentation)
                } else if value as? String == "none" {
                    state.setTextHighlight(nil, in: &presentation)
                }
            case "align":
                if let alignment = (value as? String).flatMap(ParagraphAlignment.init(rawValue:)) { state.setAlignment(alignment, in: &presentation) }
            case "list":
                let choice: EditorState.ListStyleChoice = switch value as? String {
                case "bullets": .bullets
                case "numbers": .numbers
                default: .none
                }
                state.setListStyle(choice, in: &presentation)
            case "indent":
                state.changeIndent(by: value as? Int ?? 1, in: &presentation)
            case "lineSpacing":
                if let multiple = value as? Double { state.setLineSpacing(multiple, in: &presentation) }
            case "anchor":
                guard let anchor = (value as? String).flatMap(BodyProperties.Anchor.init(rawValue:)) else { continue }
                state.setAnchor(anchor, in: &presentation)
            default:
                continue
            }
        }
    }

    private static func change(_ chart: inout Chart, _ set: [String: Any]) {
        if set.keys.contains("title") {
            let title = set["title"] as? String
            chart.title = title?.isEmpty == false ? title : nil
        }
        if let legend = set["legend"] as? String {
            chart.hasLegend = legend != "none"
            if legend != "none" { chart.legendPosition = legend }
        }
        if let gridlines = set["gridlines"] as? Bool { chart.showsGridlines = gridlines }
        if let labels = set["labels"] as? Bool { chart.showsValueLabels = labels }
        if let grouping = (set["grouping"] as? String).flatMap(Chart.Grouping.init(rawValue:)) {
            for plot in chart.plots.indices where chart.plots[plot].kind.hasAxes { chart.plots[plot].grouping = grouping }
        }
        if let categories = set["categories"] as? [String] { chart.categories = categories }
        if let series = set["series"] as? [[String: Any]] {
            var all = chart.allSeries
            for (index, json) in series.enumerated() {
                if index >= all.count { chart.addSeries(); all = chart.allSeries }
                chart.updateSeries(at: index) { entry in
                    if let name = json["name"] as? String { entry.name = name }
                    if let values = json["values"] as? [Any] {
                        entry.values = values.map { ($0 as? Double) ?? ($0 as? String).flatMap(ChartValues.parse) }
                    }
                }
            }
            while chart.allSeries.count > series.count, chart.allSeries.count > 1 { chart.removeSeries(at: chart.allSeries.count - 1) }
        }
        // Every series has a value for every category.
        for plot in chart.plots.indices {
            for series in chart.plots[plot].series.indices {
                let count = chart.categories.count
                var values = chart.plots[plot].series[series].values
                if values.count < count { values += Array(repeating: nil, count: count - values.count) }
                if values.count > count { values = Array(values.prefix(count)) }
                chart.plots[plot].series[series].values = values
                // A bubble added is as big as the series' others are on average.
                if chart.plots[plot].kind == .bubble {
                    let sizes = chart.plots[plot].series[series].sizes
                    let known = sizes.compactMap(\.self)
                    let average = known.isEmpty ? 1 : known.reduce(0, +) / Double(known.count)
                    chart.plots[plot].series[series].sizes = (0..<count).map { sizes.indices.contains($0) ? sizes[$0] ?? average : average }
                }
            }
        }
    }

    // MARK: - Responses

    private func state() -> [String: Any] {
        var selection: [String: Any] = [
            "slide": editor.selectedSlideID?.uuidString as Any,
            "shapes": editor.selectedShapeIDs.map(\.uuidString),
            "groups": editor.openGroupIDs.map(\.uuidString),
        ]
        if let editing = editor.editingTextShapeID { selection["editing"] = editing.uuidString }
        if let cell = editor.selectedCell { selection["cell"] = ["r": cell.row, "c": cell.column, "editing": editor.isEditingCell] }
        return [
            "version": session.contentVersion,
            "edited": session.isEdited,
            "canUndo": session.canUndo,
            "canRedo": session.canRedo,
            "masterView": presentation.isInMasterView,
            "slides": presentation.slides.map { slide -> [String: Any] in
                var json: [String: Any] = ["id": slide.id.uuidString, "rev": session.revisions[slide.id] ?? 0]
                if slide.isHidden { json["hidden"] = true }
                // In master view: which it is, what it is called, and whether it can go.
                switch slide.role {
                case .slide: break
                case .master: json["role"] = "master"
                case .layout:
                    json["role"] = "layout"
                    json["name"] = slide.layoutName ?? ""
                    json["canDelete"] = editor.canDeleteLayout(slide.id, in: presentation)
                }
                return json
            },
            // In master view the slides, and so their sections, are set aside.
            "sections": (presentation.isInMasterView ? [] : presentation.sections).map { section -> [String: Any] in
                ["id": section.id, "name": section.name, "slides": section.slideIDs.map(\.uuidString)]
            },
            "sel": selection,
        ]
    }

    private func info() -> [String: Any] {
        let size = presentation.slideSize.points
        var fonts = Set<String>()
        for theme in Set(presentation.resources.masters.values.map(\.theme.minorFont) + presentation.resources.masters.values.map(\.theme.majorFont)) {
            fonts.insert(theme)
        }
        func collect(_ shapes: [SlideShape]) {
            for shape in shapes {
                for paragraph in shape.text?.paragraphs ?? [] {
                    for run in paragraph.runs { if let font = run.properties.latinFont, !font.hasPrefix("+") { fonts.insert(font) } }
                }
                switch shape.kind {
                case .group(let group): collect(group.children)
                case .diagram(let members): collect(members)
                default: break
                }
            }
        }
        for slide in presentation.slides { collect(slide.shapes) }
        let report = presentation.unsupportedFeatures
        return [
            "fileName": session.fileName,
            "format": session.format.rawValue,
            "saveFormats": session.saveFormats.map { format -> [String: Any] in
                ["key": format.rawValue, "extension": format.rawValue, "mime": format.mimeType, "fileName": session.fileName(for: format)]
            },
            "size": ["w": Double(size.width), "h": Double(size.height)],
            "sizePreset": SlideSizeConverter.Preset.matching(presentation.slideSize)?.rawValue as Any,
            "designs": PresentationTemplate.Design.allCases.map { ["name": $0.rawValue, "font": $0.font] },
            "layouts": presentation.resources.orderedLayouts.map { ["path": $0.path, "name": $0.name] },
            "loop": presentation.loopsSlideshow,
            "canEditTheme": editor.canEditTheme(in: presentation),
            "show": showSettingsJSON(presentation.showSettings),
            "customShows": presentation.customShows.map { show -> [String: Any] in
                [
                    "id": show.id, "name": show.name,
                    "slides": show.slideIDs.filter { presentation.index(of: $0) != nil }.map(\.uuidString),
                ]
            },
            "fonts": fonts.sorted(),
            "hasEmbeddedFonts": !presentation.resources.embeddedFonts.isEmpty,
            // The typefaces the slides ask for that the presentation doesn't carry,
            // for the page to say which this device draws in others.
            "typefaces": {
                let carried = Set(presentation.resources.embeddedFonts.typefaces.map { $0.lowercased() })
                return presentation.typefaces.filter { !carried.contains($0.lowercased()) }.sorted()
            }(),
            "unsupported": UnsupportedFeatureReport.Feature.allCases.filter(report.features.contains).map(\.message),
            "omissions": UnsupportedFeatureReport.Omission.allCases.filter(report.omissions.contains).map(\.message),
            "keynote": presentation.keynoteSource != nil,
            "canEditMasters": presentation.canEditMasters,
            "outline": presentation.slides.enumerated().map { index, slide -> [String: Any] in
                [
                    "id": slide.id.uuidString, "title": slide.title ?? "", "notes": slide.notes, "number": index + 1,
                    "layout": slide.layoutPath, "comments": slide.comments.count,
                ]
            },
            "choices": choices(),
        ]
    }

    /// The menus' and inspector's choices, labelled as the Apple apps label them.
    private func choices() -> [String: Any] {
        func effects(_ category: ShapeAnimation.Category) -> [[String: Any]] {
            ShapeAnimation.Effect.choices(for: category).map { effect in
                ["name": Self.effectName(effect), "label": effect.label(in: category), "directional": effect.direction != nil]
            }
        }
        return [
            "shapes": [["preset": "dazzleCamera", "label": String(localized: "Play.Camera")]] + ShapeChoice.all.map { ["preset": $0.preset, "label": $0.label] },
            "shadows": FormatChoices.shadows.map { ["id": $0.id, "label": $0.label] },
            "reflections": FormatChoices.reflections.map { ["id": $0.id, "label": $0.label] },
            "glowSizes": FormatChoices.glowSizes,
            "softEdgeSizes": FormatChoices.softEdgeSizes,
            "innerShadows": FormatChoices.innerShadows.map { ["id": $0.id, "label": $0.label] },
            "bevels": FormatChoices.bevels.map { ["id": $0.0, "label": $0.1] },
            "cameras": FormatChoices.cameras.map { ["id": $0.0, "label": $0.1] },
            "textWarps": FormatChoices.textWarps.map { ["id": $0.0, "label": $0.1] },
            "patterns": FormatChoices.patterns.map { ["id": $0.0, "label": $0.1] },
            "dashes": FormatChoices.dashes.map { ["id": $0.0, "label": $0.1] },
            "lineEnds": FormatChoices.lineEnds.map { ["id": $0.0, "label": $0.1] },
            "charts": Chart.Kind.insertable.map { ["kind": $0.rawValue, "label": $0.label] },
            "sizes": SlideSizeConverter.Preset.allCases.map { ["id": $0.rawValue, "label": $0.label] },
            "transitions": TransitionChoice.all.map {
                ["id": $0.id, "label": $0.label, "directional": $0.hasDirection, "directions": $0.availableDirections.map(\.rawValue)]
            },
            "transitionDirections": TransitionChoice.directions.map { ["id": $0.rawValue, "label": $0.label] },
            "dateFormats": DateField.allCases.map { ["id": $0.rawValue, "label": $0.string(for: Date(), locale: Locale(identifier: PortableStrings.localeIdentifier))] },
            "animations": [
                ["category": "path", "label": ShapeAnimation.Category.motionPath.label, "effects": effects(.motionPath)],
                ["category": "entr", "label": ShapeAnimation.Category.entrance.label, "effects": effects(.entrance)],
                ["category": "emph", "label": ShapeAnimation.Category.emphasis.label, "effects": effects(.emphasis)],
                ["category": "exit", "label": ShapeAnimation.Category.exit.label, "effects": effects(.exit)],
            ],
            "triggers": ShapeAnimation.Trigger.allCases.map { trigger -> [String: Any] in
                let id = switch trigger {
                case .onClick: "onClick"
                case .withPrevious: "withPrevious"
                case .afterPrevious: "afterPrevious"
                }
                return ["id": id, "label": trigger.label]
            },
            "directions": ShapeAnimation.Direction.edges.map { ["id": $0.rawValue, "label": $0.label] },
            "flightDirections": ShapeAnimation.Direction.allCases.map { ["id": $0.rawValue, "label": $0.label] },
            "groupings": Chart.Grouping.allCases.map { ["id": $0.rawValue, "label": Self.groupingLabel($0)] },
        ]
    }

    private static func groupingLabel(_ grouping: Chart.Grouping) -> String {
        switch grouping {
        case .standard: String(localized: "Chart.Grouping.Standard")
        case .stacked: String(localized: "Chart.Grouping.Stacked")
        case .percentStacked: String(localized: "Chart.Grouping.Percent")
        }
    }

    private static func effectName(_ effect: ShapeAnimation.Effect) -> String {
        switch effect {
        case .appear: "appear"
        case .fade: "fade"
        case .fly: "fly"
        case .wipe: "wipe"
        case .twirl: "twirl"
        case .compress: "compress"
        case .pop: "pop"
        case .flip: "flip"
        case .zoom: "zoom"
        case .float: "float"
        case .bounce: "bounce"
        case .blink: "blink"
        case .pulse: "pulse"
        case .spin: "spin"
        case .growShrink: "growShrink"
        case .transparency: "transparency"
        case .teeter: "teeter"
        case .shake: "shake"
        case .swing: "swing"
        case .path: "path"
        case .filter: "filter"
        case .preset: "preset"
        }
    }

    /// The look where formatting applies, for the toolbar and inspector.
    private func look() -> [String: Any] {
        guard editor.selectedShape(in: presentation) != nil else { return [:] }
        let run = editor.effectiveRunProperties(in: presentation)
        let paragraph = editor.effectiveParagraphProperties(in: presentation)
        var json: [String: Any] = [
            "size": Double(run.size ?? 1_800) / 100,
            "bold": run.isBold ?? false, "italic": run.isItalic ?? false,
            "underline": run.isUnderlined ?? false, "strike": run.isStruckThrough ?? false,
            "baseline": run.baseline ?? 0,
            "align": paragraph.effectiveAlignment.rawValue,
        ]
        json["equation"] = editor.selectedEquation(in: presentation)?.editingText
        json["list"] = switch editor.listStyle(in: presentation) {
        case .bullets: "bullets"
        case .numbers: "numbers"
        case .none: "none"
        }
        if let slide = editor.selectedSlide(in: presentation) {
            let style = SlideStyleContext(presentation: presentation, slide: slide)
            json["font"] = style.typeface(run.latinFont) ?? style.theme.minorFont
            json["color"] = inspectorColor(run.color.map { style.color($0) } ?? style.color(.scheme("tx1")))
            if case .scheme(let name)? = run.color?.base, run.color?.transforms.isEmpty == true { json["scheme"] = name }
            if let highlight = run.highlight?.color {
                json["highlight"] = inspectorColor(style.color(highlight))
                if case .scheme(let name) = highlight.base, highlight.transforms.isEmpty { json["highlightScheme"] = name }
            }
        }
        if case .percent(let value)? = paragraph.lineSpacing { json["lineSpacing"] = value }
        if let shape = editor.selectedShape(in: presentation), let slide = editor.selectedSlide(in: presentation) {
            let style = SlideStyleContext(presentation: presentation, slide: slide)
            json["anchor"] = (style.bodyProperties(for: shape, sources: style.sources(for: shape)).anchor ?? .top).rawValue
        }
        return json
    }

    /// Everything the inspector shows about the selection and the slide.
    private func inspection() -> [String: Any] {
        guard let slide = editor.selectedSlide(in: presentation) else { return [:] }
        let style = SlideStyleContext(presentation: presentation, slide: slide)
        var json: [String: Any] = [:]

        // The slide
        let background = style.background(of: slide)
        json["slide"] = [
            "id": slide.id.uuidString, "layout": slide.layoutPath, "hidden": slide.isHidden,
            "background": fillJSON(slide.background.flatMap { if case .fill(let fill) = $0 { fill } else { nil } }, resolved: background.fill, style: style, placeholder: background.placeholderColor),
            "advanceAfter": slide.autoAdvanceAfter as Any, "onClick": slide.advancesOnClick, "canEdit": slide.canEditShapes,
            "notes": slide.notes, "transition": transitionJSON(of: slide) as Any,
        ]
        let headerFooter = editor.headerFooter(in: presentation)
        json["headerFooter"] = [
            "date": headerFooter.showsDate, "updates": headerFooter.updatesDate, "dateFormat": headerFooter.dateFormat.rawValue,
            "fixedDate": headerFooter.fixedDate, "number": headerFooter.showsSlideNumber, "footer": headerFooter.showsFooter,
            "footerText": headerFooter.footer,
        ]
        // The theme itself, for Theme Colors & Fonts.
        let theme = editor.theme(in: presentation)
        json["themeSettings"] = [
            "canEdit": editor.canEditTheme(in: presentation),
            "colors": ThemeColorSlot.all.map { slot, key in
                ["slot": slot, "label": ThemeColorSlot.label(key), "color": inspectorColor(RGBAColor(hex: theme.colors[slot] ?? 0))]
            },
            "heading": theme.majorFont, "body": theme.minorFont,
        ] as [String: Any]
        // The theme's colours, offered first and written as theme references, as the Apple apps do.
        json["theme"] = [
            ("tx1", "Color.Theme.Text"), ("bg1", "Color.Theme.Background"), ("tx2", "Color.Theme.Text2"), ("bg2", "Color.Theme.Background2"),
            ("accent1", "Color.Theme.Accent1"), ("accent2", "Color.Theme.Accent2"), ("accent3", "Color.Theme.Accent3"),
            ("accent4", "Color.Theme.Accent4"), ("accent5", "Color.Theme.Accent5"), ("accent6", "Color.Theme.Accent6"),
        ].map { slot, key in ["slot": slot, "label": String(localized: String.LocalizationValue(key)), "color": inspectorColor(style.color(.scheme(slot)))] }
        json["comments"] = slide.comments.map(commentJSON)
        let animationTargets = slide.animationTargets
        let choices = animationTargets.map { ["id": String($0.shapeID), "name": $0.name + " #"+String($0.shapeID)] }
        json["animations"] = slide.editableAnimations.map { animation -> [String: Any] in
            let shape = animationTargets.first { $0.shapeID == animation.shapeID }
            let trigger = switch animation.trigger {
            case .onClick: "onClick"
            case .withPrevious: "withPrevious"
            case .afterPrevious: "afterPrevious"
            }
            var nodes: [MotionPath.Node] = []
            var align = false
            if case .path(let path) = animation.effect, let shape {
                align = path.alignsToPath
                nodes = path.nodes(frame: shape.frame.points, size: presentation.slideSize.points)
            }
            let points = nodes.map { [Double($0.point.x), Double($0.point.y)] }
            let commands = nodes.map { $0.kind + ($0.closes ? "Z" : "") }
            return [
                "action": animation.actionAmount.map { amount in
                    ["amount": amount, "unit": animation.actionUnit, "label": animation.actionLabel,
                     "min": animation.actionRange.lowerBound, "max": animation.actionRange.upperBound] as [String: Any]
                } as Any,
                "points": points, "pointKinds": commands, "alignToPath": align,
                "tableBuildLabels": animation.canSplitTable(shape) ? ShapeAnimation.tableLabels : [],
                "delivery": String(animation.deliveryIndex), "deliveryLabels": ShapeAnimation.deliveryLabels,
                "canDeliver": animation.effect == .appear && shape?.text != nil,
                "cycle": animation.cycleIndex.map(String.init) as Any, "cycleLabels": ShapeAnimation.cycleLabels,
                "curve": animation.curveIndex.map(String.init) as Any, "curveLabels": ShapeAnimation.curveLabels,
                "clickTarget": animation.clickShapeID.map(String.init) ?? "",
                "targets": choices,
                "id": animation.id.uuidString, "shape": shape?.id.uuidString as Any, "target": animation.targetLabel(shape: shape),
                "category": animation.category.presetClass, "categoryLabel": animation.category.label,
                "effect": Self.effectName(animation.effect), "effectLabel": animation.effect.label(in: animation.category),
                "direction": animation.effect.direction?.rawValue as Any, "trigger": trigger,
                "duration": animation.duration, "delay": animation.delay, "editable": animation.effect.isMadeByDazzle,
                "tap": slide.animationTimeline.tapNumber(of: animation.id) as Any,
            ]
        }

        // The selected shapes
        let shapes = editor.selectedShapes(in: presentation)
        guard let shape = shapes.last else { return json }
        let sources = style.sources(for: shape)
        let frame = shape.frame.points
        var shapeJSON: [String: Any] = [
            "id": shape.id.uuidString, "name": shape.name, "count": shapes.count,
            "x": Double(frame.minX), "y": Double(frame.minY), "w": Double(frame.width), "h": Double(frame.height),
            "rot": shape.rotation, "canRotate": shape.canRotate, "editable": shape.isEditable,
            "altText": shape.altText ?? "", "canGroup": editor.canGroupSelection,
            "placeholder": shape.placeholder?.type as Any,
        ]
        shapeJSON["kind"] = switch shape.kind {
        case .shape: "shape"
        case .connector: "connector"
        case .picture(let picture): picture.media == nil ? "picture" : "media"
        case .group: "group"
        case .table: "table"
        case .chart(let chart): chart == nil ? "other" : "chart"
        case .diagram: "diagram"
        case .unsupported: "other"
        }
        if case .shape = shape.kind {
            let resolved = style.fill(for: shape, sources: sources)
            shapeJSON["fill"] = fillJSON(shape.fill, resolved: resolved?.fill, style: style, placeholder: resolved?.placeholderColor)
            shapeJSON["hasText"] = true
        }
        if [.shape, .connector].contains(shape.kind) || shape.isPicture {
            let resolved = style.line(for: shape, sources: sources)
            var line: [String: Any] = ["width": EMU.points(resolved?.line.width ?? 9_525)]
            if case .solid(let color)? = resolved?.line.fill {
                line["kind"] = "solid"
                line["color"] = inspectorColor(style.color(color, placeholder: resolved?.placeholderColor))
            } else {
                line["kind"] = "none"
            }
            line["dash"] = resolved?.line.dash ?? "solid"
            line["head"] = resolved?.line.head ?? "none"
            line["tail"] = resolved?.line.tail ?? "none"
            shapeJSON["line"] = line
            shapeJSON["shadow"] = FormatChoices.shadows.first { $0.shadow == shape.shadow }?.id ?? (shape.shadow == nil ? "none" : "custom")
            shapeJSON["reflection"] = FormatChoices.reflections.first { $0.reflection == shape.reflection }?.id ?? (shape.reflection == nil ? "none" : "custom")
            shapeJSON["glow"] = shape.effects.glow.map { EMU.points($0.radius) } ?? 0
            if let glow = shape.effects.glow {
                var color = glow.color
                color.transforms.removeAll { $0.name == "alpha" }
                shapeJSON["glowColor"] = inspectorColor(style.color(color))
            }
            shapeJSON["softEdge"] = shape.effects.softEdge.map(EMU.points) ?? 0
            shapeJSON["innerShadow"] = FormatChoices.innerShadows.first { $0.shadow == shape.effects.innerShadow }?.id
                ?? (shape.effects.innerShadow == nil ? "none" : "custom")
            if shape.kind == .shape || shape.isPicture {
                shapeJSON["bevel"] = shape.shape3D?.topBevel?.preset ?? "none"
                shapeJSON["depth"] = EMU.points(shape.shape3D?.extrusionHeight ?? 0)
                shapeJSON["camera"] = shape.scene3D?.camera ?? "orthographicFront"
            }
            if shape.kind == .shape, let text = shape.text {
                shapeJSON["warp"] = text.properties.warp?.preset ?? "textNoShape"
            }
        }
        if let link = shape.link { shapeJSON["link"] = WebRenderer.link(link, tooltip: shape.linkTooltip) as Any }
        if case .picture(let picture) = shape.kind {
            shapeJSON["crop"] = [picture.cropLeft, picture.cropTop, picture.cropRight, picture.cropBottom]
            let image = SlideShape.Picture.imageRect(frame: frame, picture: picture)
            shapeJSON["image"] = ["x": Double(image.minX), "y": Double(image.minY), "w": Double(image.width), "h": Double(image.height)]
            if let media = picture.media {
                shapeJSON["media"] = [
                    "kind": media.kind == .video ? "video" : "audio", "path": media.path as Any,
                    "trimStart": media.trimStart, "trimEnd": media.trimEnd, "fadeIn": media.fadeIn, "fadeOut": media.fadeOut,
                    "volume": media.volume, "muted": media.isMuted, "loops": media.loops, "rewinds": media.rewinds,
                    "fullScreen": media.playsFullScreen, "acrossSlides": media.playsAcrossSlides, "hidesWhenStopped": media.hidesWhenNotPlaying,
                ]
            }
        }
        if case .table(let table) = shape.kind {
            var tableJSON: [String: Any] = [
                "rows": table.rows.count, "columns": table.columnCount, "options": Dictionary(uniqueKeysWithValues: SlideTable.StyleOption.allCases.map { ($0.rawValue, table[$0]) }),
            ]
            if let position = editor.selectedCell, let cell = table.cell(at: position) {
                tableJSON["cell"] = ["r": position.row, "c": position.column, "fill": fillJSON(cell.fill, resolved: cell.fill, style: style, placeholder: nil)]
            }
            shapeJSON["table"] = tableJSON
        }
        if case .chart(let chart?) = shape.kind {
            shapeJSON["chart"] = [
                "kind": chart.kind.rawValue, "title": chart.title ?? "", "legend": chart.hasLegend ? chart.legendPosition : "none",
                "gridlines": chart.showsGridlines, "labels": chart.showsValueLabels,
                "grouping": chart.plots.first?.grouping.rawValue ?? "standard", "hasAxes": chart.kind.hasAxes,
                "hasGrouping": chart.kind.hasGrouping, "kinds": chart.kind.choices.map { ["kind": $0.rawValue, "label": $0.label] },
                "categories": chart.categories,
                "series": chart.allSeries.map { ["name": $0.name, "values": $0.values.map { $0.map(ChartValues.format) ?? "" }] },
            ]
        }
        json["shape"] = shapeJSON
        json["text"] = look()
        return json
    }

    private func fillJSON(_ own: Fill?, resolved: Fill?, style: SlideStyleContext, placeholder: RGBAColor?) -> [String: Any] {
        var json: [String: Any] = ["own": own != nil]
        switch resolved ?? .none {
        case .none, .group:
            json["kind"] = "none"
        case .solid(let color):
            json["kind"] = "solid"
            json["color"] = inspectorColor(style.color(color, placeholder: placeholder))
        case .gradient(let gradient):
            json["kind"] = "gradient"
            json["start"] = gradient.stops.first.map { inspectorColor(style.color($0.color, placeholder: placeholder)) } ?? "#ffffff"
            json["end"] = gradient.stops.last.map { inspectorColor(style.color($0.color, placeholder: placeholder)) } ?? "#000000"
            json["angle"] = gradient.angle
            json["path"] = gradient.path?.rawValue ?? "linear"
            json["focus"] = [gradient.fillToRect.left, gradient.fillToRect.top, gradient.fillToRect.right, gradient.fillToRect.bottom]
            json["tile"] = [gradient.tileRect.left, gradient.tileRect.top, gradient.tileRect.right, gradient.tileRect.bottom]
            json["scaled"] = gradient.isScaled
        case .pattern(let pattern):
            // Its foreground is its colour, carried over to a solid fill.
            json["kind"] = "pattern"
            json["preset"] = pattern.preset
            json["color"] = inspectorColor(style.color(pattern.foreground, placeholder: placeholder))
            json["background"] = inspectorColor(style.color(pattern.background, placeholder: placeholder))
        case .picture:
            json["kind"] = "picture"
        case .tiledPicture:
            json["kind"] = "picture"
            json["tiled"] = true
        }
        return json
    }

    private func commentJSON(_ comment: SlideComment) -> [String: Any] {
        [
            "id": comment.id, "author": comment.author, "initials": comment.initials, "text": comment.text,
            "date": comment.date.map { $0.timeIntervalSince1970 * 1000 } as Any, "resolved": comment.isResolved,
            "x": comment.position.map { Double($0.x) } as Any, "y": comment.position.map { Double($0.y) } as Any,
            "replies": comment.replies.map(commentJSON),
        ]
    }

    /// The sound a slide's transition starts (`path`, `loop`) or stops (`stop`).
    private func transitionSoundJSON(of slide: Slide) -> [String: Any]? {
        guard let sound = slide.transitionSound else { return nil }
        if sound.stopsSound { return ["stop": true] }
        guard let path = slide.transitionSoundPath else { return nil }
        return ["path": path, "loop": sound.loops]
    }

    /// A transition as keyframes for each of its layers, back to front: a
    /// moment every thirtieth of a second, in slide points.
    private func transitionJSON(_ transition: SlideTransition, size: CGSize) -> [String: Any] {
        let count = min(max(Int((transition.duration * 30).rounded(.up)), 2), 120)
        let frames = (0...count).map { transition.frame(progress: Double($0) / Double(count), size: size) }
        func n(_ value: CGFloat) -> String {
            let rounded = (Double(value) * 1_000).rounded() / 1_000
            return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
        }
        let layers = frames[0].layers.indices.map { index -> [String: Any] in
            [
                "content": frames[0].layers[index].content.rawValue,
                "keyframes": frames.enumerated().map { offset, frame -> [String: Any] in
                    let layer = frame.layers[index]
                    let t = layer.transform
                    var key: [String: Any] = [
                        "offset": Double(offset) / Double(count),
                        "opacity": layer.opacity,
                        "transform": "matrix(\(n(t.a)), \(n(t.b)), \(n(t.c)), \(n(t.d)), \(n(t.tx)), \(n(t.ty)))",
                        "clipPath": layer.clip.map { $0.isEmpty ? "polygon(0 0, 0 0, 0 0)" : "path(evenodd, \"\($0.svgData)\")" } ?? "none",
                    ]
                    if let projection = layer.projection { key["projection"] = projection.map { Double($0) } }
                    return key
                },
            ]
        }
        return ["duration": transition.duration, "layers": layers]
    }

    /// A Morph's shared shapes, back to front: each pair's two shapes, and
    /// keyframes placing both (a transform of the slide, in slide points)
    /// with how far the first has dissolved into the second.
    private func morphJSON(_ morph: SlideMorph, duration: Double) -> [[String: Any]] {
        let count = min(max(Int((duration * 30).rounded(.up)), 2), 120)
        func n(_ value: CGFloat) -> String {
            let rounded = (Double(value) * 10_000).rounded() / 10_000
            return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
        }
        func css(_ t: CGAffineTransform) -> String {
            "matrix(\(n(t.a)), \(n(t.b)), \(n(t.c)), \(n(t.d)), \(n(t.tx)), \(n(t.ty)))"
        }
        return morph.pairs.map { pair in
            [
                "textMatches": pair.matches.map {
                    [$0.from.paragraph, $0.from.start, $0.from.length, $0.to.paragraph, $0.to.start, $0.to.length]
                },
                "from": pair.outgoing.id.uuidString,
                "to": pair.incoming.id.uuidString,
                "keyframes": (0...count).map { index -> [String: Any] in
                    let offset = Double(index) / Double(count)
                    let placement = morph.placement(of: pair, progress: offset)
                    return ["offset": offset, "from": css(placement.outgoing), "to": css(placement.incoming), "mix": placement.mix]
                },
            ]
        }
    }

    @discardableResult
    private static func includeButtonTargets(in slide: inout Slide) -> [Int: Bool] {
        let targets = slide.buttonTargets
        if !targets.isEmpty {
            for i in slide.shapes.indices where targets[slide.shapes[i].shapeID] == false {
                slide.shapes[i].isHidden = false
            }
        }
        return targets
    }

    private func frameJSON(_ frame: AnimationFrame, slide: Slide) -> [String: Any] {
        let style = SlideStyleContext(presentation: presentation, slide: slide)
        let ids = Dictionary(slide.animationTargets.map { ($0.shapeID, $0) }) { first, _ in first }
        func appearance(_ appearance: AnimatedAppearance, shape: SlideShape?, size: CGSize? = nil) -> [String: Any] {
            var json: [String: Any] = [:]
            if let hidden = appearance.hiddenText {
                json["hideStart"] = hidden.lowerBound
                json["hideEnd"] = hidden.upperBound
            }
            if appearance.opacity != 1 { json["o"] = appearance.opacity }
            if appearance.offset != .zero { json["dx"] = Double(appearance.offset.width); json["dy"] = Double(appearance.offset.height) }
            if appearance.scale != 1 { json["s"] = appearance.scale }
            if appearance.axisScale != CGSize(width: 1, height: 1) {
                json["sx"] = Double(appearance.axisScale.width)
                json["sy"] = Double(appearance.axisScale.height)
            }
            if appearance.rotation != 0 { json["r"] = appearance.rotation }
            if let reveal = appearance.reveal {
                let edge = switch reveal.edge {
                case .top, .topLeft, .topRight: "t"
                case .bottom, .bottomLeft, .bottomRight: "b"
                case .left: "l"
                case .right: "r"
                }
                json["reveal"] = ["edge": edge, "f": reveal.fraction]
            }
            if let mask = appearance.mask, let shape {
                let frame = shape.frame.points
                json["mask"] = mask.filter.path(progress: mask.progress, frame: CGRect(origin: .zero, size: size ?? frame.size)).svgData
            }
            // Colour changes, worked out from what the shape is drawn in.
            for (target, changes) in appearance.colors where !changes.isEmpty {
                let base: RGBAColor
                switch target {
                case .fill:
                    let fill = shape.flatMap { style.fill(for: $0, sources: style.sources(for: $0)) }
                    if case .solid(let color)? = fill?.fill { base = style.color(color, placeholder: fill?.placeholderColor) } else { base = .black }
                case .stroke:
                    let line = shape.flatMap { style.line(for: $0, sources: style.sources(for: $0)) }
                    if case .solid(let color)? = line?.line.fill { base = style.color(color, placeholder: line?.placeholderColor) } else { base = .black }
                case .text:
                    let run = shape?.text?.paragraphs.first?.runs.first?.properties.color
                    base = run.map { style.color($0) } ?? style.color(.scheme("tx1"))
                }
                let color = changes.reduce(base) { base, change in change.color(base: base) { style.color($0) } }
                json[target.rawValue] = css(color)
            }
            return json
        }
        var shapes: [String: Any] = [:]
        for (shapeID, value) in frame.shapes {
            guard let shape = ids[shapeID] else { continue }
            shapes[shape.id.uuidString] = appearance(value, shape: shape)
        }
        var paragraphs: [String: Any] = [:]
        for (shapeID, values) in frame.paragraphs {
            guard let shape = ids[shapeID] else { continue }
            paragraphs[shape.id.uuidString] = Dictionary(uniqueKeysWithValues: values.map { (String($0.key), appearance($0.value, shape: shape)) })
        }
        var cells: [String: Any] = [:]
        for (shapeID, values) in frame.cells {
            guard let shape = ids[shapeID], case .table(let table) = shape.kind else { continue }
            var looks: [String: Any] = [:]
            for (position, look) in values {
                var size: CGSize?
                if look.mask != nil, let cell = table.cell(at: position) {
                    let widths = table.columnWidths.dropFirst(position.column).prefix(max(1, cell.columnSpan))
                    let rows = table.rows.dropFirst(position.row).prefix(max(1, cell.rowSpan))
                    size = CGSize(width: widths.reduce(0.0) { $0 + CGFloat($1) / 12700 },
                                  height: rows.reduce(0.0) { $0 + CGFloat($1.height) / 12700 })
                }
                looks["\(position.row):\(position.column)"] = appearance(look, shape: shape, size: size)
            }
            cells[shape.id.uuidString] = looks
        }
        return ["shapes": shapes, "paras": paragraphs, "cells": cells]
    }

    private static func mimeType(of data: Data, path: String) -> String {
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if data.starts(with: Array("GIF8".utf8)) { return "image/gif" }
        let ext = (path as NSString).pathExtension
        return MediaTypes.mimeType(forExtension: ext)
    }
}
