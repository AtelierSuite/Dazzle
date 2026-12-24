import AppKit
import DazzleEngine

/// What the MCP tools reach on this Mac: open documents where they are being edited, and other files through the library.
struct MacWorkspace: MCPWorkspace {
    var folders: MCPFolders
    var typing: TypingMonitor

    private static let extensions: Set<String> = ["pptx", "pptm", "ppsx", "key"]
    private static let fileLimit = 200

    // MARK: - Open documents

    @MainActor
    private static var documents: [PresentationDocument] {
        let inFront = NSApp.orderedDocuments.compactMap { $0 as? PresentationDocument }
        let others = NSDocumentController.shared.documents.compactMap { $0 as? PresentationDocument }
        return inFront + others.filter { !inFront.contains($0) }
    }

    @MainActor
    private static func id(of document: PresentationDocument) -> String {
        document.fileURL.map(PresentationLibrary.identifier(for:)) ?? "untitled:" + document.deck.id.uuidString
    }

    @MainActor
    private static func describe(_ document: PresentationDocument) -> MCPPresentation {
        let deck = document.deck
        return MCPPresentation(
            id: id(of: document), name: document.name, isOpen: true, isFrontmost: document == documents.first,
            currentSlide: deck.presentation.isInMasterView ? nil : deck.selectedIndex + 1,
            hasUnsavedChanges: document.isDocumentEdited || document.fileURL == nil
        )
    }

    @MainActor
    private func document(_ id: String?) throws -> PresentationDocument? {
        guard let id else {
            guard let front = Self.documents.first else {
                throw MCPToolError("No presentation is open. Say which one, with its id from list_presentations.")
            }
            return front
        }
        if let document = Self.documents.first(where: { Self.id(of: $0) == id }) { return document }
        // A presentation known from before may have moved since.
        return (PresentationLibrary.location(of: id) ?? MCPPath.resolve(id)).flatMap(Self.document(at:))
    }

    @MainActor
    private static func document(at url: URL) -> PresentationDocument? {
        documents.first { document in document.fileURL.map { MCPPath.isSame($0, url) } ?? false }
    }

    // MARK: - Files

    @MainActor
    private func file(_ id: String) throws -> URL {
        if let url = PresentationLibrary.location(of: id) { return url }
        guard id.contains("/") else { throw MCPToolError("There's no presentation with the id \(id). Use list_presentations.") }
        let url = try folders.url(for: id)
        guard Self.extensions.contains(url.pathExtension.lowercased()) else {
            throw MCPToolError("Dazzle opens .pptx, .pptm, .ppsx and .key files.")
        }
        guard FileManager.default.fileExists(atPath: url.path) else { throw MCPToolError("There's no file at \(id).") }
        return url
    }

    private static func describe(_ url: URL) -> MCPPresentation {
        MCPPresentation(id: PresentationLibrary.identifier(for: url), name: url.deletingPathExtension().lastPathComponent)
    }

