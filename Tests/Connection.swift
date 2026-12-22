import XCTest
import SwiftUI
import MPVUI
import JellyfinAPI
@testable import Foyer

@MainActor
final class Connection: XCTestCase {
    // All endpoints are isolated lab instances. No remote clicks or audio output.
    private func localSession() async throws -> Jelly {
        let url = URL(string: "http://127.0.0.1:18886")!
        let c = Account.connect(url, device: "foyer-integration")
        let login = try await c.signIn(username: "FoyerLab", password: "")
        return Jelly(try Account.decode(login, server: url, device: "foyer-integration"))
    }

    private func awaitValue(file: StaticString = #filePath, line: UInt = #line, _ check: () -> Bool) async throws {
        let end = Date().addingTimeInterval(15)
        while !check() && Date() < end { try await Task.sleep(for: .milliseconds(125)) }
        XCTAssertTrue(check(), file: file, line: line)
    }

    private func peer(_ name: String) async throws -> Room {
        let url = URL(string: "http://127.0.0.1:18886")!
        let c = Account.connect(url, device: name)
        let login = try await c.signIn(username: "FoyerLab", password: "")
        return Room(try Account.decode(login, server: url, device: name))
    }

    func testTwoSessions() async throws {
        #if targetEnvironment(simulator)
        let tv = try await peer("foyer-screen")
        let phone = try await peer("foyer-controller")
        let loop = Task { await tv.party.listen(tv) }
        defer { loop.cancel() }
        try await awaitValue { tv.party.online }
        let controller = phone.jelly.client
        let movies = try await phone.jelly.library(.movies,query:"Offset")
        let film = try XCTUnwrap(movies.first)
        let find = Paths.getSessions(parameters: .init(controllableByUserID: phone.jelly.profile.user, activeWithinSeconds:120))
        var destination: String?
        for _ in 0..<25 {
            let peers = try await controller.send(find).value
            destination = peers.first { $0.deviceID == tv.jelly.profile.device && $0.userID == phone.jelly.profile.user }?.id
            if destination != nil { break }
            try await Task.sleep(for:.milliseconds(160))
        }
        let id = try XCTUnwrap(destination)
        _ = try await controller.send(Paths.play(sessionID:id, parameters:.init(playCommand:.playNow,itemIDs:[film.id],startPositionTicks:50_000_000)))
        try await awaitValue { tv.playing != nil }
        let video = try XCTUnwrap(tv.playing)
        XCTAssertEqual(video.film.id, film.id)
        XCTAssertEqual(video.start,5)
        let model = ScreenModel(video, jelly:tv.jelly) { _ in tv.playing=nil }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene:scene)
        window.rootViewController = UIHostingController(rootView: MPVVideoPlayer(player:model.player))
        window.windowLevel = .alert
        window.isHidden = false
        model.party = tv.party
        tv.party.screen = model
        let task = Task { await model.observe() }
        defer { task.cancel(); model.player.stop(); window.isHidden=true }
        try await awaitValue { model.ready && model.confirmed > 5 }
        XCTAssertEqual(model.player.volume,0)
        _ = try await controller.send(Paths.sendPlaystateCommand(sessionID:id,command:"Pause"))
        try await awaitValue { model.player.isPaused }
        _ = try await controller.send(Paths.sendPlaystateCommand(sessionID:id,command:"Seek",seekPositionTicks:240_000_000))
        try await awaitValue { !model.committing && abs(model.confirmed-24)<1.2 }
        _ = try await controller.send(Paths.sendPlaystateCommand(sessionID:id,command:"Unpause"))
        try await awaitValue { !model.player.isPaused && model.confirmed>24 }
        _ = try await controller.send(Paths.sendPlaystateCommand(sessionID:id,command:"Stop"))
        try await awaitValue { model.closing && tv.playing == nil }
        loop.cancel()
        try await tv.jelly.client.signOut()
        try await controller.signOut()
        #else
        throw XCTSkip("Local fixture only")
        #endif
    }

    func testSyncPlay() async throws {
        #if targetEnvironment(simulator)
        let first = try await peer("foyer-roomA")
        let last = try await peer("foyer-roomB")
        let host = Task { await first.party.listen(first) }
        let guest = Task { await last.party.listen(last) }
        defer { host.cancel(); guest.cancel() }
        try await awaitValue { first.party.online && last.party.online }
        await first.party.join()
        let group = try XCTUnwrap(first.party.active)
        await last.party.list()
        XCTAssertTrue(last.party.groups.contains { $0.groupID == group.groupID })
        await last.party.join(group)
        let movies = try await first.jelly.library(.movies,query:"Offset")
        let film = try XCTUnwrap(movies.first)
        try await first.party.queue(film, start: 17)
        try await awaitValue { first.playing?.film.id == film.id && last.playing?.film.id == film.id }
        XCTAssertEqual(first.playing?.start,17)
        XCTAssertEqual(last.playing?.start,17)
        XCTAssertNotNil(first.party.queuedID)
        XCTAssertEqual(last.party.queuedID,first.party.queuedID)
        await last.party.leave()
        await first.party.leave()
        XCTAssertFalse(first.party.joined || last.party.joined)
        host.cancel(); guest.cancel()
        try await first.jelly.client.signOut()
        try await last.jelly.client.signOut()
        #else
        throw XCTSkip("Local fixture only")
        #endif
    }

    func testLibrarySurfaces() async throws {
        #if targetEnvironment(simulator)
        let jelly = try await localSession()
        let lineup = try await jelly.lineup()
        XCTAssertGreaterThanOrEqual(lineup.films.count,8)
        XCTAssertEqual(lineup.films.count,Set(lineup.films.map(\.id)).count)
        let film = try XCTUnwrap(lineup.films.first { $0.name.hasPrefix("Harbor") })
        let id = try XCTUnwrap(film.art)
        let image = await Artwork.shared.fetch(jelly.image(id, type:"Backdrop",width:1600),profile:jelly.profile)
        XCTAssertNotNil(image)
        let house = House()
        house.open(jelly.profile)
        let room = Room(jelly.profile)
        room.ambience.updateCatalog(lineup.films)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap{$0 as? UIWindowScene}.first)
        let window = UIWindow(windowScene:scene)
        window.windowLevel = .alert
        defer { window.isHidden=true }
        func show<V:View>(_ screen: V, _ title: String) async throws {
            let view = screen.environment(room).environment(house).preferredColorScheme(.dark).tint(.linen)
            window.rootViewController = UIHostingController(rootView:view)
            window.isHidden=false
            try await Task.sleep(for:.milliseconds(1300))
            Link.record(window,as:title,in:self)
        }
        try await show(Library(profile: jelly.profile,restricted:false), "Tonight")
        try await show(TitlePage(item:film), "Details")
        try await show(AmbienceCoverWallView(coordinator:room.ambience,jelly:room.jelly), "Cover wall")
        try await show(NavigationStack { AmbiencePreferencesView(coordinator:room.ambience) }, "Living room")
        window.isHidden=true
        await TopShelf.update(lineup.films,jelly:jelly)
        if ShelfSnapshot.directory != nil {
            let snapshot = try XCTUnwrap(ShelfSnapshot.read())
            XCTAssertEqual(snapshot.device,jelly.profile.device)
            let first = try XCTUnwrap(snapshot.entries.first)
            let link=URL(string:"foyertv://title/"+first.handle)!
            house.handle(link)
            XCTAssertEqual(house.pending,link)
            house.pending=nil
            house.handle(URL(string:"foyertv://play/unknown")!)
            XCTAssertNil(house.pending)
            TopShelf.clear()
            XCTAssertNil(ShelfSnapshot.read())
        }
        try await jelly.client.signOut()
        #else
        throw XCTSkip("Local fixture only")
        #endif
    }

    func testRestrictedAccount() async throws {
        #if targetEnvironment(simulator)
        guard try KidsLock.read() == nil else { throw XCTSkip("Use an isolated simulator with no existing profile lock") }
        let adult = try await localSession()
        let child = Account.connect(adult.profile.server, device:"foyer-limit")
        let login = try await child.signIn(username:"FoyerRestricted",password:"")
        let limited = try Account.decode(login, server:adult.profile.server, device:"foyer-limit")
        let pin=String(Int.random(in:100000...999999))
        do {
            let unsafeLock = try await KidsLock.enable(adult.profile, pin:pin)
            try unsafeLock.remove(pin:pin)
            XCTFail("Unrestricted profile accepted")
        } catch { XCTAssertTrue(explain(error).contains("non-admin")) }
        let lock = try await KidsLock.enable(limited,pin:pin)
        defer { try? lock.remove(pin:pin) }
        XCTAssertEqual(try KidsLock.read()?.accountID, limited.id)
        let room = Room(limited,restricted:true)
        XCTAssertFalse(room.privateTools)
        let shows = try await room.jelly.library(.shows)
        let movies = try await room.jelly.library(.movies)
        XCTAssertTrue(shows.isEmpty)
        XCTAssertFalse(movies.isEmpty)
        let ownerShows = try await adult.library(.shows)
        XCTAssertFalse(ownerShows.isEmpty)
        do { try lock.remove(pin:"000000"); XCTFail("Wrong PIN accepted") } catch { }
        XCTAssertNotNil(try KidsLock.read())
        try lock.remove(pin:pin)
        XCTAssertNil(try KidsLock.read())
        try await room.jelly.client.signOut()
        try await adult.client.signOut()
        #else
        throw XCTSkip("Local fixture only")
        #endif
    }

    func testSeerr() async throws {
        #if targetEnvironment(simulator)
        let host = URL(string: "http://127.0.0.1:18887")!
        let account = Account(server: host, serverID: "test", user: "viewer", name: "Test", token: "fixture", device: "silent")
        let room = Room(account)
        let desk = room.desk
        try await desk.connect(origin: host.absoluteString, email: "test@example.invalid", password: "local")
        let list = try await desk.search("", shelf: .tv)
        let title = try XCTUnwrap(list.first)
        let detail = try await desk.detail(title)
        XCTAssertEqual(detail.mediaInfo?.canRequest("tv", season: 1), false)
        XCTAssertEqual(detail.mediaInfo?.canRequest("tv", season: 2), true)
        // Seerr separates the overall state, each season and outstanding requests.
        let partial = try JSONDecoder().decode(RequestTitle.Info.self, from: Data("""
            {"status":2,"seasons":[{"seasonNumber":1,"status":2},{"seasonNumber":4,"status":4}],
             "requests":[{"status":2,"seasons":[{"seasonNumber":3}]},
                         {"status":3,"seasons":[{"seasonNumber":2}]},
                         {"status":4,"seasons":[{"seasonNumber":5}]}]}
            """.utf8))
        XCTAssertFalse(partial.canRequest("tv", season: 1))
        XCTAssertTrue(partial.canRequest("tv", season: 2))
        XCTAssertEqual(partial.seasonState(3), "Processing")
        XCTAssertFalse(partial.canRequest("tv", season: 3))
        XCTAssertFalse(partial.canRequest("tv", season: 4))
        XCTAssertEqual(partial.seasonStatus(5), .failed)
        XCTAssertFalse(partial.canRequest("tv", season: 5))
        let missing = try JSONDecoder().decode(RequestTitle.Info.self, from: Data(#"{"status":2}"#.utf8))
        XCTAssertFalse(missing.canRequest("tv", season: 2))
        let related = try await desk.recommendations(title)
        XCTAssertEqual(related.first?.label, "Night Window")
        XCTAssertTrue(detail.isSeries)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert
        defer { window.isHidden = true }
        func show<V: View>(_ screen: V, as name: String) async throws {
            window.rootViewController = UIHostingController(rootView: NavigationStack {
                screen.environment(room)
            }.preferredColorScheme(.dark))
            window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(650))
            Link.record(window, as: name, in: self)
        }
        try await show(Requests(), as: "Requests")
        try await show(RequestDetails(item: title, desk: desk), as: "Check seasons")
        guard case .sent = await desk.submit(title, season: 2) else {
            return XCTFail("Could not request an available season")
        }
        let current = try await desk.detail(title)
        XCTAssertEqual(try XCTUnwrap(current.mediaInfo?.progress), 0.65, accuracy: 0.001)
        XCTAssertEqual(current.mediaInfo?.canRequest("tv", season: 2), false)
        try await show(RequestDetails(item: title, desk: desk), as: "Season requested")
        guard case .rejected(let reason, let refresh) = await desk.submit(title, season: 2) else {
            return XCTFail("Accepted repeated season")
        }
        XCTAssertTrue(reason.contains("availability"))
        XCTAssertTrue(refresh)
        await desk.disconnect()
        XCTAssertFalse(desk.connected)
        #else
        throw XCTSkip("Local fixture only")
        #endif
    }

    func testShufflePreparationAndSeasonBoundary() async throws {
        #if targetEnvironment(simulator)
        let jelly = try await localSession()
        let shows = try await jelly.library(.shows)
        let show = try XCTUnwrap(shows.first { $0.name == "Two Seasons" })
        let available = try await jelly.hasShuffleChoices(show.id)
        XCTAssertTrue(available)
        let rows = try await jelly.episodes(show.id)
        XCTAssertEqual(rows.count, 5)
        let inspected = try XCTUnwrap(rows.first)

        let room = Room(jelly.profile)
        room.shuffleShow(show.id)
        let stopped = try XCTUnwrap(room.loading)
        room.abort()
        await stopped.value
        XCTAssertNil(room.playing)
        XCTAssertFalse(room.preparing)

        room.shuffleShow(show.id, avoiding: inspected.id)
        try await awaitValue { !room.preparing }
        let video = try XCTUnwrap(room.playing, room.error ?? "No shuffled episode")
        XCTAssertNotEqual(video.film.id, inspected.id)
        XCTAssertEqual(video.start, 0)
        let order = try XCTUnwrap(video.queue)
        XCTAssertEqual(order.scope, .show)
        XCTAssertEqual(Set(order.order.map(\.id)), Set(rows.map(\.id)))
        XCTAssertEqual(order.position(of: video.film.id), "1 of 5")
        let currentID = video.film.id
        room.shuffleShow(show.id)
        XCTAssertFalse(room.preparing)
        XCTAssertEqual(room.playing?.film.id, currentID)
        room.playing = nil

        let season = rows.filter { $0.seasonIndex == 2 }
        XCTAssertEqual(season.count, 3)
        let current = try XCTUnwrap(season.first)
        let queue = WatchQueue()
        for scope in [WatchQueue.Scope.season("Season 2"), .era("Later"), .playlist] {
            try queue.start(season, profile: jelly.profile, scope: scope)
            try await queue.toggle(current: current, jelly: jelly)
            XCTAssertFalse(queue.shuffled)
            try await queue.toggle(current: current, jelly: jelly)
            XCTAssertEqual(queue.scope, scope)
            XCTAssertEqual(queue.order.first?.id, current.id)
            XCTAssertEqual(Set(queue.order.map(\.id)), Set(season.map(\.id)))
        }
        try await jelly.client.signOut()
        #else
        throw XCTSkip("Local library only")
        #endif
    }

    func testShuffleRespectsErasAlternateTagsAndPlaybackOrder() async throws {
        #if targetEnvironment(simulator)
        let jelly = try await localSession()
        let shows = try await jelly.library(.shows)
        let show = try XCTUnwrap(shows.first { $0.name.contains("Quiet Season") })
        let rows = try await jelly.episodes(show.id)
        let first = try XCTUnwrap(rows.first)
        let queue = WatchQueue()
        var dto = BaseItemDto()
        dto.id = "alternate"
        dto.type = .episode
        dto.seriesID = first.seriesID
        dto.indexNumber = 900
        dto.parentIndexNumber = 1
        dto.tags = ["Era · Early years", "Alternate of S01E01"]
        let alternate = try XCTUnwrap(Film(dto))
        XCTAssertEqual(alternate.era, "Early years")
        XCTAssertEqual(WatchQueue.candidates([first, alternate, first]), [first])
        XCTAssertEqual(WatchQueue.candidates([alternate]), [alternate])
        dto.id = "second-cut"
        dto.indexNumber = 901
        let sibling = try XCTUnwrap(Film(dto))
        XCTAssertEqual(WatchQueue.candidates([alternate, sibling]), [alternate])
        XCTAssertFalse(WatchQueue.canShuffle([first, alternate, sibling]))
        try queue.start([first, alternate, sibling, rows[1]], profile: jelly.profile, current: alternate)
        XCTAssertEqual(queue.order, [alternate, rows[1]])
        dto.id = "blocked"
        dto.playAccess = PlayAccess.none
        let blocked = try XCTUnwrap(Film(dto))
        XCTAssertTrue(WatchQueue.candidates([blocked]).isEmpty)
        dto.playAccess = nil
        dto.tags = []
        dto.parentIndexNumber = 0
        dto.id = "special"
        let special = try XCTUnwrap(Film(dto))
        dto.id = "extra"
        dto.indexNumber = 902
        let extra = try XCTUnwrap(Film(dto))
        XCTAssertFalse(WatchQueue.canShuffle([special, blocked, extra, first]))
        XCTAssertTrue(WatchQueue.canShuffle([special, extra], scope: .season("Specials")))
        XCTAssertTrue(WatchQueue.canShuffle([special, extra]))
        XCTAssertEqual(WatchQueue.candidates([special, extra, first, rows[1]]), [first, rows[1]])
        XCTAssertTrue(WatchQueue.canShuffle([special, first], scope: .playlist))
        try queue.start([first, sibling, rows[1]], profile: jelly.profile, avoiding: sibling.id)
        XCTAssertEqual(queue.order.first?.id, rows[1].id)

        try queue.start(rows + [alternate], profile: jelly.profile, avoiding: first.id)
        XCTAssertEqual(Set(queue.order.map(\.id)).count, 389)
        XCTAssertNotEqual(queue.order.first?.id, first.id)
        let head = try XCTUnwrap(queue.order.first)
        let second = try XCTUnwrap(queue.relative(to: head.id, by: 1))
        XCTAssertEqual(queue.relative(to: second.id, by: -1)?.id, head.id)
        let last = try XCTUnwrap(queue.order.last)
        XCTAssertNil(queue.relative(to: last.id, by: 1))
        try await queue.toggle(current: head, jelly: jelly)
        XCTAssertFalse(queue.shuffled)
        let stream = try await jelly.resolve(first, fromStart: true)
        // Exercise the widest drawer even when this test server has no chapter metadata.
        let video = Viewing(film: stream.film, source: stream.source, session: stream.session, url: stream.url,
                            delivery: stream.delivery, start: stream.start,
                            chapters: [ChapterInfo(name: "Opening", startPositionTicks: 0)],
                            segments: stream.segments, preview: stream.preview, next: stream.next, queue: queue)
        let model = ScreenModel(video, jelly: jelly) { _ in }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: MPVVideoPlayer(player: model.player))
        window.makeKeyAndVisible()
        let observation = Task { await model.observe() }
        defer { observation.cancel(); model.leave(); window.isHidden = true }
        try await awaitValue { model.ready && model.confirmed > 0.6 }
        model.toggle()
        try await awaitValue { model.player.isPaused }
        let at = model.confirmed
        try await queue.toggle(current: first, jelly: jelly)
        XCTAssertEqual(queue.order.first?.id, first.id)
        XCTAssertEqual(model.nextTitle?.id, queue.order[1].id)
        XCTAssertTrue(model.player.isPaused)
        XCTAssertEqual(model.confirmed, at, accuracy: 0.5)
        let panel = UIWindow(windowScene: scene)
        panel.windowLevel = .alert
        model.tray = .audio
        panel.rootViewController = UIHostingController(rootView:
            PlayerPanel(m: model, onClose: {}).preferredColorScheme(.dark))
        panel.makeKeyAndVisible()
        defer { panel.isHidden = true }
        try await Task.sleep(for: .milliseconds(650))
        model.tray = .queue
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(model.tray, .queue)
        Link.record(panel, as: "Up Next", in: self)
        panel.isHidden = true
        model.tray = nil
        try await queue.toggle(current: first, jelly: jelly)
        XCTAssertEqual(model.nextTitle?.id, rows[1].id)
        XCTAssertTrue(model.player.isPaused)
        XCTAssertEqual(model.video.session, video.session)
        observation.cancel()
        model.player.stop()
        await model.reports.stop(model.confirmed)
        try await jelly.client.signOut()
        #else
        throw XCTSkip("Local library only")
        #endif
    }

    func testLongSeason() async throws {
        #if targetEnvironment(simulator)
        let jelly = try await localSession()
        let series = try await jelly.library(.shows)
        let show = try XCTUnwrap(series.first { $0.name.contains("Quiet Season") })
        let episodes = try await jelly.children(show)
        XCTAssertEqual(episodes.count,389)
        guard episodes.count == 389 else { return }
        let last = episodes[388], before = episodes[387]
        let video = try await jelly.resolve(before, fromStart:true)
        XCTAssertEqual(video.next?.id, last.id)
        let end = try await jelly.resolve(last, fromStart:true)
        XCTAssertNil(end.next)
        let room = Room(jelly.profile)
        let reel = EpisodeList.Reel()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let listWindow = UIWindow(windowScene: scene)
        let parent = UIViewController()
        let resume = UIButton(type: .system)
        resume.setTitle("Resume S1 E171", for: .normal)
        resume.frame = CGRect(x: 120, y: 100, width: 360, height: 80)
        parent.view.addSubview(resume)
        var anchor: String?
        // The real controller gets its snapshot before it has a window.
        reel.update(episodes, anchor: episodes[170].id, room: room) { anchor = $0 }
        listWindow.rootViewController = parent
        listWindow.makeKeyAndVisible()
        defer { listWindow.isHidden = true }
        try await awaitValue { resume.isFocused }
        parent.addChild(reel)
        reel.view.frame = CGRect(x: 120, y: 220, width: 1680, height: 740)
        parent.view.addSubview(reel.view)
        reel.didMove(toParent: parent)
        try await awaitValue { reel.collectionView.indexPathsForVisibleItems.map(\.item).min() == 170 }
        XCTAssertTrue(resume.isFocused)
        XCTAssertEqual(reel.anchor, episodes[170].id)
        Link.record(listWindow, as: "Long season", in: self)
        let current = IndexPath(item: 170, section: 0)
        let card = try XCTUnwrap(reel.collectionView.cellForItem(at: current))
        XCTAssertTrue(reel.collectionView.bounds.contains(card.frame))
        // Menu-to-list focus transfer is exercised through the real SwiftUI
        // parent in testSeasonOpensAtResumeAndJumpsToAnotherRange.
        reel.jump(last.id)
        XCTAssertEqual(anchor,last.id)
        let updated = try await jelly.mark(last,favorite:true)
        XCTAssertNotEqual(updated.favorite,last.favorite)
        let refreshed = try await jelly.children(show)
        reel.update(refreshed,anchor:anchor, room:room){anchor=$0}
        XCTAssertEqual(reel.anchor,last.id)
        XCTAssertEqual(reel.indexPathForPreferredFocusedView(in:reel.collectionView)?.item,388)
        let original = try await jelly.mark(updated,favorite:true)
        XCTAssertEqual(original.favorite,last.favorite)
        reel.update(Array(refreshed.dropLast()), anchor:last.id,room:room){anchor=$0}
        XCTAssertEqual(reel.anchor,before.id)
        let m = ScreenModel(video,jelly:jelly){_ in}
        var credits = MediaSegmentDto()
        credits.type = .outro
        credits.startTicks = Int(m.length * 0.7 * 1e7)
        credits.endTicks = Int((m.length - 13) * 1e7)
        m.confirmed = m.length * 0.8
        m.video.segments = [credits]
        XCTAssertFalse(m.finalCredits)
        credits.endTicks = Int(m.length * 1e7)
        m.video.segments = [credits]
        XCTAssertTrue(m.finalCredits)
        m.autoNext=true; m.cancelNext()
        XCTAssertFalse(m.mayAdvance)
        try await jelly.client.signOut()
        #else
        throw XCTSkip("Local fixture only")
        #endif
    }

    func testApproveAndRevoke() async throws {
        #if targetEnvironment(simulator)
            let approving = try await localSession()
            let url = approving.profile.server
            let device = "foyer-qr-integration"
            let tv = Account.connect(url, device: device)
            var authorized = false
            var token: String?
            for try await e in tv.quickConnect.connect(poll: 1, max: 10) {
                switch e {
                case .polling(let code):
                    if !authorized {
                        let reply = try await approving.client.data(for: Paths.authorizeQuickConnect(
                            code: code,
                            userID: approving.profile.user
                        ))
                        XCTAssertNotEqual(reply.value, Data("false".utf8))
                        authorized = true
                    }
                case .authenticated(let secret): token = secret
                }
            }
            let login = try await tv.signIn(quickConnectSecret: XCTUnwrap(token))
            let account = try Account.decode(login, server: url, device: device)
            XCTAssertEqual(account.user, approving.profile.user)
            let linked = Jelly(account)
            try await linked.validate()
            try await linked.client.signOut()
            do { try await Jelly(account).validate()
                XCTFail("Revoked TV account still accepted") } catch {}
            try await approving.client.signOut()
        #else
            throw XCTSkip("Use only with loopback fixtures")
        #endif
    }

    func testCodecMatrix() async throws {
        #if targetEnvironment(simulator)
        let jelly = try await localSession()
        let rows = try await jelly.library(.movies)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap{$0 as? UIWindowScene}.first)
        let window = UIWindow(windowScene:scene)
        window.windowLevel = .alert
        for (name,picture,sound) in [
            ("Harbor","hevc","eac3"), ("Indigo","h264","aac"), ("Tidal","mpeg2video","ac3"),
            ("Orchid","av1","flac"), ("Glade","h264","dts"), ("Lantern","h264","truehd")
        ] {
            let item = try XCTUnwrap(rows.first { $0.name.hasPrefix(name) })
            let v = try await jelly.resolve(item,fromStart:true)
            XCTAssertEqual(v.delivery.mode,.original)
            let m = ScreenModel(v,jelly:jelly){_ in}
            window.rootViewController = UIHostingController(rootView: MPVVideoPlayer(player:m.player))
            window.isHidden=false
            let task = Task { await m.observe() }
            defer { task.cancel(); m.player.stop(); window.isHidden=true }
            try await awaitValue { m.startFailure || (m.ready && m.confirmed>0.6) }
            XCTAssertTrue(m.ready && !m.startFailure, name)
            XCTAssertTrue(m.player.isMuted || m.player.volume==0)
            XCTAssertEqual(m.player.videoTracks.first(where: \.isSelected)?.codec,picture,name)
            XCTAssertEqual(m.player.audioTracks.first(where: \.isSelected)?.codec,sound,name)
            print("Silent sample", name, m.confirmed, m.length)
            task.cancel()
            m.player.stop()
            await m.reports.stop(m.confirmed)
        }
        try await jelly.client.signOut()
        #else
        throw XCTSkip("Local fixture only")
        #endif
    }

    func testUnprobedAVI() async throws {
        #if targetEnvironment(simulator)
            let jelly = try await localSession()
            let items = try await jelly.library(.movies, query: "Pattern")
            let avi = try XCTUnwrap(items.first { $0.name.hasPrefix("Pattern") })
            let screen = try await jelly.resolve(avi, fromStart: true)
            let model = ScreenModel(screen, jelly: jelly) { _ in }
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.rootViewController = UIHostingController(rootView: MPVVideoPlayer(player: model.player))
            window.windowLevel = .alert
            window.isHidden = false
            let task = Task { await model.observe() }
            defer { task.cancel()
                model.player.stop()
                window.isHidden = true }
            try await awaitValue { model.ready && model.confirmed > 0.6 && model.length > 80 }
            XCTAssertTrue(model.player.isMuted || model.player.volume == 0)
            XCTAssertTrue(model.player.isSeekable)
            model.toggle()
            try await awaitValue { model.player.isPaused }
            try await Task.sleep(for: .milliseconds(500))
            let paused = model.confirmed
            model.nudge(15, previewOnly: true)
            XCTAssertNotNil(model.ghost)
            model.cancelPreview()
            XCTAssertNil(model.ghost)
            try await Task.sleep(for: .seconds(35))
            XCTAssertEqual(model.confirmed, paused, accuracy: 0.3)
            model.jump(72)
            try await awaitValue { !model.committing && abs(model.confirmed - 72) < 1.5 }
            model.toggle()
            try await awaitValue { model.confirmed > 73 }
            model.jump(14)
            try await awaitValue { !model.committing && abs(model.confirmed - 14) < 2 }
            task.cancel()
            model.player.stop()
            await model.reports.stop(model.confirmed)
            try await jelly.client.signOut()
        #else
            throw XCTSkip("Synthetic playback is simulator-only")
        #endif
    }

    func testStreamingQuality() async throws {
        #if targetEnvironment(simulator)
        let jelly = try await localSession()
        let films = try await jelly.library(.movies, query: "Offset")
        let film = try XCTUnwrap(films.first)
        let speed = try await jelly.measureLink()
        XCTAssertGreaterThan(speed, 0)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        for setting in [Quality.lean, .travel] {
            let video = try await jelly.resolve(film, fromStart: true, quality: setting, audio: 2)
            XCTAssertTrue(video.url.path.hasSuffix("main.m3u8"))
            XCTAssertFalse(video.url.absoluteString.contains(jelly.profile.token))
            XCTAssertEqual(video.delivery.mode, setting == .lean ? .remux : .transcode)
            let model = ScreenModel(video, jelly: jelly) { _ in }
            window.rootViewController = UIHostingController(rootView: MPVVideoPlayer(player: model.player))
            window.windowLevel = .alert
            window.isHidden = false
            let task = Task { await model.observe() }
            defer { task.cancel(); model.player.stop(); window.isHidden = true }
            try await awaitValue { model.startFailure || (model.ready && model.confirmed > 0.6) }
            XCTAssertTrue(model.ready && !model.startFailure)
            XCTAssertTrue(model.player.isMuted || model.player.volume == 0)
            XCTAssertEqual(model.player.audioTracks.count, 1)
            if model.ready {
                print("Verified stream start", setting.rawValue, model.confirmed, model.length, model.player.isSeekable)
                model.jump(23)
                try await awaitValue { !model.committing && abs(model.confirmed - 23) < 2 }
                print("Verified stream seek", setting.rawValue, model.confirmed, model.length, model.player.isSeekable)
            }
            task.cancel()
            model.player.stop()
            await model.reports.stop(model.confirmed)
        }
        try await jelly.client.signOut()
        #else
        throw XCTSkip("Only silent lab media")
        #endif
    }

    func testChangeDuringPlayback() async throws {
        #if targetEnvironment(simulator)
        let jelly = try await localSession()
        let items = try await jelly.library(.movies,query:"Offset")
        let title = try XCTUnwrap(items.first)
        let video = try await jelly.resolve(title,fromStart:true,quality:.automatic,ceiling:100_000_000)
        XCTAssertEqual(video.delivery.mode,.original)
        let model = ScreenModel(video, jelly:jelly){_ in}
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap{$0 as? UIWindowScene}.first)
        let window = UIWindow(windowScene:scene)
        window.rootViewController = UIHostingController(rootView:MPVVideoPlayer(player:model.player))
        window.windowLevel = .alert
        window.isHidden = false
        let observation = Task{await model.observe()}
        defer {observation.cancel();model.player.stop();window.isHidden=true}
        try await awaitValue { model.ready && model.confirmed>1 }
        model.jump(14)
        try await awaitValue { !model.committing && model.confirmed>=13 }
        model.toggle()
        try await awaitValue { model.player.isPaused }
        let position=model.confirmed
        model.changeQuality(.travel, selectedAudio:3)
        try await awaitValue { !model.changingQuality && model.ready && model.delivery.mode == .transcode }
        XCTAssertEqual(model.delivery.audioIndex,3)
        XCTAssertEqual(model.confirmed,position,accuracy:2)
        XCTAssertTrue(model.player.isPaused)
        let sub = try XCTUnwrap(model.subtitles.first{$0.stream?.isExternal==true})
        model.choose(sub,audio:false)
        try await awaitValue { model.subtitles.first{$0.selected}?.id == sub.id }
        model.toggle()
        try await awaitValue { model.confirmed>position+0.3 }
        model.changeQuality(.original)
        try await awaitValue { !model.changingQuality && model.ready && model.delivery.mode == .original }
        try await awaitValue { model.audio.first{$0.selected}?.stream?.index == 3 && model.subtitles.first{$0.selected}?.id == sub.id }
        XCTAssertTrue(model.player.isMuted || model.player.volume==0)
        observation.cancel()
        model.player.stop()
        await model.reports.stop(model.confirmed)
        try await jelly.client.signOut()
        #else
        throw XCTSkip("Local fixture only")
        #endif
    }

    func testRetryReopensTheSameVersionAtTheConfirmedPosition() async throws {
        #if targetEnvironment(simulator)
        let jelly = try await localSession()
        let rows = try await jelly.library(.movies, query: "Offset")
        let film = try XCTUnwrap(rows.first { $0.name.hasPrefix("Offset") })
        var video = try await jelly.resolve(film, fromStart: true)
        video.start = 18
        video.url = URL.temporaryDirectory.appendingPathComponent("unavailable.mkv")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let view = UIWindow(windowScene: scene)
        let m = ScreenModel(video, jelly: jelly) { _ in }
        view.rootViewController = UIHostingController(rootView: MPVVideoPlayer(player: m.player))
        view.makeKeyAndVisible()
        let failed = Task { await m.observe() }
        defer { failed.cancel(); m.leave(); view.isHidden = true }
        try await awaitValue { m.startFailure && !m.retrying }
        guard m.startFailure else { return }
        XCTAssertEqual(m.confirmed, 18)
        XCTAssertFalse(m.hasPlayed)
        await m.retryPlayback()
        XCTAssertFalse(m.startFailure)
        XCTAssertEqual(m.video.source.id, video.source.id)
        XCTAssertEqual(m.video.start, 18)
        XCTAssertEqual(m.playbackAttempt, 1)
        let resumed = Task { await m.observe() }
        defer { resumed.cancel() }
        try await awaitValue { m.ready && m.confirmed > 18 }
        XCTAssertLessThan(m.confirmed, 22)
        XCTAssertTrue(m.hasPlayed)
        m.setSpeed(1.5)
        m.beginFastForward()
        XCTAssertEqual(m.player.playbackRate, 2)
        m.restoreSpeed()
        XCTAssertEqual(m.player.playbackRate, 1.5)
        m.sleep = .after(minutes: 15, deadline: .now.addingTimeInterval(0.3))
        XCTAssertEqual(m.timerMinutes, 15)
        try await awaitValue { m.player.isPaused && m.sleep == .off }
        XCTAssertNil(m.timerEnds)

        // The next two clicks arrive before the first seek can complete.
        m.jump(24)
        m.nudge(10)
        XCTAssertEqual(m.ghost, 34)
        m.nudge(10)
        XCTAssertEqual(m.ghost, 44)
        try await awaitValue { m.ghost == nil && !m.committing && abs(m.confirmed - 44) < 1 }
        XCTAssertTrue(m.player.isPaused)
        m.jump(26)
        m.nudge(-10, previewOnly: true)
        XCTAssertEqual(m.ghost, 16)
        m.cancelPreview()
        try await awaitValue { !m.committing && abs(m.confirmed - 26) < 1 }
        m.checkingTarget = 37
        m.nudge(10, previewOnly: true)
        XCTAssertEqual(m.ghost, 47)
        XCTAssertNil(m.checkingTarget)
        m.cancelPreview()
        XCTAssertTrue(m.player.isMuted || m.player.volume == 0)
        resumed.cancel()
        m.player.stop()
        await m.reports.stop(m.confirmed)
        try await jelly.client.signOut()
        #else
        throw XCTSkip("Loopback playback only")
        #endif
    }

    func testPreviewShowsTargetWhileWaitingForPreviousSheet() async throws {
        let strip = TrickplayFilmstrip()
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 18))
        let sheet = try XCTUnwrap(renderer.image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 18))
        }.cgImage)
        strip.update(targetSeconds: 2, width: 32, height: 18, tileWidth: 2, tileHeight: 1,
                     intervalMs: 1000, thumbnailCount: 4) { tile in
            if tile == 0 { try? await Task.sleep(for: .seconds(2)) }
            return sheet
        }
        try await awaitValue { strip.centerFrame != nil }
        XCTAssertNotNil(strip.nextFrame)
        XCTAssertNil(strip.previousFrame)
        strip.reset()
        XCTAssertNil(strip.centerFrame)
    }

    func testSessionAndResume() async throws {
        #if targetEnvironment(simulator)
            let jelly = try await localSession()
            let candidates = try await jelly.home()
            let film = try XCTUnwrap(candidates.first { $0.name.hasPrefix("Offset") })
            let v = try await jelly.resolve(film, fromStart: true)
            let m = ScreenModel(v, jelly: jelly) { _ in }
            let window = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let view = UIWindow(windowScene: window)
            view.rootViewController = UIHostingController(rootView: MPVVideoPlayer(player: m.player))
            view.windowLevel = .alert
            view.isHidden = false
            let observation = Task { await m.observe() }
            defer { observation.cancel()
                m.player.stop()
                view.isHidden = true }
            try await awaitValue { m.ready && m.confirmed > 1 }
            XCTAssertTrue(m.player.isMuted || m.player.volume == 0)
            let ac3 = try XCTUnwrap(m.audio.first { $0.track?.codec == "ac3" })
            let aac = try XCTUnwrap(m.audio.first { $0.track?.codec == "aac" })
            XCTAssertEqual(ac3.stream?.index, 2)
            XCTAssertEqual(aac.stream?.index, 3)
            m.choose(aac, audio: true)
            try await awaitValue { m.player.audioTracks.first(where: { $0.isSelected })?.codec == "aac" }
            m.choose(ac3, audio: true)
            try await awaitValue { m.player.audioTracks.first(where: { $0.isSelected })?.codec == "ac3" }
            if let external = m.subtitles.first(where: { $0.stream?.isExternal == true }) {
                m.choose(external, audio: false)
                try await awaitValue { m.player.subtitleTracks.contains(where: { $0.isSelected && $0.isExternal }) }
            } else { XCTFail("Sidecar not indexed") }
            m.jump(21)
            try await awaitValue { !m.committing && m.confirmed >= 20 }
            m.toggle()
            try await Task.sleep(for: .seconds(1))
            let pos = m.confirmed
            XCTAssertTrue(m.player.isPaused)
            observation.cancel()
            m.player.stop()
            await m.reports.stop(pos)
            let later = try await jelly.film(film.id)
            XCTAssertEqual(later.position, pos, accuracy: 1.0)
            let follow = try await jelly.resolve(later)
            XCTAssertEqual(follow.start, pos, accuracy: 1.0)
            let scene = ScreenModel(follow, jelly: jelly) { _ in }
            view.rootViewController = UIHostingController(rootView: MPVVideoPlayer(player: scene.player))
            let second = Task { await scene.observe() }
            defer { second.cancel()
                scene.player.stop() }
            try await awaitValue { scene.ready && scene.confirmed >= pos - 0.8 }
            XCTAssertEqual(scene.player.position.secondsValue, pos, accuracy: 3)
            second.cancel()
            scene.player.stop()
            await scene.reports.stop(scene.confirmed)
            try await jelly.client.signOut()
        #else
            throw XCTSkip("Synthetic playback is simulator-only")
        #endif
    }

    func testSearchPastTheServerRankingLimit() async throws {
        #if targetEnvironment(simulator)
        let profile = Account(server: URL(string: "http://127.0.0.1:18887")!, serverID: "test",
                              user: "viewer", name: "Home", token: "downloads", device: "simulator")
        let api = Jelly(profile)
        let matches = LibraryMatches(.episodes)
        await matches.load(api, term: "broad")
        XCTAssertEqual(matches.countLabel, "180+")
        let original = matches.films.map(\.id)
        for _ in 0..<4 where matches.hasMore {
            let firstNew = await matches.next(api)
            XCTAssertNotNil(firstNew)
            XCTAssertEqual(Array(matches.films.prefix(original.count)).map(\.id), original)
        }
        XCTAssertFalse(matches.hasMore)
        XCTAssertEqual(matches.films.count, 324)
        XCTAssertEqual(Set(matches.films.map(\.id)), Set((0..<324).map { "ep\($0)" }))
        XCTAssertEqual(matches.countLabel, "324")
        await matches.load(api, term: "overlap")
        for _ in 0..<3 where matches.hasMore { _ = await matches.next(api) }
        XCTAssertFalse(matches.hasMore)
        XCTAssertEqual(matches.films.map(\.id), (0..<126).map { "ep\($0)" })
        #else
        throw XCTSkip("Local search fixture only")
        #endif
    }

    func testArchivePermissionsRestoreProgressAndEpisodeOrdering() async throws {
        #if targetEnvironment(simulator)
        let host = URL(string: "http://127.0.0.1:18887")!
        func account(_ token: String) -> Account {
            Account(server: host, serverID: "test", user: "viewer", name: "Test", token: token, device: "silent")
        }
        let restricted = Room(account("fixture-cloud"), restricted: true)
        await restricted.archive.refresh()
        XCTAssertFalse(restricted.archive.canManage)
        let viewer = Room(account("downloads"))
        await viewer.archive.refresh()
        XCTAssertFalse(viewer.archive.canManage)
        let room = Room(account("fixture-cloud"))
        let archive = room.archive
        await archive.refresh()
        XCTAssertTrue(archive.canManage)
        XCTAssertFalse(archive.canMakeSpace)
        let movie = try XCTUnwrap(archive.item(String(repeating: "a", count: 32)))
        let show = try XCTUnwrap(archive.item(String(repeating: "b", count: 32)))
        XCTAssertFalse(show.canRestore)
        do {
            try await archive.execute("restore", item: show)
            XCTFail("Restored without sufficient free space")
        } catch { XCTAssertTrue(explain(error).contains("space")) }
        let sid = String(repeating: "1", count: 32)
        let season = String(repeating: "3", count: 32)
        let context = try await archive.context(sid)
        var dto = BaseItemDto()
        dto.id = "local"
        dto.type = .episode
        dto.seriesID = sid
        dto.name = "Episode two"
        dto.parentIndexNumber = 1
        dto.indexNumber = 2
        let live = try XCTUnwrap(Film(dto))
        let rows = context.insertingMissingEpisodes(into: [live], series: sid, season: season, number: 1)
        XCTAssertEqual(rows.map(\.episodeIndex), [1, 2])
        let first = try XCTUnwrap(rows.first)
        XCTAssertFalse(first.playable)
        XCTAssertEqual(rows.filter(\.playable), [live])
        room.play(first)
        XCTAssertNil(room.playing)
        XCTAssertFalse(room.preparing)
        XCTAssertEqual(room.path.count, 1)
        XCTAssertEqual(context.insertingMissingEpisodes(into: [live], series: sid, season: "other", number: 2), [live])
        dto.indexNumber = 1
        let restored = try XCTUnwrap(Film(dto))
        XCTAssertEqual(context.insertingMissingEpisodes(into: [restored], series: sid, season: season, number: 1), [restored])

        let preview = try await archive.preview(.title(sid))
        XCTAssertTrue(preview.providers.google)
        XCTAssertTrue(preview.providers.icloud)
        XCTAssertFalse(preview.providers.awake)
        try await archive.configure(target: .storage(context.id), enabled: false)
        XCTAssertEqual(archive.policy?.pins.count, 0)
        try await archive.configure(target: nil, enabled: false)
        XCTAssertEqual(archive.policy?.enabled, false)
        let id = try await archive.move(preview, provider: "google")
        XCTAssertEqual(archive.item(id)?.status, "uploading")
        try await archive.execute("restore", item: movie)
        let active = try XCTUnwrap(archive.item(movie.id))
        XCTAssertEqual(active.status, "downloading")
        XCTAssertTrue(active.busy)
        do {
            try await archive.execute("restore", item: movie)
            XCTFail("Accepted an outdated restore decision")
        } catch { XCTAssertTrue(explain(error).contains("changed")) }
        try await archive.execute("cancel", item: active)
        XCTAssertEqual(archive.item(movie.id)?.status, "archived")
        #else
        throw XCTSkip("Synthetic archive only")
        #endif
    }

    func testMakeRoomUsesFreshPlanAndTracksServerAcceptance() async throws {
        #if targetEnvironment(simulator)
        let account = Account(server: URL(string: "http://127.0.0.1:18887")!, serverID: "test",
                              user: "viewer", name: "Test", token: "fixture-space", device: "silent")
        let room = Room(account)
        let archive = room.archive
        await archive.refresh()
        XCTAssertTrue(archive.canManage)
        XCTAssertTrue(archive.canMakeSpace)
        XCTAssertFalse(archive.active)
        XCTAssertEqual(archive.downloadBudget, 9)
        let saved = try XCTUnwrap(archive.item(String(repeating: "d", count: 32)))
        XCTAssertEqual(ArchivePresentation.phase(for: saved), .restored)
        XCTAssertFalse(saved.busy)
        XCTAssertEqual(ArchivePresentation.availableFilters(for: archive.items), [.archived, .backups])
        XCTAssertEqual(ArchivePresentation.libraryItems(in: archive.items, filter: .backups).map(\.id), [saved.id])
        let offDevice = ArchivePresentation.libraryItems(in: archive.items, filter: .archived)
        XCTAssertFalse(offDevice.contains { $0.id == saved.id })
        XCTAssertEqual(archive.summary, "2 archived · 1 backed up")
        XCTAssertEqual(archive.listing?.libraryState.count, 2)
        try await archive.configureBackup(true)
        XCTAssertEqual(archive.listing?.backup?.enabled, true)
        let item = try XCTUnwrap(archive.item(String(repeating: "b", count: 32)))
        let target = SpaceTarget.restore(item)
        let estimate = try await archive.estimate(target)
        XCTAssertEqual(estimate.plan.first?.name, "Watched film")
        XCTAssertTrue(estimate.remaining >= estimate.floor)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert
        defer { window.isHidden = true }
        func review<V: View>(_ screen: V, as name: String) async throws {
            window.rootViewController = UIHostingController(rootView: NavigationStack {
                screen.environment(room)
            }.preferredColorScheme(.dark))
            window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(650))
            Link.record(window, as: name, in: self)
        }
        try await review(Archived(), as: "Backups and archived titles")
        try await review(CloudSettings(), as: "Background backup")
        try await review(CloudMove(target: .title(String(repeating: "1", count: 32))), as: "Move a pinned show")
        try await review(ArchiveDetail(id: item.id), as: "Make room entry")
        try await review(MakeSpace(target: target), as: "Review before making room")
        let stale = SpacePlan(plan: [], shortfall: estimate.shortfall, need: estimate.need,
                              free: estimate.free, floor: estimate.floor, remaining: estimate.remaining)
        do {
            try await archive.approve(target, plan: stale)
            XCTFail("Accepted a changed selection")
        } catch { XCTAssertTrue(explain(error).contains("changed")) }
        XCTAssertNil(archive.listing?.room)
        try await archive.approve(target, plan: estimate)
        let pending = try XCTUnwrap(archive.listing?.room)
        XCTAssertEqual(pending.archive, item.id)
        try await review(ArchiveDetail(id: item.id), as: "Waiting for storage")
        window.isHidden = true
        XCTAssertTrue(archive.active)
        XCTAssertFalse(archive.canMakeSpace)
        try await archive.stop(pending)
        XCTAssertNil(archive.listing?.room)
        XCTAssertFalse(archive.active)
        #else
        throw XCTSkip("Local test service only")
        #endif
    }

    func testStorageScopesKeepTheirOwnPermissions() throws {
        let data = Data("""
        {"total_bytes":200,"used_bytes":90,"free_bytes":110,"items":[
         {"id":"a","kind":"series","title":"A","scope":"Full series","deletable":false,"problem":"In use","reclaimable_bytes":90,"stored_bytes":90},
         {"id":"b","parent":"a","kind":"season","title":"A","scope":"Season 10","deletable":true,"reclaimable_bytes":35,"stored_bytes":35},
         {"id":"c","parent":"a","kind":"season","title":"A","scope":"Season 2","deletable":true,"reclaimable_bytes":55,"stored_bytes":55},
         {"id":"d","parent":"gone","kind":"season","title":"A","scope":"Season 1","deletable":true,"reclaimable_bytes":35,"stored_bytes":35},
         {"id":"e","kind":"series","title":"A","scope":"Full series","deletable":false,"reclaimable_bytes":1,"stored_bytes":1},
         {"id":"f","parent":"e","kind":"season","title":"A","scope":"Season 1","deletable":false,"problem":"Playing","reclaimable_bytes":1,"stored_bytes":1}
        ]}
        """.utf8)
        let titles = try JSONDecoder().decode(Inventory.self, from: data).titles
        XCTAssertEqual(titles.map(\.id), ["a", "d", "e"])
        XCTAssertTrue(titles[0].canReview)
        XCTAssertEqual(titles[0].maximumRecovery, 55)
        XCTAssertTrue(titles[0].reviewHint.contains("In use"))
        XCTAssertEqual(titles[0].seasons.map(\.id), ["c", "b"])
        XCTAssertFalse(titles[2].canReview)
        XCTAssertNil(titles[2].maximumRecovery)
        XCTAssertEqual(titles[2].reviewHint, "Playing")
    }

    func testDiscoveryAndSpace() async throws {
        #if targetEnvironment(simulator)
            let url = URL(string: "http://127.0.0.1:18887")!
            let profile = Account(server: url, serverID: "unit", user: "TV", name: "Guest", token: "fixture", device: "UI")
            let api = FileList(profile)
            let page = try await api.catalog("sample")
            let detail = try await api.details(XCTUnwrap(page.movies.first?.id))
            let pick = try XCTUnwrap(detail.releases.first)
            let content = try await api.contents(detail.id, selection: pick.selection)
            XCTAssertEqual(content.episode_count, 389)
            let before = try await api.jobs()
            XCTAssertGreaterThan(pick.size_gb, before.downloadable_gb)
            do { _ = try await api.submit(detail.id, pick, watch:true); XCTFail("Accepted over-budget release") }
            catch SelectionIssue.insufficient { }
            let missing = try await api.source(item:"test",source:"version",target:25000)
            XCTAssertFalse(missing.covers(25000))
            let readyWindow = try await api.source(item:"test",source:"version",target:12000)
            XCTAssertTrue(readyWindow.covers(12000))
            XCTAssertFalse(readyWindow.covers(25000))
            let secondPage = try await api.catalog("",cursor:"next")
            XCTAssertEqual(page.appending(secondPage).movies.count,2)
            let list = try await api.inventory()
            let review = try await api.review(XCTUnwrap(list.items.first?.id), cancel: false)
            XCTAssertTrue(review.notes.joined().contains("seed"))
            let done = try await api.remove(review.token, cancel: false)
            XCTAssertTrue(done.deleted)
            do { _ = try await api.remove(review.token, cancel: false)
                XCTFail("Accepted spent token") } catch {}
            let updated = try await api.jobs()
            XCTAssertLessThan(pick.size_gb, updated.downloadable_gb)
            XCTAssertTrue(updated.jobs.isEmpty)
            do { _ = try await api.submit("expired", pick, watch:true); XCTFail("Accepted changed release") }
            catch SelectionIssue.changed { }
            let receipt = try await api.submit(detail.id, pick, watch: true)
            let early = try await api.jobs()
            let ready = try XCTUnwrap(early.jobs.first { $0.hash == receipt.hash })
            XCTAssertEqual(ready.watch, "episode")
            let cancel = try await api.review(receipt.hash, cancel: true)
            let stop = try await api.remove(cancel.token, cancel: true)
            XCTAssertTrue(stop.deleted)
            let final = try await api.jobs()
            XCTAssertTrue(final.jobs.isEmpty)
        #else
            throw XCTSkip("Use only with loopback fixtures")
        #endif
    }
}
