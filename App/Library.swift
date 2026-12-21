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
    var afterDismissal: Film?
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
        desk = RequestDesk(p)
    }

    func libraryChanged(_ ids: [String]) {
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

    func open(_ item: Film) { path.append(item) }
    func play(_ item: Film, fromStart: Bool = false, version: String? = nil, remote: Bool = false) {
        guard item.playable else { open(item)
            return }
        loading?.cancel()
        preparing = true
        ambience.stopThemeImmediately()
        ambience.dismissWall()
        loading = Task {
            do {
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
    @State private var focusMovie: Film?
    @FocusState private var focusedTab: Place?
    @Environment(\.scenePhase) private var phase
    init(profile: Account, restricted: Bool) { _room = State(initialValue: Room(profile, restricted: restricted)) }
    var body: some View {
        @Bindable var ctx = room
        NavigationStack(path: $ctx.path) {
            ZStack {
                Backdrop(item: place == .tonight || place == .library ? focusMovie : nil, jelly: room.jelly)
                VStack(alignment: .leading, spacing: 26) {
                    HStack(spacing: 31) {
                        Marque().padding(.trailing, 26)
                        ForEach(Place.allCases.filter { $0 != .downloads || room.privateTools }) { t in
                            Button { place = t } label: {
                                if t == .settings { Label(room.jelly.profile.name, systemImage: "person.circle").lineLimit(1) }
                                else { Text(t.rawValue) }
                            }.buttonStyle(FoyerButton()).focused($focusedTab, equals: t)
                                .overlay(alignment: .bottom) {
                                    if t == place && focusedTab != t { Capsule().fill(Color.amber).frame(
                                        width: 44,
                                        height: 4
                                    ) }}
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).focusSection()
                    Group {
                        switch place {
                        case .tonight: Programme(home: true, focused: $focusMovie)
                        case .library: Programme(home: false, focused: $focusMovie)
                        case .find: Discover()
                        case .downloads:
                            Downloads { other in
                                place = other
                                focusedTab = other
                            }.onExitCommand { focusedTab = .downloads }
                        case .settings: Preferences()
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }.padding(.horizontal, 22)
            }
            .navigationDestination(for: Film.self) { item in TitlePage(item: item) }
        }
        .environment(room)
        .overlay(alignment: .bottomTrailing) {
            if let message = room.arrivalNotice, !room.ambience.wallPresented {
                Text(message).font(.caption).lineLimit(2).padding(20).background(.ultraThickMaterial,in:Capsule())
                    .allowsHitTesting(false)
            }
        }
        .modifier(RoomAtmosphere(room: room))
        .task { if !room.restricted { await room.party.listen(room) }}
        .task { if !room.restricted { await room.together.observe(room) }}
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
            room.revision += 1
            if let next = room.afterDismissal {
                room.afterDismissal = nil
                if phase == .active && room.playing == nil && !room.preparing { room.play(next, fromStart: true) }
            }
        }) { video in
            Screening(video: video, jelly: room.jelly, party: room.party, together: room.together, ambience: room.ambience) { next in
                guard room.playing?.id == video.id else { return }
                room.afterDismissal = next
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

struct Programme: View {
    @Environment(Room.self) var room
    let home: Bool
    @Binding var focused: Film?
    @State private var shelf = Shelf.movies
    @State private var order = Ordering.latest
    @State private var onlyNew = false
    @State private var grouped = false
    @State private var genres: [String] = []
    @State private var genre: String?
    @State private var decade: Int?
    @State private var minimum: Double?
    var filterCount: Int { [onlyNew, grouped, genre != nil, decade != nil, minimum != nil].filter { $0 }.count }
    func clearFilters() { onlyNew = false
        grouped = false
        genre = nil
        decade = nil
        minimum = nil }

    @State private var films: [Film] = []
    @State private var sections: [String:String] = [:]
    @State private var failed: String?
    @State private var more = false
    @State private var fetching = false
    @State private var reload = 0
    @FocusState private var selected: String?
    @Namespace private var zone
    var identity: String {
        "\(shelf)-\(order)-\(onlyNew)-\(reload)-\(room.revision)-\(grouped)-\(genre ?? "")-\(decade ?? 0)-\(minimum ?? 0)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            if !home {
                HStack(spacing: 17) {
                    ForEach(Shelf.allCases) { s in
                        Button { if s != shelf { shelf = s
                            films = []
                            focused = nil
                            clearFilters() }} label: { Text((shelf == s ? "✓ " : "") + s.rawValue) }
                    }
                    Menu(order.rawValue) { ForEach(Ordering.allCases) { v in Button(v.rawValue) { order = v }}}
                    filterMenu
                }.buttonStyle(FoyerButton()).focusSection()
            }
            HStack(alignment: .bottom, spacing: 80) {
                VStack(alignment: .leading, spacing: 21) {
                    Text(home ? (sections[focused?.id ?? ""] ?? "Tonight") : shelf.rawValue).font(.system(size: 54, weight: .semibold)).tracking(-2)
                    if let failed {
                        Text(failed).font(.body)
                        Button("Try again") { reload += 1 }.buttonStyle(FoyerButton())
                    } else if films.isEmpty {
                        if fetching { ProgressView("Opening library…") }
                        else { Text("Nothing to show yet.").foregroundStyle(.secondary) }
                    }
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 14) {
                                ForEach(films) { film in
                                    if home, let title = sectionStart(film) {
                                        Text(title).font(.caption).foregroundStyle(Color.sea)
                                            .frame(maxWidth:.infinity,alignment:.leading).padding(.top,13).padding(.leading,4)
                                    }
                                    FilmRow(item: film) { room.open(film) }.id(film.id)
                                        .focused($selected, equals: film.id)
                                        .prefersDefaultFocus(film.id == (focused?.id ?? films.first?.id), in: zone)
                                        .onPlayPauseCommand { room.play(film) }
                                }
                                if more {
                                    Button(fetching ? "Loading…" : "Load more") { Task { await load(add: true) }}
                                        .buttonStyle(FoyerButton()).disabled(fetching)
                                }
                            }.padding(17)
                        }.scrollIndicators(.hidden).focusSection()
                            .onChange(of: selected) { _, id in
                                if let id, let match = films.first(where: { $0.id == id }) { focused = match }}
                            .onAppear { if let focused { proxy.scrollTo(focused.id, anchor: .center) }}
                    }
                }.frame(width: 690)
                if let film = focused ?? films.first {
                    VStack(alignment: .trailing, spacing: 15) {
                        Text(film.title).font(.system(size: 82, design: .serif)).tracking(-2).lineLimit(3)
                            .minimumScaleFactor(0.56)
                        Text(film.more).font(.title3)
                        if
                            !film.synopsis
                                .isEmpty
                        {
                            Text(film.synopsis).lineLimit(3).font(.system(size: 28)).foregroundStyle(.white.opacity(0.85)) }
                    }.shadow(color: .black, radius: 14).multilineTextAlignment(.trailing).frame(
                        maxWidth: .infinity,
                        alignment: .trailing
                    ).padding(.bottom, 58)
                }
            }
            Text("▶  Play or resume     •     Select for details").font(.caption).foregroundStyle(.white.opacity(0.78))
        }.focusScope(zone)
            .task(id: identity) { await load(add: false) }
            .task(id: shelf) {
                guard !home else { return }
                genres = []
                if let values = try? await room.jelly.genres(shelf),!Task.isCancelled { genres = values }
            }
    }

    var filterMenu: some View {
        Menu(filterCount == 0 ? "Filter" : "Filter (\(filterCount))") {
            Toggle("Unwatched", isOn: $onlyNew)
            if shelf == .movies { Toggle("Group collections", isOn: $grouped) }
            if !genres.isEmpty {
                Menu(genre ?? "Genre") {
                    Button("All genres") { genre = nil }
                    ForEach(genres, id: \.self) { name in Button(name) { genre = name }}
                }
            }
            Menu(decade.map { String($0) + "s" } ?? "Decade") {
                Button("Any decade") { decade = nil }
                ForEach(
                    Array(stride(from: Calendar.current.component(.year, from: Date()) / 10 * 10, through: 1900, by: -10)),
                    id: \.self
                ) { y in Button(String(y) + "s") { decade = y }}
            }
            Menu(minimum.map { "★ " + String(Int($0)) + "+" } ?? "Rating") {
                Button("All ratings") { minimum = nil }
                ForEach([9, 8, 7, 6, 5], id: \.self) { n in Button("★ \(n)+") { minimum = Double(n) }}
            }
            Button("Clear filters") { clearFilters() }
        }
    }

    private func sectionStart(_ film: Film) -> String? {
        guard let index = films.firstIndex(where: { $0.id == film.id }), index > 0 else { return nil }
        return sections[films[index - 1].id] != sections[film.id] ? sections[film.id] : nil
    }

    func load(add: Bool) async {
        let requestID = identity
        if add && fetching { return }
        fetching = true
        failed = nil
        do {
            let result: [Film]
            if home {
                let lineup = try await room.jelly.lineup()
                try Task.checkCancellation()
                sections = lineup.labels
                result = lineup.films
            }
            else { result = try await room.jelly.library(
                shelf,
                order: order,
                offset: add ? films.count : 0,
                genre: genre,
                year: decade,
                unwatched: onlyNew,
                rating: minimum,
                grouped: grouped
            ) }
            try Task.checkCancellation()
            guard requestID == identity else { return }
            let prior = focused?.id
            films = add ? (films + result).distinct : result
            room.ambience.updateCatalog(films)
            focused = films.first(where: { $0.id == prior }) ?? films.first
            more = !home && result.count == 80
            if home && !room.restricted {
                fetching = false
                await TopShelf.update(films, jelly: room.jelly)
                if room.privateTools, !Task.isCancelled, let state = try? await room.jelly.fileList.jobs() {
                    let ids = state.jobs.compactMap { $0.stream?.watch?.id }
                    if let early = try? await room.jelly.arrivals(ids), !Task.isCancelled {
                        var merged = TonightLineup(films:films,labels:sections)
                        merged.add("Ready while downloading",early)
                        sections = merged.labels
                        films = merged.films
                    }
                }
            }
        } catch { if !Task.isCancelled { failed = explain(error) }}
        if !Task.isCancelled { fetching = false }
    }
}

struct FilmRow: View {
    let item: Film
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 19) {
                Image(systemName: item.playable ? "play.circle.fill" : item.type == .series ? "tv" : "rectangle.stack")
                    .font(.system(size: 38))
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.type == .episode ? item.name : item.title).font(.system(size: 33, weight: .semibold)).lineLimit(1)
                    if
                        !item.summary
                            .isEmpty { Text(item.summary).font(.system(size: 24, weight: .regular)).lineLimit(1).opacity(0.82) }
                    if item.duration > 0 && item.position > 0 {
                        ProgressView(value: min(1, item.position / item.duration)).tint(.orange).frame(maxWidth: 355)
                    }
                }
                Spacer()
                if item.favorite { Image(systemName: "heart.fill").font(.caption) }
                if item.watched { Image(systemName: "checkmark.circle").font(.caption) }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
        }.buttonStyle(FoyerButton()).accessibilityIdentifier("film." + item.id)
    }
}
