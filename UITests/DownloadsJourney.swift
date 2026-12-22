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

    private func enterDownloads(_ fixture: String = "1") throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        app.launchEnvironment = ["FOYER_FIXTURE": fixture, "FOYER_LOCAL": "http://127.0.0.1:18887"]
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
        expectFocus(review)
        remote.press(.select)
        let old = app.buttons["storage.old"]
        expectFocus(old)
        capture("Space needed")
        remote.press(.menu)
        expectFocus(review)
        remote.press(.menu)
        expectFocus(result)
        remote.press(.right)
        expectFocus(app.buttons["Library"])
        remote.press(.down)
        expectFocus(app.buttons["Movies"])
        remote.press(.select)
        let poster = app.cells["film.film"]
        expectFocus(poster)
        remote.press(.menu)
        expectFocus(app.buttons["Movies"])
        remote.press(.left)
        expectFocus(app.buttons["Find"])
        #else
        throw XCTSkip("Local TV fixture only")
        #endif
    }

    func testSeasonChoiceReviewAndCancel() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        app.launchEnvironment = ["FOYER_FIXTURE": "1"]
        app.launch()
        expectFocus(app.buttons["Tonight"])
        remote.press(.right)
        expectFocus(app.buttons["Find"])
        remote.press(.down)
        let single = app.buttons["find.title.sample"]
        XCTAssertTrue(single.waitForExistence(timeout: 8))
        if !single.hasFocus { remote.press(.down) }
        expectFocus(single)
        remote.press(.down)
        let result = app.buttons["find.title.seasons"]
        expectFocus(result)
        remote.press(.select)
        expectFocus(app.buttons["find.season.1"])
        XCTAssertTrue(app.buttons["find.version.part-1"].exists)
        remote.press(.right)
        remote.press(.select)
        let second = app.buttons["find.version.part-2"]
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        remote.press(.down)
        expectFocus(second)
        capture("Choose season")
        remote.press(.select)
        expectFocus(app.buttons["find.watch"])
        remote.press(.select)
        XCTAssertTrue(app.buttons["Confirm download"].waitForExistence(timeout: 5))
        capture("Confirmation")
        remote.press(.menu)
        expectFocus(app.buttons["find.watch"])
        remote.press(.menu)
        expectFocus(second)
        remote.press(.menu)
        expectFocus(result)
        #else
        throw XCTSkip("Local TV fixture only")
        #endif
    }

    func testKeepAnActiveDownload() throws {
        try enterDownloads("queue")
        remote.press(.down)
        let active = app.buttons["download.job"]
        expectFocus(active)
        capture("Queue")
        remote.press(.down)
        expectFocus(app.buttons["download.pending"])
        remote.press(.up)
        expectFocus(active)
        remote.press(.select)
        let keep = app.buttons["Keep downloading"]
        expectFocus(keep)
        capture("Cancellation review")
        remote.press(.right)
        expectFocus(app.buttons["Stop and remove…"])
        remote.press(.select)
        XCTAssertTrue(app.buttons["Remove permanently"].waitForExistence(timeout: 4))
        capture("Removal confirmation")
        remote.press(.menu)
        XCTAssertTrue(app.buttons["Remove permanently"].waitForNonExistence(timeout: 5))
        expectFocus(app.buttons["Stop and remove…"])
        remote.press(.left)
        expectFocus(keep)
        remote.press(.select)
        expectFocus(active)
        remote.press(.menu)
        expectFocus(app.buttons["Downloads"])
    }

    func testProfileSelectorAndBackKeepTheSignedInAccount() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        app.launchEnvironment = ["FOYER_FIXTURE": "1"]
        app.launch()
        expectFocus(app.buttons["Tonight"])
        for _ in 0..<5 { remote.press(.right) }
        expectFocus(app.buttons["profiles"])
        remote.press(.select)
        let picker = app.staticTexts["Who’s watching?"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5), app.debugDescription)
        capture("Choose profile")
        remote.press(.menu)
        expectFocus(app.buttons["Tonight"])
        XCTAssertTrue(app.buttons["profiles"].exists)
        XCTAssertFalse(picker.exists)
        #else
        throw XCTSkip("Local TV fixture only")
        #endif
    }

    func testBackLeavesSignInStepsWithoutExiting() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        app.launchEnvironment = ["FOYER_LOCAL": "http://127.0.0.1:18887"]
        app.launch()
        let server = app.textFields["server"]
        XCTAssertTrue(server.waitForExistence(timeout: 8))
        expectFocus(server)
        remote.press(.down)
        let quick = app.buttons["quickConnect"]
        expectFocus(quick)
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["654321"].waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(app.staticTexts["127.0.0.1"].exists)
        capture("Quick Connect")
        remote.press(.menu)
        expectFocus(quick)
        remote.press(.down)
        let manual = app.buttons["credentials"]
        expectFocus(manual)
        remote.press(.select)
        expectFocus(app.textFields["username"])
        capture("Manual sign in")
        remote.press(.menu)
        expectFocus(manual)
        XCTAssertTrue(server.exists)
        XCTAssertFalse(app.textFields["username"].exists)
        #else
        throw XCTSkip("Local TV fixture only")
        #endif
    }

    func testSearchLocalAndFileListWithoutLosingTheFocusedTitle() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        app.launchEnvironment = ["FOYER_FIXTURE": "1"]
        app.launch()
        expectFocus(app.buttons["Tonight"])
        remote.press(.right)
        expectFocus(app.buttons["Find"])
        remote.press(.select)
        expectFocus(app.textFields["find"])
        remote.press(.select)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.typeText("film")
        remote.press(.menu)
        expectFocus(app.textFields["find"])

        let result = app.buttons["find.title.result"]
        XCTAssertTrue(result.waitForExistence(timeout: 6))
        let first = app.buttons["find.library.local0"]
        let last = app.buttons["find.library.local5"]
        XCTAssertTrue(first.waitForExistence(timeout: 3))
        XCTAssertTrue(last.waitForExistence(timeout: 3))
        XCTAssertGreaterThanOrEqual(first.frame.minY, app.textFields["find"].frame.maxY)
        XCTAssertGreaterThan(last.frame.minY, first.frame.maxY)
        XCTAssertGreaterThan(result.frame.minY, last.frame.maxY)
        XCTAssertLessThanOrEqual(result.frame.maxY, app.frame.height - 44)
        for i in 0..<6 {
            remote.press(.down)
            expectFocus(app.buttons["find.library.local\(i)"])
        }
        remote.press(.down)
        expectFocus(result)
        XCTAssertTrue(app.staticTexts["This overview arrived after the results."].waitForExistence(timeout: 6))
        expectFocus(result)
        capture("Combined search")
        remote.press(.select)
        expectFocus(app.buttons["Review storage"])
        remote.press(.menu)
        expectFocus(result)
        remote.press(.menu)
        expectFocus(app.buttons["Find"])
        #else
        throw XCTSkip("Local TV fixture only")
        #endif
    }

    func testSearchSeparatesEpisodesAndKeepsBothSourcesInReach() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        app.launchEnvironment = ["FOYER_FIXTURE": "1"]
        app.launch()
        expectFocus(app.buttons["Tonight"])
        remote.press(.right)
        expectFocus(app.buttons["Find"])
        remote.press(.select)
        let search = app.textFields["find"]
        expectFocus(search)
        remote.press(.select)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.typeText("show")
        remote.press(.menu)
        expectFocus(search)
        let otherSource = app.buttons["find.title.result"]
        XCTAssertTrue(otherSource.waitForExistence(timeout: 6))
        XCTAssertLessThanOrEqual(otherSource.frame.maxY, app.frame.height - 44)
        XCTAssertTrue(app.staticTexts["Episodes (132)"].waitForExistence(timeout: 4))
        for i in 0..<5 {
            remote.press(.down)
            expectFocus(app.buttons["find.library.local\(i)"])
        }
        remote.press(.down)
        expectFocus(app.buttons["find.allLocal"])
        capture("Mixed large")
        remote.press(.select)
        expectFocus(app.buttons["find.library.local5"])
        for _ in 0..<6 { remote.press(.up) }
        expectFocus(search)
        remote.press(.right)
        remote.press(.right)
        let menu = app.buttons["find.source"]
        XCTAssertTrue(menu.hasFocus || menu.descendants(matching: .any)
            .matching(NSPredicate(format: "hasFocus == YES")).firstMatch.exists)
        remote.press(.select)
        let episodes = app.cells.containing(.any, identifier: "Episodes (132)").firstMatch
        XCTAssertTrue(episodes.waitForExistence(timeout: 4), app.debugDescription)
        capture("Sources")
        for _ in 0..<2 {
            if episodes.hasFocus { break }
            remote.press(.down)
        }
        expectFocus(episodes)
        remote.press(.select)
        let firstEpisode = app.buttons["find.library.episode0"]
        XCTAssertTrue(firstEpisode.waitForExistence(timeout: 5))
        remote.press(.down)
        expectFocus(firstEpisode)
        XCTAssertTrue(firstEpisode.label.hasPrefix("Episode 1"), firstEpisode.label)
        XCTAssertTrue(firstEpisode.label.contains("Film club"))
        XCTAssertTrue(firstEpisode.label.contains("S1 E1"))
        capture("Episode matches")
        remote.press(.menu)
        expectFocus(app.buttons["Find"])
        #else
        throw XCTSkip("Local TV fixture only")
        #endif
    }

    func testNoResultsLetsTheRemoteClearAndRecover() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        app.launchEnvironment = ["FOYER_FIXTURE": "1"]
        app.launch()
        expectFocus(app.buttons["Tonight"])
        remote.press(.right)
        expectFocus(app.buttons["Find"])
        remote.press(.select)
        let search = app.textFields["find"]
        expectFocus(search)
        remote.press(.select)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.typeText("none")
        remote.press(.menu)
        expectFocus(search)
        let empty = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'No results'")).firstMatch
        XCTAssertTrue(empty.waitForExistence(timeout: 6))
        remote.press(.down)
        let clear = app.buttons.matching(NSPredicate(format: "label == 'Clear search' AND hasFocus == YES")).firstMatch
        XCTAssertTrue(clear.waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertGreaterThan(clear.frame.minY, search.frame.maxY)
        remote.press(.select)
        expectFocus(search)
        XCTAssertTrue(app.buttons["find.title.sample"].waitForExistence(timeout: 6))
        #else
        throw XCTSkip("Local TV fixture only")
        #endif
    }

    func testBulkHistoryChangesRequireConfirmation() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        app.launchEnvironment = ["FOYER_FIXTURE": "1"]
        app.launch()
        expectFocus(app.buttons["Tonight"])
        remote.press(.right)
        remote.press(.right)
        expectFocus(app.buttons["Library"])
        remote.press(.down)
        remote.press(.down)
        expectFocus(app.buttons["Shows"])
        remote.press(.select)
        expectFocus(app.cells["film.series0"])
        remote.press(.select)
        expectFocus(app.buttons["playTitle"])
        let watched = app.buttons["title.watched"]
        for _ in 0..<5 {
            if watched.hasFocus { break }
            remote.press(.right)
        }
        expectFocus(watched)
        remote.press(.select)
        let apply = app.buttons["Mark all watched"]
        XCTAssertTrue(apply.waitForExistence(timeout: 4))
        capture("Confirm all episodes")
        remote.press(.menu)
        XCTAssertTrue(apply.waitForNonExistence(timeout: 4))
        expectFocus(watched)
        XCTAssertEqual(watched.label, "Mark watched")
        #else
        throw XCTSkip("Local TV fixture only")
        #endif
    }

    func testShuffleWithAnEmptySeasonAndASingleStory() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        app.launchEnvironment = ["FOYER_FIXTURE": "1"]
        app.launch()
        expectFocus(app.buttons["Tonight"])
        remote.press(.right)
        remote.press(.right)
        expectFocus(app.buttons["Library"])
        remote.press(.down)
        remote.press(.down)
        expectFocus(app.buttons["Shows"])
        remote.press(.select)
        expectFocus(app.cells["film.series0"])
        remote.press(.right)
        expectFocus(app.cells["film.series1"])
        remote.press(.select)
        let shuffle = app.buttons["episode.shuffle"]
        XCTAssertTrue(shuffle.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["playTitle"].exists)
        XCTAssertFalse(app.buttons["season.shuffle"].exists)
        let seasons = app.buttons["season.picker"]
        XCTAssertTrue(seasons.waitForExistence(timeout: 4), app.debugDescription)
        capture("Empty season with playable show")
        remote.press(.down)
        remote.press(.select)
        let second = app.cells.containing(.any, identifier: "Season 2").firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 5), app.debugDescription)
        remote.press(.down)
        expectFocus(second)
        remote.press(.select)
        let season = app.buttons["season.shuffle"]
        XCTAssertTrue(season.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(season.label, "Shuffle Season 2")
        capture("Compact season selector")
        remote.press(.menu)
        expectFocus(app.cells["film.series1"])
        remote.press(.right)
        expectFocus(app.cells["film.series2"])
        remote.press(.select)
        expectFocus(app.buttons["playTitle"])
        XCTAssertFalse(shuffle.exists)
        capture("No shuffle for a single story")
        #else
        throw XCTSkip("Local TV fixture only")
        #endif
    }

    func testFilterEpisodesByEraAndReturnToAll() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        app.launchEnvironment = ["FOYER_FIXTURE": "1"]
        app.launch()
        expectFocus(app.buttons["Tonight"])
        remote.press(.right)
        remote.press(.right)
        expectFocus(app.buttons["Library"])
        remote.press(.down)
        remote.press(.down)
        expectFocus(app.buttons["Shows"])
        remote.press(.select)
        expectFocus(app.cells["film.series0"])
        remote.press(.select)
        expectFocus(app.buttons["playTitle"])
        remote.press(.right)
        let shuffle = app.buttons["episode.shuffle"]
        expectFocus(shuffle)
        XCTAssertEqual(shuffle.label, "Shuffle episodes")
        capture("Shuffle episodes")
        remote.press(.right)
        remote.press(.right)
        let eras = app.buttons["episode.eras"]
        XCTAssertTrue(eras.exists, app.debugDescription)
        remote.press(.select)
        let later = app.cells.containing(.any, identifier: "Later").firstMatch
        XCTAssertTrue(later.waitForExistence(timeout: 4))
        capture("Choose era")
        remote.press(.down)
        remote.press(.down)
        expectFocus(later)
        remote.press(.select)
        let eraShuffle = app.buttons["episode.shuffle"]
        XCTAssertTrue(eraShuffle.waitForExistence(timeout: 4))
        XCTAssertEqual(eraShuffle.label, "Shuffle era")
        XCTAssertTrue(app.buttons["playTitle"].label.contains("E195"))
        capture("Filtered era")
        remote.press(.select)
        let all = app.cells.containing(.any, identifier: "All eras").firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 4))
        for _ in 0..<2 where !all.hasFocus { remote.press(.up) }
        expectFocus(all)
        remote.press(.select)
        XCTAssertTrue(app.buttons["playTitle"].label.contains("E171"))
        XCTAssertEqual(shuffle.label, "Shuffle episodes")
        #else
        throw XCTSkip("Local TV fixture only")
        #endif
    }

    func testSeasonOpensAtResumeAndJumpsToAnotherRange() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        app.launchEnvironment = ["FOYER_FIXTURE": "1"]
        app.launch()
        expectFocus(app.buttons["Tonight"])
        remote.press(.right)
        remote.press(.right)
        expectFocus(app.buttons["Library"])
        remote.press(.down)
        expectFocus(app.buttons["Movies"])
        remote.press(.down)
        expectFocus(app.buttons["Shows"])
        remote.press(.select)
        expectFocus(app.cells["film.series0"])
        remote.press(.select)
        let current = app.cells["episode.part171"]
        XCTAssertTrue(current.waitForExistence(timeout: 8), app.debugDescription)
        capture("Resume in a long season")
        XCTAssertLessThan(current.frame.midY, app.frame.height)
        expectFocus(app.buttons["playTitle"])
        let menu = app.buttons["episode.jumps"]
        remote.press(.right)
        expectFocus(app.buttons["episode.shuffle"])
        remote.press(.right)
        capture("Menu entry")
        XCTAssertTrue(menu.hasFocus || menu.descendants(matching: .any)
            .matching(NSPredicate(format: "hasFocus == YES")).firstMatch.exists, app.debugDescription)
        remote.press(.select)
        let second = app.cells.containing(.any, identifier: "S1 E26 – S1 E50").firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 5), app.debugDescription)
        remote.press(.down)
        expectFocus(second)
        remote.press(.select)
        let target = app.cells["episode.part26"]
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        XCTAssertLessThan(target.frame.midY, app.frame.height)
        capture("Range selected")
        remote.press(.down)
        expectFocus(target)
        capture("Jump to 26")
        remote.press(.down)
        expectFocus(app.cells["episode.part27"])
        remote.press(.menu)
        expectFocus(app.cells["film.series0"])
        #else
        throw XCTSkip("Local TV fixture only")
        #endif
    }

    func testRetryAfterPageFailureIsVisibleAndEntersTheNewRow() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        app.launchEnvironment = ["FOYER_FIXTURE": "1"]
        app.launch()
        expectFocus(app.buttons["Tonight"])
        remote.press(.right)
        remote.press(.right)
        expectFocus(app.buttons["Library"])
        remote.press(.down)
        expectFocus(app.buttons["Movies"])
        remote.press(.down)
        expectFocus(app.buttons["Shows"])
        remote.press(.select)
        expectFocus(app.cells["film.series0"])
        let top = app.cells["film.series0"].frame.minY
        remote.press(.down)
        expectFocus(app.cells["film.series6"])
        remote.press(.down)
        let retry = app.cells["grid.footer"]
        expectFocus(retry)
        XCTAssertEqual(retry.label, "Try again")
        XCTAssertLessThanOrEqual(retry.frame.maxY, app.frame.height - 44)
        capture("Retry next page")
        remote.press(.select)
        let next = app.cells["film.series12"]
        expectFocus(next)
        capture("After retry")
        XCTAssertGreaterThanOrEqual(app.cells["film.series6"].frame.minY, top - 4)
        XCTAssertLessThanOrEqual(next.frame.maxY, app.frame.height - 44)
        remote.press(.up)
        expectFocus(app.cells["film.series6"])
        remote.press(.menu)
        expectFocus(app.buttons["Shows"])
        #else
        throw XCTSkip("Local TV fixture only")
        #endif
    }

    func testTonightKeepsSixWholeRowsAcrossSectionChanges() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        app.launchEnvironment = ["FOYER_FIXTURE": "1"]
        app.launch()
        expectFocus(app.buttons["Tonight"])
        let first = app.buttons["film.film"]
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        let top = first.frame.minY
        let bottom = app.buttons["film.grid5"].frame.maxY
        for _ in 0..<10 { remote.press(.down) }
        let current = app.buttons["film.grid9"]
        expectFocus(current)
        let selectedY = current.frame.midY
        capture("Leaving Tonight")
        remote.press(.right)
        expectFocus(app.buttons["Find"])
        remote.press(.left)
        expectFocus(app.buttons["Tonight"])
        XCTAssertTrue(current.waitForExistence(timeout: 4))
        capture("Return to Tonight")
        XCTAssertEqual(current.frame.midY, selectedY, accuracy: 5)
        let visible = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'film.'"))
            .allElementsBoundByIndex.map(\.frame).filter {
                $0.height > 0 && $0.minY >= top - 4 && $0.maxY <= bottom + 4
            }
        XCTAssertEqual(visible.count, 6)
        remote.press(.down)
        expectFocus(current)
        XCTAssertEqual(current.frame.midY, selectedY, accuracy: 5)
        #else
        throw XCTSkip("Local TV fixture only")
        #endif
    }

    func testMovieGridStaysOnTheSameColumnAcrossPageBoundaries() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        app.launchEnvironment = ["FOYER_FIXTURE": "1"]
        app.launch()
        expectFocus(app.buttons["Tonight"])
        remote.press(.right)
        remote.press(.right)
        expectFocus(app.buttons["Library"])
        remote.press(.down)
        expectFocus(app.buttons["Movies"])
        remote.press(.select)
        let first = app.cells["film.film"]
        expectFocus(first)
        let last = app.cells["film.grid11"]
        XCTAssertTrue(last.waitForExistence(timeout: 4))
        let top = first.frame.minY
        XCTAssertGreaterThan(top, 65)
        XCTAssertLessThanOrEqual(last.frame.maxY, app.frame.height - 44)
        remote.press(.right)
        for row in 1...14 {
            remote.press(.down)
            let poster = app.cells["film.grid\(6 * row + 1)"]
            expectFocus(poster)
            XCTAssertGreaterThanOrEqual(poster.frame.minY, top - 4)
            XCTAssertLessThanOrEqual(poster.frame.maxY, app.frame.height - 44)
        }
        let current = app.cells["film.grid85"]
        capture("Page two")
        let priorRow = app.cells["film.grid79"].frame
        XCTAssertGreaterThanOrEqual(priorRow.minY, top - 4, "Previous row was clipped above the usable area.")
        XCTAssertLessThanOrEqual(priorRow.maxY, current.frame.minY)
        remote.press(.select)
        XCTAssertTrue(app.buttons["playTitle"].waitForExistence(timeout: 4), app.debugDescription)
        remote.press(.menu)
        expectFocus(current)
        remote.press(.up)
        expectFocus(app.cells["film.grid79"])
        remote.press(.menu)
        expectFocus(app.buttons["Movies"])
        #else
        throw XCTSkip("Local TV fixture only")
        #endif
    }

    func testRequestOneSeasonAndReturnToUpdatedResults() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        app.launchEnvironment = ["FOYER_FIXTURE": "1", "FOYER_LOCAL": "http://127.0.0.1:18887"]
        app.launch()
        expectFocus(app.buttons["Tonight"])
        for _ in 0..<4 { remote.press(.right) }
        let settings = app.buttons["Settings"]
        expectFocus(settings)
        remote.press(.select)
        expectFocus(app.buttons["settings.Playback"])
        for _ in 0..<3 { remote.press(.down) }
        let services = app.buttons["settings.Services & Safety"]
        expectFocus(services)
        remote.press(.select)
        let connect = app.buttons["seerr.connect"]
        let disconnect = app.buttons["seerr.disconnect"]
        if disconnect.exists {
            expectFocus(disconnect)
            XCTAssertTrue(disconnect.label.contains("127.0.0.1"))
            remote.press(.select)
        }
        expectFocus(connect)
        remote.press(.select)
        let server = app.textFields["seerr.login.server"]
        expectFocus(server)
        capture("Connect Seerr")
        func fill(_ field: XCUIElement, _ value: String) {
            expectFocus(field)
            remote.press(.select)
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
            app.typeText(value)
            remote.press(.menu)
            expectFocus(field)
            remote.press(.down)
        }
        fill(server, "http://127.0.0.1:18887")
        fill(app.textFields["seerr.login.email"], "test@example.invalid")
        fill(app.secureTextFields["seerr.login.password"], "local")
        expectFocus(app.buttons["seerr.login.submit"])
        remote.press(.select)
        expectFocus(services)
        XCTAssertTrue(disconnect.waitForExistence(timeout: 6), app.debugDescription)
        capture("Connected service")
        remote.press(.menu)
        expectFocus(settings)
        for _ in 0..<3 { remote.press(.left) }
        expectFocus(app.buttons["Find"])
        remote.press(.select)
        expectFocus(app.textFields["find"])
        let request = app.buttons["Request via Seerr"]
        for _ in 0..<5 {
            if request.hasFocus { break }
            remote.press(.right)
        }
        expectFocus(request)
        remote.press(.select)
        expectFocus(app.textFields["seerr.search"])
        let match = app.buttons["seerr.item.tv:9"]
        XCTAssertTrue(match.waitForExistence(timeout: 5))
        remote.press(.down)
        expectFocus(match)
        remote.press(.select)
        let second = app.buttons["seerr.season.2"]
        expectFocus(second)
        remote.press(.down)
        let send = app.buttons["seerr.request"]
        expectFocus(send)
        XCTAssertTrue(send.label.contains("Season 2"))
        remote.press(.select)
        let review = app.sheets.firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        XCTAssertTrue(review.label.contains("Season 2"))
        capture("Review request")
        let confirm = review.buttons.matching(NSPredicate(format: "label == 'Confirm request' AND hasFocus == YES")).firstMatch
        if !confirm.exists { remote.press(.up) }
        XCTAssertTrue(confirm.waitForExistence(timeout: 4), app.debugDescription)
        remote.press(.select)
        let progress = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Downloading' AND label CONTAINS '65'")).firstMatch
        XCTAssertTrue(progress.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertFalse(send.exists)
        remote.press(.menu)
        expectFocus(match)
        XCTAssertTrue(progress.waitForExistence(timeout: 6), app.debugDescription)
        capture("Request after Back")
        remote.press(.menu)
        expectFocus(request)
        #else
        throw XCTSkip("Disposable request service only")
        #endif
    }

    private func openArchive(_ mode: String) throws -> XCUIElement {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        app.launchEnvironment = ["FOYER_FIXTURE": mode, "FOYER_LOCAL": "http://127.0.0.1:18887"]
        app.launch()
        expectFocus(app.buttons["Tonight"])
        remote.press(.right)
        remote.press(.right)
        expectFocus(app.buttons["Library"])
        remote.press(.select)
        expectFocus(app.buttons["Movies"])
        remote.press(.down)
        expectFocus(app.buttons["Shows"])
        remote.press(.down)
        let archived = app.buttons["library.archived"]
        expectFocus(archived)
        remote.press(.select)
        let first = app.buttons["archive.item." + String(repeating: "a", count: 32)]
        expectFocus(first)
        return first
        #else
        throw XCTSkip("Synthetic archive only")
        #endif
    }

    func testBackupsStaySeparateAndStoragePreviewCanBeDeclined() throws {
        let first = try openArchive("space")
        let backup = app.buttons["archive.item." + String(repeating: "d", count: 32)]
        XCTAssertFalse(backup.exists)
        capture("Archived without backups")
        remote.press(.right)
        let episode = app.buttons["archive.item." + String(repeating: "b", count: 32)]
        expectFocus(episode)
        remote.press(.select)
        let preview = app.buttons["archive.action.makeRoom"]
        expectFocus(preview)
        remote.press(.select)
        let keep = app.buttons["Keep on server"]
        expectFocus(keep)
        remote.press(.right)
        expectFocus(app.buttons["space.approve"])
        remote.press(.select)
        let dialog = app.sheets.firstMatch
        XCTAssertTrue(dialog.waitForExistence(timeout: 4))
        XCTAssertTrue(dialog.label.contains("Sample show"))
        capture("Make room confirmation")
        remote.press(.menu)
        XCTAssertTrue(dialog.waitForNonExistence(timeout: 4))
        expectFocus(app.buttons["space.approve"])
        remote.press(.left)
        expectFocus(keep)
        remote.press(.select)
        expectFocus(preview)
        remote.press(.menu)
        expectFocus(episode)
        remote.press(.up)
        let backups = app.buttons["archive.filter.backups"]
        for _ in 0..<3 where !backups.hasFocus { remote.press(.right) }
        expectFocus(backups)
        remote.press(.select)
        XCTAssertTrue(backup.waitForExistence(timeout: 4))
        if !backup.hasFocus { remote.press(.down) }
        expectFocus(backup)
        XCTAssertFalse(first.exists)
        capture("Backups only")
        remote.press(.select)
        expectFocus(app.buttons["archive.action.library"])
        XCTAssertFalse(app.buttons["archive.action.restore"].exists)
        capture("Open local backup")
        remote.press(.menu)
        expectFocus(backup)
        remote.press(.menu)
        expectFocus(app.buttons["library.archived"])
    }

    func testArchivedMovieAndBlockedEpisode() throws {
        let first = try openArchive("cloud")
        let archived = app.buttons["library.archived"]
        capture("Archived")
        remote.press(.select)
        let restore = app.buttons["archive.action.restore"]
        expectFocus(restore)
        remote.press(.select)
        let dialog = app.sheets.firstMatch
        XCTAssertTrue(dialog.waitForExistence(timeout: 4))
        XCTAssertTrue(dialog.label.contains("Open Water"))
        capture("Confirm restore")
        remote.press(.menu)
        expectFocus(restore)
        remote.press(.menu)
        expectFocus(first)
        remote.press(.right)
        let second = app.buttons["archive.item." + String(repeating: "b", count: 32)]
        expectFocus(second)
        remote.press(.select)
        let review = app.buttons["archive.action.storage"]
        expectFocus(review)
        XCTAssertFalse(restore.isEnabled)
        capture("Archive shortfall")
        remote.press(.select)
        XCTAssertTrue(app.buttons["Refresh inventory"].waitForExistence(timeout: 6))
        remote.press(.menu)
        expectFocus(review)
        remote.press(.menu)
        expectFocus(second)
        remote.press(.menu)
        expectFocus(archived)
    }

    func testLongQueueAndSeasonStorageReview() throws {
        try enterDownloads("queue")
        for id in ["job", "pending"] + (3...9).map({ "ready\($0)" }) {
            remote.press(.down)
            expectFocus(app.buttons["download." + id])
        }
        let visible = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'download.'"))
            .allElementsBoundByIndex.filter { $0.isHittable && $0.frame.maxY <= app.frame.maxY - 26 &&
                $0.frame.minY >= app.buttons["Refresh"].frame.maxY }
        XCTAssertGreaterThanOrEqual(visible.count, 5, app.debugDescription)
        capture("Deep queue")
        for _ in 0..<10 { remote.press(.up) }
        expectHeader()
        let storage = app.buttons["Storage"]
        if !storage.hasFocus { remote.press(.left) }
        expectFocus(storage)
        remote.press(.select)
        let show = app.buttons["storage.show"]
        XCTAssertTrue(show.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["storage.part1"].exists)
        remote.press(.down)
        XCTAssertTrue(show.hasFocus || show.descendants(matching: .any)
            .matching(NSPredicate(format: "hasFocus == YES")).firstMatch.exists, app.debugDescription)
        capture("Grouped storage")
        remote.press(.select)
        let first = app.cells.containing(.any, identifier: "Season 1 · 5.10 GB").firstMatch
        expectFocus(first)
        capture("Review choices")
        remote.press(.select)
        let keep = app.buttons["Keep this title"]
        expectFocus(keep)
        XCTAssertTrue(app.staticTexts["Season 1"].exists)
        capture("Review season")
        remote.press(.right)
        expectFocus(app.buttons["Remove permanently…"])
        remote.press(.select)
        let decision = app.sheets.firstMatch
        XCTAssertTrue(decision.waitForExistence(timeout: 4))
        XCTAssertTrue(decision.label.contains("Season 1"))
        capture("Confirm season")
        remote.press(.menu)
        expectFocus(app.buttons["Remove permanently…"])
        remote.press(.left)
        expectFocus(keep)
        remote.press(.select)
        XCTAssertTrue(show.waitForExistence(timeout: 5))
        remote.press(.menu)
        expectFocus(storage)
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
        remote.press(.select)
        expectFocus(app.buttons["settings.Playback"])
        remote.press(.down)
        let category = app.buttons["settings.Living Room"]
        expectFocus(category)
        remote.press(.select)
        let wall = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Start cover wall when idle'")).firstMatch
        expectFocus(wall)
        capture("Living Room entry")
        remote.press(.menu)
        expectFocus(category)
    }
}
