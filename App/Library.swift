import SwiftUI
import JellyfinAPI
import Get

@MainActor @Observable
final class Room {
    let jelly: Jelly
    let restricted: Bool
    var privateTools: Bool { !restricted && jelly.profile.hasFileList }
    let ambience: AmbienceCoordinator
    let downloads: Acquisition
    let archive: CloudArchive
    let find = FindSession()
    let home = HomeSelection()
    var afterDismissal: Film?
    var continuingQueue: WatchQueue?
    let markers: MarkerScan
    let party: Party
    let together = Together()
    let desk: RequestDesk
    var path = NavigationPath()
    var playing: Viewing?
    var preparing = false
    var error: String?
    var revision = 0
    var arrivalNotice: String?
    @ObservationIgnored var newItemTask: Task<Void,Never>?
    @ObservationIgnored var addedIDs = Set<String>()
    var loading: Task<Void, Never>?
    init(_ p: Account, restricted: Bool = false) {
        self.restricted = restricted
        let service = Jelly(p)
        jelly = service
        ambience = AmbienceCoordinator(jelly: service, restricted: restricted)
        party = Party(service)
        markers = MarkerScan(service)
        downloads = Acquisition(api: service.fileList)
        archive = CloudArchive(service.fileList, allowed: !restricted && p.hasFileList)
        desk = RequestDesk(p)
    }

    func libraryChanged(_ ids: [String]) {
        if archive.canManage && !archive.busy { Task { await archive.refresh() } }
        if playing == nil { revision += 1 }
        guard !restricted && !ids.isEmpty && !UserDefaults.standard.bool(forKey:"hideNotices." + jelly.profile.id) else { return }
        addedIDs.formUnion(ids.prefix(32))
        newItemTask?.cancel()
        newItemTask = Task { [weak self] in
            try? await Task.sleep(for:.milliseconds(800))
            guard !Task.isCancelled, let self else { return }
            let ids = Array(self.addedIDs)
            self.addedIDs.removeAll()
            guard let fresh = try? await self.jelly.arrivals(ids), !Task.isCancelled else { return }
            let episodes = fresh.filter { $0.type == .episode }
            guard let first = episodes.first, self.playing == nil, !self.preparing else { return }
            self.arrivalNotice = episodes.count == 1 ? "New episode · " + first.title + " · " + (first.episode ?? first.name)
                : "New episodes · " + Set(episodes.map(\.title)).sorted().prefix(2).joined(separator:" and ")
            try? await Task.sleep(for:.seconds(7))
            if !Task.isCancelled { self.arrivalNotice = nil }
        }
    }

    func open(_ item: Film) {
        if let stored = item.cloud {
            if privateTools && archive.canManage { path.append(CloudRoute.detail(stored.archive)) }
        } else { path.append(item) }
    }
    var canShuffle: Bool { !party.joined && !together.joined }

    func shuffleShow(_ series: String, avoiding: String? = nil) {
        guard canShuffle, !preparing, playing == nil else { return }
        preparing = true
        ambience.stopThemeImmediately()
        loading = Task {
            do {
                let episodes = try await jelly.episodes(series)
                try Task.checkCancellation()
                preparing = false
                loading = nil
                shuffle(episodes, scope: .show, avoiding: avoiding)
            } catch {
                guard !Task.isCancelled else { return }
                preparing = false
                self.error = explain(error)
            }
        }
    }

    func shuffle(_ rows: [Film], scope: WatchQueue.Scope, avoiding: String? = nil) {
        guard canShuffle, !preparing, playing == nil else { return }
        let queue = WatchQueue()
        do {
            try queue.start(rows, profile: jelly.profile, scope: scope, avoiding: avoiding)
            if let first = queue.order.first { play(first, fromStart: true, queue: queue) }
        } catch { self.error = explain(error) }
    }

    func play(_ item: Film, fromStart: Bool = false, version: String? = nil, remote: Bool = false, queue: WatchQueue? = nil) {
        guard item.playable else { open(item)
            return }
        loading?.cancel()
        preparing = true
        ambience.stopThemeImmediately()
        ambience.dismissWall()
        loading = Task {
            do {
                if queue?.shuffled == true && !canShuffle { preparing = false; return }
                if party.joined && !remote {
                    try await party.queue(item, start: fromStart ? 0 : item.position)
                    preparing = false
                    return
                }
                var v = try await jelly.resolve(item, fromStart: fromStart, version: version, quality: Quality.saved(jelly.profile))
                var handedOff = false
                defer { if !handedOff && v.delivery.hls { let id = v.session; Task { await jelly.releaseEncoder(id) } } }
                try Task.checkCancellation()
                if remote, let time = party.desiredPosition { v.start = time
                    party.desiredPosition = nil }
                if v.film.type == .episode {
                    let local = await markers.saved(item.id, source: v.source)
                    for marker in local
                        where !v.segments.contains(where: { $0.type == marker.type }) { v.segments.append(marker) }
                }
                try Task.checkCancellation()
                if queue?.shuffled == true && !canShuffle { preparing = false; return }
                if canShuffle {
                    v.queue = queue ?? (v.film.type == .episode ? WatchQueue() : nil)
                }
                handedOff = true
                playing = v
            } catch {
                guard !Task.isCancelled else { return }
                self.error = explain(error)
            }
            preparing = false
        }
    }

