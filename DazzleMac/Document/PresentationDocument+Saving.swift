import AppKit

/// Saving, closing and printing straight after a change, or while still typing.
extension PresentationDocument {
    /// Confirms text still being composed, and sets what is typed in an inspector field as leaving it would.
    private func finishTyping() {
        for window in windowControllers.compactMap(\.window) {
            guard let editor = window.firstResponder as? NSTextView else { continue }
            if editor.hasMarkedText() {
                editor.inputContext?.discardMarkedText()
                asStep { editor.unmarkText() }
            }
            guard editor.isFieldEditor, let field = editor.delegate as? NSTextField, field.target is ActionTarget else { continue }
            let selection = editor.selectedRange()
            asStep { window.makeFirstResponder(nil) }
            guard field.window === window, window.makeFirstResponder(field) else { continue }
            field.currentEditor()?.selectedRange = selection
        }
    }

    /// Makes a change as a step of its own, or in with the one under way.
    private func asStep(_ change: () -> Void) {
        do { try deck.history.asStep(change) } catch { change() }
    }

    /// After a document's first change AppKit checks its file for a moment, which needs the main thread, so blocking it
    /// to wait for that, as saving and quitting do, would hang.
    private func whenIdle(_ work: @escaping @MainActor () -> Void) {
        performActivity(withSynchronousWaiting: false) { done in
            done()
            MainActor.assumeIsolated(work)
        }
    }

    /// Waits for the same without blocking the main thread, unless a sheet has to be answered first.
    func waitUntilIdle() {
        var isIdle = false
        whenIdle { isIdle = true }
        while !isIdle, windowForSheet?.attachedSheet == nil {
            RunLoop.main.run(mode: .modalPanel, before: Date(timeIntervalSinceNow: 0.02))
        }
    }

    private func finishTypingThen(_ work: @escaping @MainActor () -> Void) {
        finishTyping()
        whenStepEnds { [self] in whenIdle(work) }
    }

    /// The undo step made during an event ends just after it.
    private func whenStepEnds(_ work: @escaping @MainActor () -> Void) {
        guard undoManager?.groupingLevel ?? 0 > 0 else { return work() }
        RunLoop.main.perform { [self] in MainActor.assumeIsolated { whenStepEnds(work) } }
    }

    /// AppKit undoes a step that ends while it closes a document, and it doesn't end by itself before then. The undo
    /// manager still has one to end after the event, so an empty one takes its place.
    private func endStep() {
        guard let undoManager, undoManager.groupingLevel == 1 else { return }
        undoManager.endUndoGrouping()
        undoManager.beginUndoGrouping()
    }

    override func save(_ sender: Any?) { finishTypingThen { super.save(sender) } }
    override func saveAs(_ sender: Any?) { finishTypingThen { super.saveAs(sender) } }
    override func duplicate(_ sender: Any?) { finishTypingThen { super.duplicate(sender) } }
    override func rename(_ sender: Any?) { finishTypingThen { super.rename(sender) } }
    override func move(_ sender: Any?) { finishTypingThen { super.move(sender) } }
    override func revertToSaved(_ sender: Any?) { finishTypingThen { super.revertToSaved(sender) } }
    override func printDocument(_ sender: Any?) { finishTypingThen { super.printDocument(sender) } }

    override func updateChangeCount(_ change: NSDocument.ChangeType) {
        super.updateChangeCount(change)
        isChangeUnmarked = false
    }

    /// Marks the document as edited for all that was done in it, so AppKit doesn't close it unsaved.
    func markLastChange() {
        finishTyping()
        guard isChangeUnmarked else { return }
        endStep()
        updateChangeCount(.changeDone)
    }

    override func canClose(
        withDelegate delegate: Any, shouldClose selector: Selector?, contextInfo: UnsafeMutableRawPointer?
    ) {
        markLastChange()
        nonisolated(unsafe) let (delegate, contextInfo) = (delegate, contextInfo)
        whenIdle { super.canClose(withDelegate: delegate, shouldClose: selector, contextInfo: contextInfo) }
    }

    override func save(
        to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType,
        completionHandler: @escaping ((any Error)?) -> Void
    ) {
        // Typing that carried on the step being saved would leave the document unmarked.
        deck.history.endRun()
        super.save(to: url, ofType: typeName, for: saveOperation, completionHandler: completionHandler)
    }

    /// Saves an agent's changes once AppKit is done with the document.
    func saveWhenIdle(to url: URL, ofType type: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            whenIdle { [self] in
                save(to: url, ofType: type, for: .saveOperation) { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                }
            }
        }
    }
}
