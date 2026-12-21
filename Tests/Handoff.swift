import XCTest
import SwiftUI
import MPVUI
import JellyfinAPI
@testable import Foyer

/// Runs alongside RemoteTests/Handoff on a second disposable simulator. Only
/// the QR payload and test milestones travel through the loopback rendezvous.
@MainActor
final class Handoff: XCTestCase {
    func testOnTV() async throws {
        #if targetEnvironment(simulator)
        guard (try? await Link.phase()) != nil else { throw XCTSkip("Launch both clients with Tools/test-local.sh --handoff") }
        let home = URL(string:"http://127.0.0.1:18886")!
        let device = "foyer-handoff-tv"
        let client = Account.connect(home,device:device)
        var secret: String?
        var posted = false
        for try await e in client.quickConnect.connect(poll: 1,max:90) {
            switch e {
            case .polling(let code):
                if !posted { _ = try await Link.phase(code); posted = true }
            case .authenticated(let s): secret=s
            }
        }
        let login = try await client.signIn(quickConnectSecret:XCTUnwrap(secret))
        let account = try Account.decode(login,server:home,device:device)
        let tv = Room(account)
        let socket = Task { await tv.party.listen(tv) }
        defer { socket.cancel() }
        try await Link.wait("TV socket") { tv.party.online }
        _ = try await Link.phase("online")
        try await Link.wait("PlayNow") { tv.playing != nil }
        let video = try XCTUnwrap(tv.playing)
        guard video.film.name.hasPrefix("Offset"),video.url.host == "127.0.0.1" else {
            XCTFail("Expected only the synthetic Offset sample"); return
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap{$0 as? UIWindowScene}.first)
        let window = UIWindow(windowScene:scene)
        window.windowLevel = .alert
        window.rootViewController = UIHostingController(rootView: Screening(
            video:video,jelly:tv.jelly,party:tv.party,together:tv.together,ambience:tv.ambience
        ) { _ in tv.playing=nil })
        window.isHidden = false
        defer { window.isHidden=true }
        try await Link.wait("Muted playback") { tv.party.screen?.ready==true && tv.party.screen?.confirmed ?? 0 > 0.6 }
        let model = try XCTUnwrap(tv.party.screen)
        XCTAssertTrue(model.player.isMuted || model.player.volume==0)
        try await Link.wait("Playback advancing") { !model.player.isPaused && model.confirmed > 2.5 }
        _ = try await Link.phase("playing")
        try await Link.wait("TV pause") { model.player.isPaused }
        _ = try await Link.phase("paused")
        try await Link.wait("TV seek") {
            return abs(model.confirmed-21)<1.2 && !model.committing
        }
        _ = try await Link.phase("sought")
        try await Link.wait("TV audio choice") { model.audio.first(where:\.selected)?.stream?.index == 3 }
        _ = try await Link.phase("track")
        try await Link.wait("TV resume") { !model.player.isPaused && model.confirmed>21 }
        _ = try await Link.phase("resumed")
        try await Link.wait("TV exit") { model.closing && tv.playing==nil }
        _ = try await Link.phase("stopped")
        socket.cancel()
        try? await Task.sleep(for:.milliseconds(500))
        try await tv.jelly.client.signOut()
        #else
        throw XCTSkip("Two disposable simulators only")
        #endif
    }
}
