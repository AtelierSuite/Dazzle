import XCTest

@MainActor
final class PresentationWorkflowTests: XCTestCase {
    private let app = XCUIApplication()

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func testNewPresentationAndPlayback() throws {
        continueAfterFailure = false
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let create = app.buttons["New Presentation"].firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 15))
        let paper = app.buttons["Paper"].firstMatch
        let importError = app.alerts["Unable to Import Document"]
        for attempt in 0..<3 {
            let buttons = app.buttons.matching(identifier: "New Presentation").allElementsBoundByIndex
            if let visible = buttons.filter({ $0.isHittable }).max(by: { $0.frame.height < $1.frame.height }) {
                visible.tap()
                if paper.waitForExistence(timeout: 8) { break }
                if importError.exists {
                    guard attempt < 2, importError.staticTexts.containing(
                        NSPredicate(format: "label CONTAINS %@", "com.apple.DocumentManager error 1")
                    ).firstMatch.exists else { return XCTFail(importError.debugDescription) }
                    importError.buttons["OK"].tap()
                } else if !create.exists || element("slideCanvas").exists { break }
            } else if app.collectionViews.firstMatch.exists {
                app.collectionViews.firstMatch.swipeDown()
            }
            Thread.sleep(forTimeInterval: 1)
        }
        XCTAssertTrue(paper.waitForExistence(timeout: 10))
        paper.tap()
        XCTAssertTrue(element("slideCanvas").waitForExistence(timeout: 15))
        let first = element("slideThumbnail.1")
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        first.press(forDuration: 1)
        let duplicate = app.buttons["Duplicate Slide"].firstMatch
        XCTAssertTrue(duplicate.waitForExistence(timeout: 5))
        duplicate.tap()
        XCTAssertTrue(element("slideThumbnail.2").waitForExistence(timeout: 5))
        let bar = app.navigationBars.firstMatch
        let name = bar.identifier
        XCTAssertFalse(name.isEmpty)
        element("play").tap()
        XCTAssertTrue(element("endSlideshow").waitForExistence(timeout: 10))
        element("endSlideshow").tap()
        XCTAssertTrue(element("slideCanvas").waitForExistence(timeout: 10))
        bar.buttons.firstMatch.tap()
        XCTAssertTrue(element("slideCanvas").waitForNonExistence(timeout: 10))
        let file = app.collectionViews.cells.containing(.staticText, identifier: name).firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 20))
        if !file.isHittable { app.collectionViews.firstMatch.swipeUp() }
        file.tap()
        XCTAssertTrue(element("slideThumbnail.2").waitForExistence(timeout: 15))
        XCTAssertFalse(paper.exists)
        bar.buttons.firstMatch.tap()
    }
}
