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
        remote.press(.down)
        expectHeader()
        remote.press(.down)
        expectFocus(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Play'")).firstMatch)
        #else
        throw XCTSkip("Downloads remote tests run only in the local tvOS simulator.")
        #endif
    }

    func testUpToControlsAndBackFromStorage() throws {
        try enterDownloads()
        remote.press(.up)
        expectHeader()
        if app.buttons["Storage"].hasFocus { remote.press(.right) }
        expectFocus(app.buttons["Refresh"])
        remote.press(.select)
        remote.press(.left)
        expectFocus(app.buttons["Storage"])
        remote.press(.select)
        XCTAssertTrue(app.buttons["Refresh inventory"].waitForExistence(timeout: 5))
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
