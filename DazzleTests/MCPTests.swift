@testable import Dazzle
@testable import DazzleEngine
import Foundation
import Testing

@MainActor
private final class Shelf {
    var deck: Presentation
    var files: [String: Data] = [:]
    var isReadOnly = false
    var unfinished = 0
    var whileFinishing: () -> Void = {}
    init(_ deck: Presentation) { self.deck = deck }
}

private struct TestWorkspace: MCPWorkspace {
    let shelf: Shelf
    private static let item = MCPPresentation(id: "deck", name: "Deck", isOpen: true, isFrontmost: true, currentSlide: 1)

    func folders() async -> [String] { ["/Allowed"] }
    func presentations() async -> [MCPPresentation] { [Self.item] }
    func read(_ id: String?) async throws -> (MCPPresentation, Presentation) { (Self.item, await shelf.deck) }
    func change<T: Sendable>(
        _ id: String?, _ change: @escaping @MainActor @Sendable (inout Presentation) throws -> T
    ) async throws -> (MCPPresentation, T) {
        (Self.item, try await MainActor.run {
            guard shelf.unfinished == 0 else { throw DeckHistory.StepUnfinished() }
            return try change(&shelf.deck)
        })
    }
    func create(_ presentation: Presentation, named name: String, folder: String?, opens: Bool) async throws -> MCPPresentation {
        await MainActor.run { shelf.deck = presentation }
        return MCPPresentation(id: name, name: name)
    }
    func open(_ id: String) async throws -> MCPPresentation { Self.item }
    func save(_ id: String?) async throws -> MCPPresentation { Self.item }
    @MainActor
    func letStepFinish() async throws {
        shelf.unfinished -= 1
        shelf.whileFinishing()
        await Task.yield()
    }
    func contents(ofFile path: String) async throws -> Data { await shelf.files[path] ?? Data() }
    func write(_ data: Data, toFile path: String, replacing: Bool) async throws { await MainActor.run { shelf.files[path] = data } }
}

@Suite("MCP server")
@MainActor
struct MCPTests {
    private let shelf: Shelf

    init() throws {
        shelf = Shelf(try DeckAutomation.presentation(title: "Quarterly Review", subtitle: "Finance", slides: [
            (title: "Revenue", points: ["Up 12%", "Japan grew fastest"], notes: "Start with the headline."),
        ]))
    }

    private static let pixel = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="

    private func call(_ tool: String, _ arguments: JSONValue = [:], isReadOnly: Bool = false) async -> (text: String, isError: Bool) {
        let result = await MCPTool.call(tool, arguments, isReadOnly: { isReadOnly }, in: TestWorkspace(shelf: shelf))
        guard case .text(let text) = result.content.first else { return ("", result.isError) }
        return (text, result.isError)
    }

    private func shapes(_ slide: Int) async throws -> [JSONValue] {
        try JSONValue(data: Data(await call("list_shapes", ["slide": .integer(slide)]).text.utf8))["shapes"]?.array ?? []
    }

    // MARK: - HTTP

    private static func read(_ text: String, by size: Int = .max) throws -> MCPHTTPRequest? {
        var reader = MCPHTTPReader()
        var rest = Data(text.utf8)[...]
        while !rest.isEmpty {
            if let request = try reader.append(Data(rest.prefix(size))) { return request }
            rest = rest.dropFirst(size)
        }
        return nil
    }

    private static let chunkedHead = "POST /mcp HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked\r\n\r\n"

    @Test("A request is read whole, however it is split up", arguments: [1, 2, 7, .max])
    func parsing(size: Int) throws {
        let sized = "POST /mcp?x=1 HTTP/1.1\r\nHost: localhost\r\nContent-Length: 5\r\n\r\nhello"
        let expected = MCPHTTPRequest(method: "POST", path: "/mcp", headers: [
            .init(name: "Host", value: "localhost"), .init(name: "Content-Length", value: "5"),
        ], body: Data("hello".utf8))
        #expect(try Self.read(sized, by: size) == expected)
        #expect(try Self.read(String(sized.dropLast()), by: size) == nil)
        let chunked = Self.chunkedHead + "3\r\nhel\r\n2;a=b\r\nlo\r\nA\r\n01\r\n\r\n4567\r\n0\r\nTrailer: x\r\n\r\n"
        #expect(try Self.read(chunked, by: size)?.body == Data("hello01\r\n\r\n4567".utf8))
        #expect(try Self.read(Self.chunkedHead + "3\r\nhel\r\n0\r\n", by: size) == nil)
        #expect(try Self.read("GET /mcp HTTP/1.0\r\n\r\n", by: size)?.body.isEmpty == true)
    }

