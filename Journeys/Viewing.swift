import XCTest

#if targetEnvironment(simulator)
@MainActor
final class Viewing: XCTestCase {
    let remote = XCUIRemote.shared
    let app = XCUIApplication()

    private func shot(_ caption: String) {
        let photo = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        photo.name = caption
        photo.lifetime = .keepAlways
        add(photo)
    }

    private func expect(_ control: XCUIElement, _ label: String, timeout: Double = 8,
                        file: StaticString = #filePath, line: UInt = #line) {
        if !control.wait(for: \.hasFocus, toEqual: true, timeout: timeout) {
            shot(label)
            XCTFail("Expected focus on \(label).\n\(app.debugDescription)", file: file, line: line)
        }
    }

    private func enter(_ field: String, _ text: String) {
        let box = app.textFields[field]
        expect(box, field)
        remote.press(.select)
        box.typeText(text)
        func accept(_ label: String) {
            let item = app.buttons[label].firstMatch
            for _ in 0..<4 where !item.hasFocus { remote.press(.down) }
            expect(item, label)
            remote.press(.select)
        }
        let advances = app.buttons["next"].firstMatch.exists
        accept(advances ? "next" : "done")
        if advances, app.buttons["done"].firstMatch.waitForExistence(timeout: 2) { accept("done") }
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4))
        if box.wait(for: \.hasFocus, toEqual: true, timeout: 1.5) { remote.press(.down) }
    }

    private func start(_ viewer: String) throws {
        continueAfterFailure = false
        app.launch()
        guard app.textFields["Server address"].waitForExistence(timeout: 8) else {
            throw XCTSkip("Use a fresh simulator with the disposable server described in Docs/Architecture.md.")
        }
        do {
            shot("Connect")
            enter("Server address", "http://127.0.0.1:18886")
            expect(app.buttons["connect"], "Connect button")
            remote.press(.select)
            XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 3))
            shot("Connection warning")
            remote.press(.up)
            remote.press(.select)
            expect(app.buttons["method"], "Use name and password")
            remote.press(.select)
            enter("Username", viewer)
            if app.secureTextFields.firstMatch.hasFocus { remote.press(.down) }
            expect(app.buttons["connect"], "Sign in")
            shot("Password")
            remote.press(.select)
        }
        let watch = app.cells.firstMatch
        expect(watch, "Watch", timeout: 15)
        shot("Watch")
    }

    func testFromFirstSignInToReturn() throws {
        try start("Movie Night")
        remote.press(.menu)
        expect(app.buttons["tab.Watch"], "Watch tab")
        remote.press(.right)
        expect(app.buttons["tab.Films"], "Films")
        remote.press(.down)
        let film = app.cells.firstMatch
        expect(film, "First film")
        let origin = film.identifier
        shot("Films")
        remote.press(.select)
        expect(app.buttons["play"], "Play")
        shot("Film detail")
        remote.press(.select)
        expect(app.descendants(matching: .any)["video"].firstMatch, "Transport")
        let first = app.staticTexts.matching(NSPredicate(format: "label MATCHES '0:0[1-4]'")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 15), app.debugDescription)
        shot("Playback")
        remote.press(.playPause)
        remote.press(.right)
        XCTAssertTrue(app.staticTexts["previewTime"].waitForExistence(timeout: 5), app.debugDescription)
        shot("Preview")
        remote.press(.menu)
        XCTAssertTrue(app.staticTexts["previewTime"].waitForNonExistence(timeout: 4))
        for _ in 0..<6 { remote.press(.right) }
        XCTAssertTrue(app.staticTexts["previewTime"].waitForExistence(timeout: 4))
        shot("Seek target")
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["previewTime"].waitForNonExistence(timeout: 4))
        let minutes = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '1:0'")).firstMatch
        XCTAssertTrue(minutes.waitForExistence(timeout: 14), app.debugDescription)
        shot("Landed")
        remote.press(.menu)
        remote.press(.menu)
        expect(app.buttons["play"], "Return to film")
        remote.press(.menu)
        expect(app.cells[origin], "Return to origin")
        shot("Returned")
        app.terminate()
        app.launch()
        expect(app.cells.firstMatch, "Resume shelf", timeout: 15)
        remote.press(.menu)
        expect(app.buttons["tab.Watch"], "Watch again")
        remote.press(.right)
        remote.press(.down)
        expect(app.cells[origin], "Restored film")
        remote.press(.select)
        expect(app.buttons["play"], "Resume")
        XCTAssertTrue(app.buttons["play"].label.hasPrefix("Resume"), app.debugDescription)
        shot("Resume")
        remote.press(.select)
        XCTAssertTrue(minutes.waitForExistence(timeout: 15), app.debugDescription)
        shot("Resumed")
        remote.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5) || app.state == .runningBackgroundSuspended)
        app.activate()
        let paused = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Paused'")).firstMatch
        XCTAssertTrue(paused.waitForExistence(timeout: 12), app.debugDescription)
        shot("Back from Home")
        remote.press(.playPause)
        remote.press(.right)
        let later = app.staticTexts.matching(NSPredicate(format: "label MATCHES '1:[1-3][0-9]'")).firstMatch
        XCTAssertTrue(later.waitForExistence(timeout: 12), app.debugDescription)
        shot("Playing after Home")
        remote.press(.menu)
        remote.press(.menu)
        expect(app.buttons["play"], "Returned after resume")
    }
}
#endif
