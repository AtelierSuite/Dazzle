import DazzleEngine
import Foundation

extension MCPTool {
    static let all: [MCPTool] = reading + files + slides + shapes

    // MARK: - Parameters

    private static let presentation = MCPParameter.string(
        "presentation", "The presentation's id from list_presentations, or its path in an allowed folder. Leave out for the one in front."
    )
    private static let slide = MCPParameter.integer("slide", "The slide's number, from 1.", required: true)
    private static let shape = MCPParameter.integer(
        "shape", "The shape's id from list_shapes.", minimum: 0, maximum: Int(UInt32.max), required: true
    )
    private static let placement: [MCPParameter] = [
        .number("x", "Left edge, in points from the slide's left."), .number("y", "Top edge, in points from the slide's top."),
        .number("width", "Width in points."), .number("height", "Height in points."),
    ]
    private static let colorHelp = "#RRGGBB, or a theme colour, which follows the design: accent1 to accent6, tx1, tx2, bg1 or bg2"
    private static let textFormat: [MCPParameter] = [
        .number("font_size", "Text size in points."), .bool("bold", "Whether the text is bold."),
        .bool("italic", "Whether the text is italic."), .string("text_color", "Text colour: \(colorHelp)."),
        .choice("alignment", "How the text lines up.", of: ["left", "center", "right", "justified"]),
        .choice("list", "Whether each line is a list item.", of: ["none", "bullets", "numbers"]),
    ]
    private static let look: [MCPParameter] = [
        .string("fill", "Fill colour: \(colorHelp), or none."), .string("outline", "Outline colour: \(colorHelp), or none."),
        .number("rotation", "Degrees clockwise."),
    ]
    private static let altText = MCPParameter.string("alt_text", "What it shows, for people using a screen reader.")
    private static let draft: [MCPParameter] = [
        .string("title", "The slide's title.", required: true),
        .array("points", "Its bullet points, one short line each.", of: ["type": "string"]),
        .string("notes", "What the presenter will say."),
    ]
    private static let cell: [MCPParameter] = [
        .integer("row", "Row, from 1.", required: true), .integer("column", "Column, from 1.", required: true),
        .string("text", "The cell's new text.", required: true),
    ]
    private static let chartData: [MCPParameter] = [
        .array("categories", "The label of each point.", of: ["type": "string"], required: true),
        .array("series", "The sets of values, each with one value per category, or null for a gap.",
               of: MCPParameter.object(series), required: true),
        .string("title", "The chart's title."),
    ]
    private static let series: [MCPParameter] = [
        .string("name", "The series' name.", required: true),
        .array("values", "Its values.", of: ["type": ["number", "null"]], required: true),
    ]

    // MARK: - Reading arguments

    private static func color(_ text: String) throws -> DrawingColor {
        if ["accent1", "accent2", "accent3", "accent4", "accent5", "accent6", "tx1", "tx2", "bg1", "bg2"].contains(text) {
            return .scheme(text)
        }
        let digits = text.hasPrefix("#") ? String(text.dropFirst()) : text
        guard digits.count == 6, digits.allSatisfy(\.isHexDigit), let value = UInt32(digits, radix: 16) else {
            throw MCPToolError("“\(text)” isn't a colour. Use \(colorHelp).")
        }
        return .rgb(value)
    }

    private static func fill(_ name: String, in arguments: MCPArguments) throws -> Fill? {
        guard let text = try arguments.string(name) else { return nil }
        return text == "none" ? Fill.none : .solid(try color(text))
    }

