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

    private func makeTestAccount(user: String = "viewer-a", name: String = "Viewer A") -> Account {
        Account(
            server: URL(string: "http://127.0.0.1:9")!,
            serverID: "srv-test",
            user: user,
            name: name,
            token: "0123456789abcdef",
            device: "iphone-test"
        )
    }

    private func makeTestSession(
        id: String,
        deviceName: String,
        itemID: String = "item-1",
        positionSeconds: Double = 100,
        durationSeconds: Double = 600,
        canSeek: Bool = true
    ) -> SessionInfoDto {
        var item = BaseItemDto()
        item.id = itemID
        item.name = "Sample Feature"
        item.type = .movie
        item.runTimeTicks = Int(durationSeconds * 10_000_000)

        var state = PlayerStateInfo()
        state.positionTicks = Int(positionSeconds * 10_000_000)
        state.isPaused = true
        state.canSeek = canSeek
        state.mediaSourceID = "src-1"

        var session = SessionInfoDto()
        session.id = id
        session.deviceID = "tv-" + id
        session.deviceName = deviceName
        session.client = "Foyer"
        session.userID = "viewer-a"
        session.nowPlayingItem = item
        session.playState = state
        session.lastActivityDate = Date()
        return session
    }

    func testStaleSilentPollAndSessionSwitchFencing() {
        let model = RemoteModel()
        model.skipFlushDelayNanoseconds = 60_000_000_000
        let accountA = makeTestAccount(user: "viewer-a", name: "Viewer A")
        let tvA = makeTestSession(id: "tv-a", deviceName: "Living Room")
        let tvB = makeTestSession(id: "tv-b", deviceName: "Bedroom", itemID: "item-2", positionSeconds: 20)
        model.loadSessionsForTesting(active: accountA, sessions: [tvA, tvB], selectedID: "tv-a")

        let pollTargetEpoch = model.targetEpoch
        let pollCommandEpoch = model.commandEpoch
        XCTAssertTrue(model.shouldApplyPollResponse(
            silent: true,
            pollProfileID: accountA.id,
            pollTargetEpoch: pollTargetEpoch,
            pollCommandEpoch: pollCommandEpoch
        ))

        // Initiating a relative skip advances commandEpoch so earlier silent polls cannot snap the scrubber back.
        model.jumpRelative(seconds: 10)
        XCTAssertFalse(model.shouldApplyPollResponse(
            silent: true,
            pollProfileID: accountA.id,
            pollTargetEpoch: pollTargetEpoch,
            pollCommandEpoch: pollCommandEpoch
        ))
        // An explicit non-silent refresh for the same target session remains allowed.
        XCTAssertTrue(model.shouldApplyPollResponse(
            silent: false,
            pollProfileID: accountA.id,
            pollTargetEpoch: pollTargetEpoch,
            pollCommandEpoch: pollCommandEpoch
        ))

        // Switching TVs increments targetEpoch and blocks both silent and non-silent responses from the old TV.
        model.selectedSessionID = "tv-b"
        XCTAssertNotEqual(model.targetEpoch, pollTargetEpoch)
        XCTAssertFalse(model.shouldApplyPollResponse(
            silent: false,
            pollProfileID: accountA.id,
            pollTargetEpoch: pollTargetEpoch,
            pollCommandEpoch: model.commandEpoch
        ))
        XCTAssertFalse(model.canCommitPendingSkip(
            expectedProfileID: accountA.id,
            expectedSessionID: "tv-a",
            expectedTargetEpoch: pollTargetEpoch
        ))
        model.cancelPendingSkip()
    }

    func testRelativeSkipCoalescingCancelsAcrossTVAndProfileChange() {
        let model = RemoteModel()
        model.skipFlushDelayNanoseconds = 60_000_000_000
        let accountA = makeTestAccount(user: "viewer-a", name: "Viewer A")
        let tvA = makeTestSession(id: "tv-a", deviceName: "Living Room", positionSeconds: 100, durationSeconds: 600)
        let tvB = makeTestSession(id: "tv-b", deviceName: "Bedroom", itemID: "item-2", positionSeconds: 40, durationSeconds: 600)
        model.loadSessionsForTesting(active: accountA, sessions: [tvA, tvB], selectedID: "tv-a")

        let capturedEpoch = model.targetEpoch
        model.jumpRelative(seconds: 10)
        model.jumpRelative(seconds: 10)
        model.jumpRelative(seconds: 30)

        XCTAssertEqual(model.pendingSkipDelta, 50, accuracy: 0.001)
        XCTAssertEqual(model.pendingSkipTargetSeconds ?? -1, 150, accuracy: 0.001)
        XCTAssertEqual(model.interpolatedPosition(at: Date()), 150, accuracy: 0.001)

        // Switching TVs must immediately cancel any uncommitted skip for TV A and never target TV A.
        model.selectedSessionID = "tv-b"
        XCTAssertEqual(model.pendingSkipDelta, 0, accuracy: 0.001)
        XCTAssertNil(model.pendingSkipTargetSeconds)
        XCTAssertEqual(model.interpolatedPosition(at: Date()), 40, accuracy: 0.001)

        // Attempting to flush a stale skip captured for TV A must be rejected cleanly.
        model.flushPendingSkip(
            expectedProfileID: accountA.id,
            expectedSessionID: "tv-a",
            expectedTargetEpoch: capturedEpoch
        )
        XCTAssertEqual(model.interpolatedPosition(at: Date()), 40, accuracy: 0.001)

        // Switching active profile must also advance targetEpoch and discard pending skips.
        model.jumpRelative(seconds: 10)
        XCTAssertEqual(model.pendingSkipDelta, 10, accuracy: 0.001)
        let tvBEpoch = model.targetEpoch
        let accountB = makeTestAccount(user: "viewer-b", name: "Viewer B")
        model.loadSessionsForTesting(active: accountB, sessions: [], selectedID: "")
        XCTAssertNotEqual(model.targetEpoch, tvBEpoch)
        XCTAssertEqual(model.pendingSkipDelta, 0, accuracy: 0.001)
        XCTAssertNil(model.pendingSkipTargetSeconds)
    }

    func testNowPlayingDetailsRetriesAfterFailureAndRejectsStaleTV() async {
        let model = RemoteModel()
        let account = makeTestAccount()
        let tvA = makeTestSession(id: "tv-a", deviceName: "Living Room", itemID: "item-1")
        let tvB = makeTestSession(id: "tv-b", deviceName: "Bedroom", itemID: "item-2")
        model.loadSessionsForTesting(active: account, sessions: [tvA, tvB], selectedID: "tv-a")

        let epochA = model.targetEpoch
        let keyA = model.detailCacheKey(profileID: account.id, itemID: "item-1", mediaSourceID: "src-1")

        // A failed GET against unreachable loopback must NOT latch loadedDetailKey, enabling retry.
        await model.refreshNowPlayingDetailsIfNeeded()
        XCTAssertEqual(model.loadedDetailKey, "")
        XCTAssertNil(model.nowPlayingDetails)

        // Switching to TV B before a delayed response for TV A arrives must reject TV A's details.
        model.selectedSessionID = "tv-b"
        var staleDetails = BaseItemDto()
        staleDetails.id = "item-1"
        let appliedStale = model.applyFetchedNowPlayingDetails(
            staleDetails,
            forKey: keyA,
            profileID: account.id,
            sessionID: "tv-a",
            expectedTargetEpoch: epochA
        )
        XCTAssertFalse(appliedStale)
        XCTAssertNil(model.nowPlayingDetails)

        // A matching response for TV B's current epoch & item applies cleanly and latches loadedDetailKey.
        let epochB = model.targetEpoch
        let keyB = model.detailCacheKey(profileID: account.id, itemID: "item-2", mediaSourceID: "src-1")
        var freshDetails = BaseItemDto()
        freshDetails.id = "item-2"
        let appliedFresh = model.applyFetchedNowPlayingDetails(
            freshDetails,
            forKey: keyB,
            profileID: account.id,
            sessionID: "tv-b",
            expectedTargetEpoch: epochB
        )
        XCTAssertTrue(appliedFresh)
        XCTAssertEqual(model.nowPlayingDetails?.id, "item-2")
        XCTAssertEqual(model.loadedDetailKey, keyB)
    }
}
