import Foundation
import JellyfinAPI
import Observation

enum RemoteConnectionState: Equatable, Sendable {
    case signedOut
    case connecting
    case activeTV(name: String)
    case staleTV(name: String, ageSeconds: Int)
    case waitingForTV
    case offline(String)
    case sessionExpired

    var badgeText: String {
        switch self {
        case .signedOut: return "Not signed in"
        case .connecting: return "Connecting…"
        case .activeTV(let name): return name
        case .staleTV(let name, _): return "\(name) · Idle"
        case .waitingForTV: return "Waiting for Apple TV"
        case .offline: return "Server unreachable"
        case .sessionExpired: return "Session expired"
        }
    }
}

struct RemoteChapter: Identifiable, Hashable, Sendable {
    let id: Int
    let name: String
    let startTicks: Int
    var startSeconds: Double { Double(startTicks) / 10_000_000.0 }
}

@MainActor @Observable
final class RemoteModel {
    // Profiles & auth
    private(set) var profiles: [Account]
    private(set) var active: Account?
    private(set) var sessionExpiredNotice: String?

    // TV sessions & health
    private(set) var sessions: [SessionInfoDto] = []
    var selectedSessionID: String = "" {
        didSet {
            if oldValue != selectedSessionID {
                invalidateTargetContext()
                if let session = selectedSession {
                    updatePlaybackState(session)
                }
                Task { await refreshNowPlayingDetailsIfNeeded() }
            }
        }
    }
    private(set) var connectionState: RemoteConnectionState = .signedOut
    private(set) var lastSyncDate: Date?
    private(set) var isRefreshing: Bool = false

    // Monotonic fencing tokens:
    // - targetEpoch increments whenever the active account or selected TV changes, cancelling stale work.
    // - commandEpoch increments whenever a playback mutation is initiated, discarding earlier in-flight silent polls.
    private(set) var targetEpoch: UInt64 = 0
    private(set) var commandEpoch: UInt64 = 0

    // Now Playing details (audio/subtitle tracks + chapters for current item)
    private(set) var nowPlayingDetails: BaseItemDto?
    private(set) var loadedDetailKey: String = ""
    @ObservationIgnored private var loadingDetailKey: String = ""

    // Timeline interpolation, optimistic scrubbing & coalesced relative skips
    var scrubOverrideSeconds: Double?
    private(set) var pendingSkipDelta: Double = 0
    private(set) var pendingSkipTargetSeconds: Double?
    private var lastSyncedPositionSeconds: Double = 0
    private var lastPositionSyncDate: Date = Date()

    // Browse & Search (Continue Watching / Next Up / Recently Added / Search)
    private(set) var resumeItems: [BaseItemDto] = []
    private(set) var nextUpItems: [BaseItemDto] = []
    private(set) var recentItems: [BaseItemDto] = []
    private(set) var isLoadingHome: Bool = false

    var searchQuery: String = ""
    private(set) var searchResults: [BaseItemDto] = []
    private(set) var isSearching: Bool = false
    private(set) var searchError: String?
    var handoffError: String?

    // QR / Quick Connect consent
    var pendingConsent: RemoteConsentRequest?
    private(set) var isAuthorizingConsent: Bool = false

    // Command feedback & error banner
    private(set) var isSendingCommand: Bool = false
    private(set) var statusToast: String?
    private(set) var errorBanner: String?

    // Lifecycle
    private(set) var isSceneActive: Bool = true
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var postCommandRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var skipFlushTask: Task<Void, Never>?
    @ObservationIgnored private var activeCommandToken: UUID?
    @ObservationIgnored var skipFlushDelayNanoseconds: UInt64 = 240_000_000
    @ObservationIgnored private let authProbeSession = URLSession(
        configuration: .ephemeral,
        delegate: NoRedirect(),
        delegateQueue: nil
    )

    init() {
        let saved = Vault.read()
        self.profiles = saved
        self.active = saved.first
        self.connectionState = saved.isEmpty ? .signedOut : .connecting
    }

    // MARK: - Derived Session State

    var client: JellyfinClient? {
        guard let profile = active else { return nil }
        return Account.connect(profile.server, device: profile.device, token: profile.token)
    }

    var selectedSession: SessionInfoDto? {
        if let direct = sessions.first(where: { $0.id == selectedSessionID }) {
            return direct
        }
        return sessions.first
    }

    var nowPlayingItem: BaseItemDto? {
        selectedSession?.nowPlayingItem
    }