    @Test("Broken, ambiguous and oversized requests are refused")
    func malformed() {
        let start = "POST /mcp HTTP/1.1\r\nHost: localhost\r\n"
        for (text, status) in [
            ("nonsense\r\n\r\n", 400), ("POST /mcp HTTP/1.1\r\n\r\n", 400), (start + "Host: other\r\n\r\n", 400),
            ("POST /mcp HTTP/1.1\r\nHost : localhost\r\n\r\n", 400), (start + "X: a\r\n b\r\n\r\n", 400),
            (start + "Content-Length: -1\r\n\r\n", 400), (start + "Content-Length: +1\r\n\r\na", 400),
            (start + "Content-Length: 3\r\nContent-Length: 3\r\n\r\nabc", 400),
            (start + "Content-Length: 3\r\nTransfer-Encoding: chunked\r\n\r\n", 400),
            (start + "Content-Length: 999999999999\r\n\r\n", 413), (start + "Transfer-Encoding: gzip, chunked\r\n\r\n", 501),
            (start + "X: " + String(repeating: "x", count: MCPHTTPReader.headerLimit), 431),
            (Self.chunkedHead + "\r\n", 400), (Self.chunkedHead + ";a=b\r\n", 400), (Self.chunkedHead + "１\r\n", 400),
            (Self.chunkedHead + String(repeating: "F", count: 40) + "\r\n", 413),
            (Self.chunkedHead + "zz\r\n", 400), (Self.chunkedHead + "-1\r\n", 400), (Self.chunkedHead + "3\r\nabcd\r\n", 400),
            (Self.chunkedHead + String(MCPHTTPReader.bodyLimit + 1, radix: 16) + "\r\n", 413),
            (Self.chunkedHead + "3\r\nabc\r\n" + String(MCPHTTPReader.bodyLimit - 2, radix: 16) + "\r\n", 413),
        ] {
            #expect(throws: MCPHTTPReader.Refusal(status: status), "\(text.prefix(120))") { try Self.read(text) }
        }
    }