    private static func change(_ arguments: MCPArguments) throws -> DeckAutomation.ShapeChange {
        var change = DeckAutomation.ShapeChange()
        change.text = try arguments.string("text")
        change.placement = DeckAutomation.Placement(
            x: try arguments.number("x"), y: try arguments.number("y"),
            width: try arguments.number("width"), height: try arguments.number("height")
        )
        let measures = [change.placement.x, change.placement.y, change.placement.width, change.placement.height].compactMap(\.self)
        guard measures.allSatisfy({ abs($0) <= 10_000 }) else { throw MCPToolError("Positions and sizes must be within 10,000 points.") }
        change.rotation = try arguments.number("rotation")
        if let rotation = change.rotation, abs(rotation) > 360 { throw MCPToolError("“rotation” must be from -360 to 360.") }
        change.fill = try fill("fill", in: arguments)
        change.outline = try fill("outline", in: arguments)
        change.altText = try arguments.string("alt_text")
        change.format.size = try arguments.number("font_size")
        if let size = change.format.size, !(1...4000).contains(size) { throw MCPToolError("“font_size” must be from 1 to 4000.") }
        change.format.isBold = try arguments.bool("bold")
        change.format.isItalic = try arguments.bool("italic")
        change.format.color = try arguments.string("text_color").map(color)
        change.format.alignment = switch try arguments.string("alignment") {
        case "left": .left
        case "center": .center
        case "right": .right
        case "justified": .justified
        default: nil
        }
        change.format.list = switch try arguments.string("list") {
        case "none": EditorState.ListStyleChoice.none
        case "bullets": .bullets
        case "numbers": .numbers
        default: nil
        }
        return change
    }

    private static func chartSeries(_ arguments: MCPArguments) throws -> [DeckAutomation.ChartSeries] {
        try (arguments.objects("series", series) ?? []).map { item in
            DeckAutomation.ChartSeries(name: try item.requiredString("name"), values: try item.requiredArray("values", "a list of numbers") {
                $0 == .null ? .some(nil) : $0.number.map(Optional.some)
            })
        }
    }

    // MARK: - Reading

    private static let reading: [MCPTool] = [
        MCPTool("list_presentations", "List Presentations", """
        Lists the presentations open in Dazzle, frontmost first, then ones opened before and those in the folders the person \
        allowed. Also lists those folders, the only places files can be read from or written to by path.
        """, .reads, []) { _, workspace in
            let presentations = await workspace.presentations().map(\.json)
            return [.json(["presentations": .array(presentations), "folders": .array(await workspace.folders().map(JSONValue.string))])]
        },
        MCPTool("get_presentation_contents", "Get Presentation Contents", """
        Reads the text of a presentation's slides: titles, body text, tables, chart figures, picture descriptions and speaker notes.
        """, .reads, [
            presentation, .string("slides", "Which slides, such as \"4\" or \"2-5, 8\". Leave out for all of them."),
        ]) { arguments, workspace in
            let (item, deck) = try await workspace.read(arguments.string("presentation"))
            let numbers = try DeckAutomation.slideNumbers(arguments.string("slides"), in: deck)
            return [.text("\(item.name)\n\n" + DeckAutomation.contents(of: deck, slides: numbers))]
        },
        MCPTool("find_text", "Find Text", "Finds a word or phrase on slides and in speaker notes, with the slide number of each match.", .reads, [
            .string("text", "What to look for.", required: true), presentation, .bool("match_case", "Whether capitals must match."),
        ]) { arguments, workspace in
            let text = try arguments.requiredString("text")
            let (_, deck) = try await workspace.read(arguments.string("presentation"))
            let matches = DeckAutomation.find(text, in: deck, matchesCase: try arguments.bool("match_case") ?? false)
            return [.text(matches.isEmpty ? "No matches." : matches.joined(separator: "\n"))]
        },
        MCPTool("get_slide_image", "Get Slide Image", "Shows how a slide looks, as a picture.", .reads, [
            slide, presentation, .integer("width", "The picture's width in pixels, up to 2400. 1280 when left out.", minimum: 100),
        ]) { arguments, workspace in
            let (_, deck) = try await workspace.read(arguments.string("presentation"))
            let index = try DeckAutomation.index(ofSlide: arguments.requiredInteger("slide"), in: deck)
            let width = min(max(try arguments.integer("width") ?? 1280, 100), 2400)
            guard let data = SlideExporter.image(of: deck.slides[index], in: deck, width: width, format: .png) else {
                throw MCPToolError("Dazzle couldn't draw that slide.")
            }
            return [.image(data, type: "image/png")]
        },
        MCPTool("list_shapes", "List Shapes", """
        Lists everything on a slide, back to front, with each shape's id, kind, text and position. Shapes inside a group follow it.
        """, .reads, [slide, presentation]) { arguments, workspace in
            let number = try arguments.requiredInteger("slide")
            let (_, deck) = try await workspace.read(arguments.string("presentation"))
            let shapes = try DeckAutomation.shapes(onSlide: number, in: deck).map(describe)
            let size = deck.slideSize.points
            let layout = deck.layout(for: deck.slides[number - 1])?.name
            return [.json([
                "slide_width": .number(rounded(size.width)), "slide_height": .number(rounded(size.height)),
                "layout": layout.map(JSONValue.string) ?? .null, "shapes": .array(shapes),
            ])]
        },
        MCPTool("list_layouts", "List Layouts", "Lists the slide layouts a presentation has, for add_slide.", .reads, [presentation]) { arguments, workspace in
            let (_, deck) = try await workspace.read(arguments.string("presentation"))
            return [.json(.array(deck.resources.orderedLayouts.map { layout in
                let places = layout.shapes.compactMap(\.placeholder).filter { !$0.isFurniture }.map { JSONValue.string($0.type ?? "body") }
                return ["name": .string(layout.name), "placeholders": .array(places)]
            }))]
        },
    ]

