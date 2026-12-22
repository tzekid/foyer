import XCTest

@MainActor
final class Journey: XCTestCase {
    let remote = XCUIRemote.shared
    let app = XCUIApplication()
    override func setUp() {
        continueAfterFailure = false
    }

    func press(_ key: XCUIRemote.Button, _ count: Int = 1) {
        for _ in 0 ..< count { remote.press(key)
            usleep(370_000) }
    }

    func record(_ name: String) {
        let s = XCTAttachment(screenshot: app.screenshot())
        s.name = name
        s.lifetime = .keepAlways
        add(s)
    }

    func testViewer() throws {
        #if targetEnvironment(simulator)
            app.launchEnvironment = [
                "FOYER_LOCAL": "http://127.0.0.1:18886",
                "FOYER_TEST_USER": "FoyerLab",
                "FOYER_TEST_PASSWORD": "",
                "FOYER_FAIL_FIRST_OPEN": "1"
            ]
            app.launch()
        #else
            throw XCTSkip("Remote automation only runs against the local simulator lab")
        #endif
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'film.'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 18))
        press(.down)
        let offset = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'film.' AND label BEGINSWITH 'Offset'")).firstMatch
        for _ in 0..<12 {
            if offset.exists && offset.hasFocus { break }
            press(.down)
        }
        XCTAssertTrue(offset.wait(for: \.hasFocus, toEqual: true, timeout: 4), app.debugDescription)
        record("Tonight")
        press(.playPause)
        let retry = app.buttons["player.retry"]
        XCTAssertTrue(retry.wait(for: \.hasFocus, toEqual: true, timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Couldn’t open this video"].exists)
        record("Retry")
        press(.select)
        XCTAssertTrue(retry.waitForNonExistence(timeout: 8))
        let surface = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'player.surface.'")).firstMatch
        XCTAssertTrue(surface.wait(for: \.hasFocus, toEqual: true, timeout: 6), app.debugDescription)
        sleep(4)
        record("Playing")
        remote.press(.right)
        record("Scrubber")
        sleep(2)
        press(.playPause)
        sleep(2)
        record("Seek and pause")
        press(.down)
        sleep(1)
        record("Controls")
        XCTAssertTrue(app.buttons["Audio"].wait(for: \.hasFocus, toEqual: true, timeout: 6), app.debugDescription)
        press(.right)
        XCTAssertTrue(app.buttons["Subtitles"].wait(for: \.hasFocus, toEqual: true, timeout: 6))
        press(.select)
        sleep(1)
        record("Subtitle choices")
        press(.menu)
        XCTAssertTrue(app.buttons["Audio"].waitForNonExistence(timeout: 5))

        press(.down)
        let timer = app.buttons["Sleep"]
        XCTAssertTrue(timer.waitForExistence(timeout: 5))
        for _ in 0..<5 {
            if timer.hasFocus { break }
            press(.right)
        }
        XCTAssertTrue(timer.hasFocus)
        press(.select)
        press(.right)
        let fifteen = app.buttons["sleep.15"]
        XCTAssertTrue(fifteen.wait(for: \.hasFocus, toEqual: true, timeout: 4))
        press(.select)
        XCTAssertTrue(fifteen.wait(for: \.isSelected, toEqual: true, timeout: 4))
        press(.right)
        let thirty = app.buttons["sleep.30"]
        XCTAssertTrue(thirty.wait(for: \.hasFocus, toEqual: true, timeout: 4))
        press(.select)
        XCTAssertTrue(thirty.wait(for: \.isSelected, toEqual: true, timeout: 4))
        XCTAssertFalse(fifteen.isSelected)
        record("Sleep timer")
        // The last card is geometrically below another tab. Up still belongs to Sleep.
        press(.right, 2)
        XCTAssertTrue(app.buttons["sleep.60"].wait(for: \.hasFocus, toEqual: true, timeout: 4))
        press(.up)
        XCTAssertTrue(timer.wait(for: \.hasFocus, toEqual: true, timeout: 4), app.debugDescription)
        press(.select)
        XCTAssertTrue(thirty.wait(for: \.hasFocus, toEqual: true, timeout: 4))
        press(.menu)
        XCTAssertTrue(timer.waitForNonExistence(timeout: 4))
        for _ in 0..<2 {
            guard surface.waitForExistence(timeout: 1) else { break }
            XCTAssertTrue(surface.wait(for: \.hasFocus, toEqual: true, timeout: 4))
            press(.menu)
        }
        XCTAssertTrue(offset.wait(for: \.hasFocus, toEqual: true, timeout: 10), app.debugDescription)
        record("Return")
    }
}