    var isPlayingOnTV: Bool {
        nowPlayingItem != nil
    }

    var isPausedOnTV: Bool {
        selectedSession?.playState?.isPaused ?? false
    }

    var canSeekOnTV: Bool {
        guard isPlayingOnTV, durationSeconds > 1 else { return false }
        return selectedSession?.playState?.canSeek ?? true
    }

    var durationSeconds: Double {
        let ticks = nowPlayingItem?.runTimeTicks ?? nowPlayingDetails?.runTimeTicks ?? 0
        return Double(ticks) / 10_000_000.0
    }

    var activeMediaStreams: [MediaStream] {
        let mediaSourceID = selectedSession?.playState?.mediaSourceID
        if let sources = nowPlayingDetails?.mediaSources,
           let matched = sources.first(where: { mediaSourceID != nil && $0.id == mediaSourceID }),
           let streams = matched.mediaStreams, !streams.isEmpty
        {
            return streams
        }
        if let streams = nowPlayingDetails?.mediaStreams, !streams.isEmpty {
            return streams
        }
        return nowPlayingItem?.mediaStreams ?? []
    }

    var audioStreams: [MediaStream] {
        activeMediaStreams
            .filter { $0.type == .audio && $0.index != nil }
            .sorted { ($0.index ?? 0) < ($1.index ?? 0) }
    }

    var subtitleStreams: [MediaStream] {
        activeMediaStreams
            .filter { $0.type == .subtitle && $0.index != nil }
            .sorted { ($0.index ?? 0) < ($1.index ?? 0) }
    }

    var chapters: [RemoteChapter] {
        let raw = nowPlayingDetails?.chapters ?? nowPlayingItem?.chapters ?? []
        return raw.enumerated().compactMap { index, chapter in
            guard let start = chapter.startPositionTicks else { return nil }
            let name = chapter.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            return RemoteChapter(
                id: index,
                name: (name?.isEmpty == false ? name! : "Chapter \(index + 1)"),
                startTicks: start
            )
        }
    }

    var selectedAudioIndex: Int? {
        selectedSession?.playState?.audioStreamIndex
    }

    var selectedSubtitleIndex: Int? {
        let idx = selectedSession?.playState?.subtitleStreamIndex
        return (idx ?? -1) >= 0 ? idx : nil
    }

    var supportsTrackSwitching: Bool {
        guard let cmds = selectedSession?.supportedCommands else { return true }
        return cmds.contains(.setAudioStreamIndex) || cmds.contains(.setSubtitleStreamIndex)
    }

    func interpolatedPosition(at now: Date) -> Double {
        if let override = scrubOverrideSeconds {
            return override
        }
        if let pending = pendingSkipTargetSeconds {
            return pending
        }
        guard isPlayingOnTV else { return 0 }
        let base = lastSyncedPositionSeconds
        let cap = durationSeconds > 0 ? durationSeconds : max(base, 0)
        guard !isPausedOnTV else { return min(max(0, base), cap) }
        let delta = max(0, min(15, now.timeIntervalSince(lastPositionSyncDate)))
        return min(max(0, base + delta), cap)
    }

    func shouldApplyPollResponse(
        silent: Bool,
        pollProfileID: String,
        pollTargetEpoch: UInt64,
        pollCommandEpoch: UInt64
    ) -> Bool {
        guard active?.id == pollProfileID, targetEpoch == pollTargetEpoch else { return false }
        if silent && commandEpoch != pollCommandEpoch { return false }
        return true
    }

    func canCommitPendingSkip(
        expectedProfileID: String,
        expectedSessionID: String,
        expectedTargetEpoch: UInt64
    ) -> Bool {
        active?.id == expectedProfileID
            && selectedSession?.id == expectedSessionID
            && targetEpoch == expectedTargetEpoch
            && isPlayingOnTV
    }

    // MARK: - Foreground & Polling Loop

    func setSceneActive(_ active: Bool) {
        let becameActive = active && !isSceneActive
        isSceneActive = active
        if becameActive && self.active != nil {
            Task {
                await refreshSessions(silent: true)
                if resumeItems.isEmpty && nextUpItems.isEmpty {
                    await refreshHomeShelves()
                }
            }
        }
    }

    func runLivePollingLoop() async {
        while !Task.isCancelled {
            let intervalSeconds: Double = isPlayingOnTV ? 3.5 : 12.0
            try? await Task.sleep(for: .milliseconds(Int64(intervalSeconds * 1000)))
            guard !Task.isCancelled else { break }
            guard isSceneActive, active != nil, scrubOverrideSeconds == nil, pendingSkipTargetSeconds == nil else { continue }
            await refreshSessions(silent: true)
        }
    }

