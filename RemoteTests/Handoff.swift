import XCTest
import SwiftUI
import JellyfinAPI
@testable import FoyerRemote

@MainActor
final class Handoff: XCTestCase {
    func testFromPhone() async throws {
        #if targetEnvironment(simulator)
        guard (try? await Link.phase()) != nil else { throw XCTSkip("Launch both clients with Tools/test-local.sh --handoff") }
        guard Vault.read().allSatisfy({ $0.server.absoluteString == "http://127.0.0.1:18886" && $0.name == "FoyerLab" }) else { throw XCTSkip("Use a fresh iPhone simulator") }
        let model = RemoteModel()
        let base = "http://127.0.0.1:18886"
        try await model.signIn(serverRaw:base,username:"FoyerLab",password:"")
        var code = ""
        try await Link.wait("TV Quick Connect code",timeout:60) {
            code = try await Link.phase()
            return code.count == 6 && code.allSatisfy(\.isNumber)
        }
        let link = try XCTUnwrap(URL(string:"foyer-remote://sign-in?origin=http%3A%2F%2F127.0.0.1%3A18886&code=" + code))
        XCTAssertNil(RemoteDeepLink.parse(URL(string:link.absoluteString+"&code=000000")!))
        model.handleIncomingURL(URL(string:"foyer-remote://sign-in?origin=https%3A%2F%2Fother.invalid&code="+code)!)
        let mismatch = await model.approvePendingConsent()
        XCTAssertFalse(mismatch)
        model.declinePendingConsent()
        model.handleIncomingURL(link)
        XCTAssertEqual(model.pendingConsent?.origin.absoluteString,base)
        XCTAssertTrue(model.pendingConsent?.fromDeepLink == true)
        model.declinePendingConsent()
        XCTAssertNil(model.pendingConsent)
        model.handleIncomingURL(link)
        let approved = await model.approvePendingConsent()
        XCTAssertTrue(approved)
        try await Link.wait("TV sessions") {
            try await Task.sleep(for:.milliseconds(300))
            await model.refreshSessions()
            let phase = try await Link.phase()
            return model.sessions.contains { $0.deviceID == "foyer-handoff-tv" } && phase == "online"
        }
        model.selectedSessionID = try XCTUnwrap(model.sessions.first { $0.deviceID == "foyer-handoff-tv" }?.id)
        model.searchQuery = "Offset"
        await model.performSearch()
        let first = try XCTUnwrap(model.searchResults.first { $0.name?.hasPrefix("Offset") == true })
        let sent = await model.playOnTV(first,fromStart:true)
        XCTAssertTrue(sent)
        try await Link.wait("TV playing") { try await Link.phase() == "playing" }
        try await Link.wait("phone playing") {
            await model.refreshSessions()
            return model.isPlayingOnTV && !model.isSendingCommand
        }
        model.sendPlaystate(.pause)
        try await Link.wait("TV pause") { try await Link.phase() == "paused" }
        try await Link.wait("phone pause") { await model.refreshSessions(); return model.isPausedOnTV && !model.isSendingCommand }
        model.seek(toSeconds: 21)
        try await Link.wait("TV seek") { try await Link.phase() == "sought" }
        try await Link.wait("tracks") { await model.refreshSessions(); return !model.isSendingCommand && model.audioStreams.count == 2 }
        model.selectAudioStream(try XCTUnwrap(model.audioStreams.first { $0.index == 3 }))
        try await Link.wait("TV track") { try await Link.phase() == "track" }
        try await Link.wait("phone track") { await model.refreshSessions(); return model.selectedAudioIndex == 3 && !model.isSendingCommand }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap{$0 as? UIWindowScene}.first)
        let window = UIWindow(windowScene:scene)
        window.rootViewController = UIHostingController(rootView:RemoteRootView(model:model).preferredColorScheme(.dark).tint(.foyerAmber))
        window.windowLevel = .alert
        window.isHidden = false
        try await Task.sleep(for:.milliseconds(2900))
        Link.record(window,as:"Foyer Remote",in:self)
        window.isHidden = true
        model.sendPlaystate(.unpause)
        try await Link.wait("TV resume") { try await Link.phase() == "resumed" }
        try await Link.wait("phone ready") { !model.isSendingCommand }
        model.sendPlaystate(.stop)
        try await Link.wait("TV stop") { try await Link.phase() == "stopped" }
        await model.signOutCurrentProfile()
        XCTAssertNil(model.active)
        #else
        throw XCTSkip("Only disposable simulators")
        #endif
    }
}