    func abort() { loading?.cancel()
        loading = nil
        preparing = false }

    func byID(_ id: String, autoplay: Bool = false) async {
        do {
            let item = try await jelly.film(id)
            guard !Task.isCancelled else { return }
            if autoplay && item.playable { play(item) } else { open(item) }
        } catch { self.error = explain(error) }
    }
}

struct Library: View {
    @Environment(House.self) var house
    @State private var backgrounded = false
    @State private var room: Room
    @State private var place = Place.tonight
    @State private var enter = 0
    @Namespace private var navigation
    private var tabs: [Place] { Place.allCases.filter { $0 != .downloads || room.privateTools } }
    private func move(_ step: Int) {
        guard let i = tabs.firstIndex(of: place), tabs.indices.contains(i + step) else { return }
        select(tabs[i + step])
    }

    private func select(_ tab: Place) {
        place = tab
        focusedTab = tab
    }

    private var navigationBar: some View {
        HStack(spacing: 0) {
            Marque().frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 3) {
                ForEach(tabs) { tab in
                    Button {
                        if place == tab { enter += 1 }
                        else { place = tab }
                    } label: {
                        if tab == .settings {
                            Image(systemName: "gearshape.fill").frame(width: 42)
                        } else { Text(tab.rawValue) }
                    }
                    .buttonStyle(TopTab(active: place == tab))
                    .accessibilityLabel(tab.rawValue)
                    .accessibilityAddTraits(place == tab ? .isSelected : [])
                    .focused($focusedTab, equals: tab)
                    .onMoveCommand { heading in
                        if heading == .down { enter += 1 }
                    }
                    .onPlayPauseCommand {
                        if tab == .tonight, let film = room.home.current { room.play(film) }
                    }
                    .prefersDefaultFocus(tab == place, in: navigation)
                }
            }
            .fixedSize(horizontal: true, vertical: false).layoutPriority(2)
            .padding(6).background(.black.opacity(0.39), in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.12), lineWidth: 1))
            Group {
                if room.restricted {
                    Label(room.jelly.profile.name, systemImage: "lock.fill")
                        .font(.system(size: 26, weight: .medium)).foregroundStyle(.white.opacity(0.84))
                } else {
                    Button { house.chooseProfile() } label: {
                        Label(room.jelly.profile.name, systemImage: "person.crop.circle")
                    }
                    .buttonStyle(TopTab(active: false))
                    .accessibilityLabel("Change profile, " + room.jelly.profile.name)
                    .accessibilityIdentifier("profiles")
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }.frame(maxWidth: .infinity, minHeight: 86)
            .focusSection()
            .onChange(of: focusedTab) { _, value in
                if let value, place != value { place = value }
            }
    }
    @FocusState private var focusedTab: Place?
    @Environment(\.scenePhase) private var phase
    init(profile: Account, restricted: Bool) { _room = State(initialValue: Room(profile, restricted: restricted)) }
    var body: some View {
        @Bindable var ctx = room
        NavigationStack(path: $ctx.path) {
            ZStack {
                TheatreTheme.obsidian.ignoresSafeArea()
                if place == .tonight {
                    TonightBackdrop()
                }
                VStack(alignment: .leading, spacing: 18) {
                    navigationBar
                    Group {
                        switch place {
                        case .tonight: Tonight(enter: enter)
                        case .library: LibraryShelves(enter: enter)
                        case .find: Discover()
                        case .downloads: Downloads(switchTo: select)
                        case .settings: Preferences()
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .environment(\.sectionStep, SectionStep(perform: move))
                        .environment(\.sectionEntry, enter)
                        .focusSection()
                        .onExitCommand { focusedTab = place }
                }.padding(.horizontal, 12)
            }
            .focusScope(navigation)
            .navigationDestination(for: Shelf.self) { shelf in LibraryGrid(shelf: shelf) }
            .navigationDestination(for: Film.self) { item in TitlePage(item: item) }
            .navigationDestination(for: CloudRoute.self) { destination in
                if room.privateTools, room.archive.canManage {
                    switch destination {
                    case .archived: Archived()
                    case .filtered(let title): Archived(search: title)
                    case .detail(let id): ArchiveDetail(id: id)
                    case .move(let target): CloudMove(target: target)
                    case .manage: CloudSettings()
                    }
                } else {
                    ContentUnavailableView("Archived unavailable", systemImage: "lock.icloud",
                                           description: Text("Use a server administrator profile to manage archived titles."))
                }
            }
        }
        .environment(room)
        .accessibilityHidden(room.playing != nil || room.preparing)
        .overlay(alignment: .bottomTrailing) {
            if let message = room.arrivalNotice, !room.ambience.wallPresented {
                Text(message).font(.caption).lineLimit(2).padding(20).background(.ultraThickMaterial,in:Capsule())
                    .allowsHitTesting(false)
            }
        }
        .modifier(RoomAtmosphere(room: room))
        .task { if !room.restricted { await room.party.listen(room) }}
        .task { if !room.restricted { await room.together.observe(room) }}
        .task(id: phase) {
            if phase == .active, room.privateTools { await room.archive.refresh() }
        }
        .task(id: place) {
            if (place == .library || place == .downloads), room.archive.canCheck,
               !room.archive.busy, room.archive.failure != nil { await room.archive.refresh() }
        }
        .onChange(of: room.archive.revision) { _, _ in
            if room.playing == nil { room.revision += 1 }
            Task { await room.downloads.refresh() }
        }
        .task(id: room.revision) {
            do { try await room.jelly.validate() }
            catch APIError.unacceptableStatusCode(401) { house.expired(room.jelly.profile) }
            catch is Failure { house.expired(room.jelly.profile) }
            catch {} // Keep saved accounts when the network is down.
        }
        .task(id: house.pending) {
            guard
                let url = house.pending, url.scheme == "foyertv", let snap = ShelfSnapshot.read(),
                snap.device == room.jelly.profile.device,
                let match = snap.entries.first(where: { $0.handle == url.lastPathComponent }),
                ["play", "title"].contains(url.host ?? "") else { return }
            house.pending = nil
            Task { await room.byID(match.item, autoplay: url.host == "play") }
        }
        .fullScreenCover(item: $ctx.playing, onDismiss: {
            if place == .tonight, room.path.isEmpty { room.home.returnToID = room.home.selectedID }
            room.revision += 1
            if let next = room.afterDismissal {
                room.afterDismissal = nil
                let queue = room.continuingQueue
                room.continuingQueue = nil
                if phase == .active && room.playing == nil && !room.preparing {
                    room.play(next, fromStart: true, queue: queue)
                }
            }
        }) { video in
            Screening(video: video, jelly: room.jelly, party: room.party, together: room.together, ambience: room.ambience) { next in
                guard room.playing?.id == video.id else { return }
                room.afterDismissal = next
                room.continuingQueue = next != nil && video.queue?.shuffled == true ? video.queue : nil
                room.playing = nil
            }.id(video.id)
        }
        .overlay {
            if room.preparing {
                VStack(spacing: 34) {
                    ProgressView("Opening video…")
                    Button("Cancel") { room.abort() }.buttonStyle(FoyerButton())
                }.frame(maxWidth: .infinity, maxHeight: .infinity).background(.black.opacity(0.82)).ignoresSafeArea()
                    .onExitCommand { room.abort() }
            }
        }
        .alert("Foyer", isPresented: Binding(get: { room.error != nil }, set: { if !$0 { room.error = nil }})) { Button(
            "OK",
            role: .cancel
        ) {}} message: { Text(room.error ?? "") }
        .onChange(of: phase) { _, value in
            if value == .background { backgrounded = true }
            if value == .active && backgrounded {
                backgrounded = false
                if room.playing == nil { room.revision += 1 }
            }
        }
        .onDisappear { room.abort() }
    }
}

private struct RoomAtmosphere: ViewModifier {
    let room: Room
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        let interior = room.ambience
        content
            .task { await interior.runIdleLoop() }
            .onChange(of: phase, initial: true) { _, value in interior.setSceneActive(value == .active) }
            .onChange(of: room.playing != nil, initial: true) { _, value in interior.setPlaybackOverlayPresented(value) }
            .onChange(of: room.preparing, initial: true) { _, value in interior.setPreparingPlayback(value) }
            .onChange(of: room.party.joined || room.together.joined, initial: true) { _, value in interior.setGroupSessionActive(value) }
            .onReceive(NotificationCenter.default.publisher(for: UIFocusSystem.didUpdateNotification)) { _ in
                if !interior.wallPresented { interior.noteUserActivity() }
            }
            .onChange(of: room.path.count) { _, _ in interior.noteUserActivity() }
            .disabled(interior.wallPresented)
            .accessibilityHidden(interior.wallPresented)
            .overlay {
                if interior.wallPresented {
                    AmbienceCoverWallView(coordinator: interior, jelly: room.jelly).ignoresSafeArea()
                }
            }
    }
}
