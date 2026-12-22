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

    private func openTwoSeasonShow() throws {
        #if targetEnvironment(simulator)
        app.launchEnvironment = [
            "FOYER_LOCAL": "http://127.0.0.1:18886",
            "FOYER_TEST_USER": "FoyerLab",
            "FOYER_TEST_PASSWORD": ""
        ]
        app.launch()
        XCTAssertTrue(app.buttons["Tonight"].wait(for: \.hasFocus, toEqual: true, timeout: 18), app.debugDescription)
        press(.right, 2)
        XCTAssertTrue(app.buttons["Library"].wait(for: \.hasFocus, toEqual: true, timeout: 4))
        press(.select)
        XCTAssertTrue(app.buttons["Movies"].wait(for: \.hasFocus, toEqual: true, timeout: 4))
        press(.down)
        XCTAssertTrue(app.buttons["Shows"].wait(for: \.hasFocus, toEqual: true, timeout: 4))
        press(.select)
        let show = app.cells.matching(NSPredicate(format: "label BEGINSWITH 'Two Seasons'")).firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 7), app.debugDescription)
        if !show.hasFocus { press(.right) }
        XCTAssertTrue(show.wait(for: \.hasFocus, toEqual: true, timeout: 4), app.debugDescription)
        press(.select)
        XCTAssertTrue(app.buttons["playTitle"].wait(for: \.hasFocus, toEqual: true, timeout: 7), app.debugDescription)
        #else
        throw XCTSkip("Disposable Jellyfin only")
        #endif
    }

    private func openShuffleControls(_ scope: String) {
        let surface = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'player.surface.'")).firstMatch
        XCTAssertTrue(surface.wait(for: \.hasFocus, toEqual: true, timeout: 12), app.debugDescription)
        press(.down)
        XCTAssertTrue(app.buttons["Audio"].wait(for: \.hasFocus, toEqual: true, timeout: 5), app.debugDescription)
        press(.right, 2)
        XCTAssertTrue(app.buttons["Up Next"].wait(for: \.hasFocus, toEqual: true, timeout: 4))
        let toggle = app.buttons["queue.shuffle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertEqual(toggle.label, "Turn off shuffle")
        XCTAssertEqual(toggle.value as? String, scope)
    }

    func testShuffleFromOneEpisode() throws {
        try openTwoSeasonShow()
        press(.down, 2)
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'episode.' AND hasFocus == YES")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 4), app.debugDescription)
        press(.select)
        let play = app.buttons["playTitle"]
        XCTAssertTrue(play.wait(for: \.hasFocus, toEqual: true, timeout: 5), app.debugDescription)
        let shuffle = app.buttons["episode.shuffle"]
        XCTAssertTrue(shuffle.waitForExistence(timeout: 5))
        press(.right)
        XCTAssertTrue(shuffle.wait(for: \.hasFocus, toEqual: true, timeout: 4), app.debugDescription)
        XCTAssertEqual(shuffle.label, "Shuffle episodes")
        record("Shuffle from one episode")
        press(.select)
        openShuffleControls("Whole show · 1 of 5")
        press(.menu, 2)
        XCTAssertTrue(shuffle.waitForExistence(timeout: 8), app.debugDescription)
    }

    func testShuffleWholeShowAndAdvance() throws {
        try openTwoSeasonShow()
        press(.right)
        let shuffle = app.buttons["episode.shuffle"]
        XCTAssertTrue(shuffle.wait(for: \.hasFocus, toEqual: true, timeout: 4))
        XCTAssertEqual(shuffle.label, "Shuffle episodes")
        XCTAssertEqual(app.buttons.matching(identifier: "episode.shuffle").count, 1)
        record("Shuffle across both seasons")
        press(.select)
        openShuffleControls("Whole show · 1 of 5")
        record("First shuffled episode")
        press(.select)
        XCTAssertTrue(app.buttons["queue.next"].wait(for: \.hasFocus, toEqual: true, timeout: 4))
        press(.select)
        XCTAssertTrue(app.buttons["queue.next"].waitForNonExistence(timeout: 5))
        openShuffleControls("Whole show · 2 of 5")
        XCTAssertTrue(app.buttons["queue.previous"].exists)
        record("Second shuffled episode")
        press(.menu)
        press(.menu)
        XCTAssertTrue(shuffle.waitForExistence(timeout: 8), app.debugDescription)
    }

    func testShuffleSelectedSeasonAndSwitchOrderDuringPlayback() throws {
        try openTwoSeasonShow()
        press(.down)
        let season = app.buttons["Season 2"]
        if !season.hasFocus { press(.right) }
        XCTAssertTrue(season.wait(for: \.hasFocus, toEqual: true, timeout: 4), app.debugDescription)
        press(.select)
        let shuffle = app.buttons["season.shuffle"]
        XCTAssertTrue(shuffle.wait(for: \.label, toEqual: "Shuffle Season 2", timeout: 6))
        press(.right)
        XCTAssertTrue(shuffle.wait(for: \.hasFocus, toEqual: true, timeout: 4), app.debugDescription)
        record("Shuffle Season 2")
        press(.select)
        openShuffleControls("Season 2 · 1 of 3")
        press(.select)
        press(.right)
        let toggle = app.buttons["queue.shuffle"]
        XCTAssertTrue(toggle.wait(for: \.hasFocus, toEqual: true, timeout: 4))
        record("Episode order within season")
        press(.select)
        XCTAssertTrue(toggle.wait(for: \.label, toEqual: "Shuffle season", timeout: 4))
        XCTAssertTrue(toggle.hasFocus)
        press(.select)
        XCTAssertTrue(toggle.wait(for: \.label, toEqual: "Turn off shuffle", timeout: 4))
        XCTAssertEqual(toggle.value as? String, "Season 2 · 1 of 3")
        press(.up)
        XCTAssertTrue(app.buttons["Up Next"].wait(for: \.hasFocus, toEqual: true, timeout: 4))
        press(.menu)
        XCTAssertTrue(app.buttons["Up Next"].waitForNonExistence(timeout: 5))
        press(.menu)
        XCTAssertTrue(shuffle.waitForExistence(timeout: 8), app.debugDescription)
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