    private static func files(in folders: [URL]) -> [MCPPresentation] {
        var found: [MCPPresentation] = []
        for folder in folders {
            let files = FileManager.default.enumerator(
                at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants]
            )
            while let url = files?.nextObject() as? URL {
                guard extensions.contains(url.pathExtension.lowercased()), !url.lastPathComponent.hasPrefix("~$"),
                      let url = MCPPath.resolve(url.path), MCPPath.contains(url, in: folders) else { continue }
                found.append(describe(url))
                if found.count >= fileLimit { return found }
            }
        }
        return found
    }

    // MARK: - MCPWorkspace

    func folders() async -> [String] {
        await MainActor.run { folders.reachable().map { $0.path(percentEncoded: false) } }
    }

    func presentations() async -> [MCPPresentation] {
        let (open, files, folders) = await MainActor.run {
            (Self.documents.map(Self.describe), Self.documents.compactMap(\.fileURL), folders.reachable())
        }
        let closed = await Task.detached {
            PresentationLibrary.records.map { MCPPresentation(id: $0.id, name: $0.name) } + Self.files(in: folders)
        }.value
        var seen = Set(open.map(\.id) + files.compactMap { MCPPath.resolve($0.path)?.path })
        return open + closed.filter { seen.insert(MCPPath.resolve($0.id)?.path ?? $0.id).inserted }
    }

    func read(_ id: String?) async throws -> (MCPPresentation, Presentation) {
        if let open = try await MainActor.run(body: {
            try document(id).map { (Self.describe($0), $0.deck.presentation.outOfMasterView) }
        }) { return open }
        let url = try await file(id ?? "")
        let item = Self.describe(url)
        return (item, try await Task.detached { try PresentationLibrary.open(url, name: item.name) }.value)
    }

    func change<T: Sendable>(
        _ id: String?, _ change: @escaping @MainActor @Sendable (inout Presentation) throws -> T
    ) async throws -> (MCPPresentation, T) {
        for _ in 0..<3 {
            if let changed = try await MainActor.run(body: { try changeOpen(id, change) }) { return changed }
            let url = try await file(id ?? "")
            let item = Self.describe(url)
            let snapshot = try await Task.detached { try PresentationLibrary.snapshot(of: url, name: item.name) }.value
            // The file isn't held while the change is made, as the main thread may be waiting to open it.
            let changed = try await MainActor.run { () throws -> (Presentation, T)? in
                guard Self.document(at: url) == nil else { return nil }
                var copy = snapshot.presentation
                let value = try change(&copy)
                return (copy, value)
            }
            guard let (presentation, value) = changed else { continue }
            let isWritten = try await Task.detached {
                try PresentationLibrary.write(presentation, over: snapshot, at: url, name: item.name)
            }.value
            if isWritten { return (item, value) }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw MCPToolError("That presentation is being opened, or something else keeps changing its file, so it was left alone. Try again.")
    }

    @MainActor
    private func changeOpen<T>(
        _ id: String?, _ change: @MainActor (inout Presentation) throws -> T
    ) throws -> (MCPPresentation, T)? {
        guard let document = try document(id) else { return nil }
        let deck = document.deck
        guard !deck.presentation.isInMasterView else {
            throw MCPToolError("\(document.name) is showing its masters and layouts. The person has to close them first.")
        }
        try checkIsFree(document)
        try deck.history.checkStepIsFinished()
        var copy = deck.presentation
        let value = try change(&copy)
        if copy.keynoteSource != nil, !KeynoteEditor.canSave(copy) {
            throw PresentationLibrary.Failure.keynoteChange(document.name)
        }
        try deck.history.asStep { deck.edit { $0 = copy } }
        return (Self.describe(document), value)
    }

    /// Refuses while the person is in the middle of something in `document`.
    @MainActor
    private func checkIsFree(_ document: PresentationDocument) throws {
        let state = document.deck.state
        let windows = document.windowControllers.compactMap(\.window)
        guard state.editingTextShapeID == nil, !state.isEditingCell, !typing.isTyping(in: windows) else {
            throw MCPToolError("The person is typing in \(document.name). Ask them to finish and click a slide, then try again.")
        }
        guard NSApp.modalWindow == nil, windows.allSatisfy({ $0.attachedSheet == nil }) else {
            throw MCPToolError("\(document.name) has a dialog open. Ask the person to close it, then try again.")
        }
    }

    func create(_ presentation: Presentation, named name: String, folder: String?, opens: Bool) async throws -> MCPPresentation {
        let folder = try await MainActor.run { try folder.map(folders.url(for:)) }
        let record = try await Task.detached { try PresentationLibrary.create(presentation, named: name, in: folder) }.value
        return opens ? try await open(record.id) : MCPPresentation(id: record.id, name: record.name)
    }

    @MainActor
    func open(_ id: String) async throws -> MCPPresentation {
        if let document = try document(id) {
            document.showWindows()
            return Self.describe(document)
        }
        let url = try file(id)
        let scope = PresentationLibrary.location(of: id) ?? folders.folder(holding: url) ?? url
        let isScoped = scope.startAccessingSecurityScopedResource()
        do {
            let (document, _) = try await NSDocumentController.shared.openDocument(withContentsOf: url, display: true)
            guard let document = document as? PresentationDocument else { throw PresentationLibrary.Failure.cannotOpen }
            if isScoped { document.hold(scope) }
            return Self.describe(document)
        } catch {
            if isScoped { scope.stopAccessingSecurityScopedResource() }
            throw error
        }
    }

    @MainActor
    func save(_ id: String?) async throws -> MCPPresentation {
        guard let document = try document(id) else { throw MCPToolError("That presentation isn't open, so it has nothing to save.") }
        guard let url = document.fileURL, let type = document.fileType else {
            throw MCPToolError("\(document.name) has never been saved. The person has to choose where it goes.")
        }
        try checkIsFree(document)
        // The document only counts as edited once the step is finished.
        try document.deck.history.checkStepIsFinished()
        try await document.save(to: url, ofType: type, for: .saveOperation)
        return Self.describe(document)
    }

    @MainActor
    func letStepFinish() async throws {
        // An idle app may leave the step open until its next event.
        if let event = NSEvent.otherEvent(
            with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            subtype: 0, data1: 0, data2: 0
        ) { NSApp.postEvent(event, atStart: false) }
        try await Task.sleep(for: .milliseconds(10))
    }

    func contents(ofFile path: String) async throws -> Data {
        let url = try await folders.url(for: path)
        return try await Task.detached { try Data(contentsOf: url) }.value
    }

    func write(_ data: Data, toFile path: String, replacing: Bool) async throws {
        let url = try await folders.url(for: path)
        do {
            let isWritten = try await Task.detached {
                try OpenFiles.whileClosed(url) { try data.write(to: url, options: replacing ? .atomic : .withoutOverwriting) }
            }.value
            guard isWritten else { throw MCPToolError("That file is open in Dazzle. Export to another name.") }
        } catch CocoaError.fileWriteFileExists {
            throw MCPToolError("There's already a file at \(path). Choose another name, or set replace to true.")
        }
    }
}