    private static func rounded(_ value: Double) -> Double { (value * 10).rounded() / 10 }

    private static func describe(_ summary: DeckAutomation.ShapeSummary) -> JSONValue {
        let shape = summary.shape
        let frame = shape.frame.points
        var members: [String: JSONValue] = [
            "id": .integer(shape.shapeID), "name": .string(shape.name),
            "x": .number(rounded(frame.minX)), "y": .number(rounded(frame.minY)),
            "width": .number(rounded(frame.width)), "height": .number(rounded(frame.height)),
        ]
        members["kind"] = switch shape.kind {
        case .shape: shape.isTextBox ? "text_box" : "shape"
        case .connector: "line"
        case .picture(let picture): picture.media == nil ? "picture" : picture.media?.kind == .video ? "movie" : "audio"
        case .group: "group"
        case .table: "table"
        case .chart: "chart"
        case .diagram: "smartart"
        case .unsupported: "unsupported"
        }
        if let placeholder = shape.placeholder { members["placeholder"] = .string(placeholder.type ?? "body") }
        if let group = summary.group { members["group"] = .integer(group) }
        if shape.rotation != 0 { members["rotation"] = .number(rounded(shape.rotation)) }
        if shape.isHidden { members["hidden"] = true }
        if !shape.isEditable { members["editable"] = false }
        if let text = shape.text?.plainText, !text.isEmpty { members["text"] = .string(text) }
        if let alt = shape.altText, !alt.isEmpty { members["alt_text"] = .string(alt) }
        switch shape.kind {
        case .shape:
            if let preset = shape.geometry.presetName, preset != "rect" { members["preset"] = .string(preset) }
        case .table(let table):
            members["rows"] = .array(table.rows.map { row in .array(row.cells.map { .string($0.text?.plainText ?? "") }) })
        case .chart(let chart?):
            members["chart"] = [
                "kind": .string(chart.kind.rawValue), "title": chart.title.map(JSONValue.string) ?? .null,
                "categories": .array(chart.categories.map(JSONValue.string)),
                "series": .array(chart.allSeries.map { series in
                    ["name": .string(series.name), "values": .array(series.values.map { $0.map(JSONValue.number) ?? .null })]
                }),
            ]
        default: break
        }
        return .object(members)
    }

