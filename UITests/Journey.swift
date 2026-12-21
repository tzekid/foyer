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
                "FOYER_TEST_PASSWORD": ""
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
        sleep(4)
        record("Playing")
        remote.press(.right)
        record("Scrubber")
        sleep(2)
        press(.playPause)
        sleep(2)
        record("Seek and pause")
        press(.playPause)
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
        for _ in 0..<2 {
            let player = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'player.surface.'")).firstMatch
            guard player.waitForExistence(timeout: 1) else { break }
            XCTAssertTrue(player.wait(for: \.hasFocus, toEqual: true, timeout: 4))
            press(.menu)
        }
        XCTAssertTrue(offset.wait(for: \.hasFocus, toEqual: true, timeout: 10), app.debugDescription)
        record("Return")
    }
}