    @Test("A line is held to the same length whether or not its end has arrived", arguments: [1000, .max])
    func longLines(size: Int) throws {
        let line = "1;" + String(repeating: "a", count: MCPHTTPReader.headerLimit - 2)
        #expect(try Self.read(Self.chunkedHead + line + "\r\nx\r\n0\r\n\r\n", by: size)?.body == Data("x".utf8))
        #expect(try Self.read(Self.chunkedHead + line + "\r") == nil)
        #expect(throws: MCPHTTPReader.Refusal(status: 431)) {
            try Self.read(Self.chunkedHead + line + "a\r\nx\r\n0\r\n\r\n", by: size)
        }
    }

    @Test("A large body arriving in small pieces is read in good time", .timeLimit(.minutes(1)))
    func largeBody() throws {
        let length = 32 * 1024 * 1024
        var reader = MCPHTTPReader()
        #expect(try reader.append(Data("POST /mcp HTTP/1.1\r\nHost: localhost\r\nContent-Length: \(length)\r\n\r\n".utf8)) == nil)
        let piece = Data(repeating: 7, count: 4096)
        var request: MCPHTTPRequest?
        for _ in 0..<(length / piece.count) { request = try reader.append(piece) }
        #expect(request?.body.count == length)
    }

    // MARK: - Calling

    @Test("Read-Only Mode leaves only the tools that read, and refuses the rest")
    func readOnly() async throws {
        let names = MCPTool.available(isReadOnly: true).map(\.name)
        #expect(names.contains("list_shapes") && !names.contains("delete_slide"))
        #expect(MCPTool.available(isReadOnly: false).count == MCPTool.all.count)
        for tool in MCPTool.all where !tool.isReadOnly {
            #expect(!names.contains(tool.name))
            let refused = await call(tool.name, ["slide": 2], isReadOnly: true)
            #expect(refused.isError && refused.text.contains("Read-Only Mode"), "\(tool.name)")
        }
        #expect(shelf.deck.slides.count == 2 && shelf.files.isEmpty)
        #expect(await !call("list_shapes", ["slide": 2], isReadOnly: true).isError)
    }

    @Test("Tool names are unique, and wrong arguments are explained")
    func arguments() async {
        #expect(Set(MCPTool.all.map(\.name)).count == MCPTool.all.count)
        #expect(await call("get_slide_image").text.contains("slide"))
        #expect(await call("delete_slide", ["slide": 2, "slied": 3]).text.contains("slied"))
        #expect(await call("delete_slide", ["slide": "two"]).isError)
        #expect(await call("add_shape", ["slide": 2, "preset": "blob"]).text.contains("ellipse"))
        #expect(await call("delete_slide", ["slide": 9]).isError)
        #expect(shelf.deck.slides.count == 2)
    }

    @Test("Numbers far out of range are refused, not crashed on")
    func extremes() async throws {
        let table = await call("add_table", ["slide": 2, "rows": [["A", "B"], ["1", "2"]]])
        let id = try #require(Int(table.text.split(separator: " ")[2]))
        let huge: [JSONValue] = [.integer(.max), .integer(.min), .number(1e300), .number(-1e300), 0]
        for value in huge {
            #expect(await call("delete_slide", ["slide": value]).isError)
            #expect(await call("move_slide", ["slide": 1, "to": value]).isError)
            #expect(await call("get_slide_image", ["slide": 1, "width": value]).isError)
            #expect(await call("set_table_cells", ["slide": 2, "shape": .integer(id), "cells": [["row": value, "column": value, "text": "x"]]]).isError)
            #expect(await call("update_shape", ["slide": 2, "shape": value, "text": "x"]).isError)
            guard value != 0 else { continue }
            #expect(await call("add_slide", ["title": "x", "after": value]).isError)
            #expect(await call("add_shape", ["slide": 2, "preset": "rect", "rotation": value]).isError)
            for name in ["x", "y", "width", "height", "font_size"] {
                #expect(await call("add_shape", .object(["slide": 2, "preset": "rect", "text": "x", name: value])).isError, "\(name)")
            }
        }
        #expect(shelf.deck.slides.count == 2)
        let values: [JSONValue] = [.number(1e308), .number(-1e308), .number(1e-308), .integer(.max)]
        for kind in DeckAutomation.chartKinds {
            let added = await call("add_chart", [
                "slide": 2, "kind": .string(kind.rawValue), "categories": ["a", "b", "c", "d"], "series": [["name": "s", "values": .array(values)]],
            ])
            #expect(!added.isError, "\(kind.rawValue): \(added.text)")
        }
        let drawn = await MCPTool.call("get_slide_image", ["slide": 2], isReadOnly: { false }, in: TestWorkspace(shelf: shelf))
        guard !drawn.isError, case .image(let image, "image/png") = drawn.content.first else { Issue.record("not drawn"); return }
        #expect(!image.isEmpty)
        #expect(await !call("get_presentation_contents").isError)
        shelf.deck = try PPTXReader.presentation(from: PPTXWriter.data(from: shelf.deck))
        let charts = try await shapes(2).compactMap { $0["chart"]?["series"]?.array?.first?["values"]?.array?.map(\.number) }
        #expect(charts.count == DeckAutomation.chartKinds.count)
        for figures in charts { #expect(figures == values.map(\.number)) }
    }

    @Test("Shapes with ids as large as a file can hold are found")
    func largeIDs() async throws {
        #expect(await !call("add_shape", ["slide": 2, "preset": "rect", "text": "Far"]).isError)
        let index = try #require(shelf.deck.slides[1].shapes.firstIndex { $0.text?.plainText == "Far" })
        shelf.deck.slides[1].shapes[index].shapeID = Int(UInt32.max)
        let id = JSONValue.integer(Int(UInt32.max))
        let changed = await call("update_shape", ["slide": 2, "shape": id, "text": "Here"])
        #expect(!changed.isError, "\(changed.text)")
        #expect(try await shapes(2).contains { $0["id"] == id && $0["text"] == "Here" })
        #expect(await call("delete_shape", ["slide": 2, "shape": .integer(Int(UInt32.max) + 1)]).text.contains("4294967295"))
        #expect(await call("delete_slide", ["slide": 1_000_001]).text.contains("1000000"))
        #expect(await !call("delete_shape", ["slide": 2, "shape": id]).isError)
    }

    // MARK: - Tools

    @Test("Every design makes a presentation with the text given")
    func designs() async {
        for design in PresentationTemplate.Design.allCases {
            let made = await call("create_presentation", [
                "title": "Launch", "subtitle": "Osaka", "design": .string(design.rawValue),
                "slides": [["title": "Why", "points": ["One", "Two"], "notes": "Say hello."]],
            ])
            #expect(!made.isError, "\(design.rawValue): \(made.text)")
            #expect(shelf.deck.slides.map(\.title) == ["Launch", "Why"])
            #expect(shelf.deck.slides[1].notes == "Say hello.")
        }
    }

    @Test("Slides are added, copied, moved, hidden and deleted")
    func slides() async {
        #expect(await !call("add_slide", ["title": "Agenda", "points": ["Revenue"], "after": 1]).isError)
        #expect(await !call("duplicate_slide", ["slide": 2]).isError)
        #expect(shelf.deck.slides.map(\.title) == ["Quarterly Review", "Agenda", "Agenda", "Revenue"])
        #expect(await !call("move_slide", ["slide": 4, "to": 2]).isError)
        #expect(await !call("set_slide_hidden", ["slide": 2, "hidden": true]).isError)
        #expect(await !call("delete_slide", ["slide": 3]).isError)
        #expect(shelf.deck.slides.map(\.title) == ["Quarterly Review", "Revenue", "Agenda"])
        #expect(shelf.deck.slides.map(\.isHidden) == [false, true, false])
        #expect(await call("add_slide", ["title": "X", "layout": "No such layout"]).isError)
        #expect(await call("add_slide", ["title": "X", "after": 40]).isError)
    }

    @Test("What is added to a slide is listed, changed and still there once saved")
    func shapesSurviveSaving() async throws {
        #expect(await !call("add_text_box", [
            "slide": 2, "text": "Hello\nWorld", "x": 40, "y": 300, "width": 200, "font_size": 20, "bold": true, "text_color": "accent2",
        ]).isError)
        #expect(await !call("add_shape", ["slide": 2, "preset": "ellipse", "fill": "#FF0000", "text": "Go", "rotation": 30]).isError)
        #expect(await !call("add_table", ["slide": 2, "rows": [["Item", "Cost"], ["Travel", "12"], ["Food"]]]).isError)
        #expect(await !call("add_chart", [
            "slide": 2, "kind": "bar", "title": "Sales", "categories": ["A", "B", "C"],
            "series": [["name": "2025", "values": [1, .number(2.5), 3]], ["name": "2026", "values": [2, .null, 4]]],
        ]).isError)
        #expect(await !call("add_picture", ["slide": 2, "data": .string(Self.pixel), "width": 50, "alt_text": "A dot"]).isError)

        shelf.deck = try PPTXReader.presentation(from: PPTXWriter.data(from: shelf.deck))
        let listed = try await shapes(2)
        func first(_ kind: String) throws -> JSONValue { try #require(listed.first { $0["kind"]?.string == kind }) }
        let box = try first("text_box")
        #expect(box["text"] == "Hello\nWorld" && box["x"]?.number == 40 && box["width"]?.number == 200)
        let run = shelf.deck.slides[1].shapes.first(where: \.isTextBox)?.text?.paragraphs.first?.runs.first?.properties
        #expect(run?.size == 2000 && run?.isBold == true && run?.color == .scheme("accent2"))
        #expect(listed.contains { $0["preset"] == "ellipse" && $0["rotation"]?.number == 30 && $0["text"] == "Go" })
        #expect(try first("table")["rows"]?.array?.last == ["Food", ""])
        let picture = try first("picture")
        #expect(picture["alt_text"] == "A dot" && picture["height"]?.number == 50)
        let chart = try first("chart")
        #expect(chart["chart"]?["categories"] == ["A", "B", "C"])
        #expect(chart["chart"]?["series"]?.array?.count == 2)

        let table = try #require(try first("table")["id"])
        #expect(await !call("set_table_cells", ["slide": 2, "shape": table, "cells": [["row": 3, "column": 2, "text": "7"]]]).isError)
        #expect(await call("set_table_cells", ["slide": 2, "shape": table, "cells": [["row": 9, "column": 2, "text": "7"]]]).isError)
        let chartID = try #require(chart["id"])
        let changed = await call("set_chart_data", [
            "slide": 2, "shape": chartID, "categories": ["Q1", "Q2"], "series": [["name": "Only", "values": [5, 6]]],
        ])
        #expect(!changed.isError, "\(changed.text)")
        #expect(await call("set_chart_data", [
            "slide": 2, "shape": chartID, "categories": ["Q1", "Q2"], "series": [["name": "Short", "values": [5]]],
        ]).isError)
        #expect(await !call("delete_shape", ["slide": 2, "shape": try #require(box["id"])]).isError)

        shelf.deck = try PPTXReader.presentation(from: PPTXWriter.data(from: shelf.deck))
        let after = try await shapes(2)
        #expect(!after.contains { $0["kind"] == "text_box" })
        #expect(after.first { $0["kind"] == "table" }?["rows"]?.array?.last == ["Food", "7"])
        let data = after.first { $0["kind"] == "chart" }?["chart"]
        #expect(data?["categories"] == ["Q1", "Q2"] && data?["series"]?.array?.count == 1 && data?["title"] == "Sales")
    }

    @Test("A shape inside a group is changed where it stands")
    func groups() async throws {
        _ = await call("add_shape", ["slide": 2, "preset": "rect", "text": "One", "x": 10, "y": 10])
        _ = await call("add_shape", ["slide": 2, "preset": "rect", "text": "Two", "x": 300, "y": 10])
        let state = EditorState()
        state.selectSlide(shelf.deck.slides[1].id)
        state.selectedShapeIDs = shelf.deck.slides[1].shapes.filter { $0.placeholder == nil }.map(\.id)
        state.groupSelectedShapes(in: &shelf.deck)
        let member = try #require(try await shapes(2).first { $0["text"] == "Two" })
        #expect(member["group"] != nil && member["x"]?.number == 300)
        #expect(await !call("update_shape", ["slide": 2, "shape": try #require(member["id"]), "text": "Three", "x": 320]).isError)
        let moved = try #require(try await shapes(2).first { $0["text"] == "Three" })
        #expect(moved["x"]?.number == 320 && moved["group"] != nil)
    }

    @Test("Placeholders keep their formatting when their text changes, and slides are drawn")
    func updateAndDraw() async throws {
        let title = try #require(try await shapes(2).first { $0["placeholder"] == "title" }?["id"])
        let index = try #require(shelf.deck.slides[1].shapes.firstIndex { $0.shapeID == title.integer })
        shelf.deck.slides[1].shapes[index].text?.updateRuns { $0.isItalic = true; $0.size = 3100 }
        shelf.deck.slides[1].shapes[index].text?.updateParagraphs { $0.alignment = .right }
        let before = shelf.deck.slides[1].shapes[index]
        #expect(await !call("update_shape", ["slide": 2, "shape": title, "text": "Revenue Up 12%"]).isError)
        #expect(shelf.deck.slides[1].title == "Revenue Up 12%")
        var expected = before
        expected.text?.paragraphs[0].runs[0].text = "Revenue Up 12%"
        expected.edits.insert(.text)
        #expect(before.text?.paragraphs.count == 1 && before.text?.paragraphs[0].runs.count == 1)
        #expect(shelf.deck.slides[1].shapes[index] == expected)
        #expect(await call("update_shape", ["slide": 2, "shape": 999, "text": "x"]).isError)
        #expect(await call("update_shape", ["slide": 2, "shape": title, "fill": "reddish"]).isError)
        let drawn = await MCPTool.call("get_slide_image", ["slide": 2, "width": 400], isReadOnly: { false }, in: TestWorkspace(shelf: shelf))
        guard case .image(let data, "image/png") = drawn.content.first else { Issue.record("no picture"); return }
        #expect(!data.isEmpty)
    }

    @Test("Pictures come from a file or as data, and exports go to a file")
    func files() async throws {
        shelf.files["/Allowed/dot.png"] = Data(base64Encoded: Self.pixel)
        #expect(await !call("add_picture", ["slide": 2, "path": "/Allowed/dot.png"]).isError)
        #expect(try await shapes(2).contains { $0["kind"] == "picture" })
        #expect(await call("add_picture", ["slide": 2]).isError)
        #expect(await call("add_picture", ["slide": 2, "path": "/Allowed/dot.png", "data": .string(Self.pixel)]).isError)
        #expect(await !call("export_presentation", ["path": "/Allowed/a.pdf"]).isError)
        #expect(shelf.files["/Allowed/a.pdf"]?.starts(with: Data("%PDF".utf8)) == true)
        #expect(await !call("export_presentation", ["path": "/Allowed/a.pptx"]).isError)
        #expect(try PPTXReader.presentation(from: #require(shelf.files["/Allowed/a.pptx"])).slides.count == 2)
        #expect(await call("export_presentation", ["path": "/Allowed/a.key"]).isError)
    }

    @Test("Files outside the allowed folders are out of reach, by links too")
    func paths() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let allowed = root.appending(path: "Allowed"), other = root.appending(path: "Allowed Not")
        for folder in [allowed.appending(path: "Sub"), other] { try files.createDirectory(at: folder, withIntermediateDirectories: true) }
        for file in [allowed.appending(path: "a.pptx"), other.appending(path: "b.pptx")] { try Data().write(to: file) }
        func link(_ name: String, to target: URL) throws {
            try files.createSymbolicLink(at: allowed.appending(path: name), withDestinationURL: target)
        }
        try link("folder", to: other)
        try link("file.pptx", to: other.appending(path: "b.pptx"))
        try link("dangling.pdf", to: other.appending(path: "new.pdf"))
        try link("inside.pptx", to: allowed.appending(path: "a.pptx"))
        func reaches(_ path: String) -> Bool {
            MCPPath.resolve(path).map { MCPPath.contains($0, in: [allowed]) } ?? false
        }
        for path in ["", "/a.pptx", "/new.pdf", "/Sub/new.pdf", "/Sub/../a.pptx", "/inside.pptx"] {
            #expect(reaches(allowed.path + path), "\(path)")
        }
        for path in ["/../Allowed Not/b.pptx", "/folder/b.pptx", "/folder/new.pdf", "/file.pptx", "/dangling.pdf", "/Missing/new.pdf"] {
            #expect(!reaches(allowed.path + path), "\(path)")
        }
        #expect(!reaches(other.path) && !reaches("a.pptx") && !reaches("~/a.pptx"))
        let real = other.appending(path: "b.pptx")
        #expect(MCPPath.isSame(allowed.appending(path: "folder/b.pptx"), real) && MCPPath.isSame(real, allowed.appending(path: "file.pptx")))
        #expect(MCPPath.isSame(allowed.appending(path: "folder/new.pdf"), other.appending(path: "new.pdf")))
        #expect(!MCPPath.isSame(real, allowed.appending(path: "a.pptx")))
    }

    @Test("A closed file is changed only if it's still as it was read, and can be opened meanwhile", .timeLimit(.minutes(1)))
    func closedFiles() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).pptx")
        defer { try? FileManager.default.removeItem(at: url) }
        try PPTXWriter.data(from: shelf.deck).write(to: url)
        let snapshot = try await Task.detached { try PresentationLibrary.snapshot(of: url, name: "Deck") }.value
        var changed = snapshot.presentation
        try DeckAutomation.setNotes("Changed", ofSlide: 2, in: &changed)
        // Opened on the main thread, which would wait forever if the snapshot still held the file.
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { #expect((try? Data(contentsOf: $0)) != nil) }
        #expect(error == nil)
        #expect(try PresentationLibrary.write(changed, over: snapshot, at: url, name: "Deck"))
        #expect(try PresentationLibrary.open(url, name: "Deck").slides[1].notes == "Changed")
        try DeckAutomation.setNotes("Too late", ofSlide: 2, in: &changed)
        #expect(try !PresentationLibrary.write(changed, over: snapshot, at: url, name: "Deck"))
        #expect(try PresentationLibrary.open(url, name: "Deck").slides[1].notes == "Changed")
    }

    @Test("An exported file never replaces another unless asked, nor one that's open")
    func exporting() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let url = folder.appending(path: "a.pdf")
        #expect(try PresentationLibrary.write(Data("1".utf8), to: url, replacing: false))
        let error = #expect(throws: CocoaError.self) { try PresentationLibrary.write(Data("2".utf8), to: url, replacing: false) }
        #expect(error?.code == .fileWriteFileExists)
        #expect(try Data(contentsOf: url) == Data("1".utf8))
        #expect(try PresentationLibrary.write(Data("3".utf8), to: url, replacing: true))
        let document = NSObject()
        OpenFiles.set([url], for: document)
        defer { OpenFiles.set([], for: document) }
        #expect(try !PresentationLibrary.write(Data("4".utf8), to: url, replacing: true))
        #expect(try Data(contentsOf: url) == Data("3".utf8))
        #expect(try files.contentsOfDirectory(atPath: folder.path) == ["a.pdf"])
    }

    @Test("Folders that end up at one path are listed once, keeping the one that was found")
    func distinctFolders() {
        func folder(_ path: String, _ mark: UInt8) -> MCPFolder { MCPFolder(path: path, bookmark: Data([mark])) }
        let (kept, dropped) = MCPFolder.distinct([
            (folder("/B", 1), nil), (folder("/B", 2), "first"), (folder("/B", 3), "second"), (folder("/A", 4), nil),
        ])
        #expect(kept.map(\.folder) == [folder("/A", 4), folder("/B", 2)])
        #expect(kept.map(\.access) == [nil, "first"])
        #expect(dropped == ["second"])
    }

    @Test("A folder is the same with or without a slash at its end, and if saved with one before")
    func folderSlashes() throws {
        #expect(MCPFolder(path: "/A/", bookmark: Data()) == MCPFolder(path: "/A", bookmark: Data()))
        #expect(MCPFolder(path: "/", bookmark: Data()).path == "/")
        let saved = Data(#"[{"path":"/A/","bookmark":""},{"path":"/A","bookmark":""}]"#.utf8)
        let folders = try JSONDecoder().decode([MCPFolder].self, from: saved)
        #expect(MCPFolder.distinct(folders.map { ($0, nil as String?) }).kept.map(\.folder.path) == ["/A"])
        #expect(try JSONDecoder().decode([MCPFolder].self, from: JSONEncoder().encode(folders)) == folders)
    }

    @Test("A file being opened is left alone, by links too, until it's closed")
    func openedMeanwhile() throws {
        let files = FileManager.default
        let url = files.temporaryDirectory.appending(path: "\(UUID().uuidString).pptx")
        let link = files.temporaryDirectory.appending(path: "\(UUID().uuidString).pptx")
        defer { for file in [url, link] { try? files.removeItem(at: file) } }
        let original = try PPTXWriter.data(from: shelf.deck)
        try original.write(to: url)
        try files.createSymbolicLink(at: link, withDestinationURL: url)
        let snapshot = try PresentationLibrary.snapshot(of: url, name: "Deck")
        var changed = snapshot.presentation
        try DeckAutomation.setNotes("Changed", ofSlide: 2, in: &changed)
        let document = NSObject()
        defer { OpenFiles.set([], for: document) }
        for opened in [url, link] {
            OpenFiles.set([opened], for: document)
            #expect(try !PresentationLibrary.write(changed, over: snapshot, at: url, name: "Deck"))
            #expect(try Data(contentsOf: url) == original)
        }
        OpenFiles.set([], for: document)
        #expect(try PresentationLibrary.write(changed, over: snapshot, at: url, name: "Deck"))
        #expect(try PresentationLibrary.open(url, name: "Deck").slides[1].notes == "Changed")
    }

    // MARK: - Undo

    private func history(with undoManager: UndoManager) -> DeckHistory {
        let history = DeckHistory()
        let shelf = shelf
        history.attach(to: undoManager, read: { shelf.deck }, write: { shelf.deck = $0 }, restored: { _ in })
        return history
    }

    private func note(_ text: String, in history: DeckHistory) {
        let old = shelf.deck
        shelf.deck.slides[1].notes = text
        history.record(from: old, to: shelf.deck)
    }

    private func finishStep(_ undoManager: UndoManager) async throws {
        for _ in 0..<200 where undoManager.groupingLevel > 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(undoManager.groupingLevel == 0)
    }

    @Test("An agent's change waits for the person's step, and each undoes and redoes on its own")
    func undoSteps() async throws {
        let undoManager = UndoManager()
        let history = history(with: undoManager)
        let start = shelf.deck.slides[1].notes
        note("Typed", in: history)
        #expect(throws: DeckHistory.StepUnfinished.self) { try history.asStep { note("Too soon", in: history) } }
        #expect(shelf.deck.slides[1].notes == "Typed" && undoManager.groupingLevel == 1)
        try await finishStep(undoManager)

        for text in ["Agent 1", "Agent 2"] { try history.asStep { note(text, in: history) } }
        #expect(undoManager.groupingLevel == 0 && undoManager.groupsByEvent)
        // The first change starts a new run of typing, which the second goes on with.
        note("Typed a", in: history)
        note("Typed ab", in: history)
        try await finishStep(undoManager)

        for text in ["Agent 2", "Agent 1", "Typed", start] {
            history.undo()
            #expect(shelf.deck.slides[1].notes == text)
        }
        #expect(!history.canUndo)
        for text in ["Typed", "Agent 1", "Agent 2", "Typed ab"] {
            history.redo()
            #expect(shelf.deck.slides[1].notes == text)
        }
        #expect(!history.canRedo)
        try await finishStep(undoManager)
    }

    @Test("An agent's change that changes nothing leaves nothing to undo")
    func emptyStep() throws {
        let undoManager = UndoManager()
        let history = history(with: undoManager)
        try history.asStep { note(shelf.deck.slides[1].notes, in: history) }
        #expect(!history.canUndo && !undoManager.canUndo && undoManager.groupingLevel == 0)
        try history.asStep { note("Agent", in: history) }
        history.undo()
        #expect(!history.canUndo)
    }

    @Test("Typing that goes on after a save is a step of its own, which marks the document as edited")
    func typingAfterSave() async throws {
        let undoManager = UndoManager()
        let history = history(with: undoManager)
        note("Typed", in: history)
        try await finishStep(undoManager)
        history.endRun()
        note("Typed more", in: history)
        try await finishStep(undoManager)
        history.undo()
        #expect(shelf.deck.slides[1].notes == "Typed" && history.canUndo)
    }

    @Test("Finishing a drag of a shape that's gone leaves nothing to undo")
    func dragOfDeletedShape() throws {
        shelf.deck.slides[1].isModified = false
        let before = shelf.deck
        let state = EditorState()
        state.selectSlide(before.slides[1].id)
        state.setTransform(frame: CGRect(x: 1, y: 2, width: 3, height: 4), rotation: 0, of: UUID(), in: &shelf.deck)
        state.setFrames([UUID(): CGRect(x: 1, y: 2, width: 3, height: 4)], in: &shelf.deck)
        #expect(shelf.deck == before)
        let shape = try #require(before.slides[1].shapes.first)
        state.setTransform(frame: CGRect(x: 1, y: 2, width: 3, height: 4), rotation: 0, of: shape.id, in: &shelf.deck)
        #expect(shelf.deck.slides[1].isModified)
    }

    @Test("Changes made by one action of the person's still undo together")
    func ordinaryUndo() async throws {
        let undoManager = UndoManager()
        let history = history(with: undoManager)
        let start = shelf.deck
        note("Typed", in: history)
        let old = shelf.deck
        shelf.deck.slides[1].isHidden = true
        history.record(from: old, to: shelf.deck)
        try await finishStep(undoManager)
        history.undo()
        #expect(shelf.deck == start && !history.canUndo)
    }

    private let notes: JSONValue = ["slide": 2, "notes": "Agent"]

    @Test("A tool starts over once the person's step is finished, checking everything again")
    func waiting() async {
        shelf.unfinished = 2
        shelf.whileFinishing = { [shelf] in shelf.deck.slides[0].notes = "Typed" }
        #expect(await !call("set_speaker_notes", notes).isError)
        #expect(shelf.deck.slides[0].notes == "Typed" && shelf.deck.slides[1].notes == "Agent")

        shelf.unfinished = 1
        shelf.whileFinishing = { [shelf] in shelf.isReadOnly = true }
        let before = shelf.deck
        let refused = await MCPTool.call("delete_slide", ["slide": 2], isReadOnly: { [shelf] in await shelf.isReadOnly },
                                         in: TestWorkspace(shelf: shelf))
        #expect(refused.isError && shelf.deck == before)
    }

    @Test("A tool gives up if the step stays open or the call is cancelled")
    func givingUp() async {
        let before = shelf.deck
        shelf.unfinished = .max
        let workspace = TestWorkspace(shelf: shelf)
        #expect(await MCPTool.call("set_speaker_notes", notes, isReadOnly: { false }, in: workspace, patience: .milliseconds(20)).isError)
        let call = Task { await MCPTool.call("set_speaker_notes", notes, isReadOnly: { false }, in: workspace).isError }
        shelf.whileFinishing = { [shelf] in
            shelf.unfinished = 0
            call.cancel()
        }
        #expect(await call.value)
        #expect(shelf.deck == before)
    }
}