    // MARK: - Files

    private static let files: [MCPTool] = [
        MCPTool("open_presentation", "Open Presentation", "Opens a presentation in a Dazzle window, for the person to see.", .reads, [
            .string("presentation", "The presentation's id from list_presentations, or its path in an allowed folder.", required: true),
        ]) { arguments, workspace in
            [.json(try await workspace.open(arguments.requiredString("presentation")).json)]
        },
        MCPTool("create_presentation", "Create Presentation", """
        Makes a new PowerPoint presentation: a title slide, then one slide per entry in slides. Never replaces a file; a name \
        already taken gets a number. Returns the id to use for further changes.
        """, .adds, [
            .string("title", "The presentation's title, also its file name.", required: true),
            .string("subtitle", "The line under the title."),
            .array("slides", "The slides after the title slide, in order.", of: MCPParameter.object(draft)),
            .choice("design", "The colours and fonts. Dazzle when left out: plain, on white.",
                    of: PresentationTemplate.Design.allCases.map(\.rawValue)),
            .string("folder", "An allowed folder to save in. Dazzle's own folder when left out."),
            .bool("open", "Whether to open it in Dazzle. True when left out."),
        ]) { arguments, workspace in
            let title = try arguments.requiredString("title")
            let drafts = try (arguments.objects("slides", draft) ?? []).map { item in
                (title: try item.requiredString("title"), points: try item.array("points", "a list of text", \.string) ?? [],
                 notes: try item.string("notes") ?? "")
            }
            let design = try arguments.string("design").flatMap(PresentationTemplate.Design.init(rawValue:))
            let deck = try DeckAutomation.presentation(
                title: title, subtitle: arguments.string("subtitle"), slides: drafts, from: design?.make(standard: false) ?? .blank
            )
            let created = try await workspace.create(
                deck, named: title, folder: arguments.string("folder"), opens: arguments.bool("open") ?? true
            )
            return [.json(created.json)]
        },
        MCPTool("save_presentation", "Save Presentation", "Saves a presentation open in Dazzle to its file.", .changes, [presentation]) { arguments, workspace in
            [.json(try await workspace.save(arguments.string("presentation")).json)]
        },
        MCPTool("export_presentation", "Export Presentation", "Writes a copy of a presentation, as PDF or PowerPoint, into an allowed folder.", .changes, [
            .string("path", "Where to write it, in an allowed folder, ending in .pdf or .pptx.", required: true), presentation,
            .bool("replace", "Whether to replace a file already there. False when left out."),
        ]) { arguments, workspace in
            let path = try arguments.requiredString("path")
            let (item, deck) = try await workspace.read(arguments.string("presentation"))
            let data: Data
            switch (path as NSString).pathExtension.lowercased() {
            case "pdf":
                data = SlideExporter.pdf(of: deck.visibleSlideIndices.map { deck.slides[$0] }, in: deck, title: item.name)
            case "pptx":
                data = try PPTXWriter.data(from: deck)
            default:
                throw MCPToolError("The path must end in .pdf or .pptx.")
            }
            try await workspace.write(data, toFile: path, replacing: arguments.bool("replace") ?? false)
            return [.text("Exported \(item.name) to \(path).")]
        },
    ]

    // MARK: - Slides