    // MARK: - Authentication & Profile Management

    func signIn(serverRaw: String, username: String, password: String) async throws {
        let url = try Account.parse(serverRaw)
        let deviceID = UUID().uuidString
        let api = Account.connect(url, device: deviceID)
        let authResult = try await api.signIn(username: username, password: password)
        let account = try Account.decode(authResult, server: url, device: deviceID)

        var updated = profiles.filter { $0.id != account.id }
        updated.insert(account, at: 0)
        try Vault.save(updated)
        profiles = updated
        active = account
        sessionExpiredNotice = nil
        errorBanner = nil
        resetTransientState()
        connectionState = .connecting

        await refreshSessions(silent: false)
        await refreshHomeShelves()
    }

    func selectProfile(_ profile: Account) {
        guard profile.id != active?.id else { return }
        var reordered = profiles.filter { $0.id != profile.id }
        reordered.insert(profile, at: 0)
        try? Vault.save(reordered)
        profiles = reordered
        active = profile
        sessionExpiredNotice = nil
        errorBanner = nil
        resetTransientState()
        connectionState = .connecting

        Task {
            await RemoteArtwork.shared.clear()
            await refreshSessions(silent: false)
            await refreshHomeShelves()
        }
    }

    func signOutCurrentProfile() async {
        guard let current = active else { return }
        let oldClient = Account.connect(current.server, device: current.device, token: current.token)
        let remaining = profiles.filter { $0.id != current.id }
        do {
            try Vault.save(remaining)
        } catch {
            errorBanner = explain(error)
            return
        }
        profiles = remaining
        active = remaining.first
        resetTransientState()
        connectionState = active == nil ? .signedOut : .connecting
        await RemoteArtwork.shared.clear()
        try? await oldClient.signOut()

        if active != nil {
            await refreshSessions(silent: false)
            await refreshHomeShelves()
        }
    }

    func matchingProfile(for origin: URL) -> Account? {
        profiles.first { $0.server == origin }
    }

    func fetchPublicUsers(for serverRaw: String) async -> [UserDto] {
        guard let origin = try? Account.parse(serverRaw),
              origin == Account.home || profiles.contains(where: { $0.server == origin })
        else {
            return []
        }
        let tempClient = Account.connect(origin, device: UUID().uuidString)
        let users = (try? await tempClient.send(Paths.getPublicUsers).value) ?? []
        return users.filter { ($0.name?.isEmpty == false) }
    }

    // MARK: - Session Discovery & Staleness Detection

    func refreshSessions(silent: Bool = false) async {
        guard let profile = active, let api = client else {
            connectionState = .signedOut
            return
        }
        let pollTargetEpoch = targetEpoch
        let pollCommandEpoch = commandEpoch
        if !silent { isRefreshing = true }
        defer { if !silent { isRefreshing = false } }

        do {
            let raw = try await api.send(
                Paths.getSessions(
                    parameters: .init(
                        controllableByUserID: profile.user,
                        activeWithinSeconds: 180
                    )
                )
            ).value
            guard shouldApplyPollResponse(
                silent: silent,
                pollProfileID: profile.id,
                pollTargetEpoch: pollTargetEpoch,
                pollCommandEpoch: pollCommandEpoch
            ) else { return }

            let foyerSessions = raw
                .filter {
                    $0.userID == profile.user
                        && $0.client == "Foyer"
                        && $0.deviceID != profile.device
                        && ($0.id?.isEmpty == false)
                }
                .sorted { lhs, rhs in
                    let lPlaying = lhs.nowPlayingItem != nil ? 1 : 0
                    let rPlaying = rhs.nowPlayingItem != nil ? 1 : 0
                    if lPlaying != rPlaying { return lPlaying > rPlaying }
                    return (lhs.lastActivityDate ?? .distantPast) > (rhs.lastActivityDate ?? .distantPast)
                }

            sessions = foyerSessions
            lastSyncDate = Date()
            errorBanner = nil

            if !foyerSessions.contains(where: { $0.id == selectedSessionID }) {
                selectedSessionID = foyerSessions.first?.id ?? ""
            }

            if let current = selectedSession {
                updatePlaybackState(current)
                await refreshNowPlayingDetailsIfNeeded()
            } else {
                nowPlayingDetails = nil
                loadedDetailKey = ""
                loadingDetailKey = ""
                connectionState = .waitingForTV
            }
        } catch {
            guard active?.id == profile.id, targetEpoch == pollTargetEpoch else { return }
            let unauthorized = await probeUnauthorized(for: profile)
            guard active?.id == profile.id, targetEpoch == pollTargetEpoch else { return }
            if unauthorized {
                handleExpiredProfile(profile)
            } else {
                let msg = explain(error)
                connectionState = .offline(msg)
                if !silent { errorBanner = msg }
            }
        }
    }

