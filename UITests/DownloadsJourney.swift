import XCTest

@MainActor
final class DownloadsJourney: XCTestCase {
    private let app = XCUIApplication()
    private let remote = XCUIRemote.shared

    private func expectFocus(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.wait(for: \.hasFocus, toEqual: true, timeout: 4),
                      "Expected focus on \(element).\n\(app.debugDescription)", file: file, line: line)
    }

    private func expectHeader(file: StaticString = #filePath, line: UInt = #line) {
        let header = app.buttons.matching(NSPredicate(
            format: "hasFocus == YES AND (label == 'Storage' OR label == 'Refresh')"
        )).firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 4), app.debugDescription, file: file, line: line)
    }

    private func enterDownloads() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        app.launchEnvironment = ["FOYER_FIXTURE": "1", "FOYER_LOCAL": "http://127.0.0.1:18887"]
        app.launch()
        expectFocus(app.buttons["Tonight"])
        for label in ["Find", "Library", "Downloads"] {
            remote.press(.right)
            expectFocus(app.buttons[label])
        }
        remote.press(.select)
        XCTAssertTrue(app.buttons["Storage"].waitForExistence(timeout: 8), app.debugDescription)
        expectHeader()
        remote.press(.down)
        expectFocus(app.buttons["download.ready"])
        #else
        throw XCTSkip("Downloads remote tests run only in the local tvOS simulator.")
        #endif
    }

    private func capture(_ name: String) {
        let photo = XCTAttachment(screenshot: app.screenshot())
        photo.name = name
        photo.lifetime = .keepAlways
        add(photo)
    }

    func testFindSeasonAndBackToTheSameResult() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        app.launchEnvironment = ["FOYER_FIXTURE": "1"]
        app.launch()
        expectFocus(app.buttons["Tonight"])
        XCTAssertTrue(app.buttons["film.film"].waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.down)
        expectFocus(app.buttons["film.film"])
        remote.press(.right)
        expectFocus(app.buttons["Find"])
        remote.press(.down)
        let result = app.buttons["find.title.sample"]
        XCTAssertTrue(result.waitForExistence(timeout: 8), app.debugDescription)
        if !result.hasFocus { remote.press(.down) }
        expectFocus(result)
        capture("Find results")
        remote.press(.select)
        let review = app.buttons["Review storage"]
        XCTAssertTrue(review.waitForExistence(timeout: 7), app.debugDescription)
        XCTAssertFalse(app.buttons["Choose a season"].exists)
        XCTAssertTrue(app.staticTexts["389 episodes"].waitForExistence(timeout: 4))
        capture("One season")
        remote.press(.menu)
        expectFocus(result)
        remote.press(.right)
        expectFocus(app.buttons["Library"])
        remote.press(.down)
        expectFocus(app.buttons["Movies"])
        remote.press(.select)
        XCTAssertTrue(app.buttons["film.film"].waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        expectFocus(app.buttons["Movies"])
        remote.press(.left)
        expectFocus(app.buttons["Find"])
        #else
        throw XCTSkip("Local TV fixture only")
        #endif
    }

    func testUpToControlsAndBackFromStorage() throws {
        try enterDownloads()
        capture("Downloads")
        remote.press(.up)
        expectHeader()
        if app.buttons["Storage"].hasFocus { remote.press(.right) }
        expectFocus(app.buttons["Refresh"])
        remote.press(.select)
        remote.press(.left)
        expectFocus(app.buttons["Storage"])
        remote.press(.select)
        XCTAssertTrue(app.buttons["Refresh inventory"].waitForExistence(timeout: 5))
        capture("Storage")
        remote.press(.menu)
        expectFocus(app.buttons["Storage"])
        remote.press(.up)
        let tab = app.buttons.matching(NSPredicate(
            format: "hasFocus == YES AND label IN %@", ["Tonight", "Find", "Library", "Downloads", "Settings"]
        )).firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 4), app.debugDescription)
    }

    func testBackFromPlayToTabs() throws {
        try enterDownloads()
        remote.press(.menu)
        expectFocus(app.buttons["Downloads"])
        remote.press(.left)
        expectFocus(app.buttons["Library"])
        remote.press(.select)
        XCTAssertTrue(app.buttons["Movies"].waitForExistence(timeout: 4), app.debugDescription)
    }

    func testLeftFromPlayToLibrary() throws {
        try enterDownloads()
        remote.press(.left)
        expectFocus(app.buttons["Library"])
        XCTAssertTrue(app.buttons["Movies"].waitForExistence(timeout: 4), app.debugDescription)
    }

    func testRightFromPlayToSettings() throws {
        try enterDownloads()
        remote.press(.right)
        expectFocus(app.buttons["Settings"])
        XCTAssertTrue(app.buttons["Change profile or add a server"].waitForExistence(timeout: 4))
    }
}