    private static let slides: [MCPTool] = [
        MCPTool("add_slide", "Add Slide", "Adds a slide with a title, bullet points and speaker notes, on one of the presentation's own layouts.", .adds, [
            .string("title", "The slide's title."),
            .array("points", "Its bullet points, one short line each.", of: ["type": "string"]),
            .string("notes", "What the presenter will say."),
            .string("layout", "A layout's name from list_layouts. Chosen to suit the content when left out."),
            .integer("after", "The slide it follows, or 0 to put it first. Last when left out.", minimum: 0), presentation,
        ]) { arguments, workspace in
            let title = try arguments.string("title")
            let points = try arguments.array("points", "a list of text", \.string) ?? []
            let notes = try arguments.string("notes")
            let name = try arguments.string("layout")
            let after = try arguments.integer("after")
            let (_, number) = try await workspace.change(arguments.string("presentation")) { deck in
                let layout = name.flatMap { name in deck.resources.orderedLayouts.first { $0.name.caseInsensitiveCompare(name) == .orderedSame } }
                if let name, layout == nil { throw MCPToolError("There's no “\(name)” layout. Use list_layouts to see them.") }
                if let layout {
                    let places = layout.shapes.compactMap(\.placeholder).filter { !$0.isFurniture }
                    if title?.isEmpty == false, !places.contains(where: \.isTitle) {
                        throw MCPToolError("The “\(layout.name)” layout has no place for a title.")
                    }
                    if !points.isEmpty, !places.contains(where: { !$0.isTitle && $0.type != "pic" }) {
                        throw MCPToolError("The “\(layout.name)” layout has no place for points.")
                    }
                }
                return try DeckAutomation.addSlide(title: title, points: points, notes: notes, after: after, using: layout, in: &deck)
            }
            return [.text("Added slide \(number).")]
        },
        MCPTool("duplicate_slide", "Duplicate Slide", "Copies a slide, putting the copy right after it.", .adds, [slide, presentation]) { arguments, workspace in
            let slide = try arguments.requiredInteger("slide")
            let (_, number) = try await workspace.change(arguments.string("presentation")) {
                try DeckAutomation.duplicateSlide(slide, in: &$0)
            }
            return [.text("The copy is slide \(number).")]
        },
        MCPTool("move_slide", "Move Slide", "Moves a slide to another place. The slides between are renumbered.", .changes, [
            slide, .integer("to", "The number the slide should have.", required: true), presentation,
        ]) { arguments, workspace in
            let slide = try arguments.requiredInteger("slide")
            let position = try arguments.requiredInteger("to")
            _ = try await workspace.change(arguments.string("presentation")) {
                try DeckAutomation.moveSlide(slide, to: position, in: &$0)
            }
            return [.text("Slide \(slide) is now slide \(position).")]
        },
        MCPTool("delete_slide", "Delete Slide", "Deletes a slide. The slides after it are renumbered.", .changes, [slide, presentation]) { arguments, workspace in
            let slide = try arguments.requiredInteger("slide")
            _ = try await workspace.change(arguments.string("presentation")) { try DeckAutomation.deleteSlide(slide, in: &$0) }
            return [.text("Deleted slide \(slide).")]
        },
        MCPTool("set_slide_hidden", "Hide or Show Slide", "Leaves a slide out of the slideshow, or puts it back.", .changes, [
            slide, .bool("hidden", "Whether the slide is left out.", required: true), presentation,
        ]) { arguments, workspace in
            let slide = try arguments.requiredInteger("slide")
            let hidden = try arguments.requiredBool("hidden")
            _ = try await workspace.change(arguments.string("presentation")) {
                try DeckAutomation.setHidden(hidden, slide: slide, in: &$0)
            }
            return [.text(hidden ? "Slide \(slide) is hidden." : "Slide \(slide) is shown.")]
        },
        MCPTool("set_speaker_notes", "Set Speaker Notes", "Writes a slide's speaker notes, replacing any there.", .changes, [
            slide, .string("notes", "The notes. Empty to clear them.", required: true), presentation,
        ]) { arguments, workspace in
            let slide = try arguments.requiredInteger("slide")
            let notes = try arguments.requiredString("notes")
            _ = try await workspace.change(arguments.string("presentation")) {
                try DeckAutomation.setNotes(notes, ofSlide: slide, in: &$0)
            }
            return [.text("Set the notes of slide \(slide).")]
        },
        MCPTool("replace_text", "Replace Text", """
        Replaces a word or phrase everywhere it appears, on slides and in notes, keeping its formatting.
        """, .changes, [
            .string("text", "What to replace.", required: true), .string("replacement", "What to put in its place.", required: true),
            .bool("match_case", "Whether capitals must match."), presentation,
        ]) { arguments, workspace in
            let text = try arguments.requiredString("text")
            let replacement = try arguments.requiredString("replacement")
            let matchesCase = try arguments.bool("match_case") ?? false
            let (_, count) = try await workspace.change(arguments.string("presentation")) {
                try DeckAutomation.replace(text, with: replacement, matchesCase: matchesCase, in: &$0)
            }
            return [.text("Replaced \(count).")]
        },
    ]