    private func updatePlaybackState(_ current: SessionInfoDto) {
        let deviceLabel = current.deviceName ?? "Apple TV"
        let ticks = current.playState?.positionTicks ?? 0
        lastSyncedPositionSeconds = Double(ticks) / 10_000_000.0
        lastPositionSyncDate = Date()
        if let activity = current.lastActivityDate {
            let age = Int(max(0, Date().timeIntervalSince(activity)))
            if age > 75 && current.nowPlayingItem == nil {
                connectionState = .staleTV(name: deviceLabel, ageSeconds: age)
            } else {
                connectionState = .activeTV(name: deviceLabel)
            }
        } else {
            connectionState = .activeTV(name: deviceLabel)
        }
    }

    func refreshNowPlayingDetailsIfNeeded() async {
        guard let profile = active,
              let api = client,
              let session = selectedSession,
              let sessionID = session.id,
              let item = session.nowPlayingItem,
              let itemID = item.id
        else {
            nowPlayingDetails = nil
            loadedDetailKey = ""
            loadingDetailKey = ""
            return
        }
        let key = detailCacheKey(profileID: profile.id, itemID: itemID, mediaSourceID: session.playState?.mediaSourceID)
        guard key != loadedDetailKey, key != loadingDetailKey else { return }
        let capturedEpoch = targetEpoch
        loadingDetailKey = key
        if loadedDetailKey != key {
            nowPlayingDetails = nil
        }
        defer {
            if loadingDetailKey == key { loadingDetailKey = "" }
        }
        do {
            let full = try await api.send(Paths.getItem(itemID: itemID, userID: profile.user)).value
            applyFetchedNowPlayingDetails(
                full,
                forKey: key,
                profileID: profile.id,
                sessionID: sessionID,
                expectedTargetEpoch: capturedEpoch
            )
        } catch {
            // Read-only metadata fetch failed: leave loadedDetailKey unset so the next refresh retries cleanly.
        }
    }

    func detailCacheKey(profileID: String, itemID: String, mediaSourceID: String?) -> String {
        "\(profileID)|\(itemID)|\(mediaSourceID ?? "")"
    }

    @discardableResult
    func applyFetchedNowPlayingDetails(
        _ details: BaseItemDto,
        forKey key: String,
        profileID: String,
        sessionID: String,
        expectedTargetEpoch: UInt64
    ) -> Bool {
        guard targetEpoch == expectedTargetEpoch,
              active?.id == profileID,
              selectedSession?.id == sessionID,
              let currentItemID = selectedSession?.nowPlayingItem?.id,
              detailCacheKey(
                  profileID: profileID,
                  itemID: currentItemID,
                  mediaSourceID: selectedSession?.playState?.mediaSourceID
              ) == key
        else { return false }
        loadedDetailKey = key
        nowPlayingDetails = details
        return true
    }

    private func probeUnauthorized(for profile: Account) async -> Bool {
        let url = profile.server.appending(path: "Users/Me")
        var request = URLRequest(url: url, timeoutInterval: 6)
        request.setValue(profile.auth, forHTTPHeaderField: "Authorization")
        guard let (_, response) = try? await authProbeSession.data(for: request),
              let http = response as? HTTPURLResponse
        else {
            return false
        }
        return http.statusCode == 401 || http.statusCode == 403
    }

    private func handleExpiredProfile(_ profile: Account) {
        let remaining = profiles.filter { $0.id != profile.id }
        try? Vault.save(remaining)
        profiles = remaining
        active = remaining.first
        resetTransientState()
        connectionState = .sessionExpired
        sessionExpiredNotice = "Your session for \(profile.name) on \(profile.server.host ?? "the server") expired. Sign in again to reconnect."
    }

    // MARK: - Playback & Track Controls

    func togglePlayPause() {
        let command: PlaystateCommand = isPlayingOnTV
            ? (isPausedOnTV ? .unpause : .pause)
            : .playPause
        sendPlaystate(command, feedback: isPausedOnTV ? "Resumed" : "Paused")
    }

