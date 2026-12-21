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
        record("Tonight")
        press(.playPause)
        sleep(5)
        record("Playing")
        press(.right)
        sleep(3)
        press(.playPause)
        sleep(2)
        record("Seek and pause")
        press(.playPause)
        press(.down)
        sleep(1)
        record("Controls")
        XCTAssertTrue(app.buttons["Audio"].waitForExistence(timeout: 6))
        press(.right)
        press(.select)
        sleep(1)
        record("Subtitle choices")
        press(.menu)
        sleep(2)
        press(.menu)
        sleep(1)
        press(.menu)
        sleep(2)
        XCTAssertFalse(app.buttons["Audio"].exists)
        XCTAssertTrue(row.isHittable)
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        record("Return")
    }
}