    // MARK: - Shapes

    private static func added(_ id: Int, to slide: Int) -> [MCPContent] { [.text("Added shape \(id) to slide \(slide).")] }

    private static let shapes: [MCPTool] = [
        MCPTool("update_shape", "Update Shape", """
        Changes a shape's text, formatting, position, size or colours. Only what is given changes. Text replaces all of the \
        shape's text, one paragraph per line.
        """, .changes, [slide, shape, .string("text", "The shape's new text.")] + textFormat + placement + look + [altText, presentation]) { arguments, workspace in
            let slide = try arguments.requiredInteger("slide")
            let shape = try arguments.requiredInteger("shape")
            let change = try change(arguments)
            _ = try await workspace.change(arguments.string("presentation")) {
                try DeckAutomation.changeShape(shape, onSlide: slide, change, in: &$0)
            }
            return [.text("Changed shape \(shape) on slide \(slide).")]
        },
        MCPTool("delete_shape", "Delete Shape", "Deletes a shape from a slide.", .changes, [slide, shape, presentation]) { arguments, workspace in
            let slide = try arguments.requiredInteger("slide")
            let shape = try arguments.requiredInteger("shape")
            _ = try await workspace.change(arguments.string("presentation")) {
                try DeckAutomation.deleteShape(shape, onSlide: slide, in: &$0)
            }
            return [.text("Deleted shape \(shape) from slide \(slide).")]
        },
        MCPTool("add_text_box", "Add Text Box", "Adds a text box, which grows down to fit its text. In the middle of the slide unless placed.", .adds, [
            slide, .string("text", "The text, one paragraph per line.", required: true),
        ] + textFormat + placement + look + [presentation]) { arguments, workspace in
            let slide = try arguments.requiredInteger("slide")
            let change = try change(arguments)
            let (_, id) = try await workspace.change(arguments.string("presentation")) {
                try DeckAutomation.addTextBox(change, toSlide: slide, in: &$0)
            }
            return added(id, to: slide)
        },
        MCPTool("add_shape", "Add Shape", "Adds a shape or line, with text inside if given. In the middle of the slide unless placed.", .adds, [
            slide, .choice("preset", "Which shape.", of: ShapeChoice.all.map(\.preset), required: true), .string("text", "Text inside it."),
        ] + textFormat + placement + look + [altText, presentation]) { arguments, workspace in
            let slide = try arguments.requiredInteger("slide")
            let preset = try arguments.requiredString("preset")
            let change = try change(arguments)
            let (_, id) = try await workspace.change(arguments.string("presentation")) {
                try DeckAutomation.addShape(preset, change, toSlide: slide, in: &$0)
            }
            return added(id, to: slide)
        },
        MCPTool("add_picture", "Add Picture", """
        Adds a picture, from a file in an allowed folder or from its bytes. Given only a width or a height, it keeps its proportions.
        """, .adds, [
            slide, .string("path", "The picture file's path."), .string("data", "The picture file's bytes in Base64, instead of a path."),
        ] + placement + [altText, presentation]) { arguments, workspace in
            let slide = try arguments.requiredInteger("slide")
            let change = try change(arguments)
            let data: Data
            switch (try arguments.string("path"), try arguments.string("data")) {
            case (let path?, nil):
                data = try await workspace.contents(ofFile: path)
            case (nil, let text?):
                guard let bytes = Data(base64Encoded: text, options: .ignoreUnknownCharacters) else {
                    throw MCPToolError("“data” must be the picture's bytes in Base64.")
                }
                data = bytes
            default:
                throw MCPToolError("Give either “path” or “data”.")
            }
            let (_, id) = try await workspace.change(arguments.string("presentation")) {
                try DeckAutomation.addPicture(data, change, toSlide: slide, in: &$0)
            }
            return added(id, to: slide)
        },
        MCPTool("add_table", "Add Table", "Adds a table in the presentation's colours. The first row is its header.", .adds, [
            slide, .array("rows", "The rows, each a list of the cells' text.", of: ["type": "array", "items": ["type": "string"]], required: true),
        ] + placement + [altText, presentation]) { arguments, workspace in
            let slide = try arguments.requiredInteger("slide")
            let change = try change(arguments)
            let rows = try arguments.requiredArray("rows", "a list of rows, each a list of text") { row -> [String]? in
                guard let cells = row.array else { return nil }
                let texts = cells.compactMap(\.string)
                return texts.count == cells.count ? texts : nil
            }
            let (_, id) = try await workspace.change(arguments.string("presentation")) {
                try DeckAutomation.addTable(rows, change, toSlide: slide, in: &$0)
            }
            return added(id, to: slide)
        },
        MCPTool("set_table_cells", "Set Table Cells", "Changes the text of a table's cells, keeping their formatting.", .changes, [
            slide, shape, .array("cells", "The cells to change.", of: MCPParameter.object(cell), required: true), presentation,
        ]) { arguments, workspace in
            let slide = try arguments.requiredInteger("slide")
            let shape = try arguments.requiredInteger("shape")
            let cells = try (arguments.objects("cells", cell) ?? []).map {
                (row: try $0.requiredInteger("row"), column: try $0.requiredInteger("column"), text: try $0.requiredString("text"))
            }
            _ = try await workspace.change(arguments.string("presentation")) {
                try DeckAutomation.setCells(cells, ofTable: shape, onSlide: slide, in: &$0)
            }
            return [.text("Changed \(cells.count) cells.")]
        },
        MCPTool("add_chart", "Add Chart", "Adds a chart in the presentation's colours, with data that stays editable.", .adds, [
            slide, .choice("kind", "Which kind of chart.", of: DeckAutomation.chartKinds.map(\.rawValue), required: true),
        ] + chartData + placement + [altText, presentation]) { arguments, workspace in
            let slide = try arguments.requiredInteger("slide")
            let change = try change(arguments)
            guard let kind = Chart.Kind(rawValue: try arguments.requiredString("kind")) else { throw MCPToolError("Unknown kind of chart.") }
            let categories = try arguments.requiredArray("categories", "a list of text", \.string)
            let series = try chartSeries(arguments)
            let title = try arguments.string("title")
            let (_, id) = try await workspace.change(arguments.string("presentation")) {
                try DeckAutomation.addChart(kind, categories: categories, series: series, title: title, change, toSlide: slide, in: &$0)
            }
            return added(id, to: slide)
        },
        MCPTool("set_chart_data", "Set Chart Data", "Replaces the figures of a chart, keeping its kind and look.", .changes, [
            slide, shape,
        ] + chartData + [presentation]) { arguments, workspace in
            let slide = try arguments.requiredInteger("slide")
            let shape = try arguments.requiredInteger("shape")
            let categories = try arguments.requiredArray("categories", "a list of text", \.string)
            let series = try chartSeries(arguments)
            let title = try arguments.string("title")
            _ = try await workspace.change(arguments.string("presentation")) {
                try DeckAutomation.setChartData(shape, onSlide: slide, categories: categories, series: series, title: title, in: &$0)
            }
            return [.text("Changed the chart's data.")]
        },
    ]
}