    func sendPlaystate(_ command: PlaystateCommand, seekTicks: Int? = nil, feedback: String? = nil) {
        cancelPendingSkip()
        dispatchPlaystate(command, seekTicks: seekTicks, feedback: feedback)
    }

    private func dispatchPlaystate(
        _ command: PlaystateCommand,
        seekTicks: Int? = nil,
        feedback: String? = nil,
        expectedEpoch: UInt64? = nil,
        expectedSessionID: String? = nil
    ) {
        guard let api = client, let profile = active, let sessionID = selectedSession?.id else {
            errorBanner = "Open Foyer on Apple TV first."
            return
        }
        if let expectedEpoch, targetEpoch != expectedEpoch { return }
        if let expectedSessionID, sessionID != expectedSessionID { return }
        guard !isSendingCommand else { return }

        let capturedEpoch = targetEpoch
        let capturedProfileID = profile.id
        let token = UUID()
        activeCommandToken = token
        isSendingCommand = true
        commandEpoch &+= 1

        Task {
            defer {
                if activeCommandToken == token {
                    activeCommandToken = nil
                    isSendingCommand = false
                }
            }
            do {
                _ = try await api.send(
                    Paths.sendPlaystateCommand(
                        sessionID: sessionID,
                        command: command.rawValue,
                        seekPositionTicks: seekTicks,
                        controllingUserID: profile.user
                    )
                )
                guard targetEpoch == capturedEpoch,
                      active?.id == capturedProfileID,
                      selectedSession?.id == sessionID
                else { return }
                errorBanner = nil
                if let seekTicks {
                    lastSyncedPositionSeconds = Double(seekTicks) / 10_000_000.0
                    lastPositionSyncDate = Date()
                }
                if let feedback { showToast(feedback) }
                schedulePostCommandRefresh(expectedEpoch: capturedEpoch)
            } catch {
                // Never blanket-retry a playback command whose delivery result is uncertain.
                guard targetEpoch == capturedEpoch, active?.id == capturedProfileID else { return }
                errorBanner = explain(error)
                await refreshSessions(silent: true)
            }
        }
    }

