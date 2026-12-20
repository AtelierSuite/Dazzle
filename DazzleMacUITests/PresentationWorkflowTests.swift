import XCTest

@MainActor
final class PresentationWorkflowTests: XCTestCase {
    func testOpenEditSaveAndPlay() throws {
        continueAfterFailure = false
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Workflow", withExtension: "pptx"))
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pptx")
        try FileManager.default.copyItem(at: fixture, to: copy)
        defer { try? FileManager.default.removeItem(at: copy) }
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        let done = app.buttons["Done"].firstMatch
        if done.waitForExistence(timeout: 5) { done.click() }
        let title = copy.deletingPathExtension().lastPathComponent
        let window = app.windows.matching(NSPredicate(format: "title BEGINSWITH %@", title)).firstMatch
        let rows = window.tables["slideNavigator"].tableRows
        func openCopy() {
            app.typeKey("o", modifierFlags: .command)
            Thread.sleep(forTimeInterval: 2)
            app.typeKey("g", modifierFlags: [.command, .shift])
            Thread.sleep(forTimeInterval: 1)
            app.typeText(copy.path)
            app.typeKey(.return, modifierFlags: [])
            Thread.sleep(forTimeInterval: 1)
            app.typeKey(.return, modifierFlags: [])
            XCTAssertTrue(window.waitForExistence(timeout: 15))
            XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        }
        openCopy()
        XCTAssertEqual(rows.count, 1)
        app.typeKey("n", modifierFlags: [.command, .shift])
        XCTAssertTrue(rows.element(boundBy: 1).waitForExistence(timeout: 5))
        app.typeKey("s", modifierFlags: .command)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(window.waitForNonExistence(timeout: 10))
        openCopy()
        XCTAssertTrue(rows.element(boundBy: 1).waitForExistence(timeout: 5))
        app.typeKey("p", modifierFlags: [.command, .option])
        XCTAssertTrue(app.windows["slideshow"].waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.windows["slideshow"].waitForNonExistence(timeout: 5))
        app.typeKey("w", modifierFlags: .command)
    }
}