    func jumpRelative(seconds delta: Double) {
        guard delta.isFinite, delta != 0 else { return }
        guard let profile = active, let sessionID = selectedSession?.id, isPlayingOnTV else {
            errorBanner = "Open Foyer on Apple TV first."
            return
        }
        guard canSeekOnTV else {
            sendPlaystate(delta >= 0 ? .fastForward : .rewind, feedback: delta >= 0 ? "+10s" : "−10s")
            return
        }
        let base = pendingSkipTargetSeconds ?? interpolatedPosition(at: Date())
        let upper = durationSeconds > 0 ? max(0, durationSeconds - 0.5) : max(base, 0)
        let target = min(max(0, base + delta), upper)

        pendingSkipDelta += delta
        pendingSkipTargetSeconds = target
        commandEpoch &+= 1

        let feedback = formatSkipDelta(pendingSkipDelta)
        showToast(feedback)

        let capturedEpoch = targetEpoch
        let capturedProfileID = profile.id
        let capturedSessionID = sessionID
        let delay = skipFlushDelayNanoseconds

        skipFlushTask?.cancel()
        skipFlushTask = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
            }
            guard let self, !Task.isCancelled else { return }
            self.flushPendingSkip(
                expectedProfileID: capturedProfileID,
                expectedSessionID: capturedSessionID,
                expectedTargetEpoch: capturedEpoch,
                remainingWaits: 4
            )
        }
    }

    func flushPendingSkip(
        expectedProfileID: String,
        expectedSessionID: String,
        expectedTargetEpoch: UInt64,
        remainingWaits: Int = 0
    ) {
        guard let target = pendingSkipTargetSeconds else { return }
        let delta = pendingSkipDelta
        guard canCommitPendingSkip(
            expectedProfileID: expectedProfileID,
            expectedSessionID: expectedSessionID,
            expectedTargetEpoch: expectedTargetEpoch
        ) else {
            cancelPendingSkip()
            return
        }
        if isSendingCommand {
            guard remainingWaits > 0 else {
                cancelPendingSkip()
                return
            }
            skipFlushTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(120))
                guard let self, !Task.isCancelled else { return }
                self.flushPendingSkip(
                    expectedProfileID: expectedProfileID,
                    expectedSessionID: expectedSessionID,
                    expectedTargetEpoch: expectedTargetEpoch,
                    remainingWaits: remainingWaits - 1
                )
            }
            return
        }
        pendingSkipDelta = 0
        pendingSkipTargetSeconds = nil
        skipFlushTask = nil
        lastSyncedPositionSeconds = target
        lastPositionSyncDate = Date()
        let ticks = Int(target * 10_000_000.0)
        dispatchPlaystate(
            .seek,
            seekTicks: ticks,
            feedback: formatSkipDelta(delta),
            expectedEpoch: expectedTargetEpoch,
            expectedSessionID: expectedSessionID
        )
    }

    func cancelPendingSkip() {
        skipFlushTask?.cancel()
        skipFlushTask = nil
        pendingSkipDelta = 0
        pendingSkipTargetSeconds = nil
    }

    private func formatSkipDelta(_ delta: Double) -> String {
        let rounded = Int(delta.rounded())
        if rounded > 0 { return "+\(rounded)s" }
        if rounded < 0 { return "−\(abs(rounded))s" }
        return "Seek"
    }

    func seek(toSeconds seconds: Double, feedback: String? = nil) {
        guard seconds.isFinite else { return }
        cancelPendingSkip()
        let clamped = max(0, durationSeconds > 0 ? min(seconds, max(0, durationSeconds - 0.5)) : seconds)
        let ticks = Int(clamped * 10_000_000.0)
        sendPlaystate(.seek, seekTicks: ticks, feedback: feedback ?? "Jumped to \(RemoteFormat.timestamp(clamped))")
    }

    func selectAudioStream(_ stream: MediaStream) {
        guard let index = stream.index else { return }
        sendGeneralCommand(
            name: .setAudioStreamIndex,
            arguments: ["Index": String(index)],
            feedback: "Audio: \(RemoteFormat.streamTitle(stream))"
        )
    }

    func selectSubtitleStream(_ stream: MediaStream?) {
        let index = stream?.index ?? -1
        let label = stream.map { "Subtitles: \(RemoteFormat.streamTitle($0))" } ?? "Subtitles off"
        sendGeneralCommand(
            name: .setSubtitleStreamIndex,
            arguments: ["Index": String(index)],
            feedback: label
        )
    }

    private func sendGeneralCommand(name: GeneralCommandType, arguments: [String: String], feedback: String) {
        cancelPendingSkip()
        guard let api = client, let profile = active, let sessionID = selectedSession?.id else {
            errorBanner = "Open Foyer on Apple TV first."
            return
        }
        guard !isSendingCommand else { return }
        let capturedEpoch = targetEpoch
        let capturedProfileID = profile.id
        let token = UUID()
        activeCommandToken = token
        isSendingCommand = true
        commandEpoch &+= 1

        Task {
            defer {
                if activeCommandToken == token {
                    activeCommandToken = nil
                    isSendingCommand = false
                }
            }
            do {
                let body = GeneralCommand(
                    arguments: arguments,
                    controllingUserID: profile.user,
                    name: name
                )
                _ = try await api.send(Paths.sendFullGeneralCommand(sessionID: sessionID, body))
                guard targetEpoch == capturedEpoch,
                      active?.id == capturedProfileID,
                      selectedSession?.id == sessionID
                else { return }
                errorBanner = nil
                showToast(feedback)
                schedulePostCommandRefresh(expectedEpoch: capturedEpoch)
            } catch {
                guard targetEpoch == capturedEpoch, active?.id == capturedProfileID else { return }
                errorBanner = explain(error)
                await refreshSessions(silent: true)
            }
        }
    }

    // MARK: - Handoff (Continue Watching, Next Up, Search, Series Drill-Down)

    func refreshHomeShelves() async {
        guard let profile = active, let api = client else { return }
        isLoadingHome = true
        defer { isLoadingHome = false }

        var resumeParams = Paths.GetResumeItemsParameters()
        resumeParams.userID = profile.user
        resumeParams.limit = 16
        resumeParams.mediaTypes = [.video]
        resumeParams.fields = [.overview]

        var nextParams = Paths.GetNextUpParameters()
        nextParams.userID = profile.user
        nextParams.limit = 16
        nextParams.fields = [.overview]

        var recentParams = Paths.GetItemsParameters()
        recentParams.userID = profile.user
        recentParams.isRecursive = true
        recentParams.limit = 16
        recentParams.includeItemTypes = [.movie, .series]
        recentParams.sortBy = [.dateCreated]
        recentParams.sortOrder = [.descending]
        recentParams.fields = [.overview]
        recentParams.enableUserData = true

        async let resumeReq = try? api.send(Paths.getResumeItems(parameters: resumeParams)).value.items
        async let nextReq = try? api.send(Paths.getNextUp(parameters: nextParams)).value.items
        async let recentReq = try? api.send(Paths.getItems(parameters: recentParams)).value.items

        let (r, n, rec) = await (resumeReq, nextReq, recentReq)
        guard active?.id == profile.id else { return }

        resumeItems = deduplicate(r ?? [])
        let resumeIDs = Set(resumeItems.compactMap(\.id))
        nextUpItems = deduplicate((n ?? []).filter { item in
            guard let id = item.id else { return false }
            return !resumeIDs.contains(id)
        })
        recentItems = deduplicate(rec ?? [])
    }

    func performSearch() async {
        searchError = nil
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchResults = []
            isSearching = false
            return
        }
        guard let profile = active, let api = client else { return }
        isSearching = true
        defer {
            if searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed { isSearching = false }
        }

        var params = Paths.GetItemsParameters()
        params.userID = profile.user
        params.isRecursive = true
        params.searchTerm = trimmed
        params.limit = 32
        params.includeItemTypes = [.movie, .series, .episode]
        params.fields = [.overview]
        params.enableUserData = true

        do {
            let items = try await api.send(Paths.getItems(parameters: params)).value.items ?? []
            guard active?.id == profile.id,
                  searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed
            else { return }
            searchResults = deduplicate(items)
            errorBanner = nil
        } catch {
            guard !Task.isCancelled, active?.id == profile.id,
                  searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed else { return }
            searchResults = []
            searchError = explain(error)
        }
    }

    func fetchChildren(for item: BaseItemDto) async throws -> [BaseItemDto] {
        guard let profile = active, let api = client, let itemID = item.id else { return [] }
        if item.type == .series {
            var seasonParams = Paths.GetSeasonsParameters()
            seasonParams.userID = profile.user
            seasonParams.fields = [.overview]
            let seasons = try await api.send(Paths.getSeasons(seriesID: itemID, parameters: seasonParams)).value.items ?? []
            if seasons.count == 1, let onlySeasonID = seasons[0].id {
                return try await fetchEpisodes(seriesID: itemID, seasonID: onlySeasonID)
            }
            if seasons.isEmpty {
                return try await fetchEpisodes(seriesID: itemID, seasonID: nil)
            }
            return deduplicate(seasons)
        }
        if item.type == .season, let seriesID = item.seriesID {
            return try await fetchEpisodes(seriesID: seriesID, seasonID: itemID)
        }
        return []
    }

    func fetchEpisodes(seriesID: String, seasonID: String?) async throws -> [BaseItemDto] {
        guard let profile = active, let api = client else { return [] }
        var params = Paths.GetEpisodesParameters()
        params.userID = profile.user
        params.seasonID = seasonID
        params.isMissing = false
        params.fields = [.overview]
        let items = try await api.send(Paths.getEpisodes(seriesID: seriesID, parameters: params)).value.items ?? []
        return deduplicate(items)
    }

    func playOnTV(_ item: BaseItemDto, fromStart: Bool = false) async -> Bool {
        handoffError = nil
        cancelPendingSkip()
        guard let itemID = item.id, RemoteFormat.isPlayable(item) else {
            errorBanner = "Choose a movie or episode to play on Apple TV."
            return false
        }
        guard let api = client, let profile = active, let sessionID = selectedSession?.id else {
            errorBanner = "Open Foyer on Apple TV first to start playback."
            return false
        }
        guard !isSendingCommand else { return false }
        let capturedEpoch = targetEpoch
        let capturedProfileID = profile.id
        let deviceName = selectedSession?.deviceName ?? "Apple TV"
        let token = UUID()
        activeCommandToken = token
        isSendingCommand = true
        commandEpoch &+= 1
        defer {
            if activeCommandToken == token {
                activeCommandToken = nil
                isSendingCommand = false
            }
        }

        let startTicks = fromStart ? 0 : (item.userData?.playbackPositionTicks ?? 0)
        do {
            _ = try await api.send(
                Paths.play(
                    sessionID: sessionID,
                    parameters: .init(
                        playCommand: .playNow,
                        itemIDs: [itemID],
                        startPositionTicks: startTicks
                    )
                )
            )
            guard targetEpoch == capturedEpoch,
                  active?.id == capturedProfileID,
                  selectedSession?.id == sessionID
            else { return true }
            errorBanner = nil
            showToast("Playing \(RemoteFormat.displayTitle(item)) on \(deviceName)")
            schedulePostCommandRefresh(delayMs: 900, expectedEpoch: capturedEpoch)
            return true
        } catch {
            guard targetEpoch == capturedEpoch, active?.id == capturedProfileID else { return false }
            handoffError = explain(error)
            await refreshSessions(silent: true)
            return false
        }
    }

    // MARK: - Incoming QR & Manual Quick Connect Consent

    func handleIncomingURL(_ url: URL) {
        guard let request = RemoteDeepLink.parse(url) else {
            errorBanner = "Unrecognized Foyer sign-in link."
            return
        }
        pendingConsent = request
        errorBanner = nil
    }

    func requestManualConsent(code: String) {
        guard let profile = active else { return }
        let digits = code.filter(\.isNumber)
        guard digits.count == 6 else {
            errorBanner = "Enter the 6-digit code shown on Apple TV."
            return
        }
        pendingConsent = RemoteConsentRequest(
            origin: profile.server,
            code: digits,
            receivedAt: Date(),
            fromDeepLink: false
        )
    }

    func approvePendingConsent() async -> Bool {
        guard let consent = pendingConsent,
              let profile = active,
              let api = client,
              consent.origin == profile.server
        else {
            errorBanner = "Sign in to the matching Jellyfin server before approving."
            return false
        }
        guard !isAuthorizingConsent, !consent.isLikelyExpired() else {
            errorBanner = "Request a fresh sign-in code from the TV."
            return false
        }
        isAuthorizingConsent = true
        defer { isAuthorizingConsent = false }

        do {
            let reply = try await api.data(
                for: Paths.authorizeQuickConnect(code: consent.code, userID: profile.user)
            )
            if reply.value == Data("false".utf8) {
                throw Failure("That Quick Connect code was rejected or has already expired.")
            }
            pendingConsent = nil
            errorBanner = nil
            showToast("Apple TV approved for \(profile.name).")
            schedulePostCommandRefresh(delayMs: 2500)
            return true
        } catch {
            errorBanner = explain(error)
            return false
        }
    }

    func declinePendingConsent() {
        pendingConsent = nil
    }

    // MARK: - Helpers

    func clearError() {
        errorBanner = nil
    }

    func clearSessionExpiredNotice() {
        sessionExpiredNotice = nil
    }

    private func showToast(_ text: String) {
        statusToast = text
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(2.6))
            guard !Task.isCancelled else { return }
            statusToast = nil
        }
    }

    private func schedulePostCommandRefresh(delayMs: Int64 = 550, expectedEpoch: UInt64? = nil) {
        let capturedEpoch = expectedEpoch ?? targetEpoch
        postCommandRefreshTask?.cancel()
        postCommandRefreshTask = Task {
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, targetEpoch == capturedEpoch else { return }
            await refreshSessions(silent: true)
        }
    }

    private func invalidateTargetContext() {
        targetEpoch &+= 1
        cancelPendingSkip()
        postCommandRefreshTask?.cancel()
        postCommandRefreshTask = nil
        activeCommandToken = nil
        isSendingCommand = false
        scrubOverrideSeconds = nil
        nowPlayingDetails = nil
        loadedDetailKey = ""
        loadingDetailKey = ""
    }

    private func resetTransientState() {
        invalidateTargetContext()
        sessions = []
        selectedSessionID = ""
        lastSyncedPositionSeconds = 0
        lastSyncDate = nil
        resumeItems = []
        nextUpItems = []
        recentItems = []
        searchQuery = ""
        searchResults = []
        searchError = nil
        handoffError = nil
        isSearching = false
    }

    func loadSessionsForTesting(active: Account, sessions: [SessionInfoDto], selectedID: String) {
        if self.active?.id != active.id {
            invalidateTargetContext()
        }
        self.active = active
        self.profiles = [active]
        self.sessions = sessions
        self.selectedSessionID = selectedID
        if let current = selectedSession {
            updatePlaybackState(current)
        }
    }

    private func deduplicate(_ items: [BaseItemDto]) -> [BaseItemDto] {
        var seen = Set<String>()
        return items.filter { item in
            guard let id = item.id, !id.isEmpty else { return false }
            return seen.insert(id).inserted
        }
    }
}
