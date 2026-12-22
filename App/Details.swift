import JellyfinAPI
import SwiftUI

struct TitlePage: View {
    @Environment(Room.self) var room
    let item: Film

    @State private var full: Film?
    @State private var fullDTO: BaseItemDto?
    @State private var members: [Film] = []
    @State private var seasons: [Film] = []
    @State private var selectedSeasonID: String?
    @State private var seasonEpisodes: [Film] = []
    @State private var loadedSeasonID: String?
    @State private var loadingSeason = false
    @State private var seasonFailed: String?
    @State private var seasonRetry = 0
    @State private var versions: [MediaSourceInfo] = []
    @State private var matching = false
    @State private var analysisVersion: String?
    @State private var markerResult: String?
    @State private var people: [BaseItemPerson] = []
    @State private var recommendations: [Film] = []
    @State private var failed: String?
    @State private var reading = true
    @State private var firstEpisodeReady = false
    @State private var retry = 0
    @State private var episodeFocus = EpisodeFocusMemory()
    @State private var requestedEpisode: String?
    @State private var showFullPlot = false
    @State private var showVersionsSheet = false
    @State private var pendingHistoryChange: Film?
    @State private var savingMark = false
    @State private var archiveInfo: ArchiveContext?
    @State private var confirmPin = false
    @State private var selectedEra: String?
    @State private var checkedShow: String?
    @State private var canShuffleShow = false

    @FocusState private var heroFocus: HeroAction?

    private enum HeroAction: Hashable {
        case primary, shuffle
        case favorite
        case watched
        case sharePlay
    }

    private var historyQuestion: String {
        let series = movie.type == .series || movie.type == .season
        let scope = series ? "every episode" : "every title"
        return "Mark " + scope + (movie.watched ? " unwatched?" : " watched?")
    }

    private var focusedIconCaption: String? {
        switch heroFocus {
        case .favorite:
            return movie.favorite ? "Remove favorite" : "Add to Favorites"
        case .watched:
            return movie.watched ? "Mark unwatched" : "Mark watched"
        case .sharePlay:
            return room.together.joined ? "Leave SharePlay" : "Watch with SharePlay"
        default:
            return nil
        }
    }

    var movie: Film { full ?? item }

    private var eras: [String] {
        var seen = Set<String>()
        let rows = unfilteredEpisodes
        guard rows.allSatisfy({ $0.era?.isEmpty == false }) else { return [] }
        return rows.compactMap(\.era).filter { seen.insert($0).inserted }
    }

    private var activeEpisodes: [Film] {
        guard let selectedEra, eras.contains(selectedEra) else { return unfilteredEpisodes }
        return unfilteredEpisodes.filter { $0.era == selectedEra }
    }

    private var unfilteredEpisodes: [Film] {
        let local = seasons.isEmpty ? (members.first?.type == .episode ? members : []) :
            (loadedSeasonID == selectedSeasonID ? seasonEpisodes : [])
        guard seasons.isEmpty || loadedSeasonID == selectedSeasonID, room.archive.canManage,
              let info = archiveInfo, movie.type == .series || movie.type == .season else { return local }
        let sid = movie.type == .series ? movie.id : movie.seriesID ?? ""
        let season = movie.type == .season ? movie.id : selectedSeasonID
        let number = movie.type == .season ? movie.episodeIndex :
            seasons.first(where: { $0.id == season })?.episodeIndex
        return info.insertingMissingEpisodes(into: local, series: sid, season: season, number: number)
    }

    private var nextPlayableEpisode: Film? {
        let eps = activeEpisodes.filter { $0.playable && $0.canQueue }
        if let resuming = eps.first(where: { $0.position > 0 && !$0.watched }) { return resuming }
        if let unwatched = eps.first(where: { !$0.watched }) { return unwatched }
        return eps.first
    }

    // A multi-season show's main action always covers the whole show. A
    // selected season can be shuffled independently in the season picker.
    private var showToCheck: String? {
        guard room.canShuffle else { return nil }
        if movie.type == .episode { return movie.seriesID }
        guard movie.type == .series, !seasons.isEmpty, selectedEra == nil,
              loadedSeasonID == selectedSeasonID || seasonFailed != nil,
              !WatchQueue.canShuffle(activeEpisodes) || activeEpisodes.allSatisfy({ $0.seasonIndex == 0 }) else { return nil }
        return movie.id
    }

    private var showCheckKey: String? {
        showToCheck.map { "\($0)-\(room.revision)-\(room.archive.revision)-\(retry)" }
    }

    private var mediaBadges: [TheatreMediaBadge] {
        TheatreMediaSpecs.badges(for: versions.first)
    }

    private var metadataLine: String {
        var parts: [String] = []
        if movie.type == .episode, let ep = movie.episode {
            parts.append(ep)
        }
        if let year = movie.displayYear { parts.append(String(year)) }
        if let age = movie.age, !age.isEmpty { parts.append(age) }
        if movie.duration > 0 { parts.append(minutes(movie.duration)) }
        if let rating = movie.rating, !rating.isEmpty { parts.append("★ " + rating) }
        if !movie.genres.isEmpty {
            parts.append(movie.genres.prefix(2).joined(separator: " · "))
        }
        return parts.joined(separator: "   ·   ")
    }

    var body: some View {
        ZStack {
            if movie.type == .person {
                TheatreTheme.obsidian.ignoresSafeArea()
            } else {
                TheatreHeroBackdrop(film: movie, jelly: room.jelly)
            }

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 56) {
                    if movie.type == .person {
                        personHeader
                        personFilmographySection
                    } else {
                        heroStage
                        belowTheFoldSections
                    }
                }
                .padding(.horizontal, 84)
                .padding(.bottom, 96)
            }
            .scrollIndicators(.hidden)
        }
        .onPlayPauseCommand {
            if movie.playable {
                room.play(movie)
            } else if let nextEp = nextPlayableEpisode {
                room.play(nextEp)
            }
        }
        .onAppear {
            if [.movie, .series, .episode, .season].contains(movie.type) {
                room.ambience.enterTitlePage(film: movie)
            }
        }
        .task {
            await Task.yield()
            if heroFocus == nil {
                heroFocus = .primary
            }
        }
        .onChange(of: nextPlayableEpisode?.id) { old, new in
            guard !firstEpisodeReady, old == nil, new != nil else { return }
            firstEpisodeReady = true
            heroFocus = .primary
        }
        .onDisappear {
            room.ambience.leaveTitlePage(filmID: movie.id)
        }
        .task(id: matching) {
            guard matching else { return }
            room.ambience.stopThemeImmediately()
            do {
                let count = try await room.markers.compare(movie, version: analysisVersion)
                try Task.checkCancellation()
                markerResult = count == 0
                    ? "No reliable match in adjacent episodes."
                    : "Found \(count) matching segment\(count == 1 ? "" : "s"). Select during playback to skip."
            } catch {
                if !Task.isCancelled { markerResult = explain(error) }
            }
            matching = false
        }
        .onChange(of: room.preparing) { _, value in
            if value { matching = false }
        }
        .task(id: "\(retry)-\(room.revision)") {
            await loadTitleData()
        }
        .task(id: "\(selectedSeasonID ?? "")-\(seasonRetry)-\(room.revision)") {
            guard let sid = selectedSeasonID, movie.type == .series else { return }
            await loadSeasonEpisodes(seriesID: movie.id, seasonID: sid)
        }
        .task(id: "\(movie.id)-\(room.archive.canManage)-\(room.archive.revision)") {
            guard room.archive.canManage, [.movie, .series, .season, .episode].contains(movie.type) else {
                archiveInfo = nil
                return
            }
            let info = try? await room.archive.context(movie.id)
            if !Task.isCancelled { archiveInfo = info }
        }
        .onChange(of: selectedSeasonID) { _, _ in selectedEra = nil }
        .onChange(of: selectedEra) { _, _ in
            episodeFocus.id = nil
            requestedEpisode = nextPlayableEpisode?.id
        }
        .task(id: showCheckKey) {
            guard let series = showToCheck, let key = showCheckKey else { return }
            let eligible = try? await room.jelly.hasShuffleChoices(series)
            guard !Task.isCancelled, showCheckKey == key else { return }
            checkedShow = key
            canShuffleShow = eligible == true
        }
        .sheet(isPresented: $showFullPlot) {
            SynopsisSheet(film: movie, metadata: metadataLine)
        }
        .sheet(isPresented: $showVersionsSheet) {
            VersionPickerSheet(film: movie, versions: versions) { chosenID in
                showVersionsSheet = false
                room.play(movie, version: chosenID)
            }
        }
    }

    // MARK: - Above-the-Fold Cinema Hero Stage

    private var heroStage: some View {
        VStack(alignment: .leading, spacing: 24) {
            Spacer(minLength: movie.backdropID == nil ? 16 : movie.type == .series ? 100 : 172)

            // Series breadcrumb for episodes/seasons so there is never a dead end.
            if let seriesID = movie.seriesID, let seriesName = movie.series,
               movie.type == .episode || movie.type == .season
            {
                Button {
                    Task { await room.byID(seriesID) }
                } label: {
                    HStack(spacing: 10) {
                        Text(seriesName)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 18, weight: .semibold))
                    }
                }
                .buttonStyle(TheatreGlassButtonStyle(compact: true))
            }

            // Real ClearLogo or balanced editorial title via shared FilmTitle component.
            if movie.type == .episode {
                Text(movie.name)
                    .font(.system(size: 66, weight: .medium, design: .serif))
                    .foregroundStyle(Color.linen)
                    .lineLimit(2)
                    .minimumScaleFactor(0.65)
                    .frame(maxWidth: 960, alignment: .leading)
                    .shadow(color: .black.opacity(0.65), radius: 18, y: 6)
            } else {
                FilmTitle(film: movie, jelly: room.jelly, width: 640, height: 148)
                    .shadow(color: .black.opacity(0.6), radius: 18, y: 6)
            }

            if !metadataLine.isEmpty {
                Text(metadataLine)
                    .font(.system(size: 25, weight: .medium))
                    .foregroundStyle(Color.amber)
            }

            if !mediaBadges.isEmpty || versions.count > 1 {
                TheatreMediaBadgeRow(
                    badges: mediaBadges,
                    extraLabel: versions.count > 1 ? "\(versions.count) Versions" : nil
                )
            }

            if !movie.synopsis.isEmpty {
                synopsisBlock
            }

            if movie.playable, let progress = movie.progress, movie.duration > movie.position {
                HStack(spacing: 18) {
                    WatchLine(progress: progress)
                        .frame(width: 260)
                    Text("\(minutes(movie.duration - movie.position)) left")
                        .font(.system(size: 21, weight: .medium))
                        .foregroundStyle(TheatreTheme.secondaryText)
                        .monospacedDigit()
                }
                .padding(.top, 2)
            }

            if let failed {
                HStack(spacing: 18) {
                    Text(failed)
                        .font(.system(size: 24))
                        .foregroundStyle(Color.amber)
                    Button("Retry") { retry += 1 }
                        .buttonStyle(TheatreGlassButtonStyle(compact: true))
                }
            }

            heroActionBar
                .lineLimit(1).minimumScaleFactor(0.82)
                .padding(.top, 8)

            if let markerResult {
                Text(markerResult)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(Color.sea)
                    .padding(.top, 16)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(minHeight: movie.backdropID == nil ? 354 : movie.type == .series ? 570 : 724, alignment: .bottomLeading)
        .focusSection()
    }

    @ViewBuilder
    private var synopsisBlock: some View {
        let longPlot = movie.synopsis.count > 190
        if longPlot {
            Button {
                showFullPlot = true
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(movie.synopsis)
                        .font(.system(size: 27, weight: .regular))
                        .foregroundStyle(Color.linen.opacity(0.90))
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                    Text("More…")
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundStyle(Color.amber.opacity(0.88))
                }
                .frame(maxWidth: 880, alignment: .leading)
            }
            .buttonStyle(TheatreSynopsisButtonStyle())
        } else {
            Text(movie.synopsis)
                .font(.system(size: 27, weight: .regular))
                .foregroundStyle(Color.linen.opacity(0.90))
                .lineLimit(4)
                .frame(maxWidth: 880, alignment: .leading)
        }
    }

    @ViewBuilder private func iconCaption(_ action: HeroAction) -> some View {
        if heroFocus == action, let caption = focusedIconCaption {
            Text(caption)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(Color.linen.opacity(0.9))
                .fixedSize()
                .offset(y: 35)
                .accessibilityHidden(true)
        }
    }

    private func shuffleButton(_ scope: WatchQueue.Scope, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(scope.action, systemImage: "shuffle")
        }
        .buttonStyle(TheatreGlassButtonStyle())
        .focused($heroFocus, equals: .shuffle)
        .accessibilityIdentifier("episode.shuffle")
        .accessibilityHint(scope == .show ? "Play episodes from the whole show in random order." : "Play in random order.")
    }

    @ViewBuilder private var shuffleAction: some View {
        if room.canShuffle {
            if movie.type == .episode, let series = movie.seriesID {
                // Reserve its place while checking so the other buttons don't
                // jump sideways when the user is moving off Resume.
                let pending = checkedShow != showCheckKey
                if pending || canShuffleShow {
                    shuffleButton(.show) { room.shuffleShow(series, avoiding: movie.id) }
                        .disabled(pending)
                }
            } else if [.playlist, .boxSet].contains(movie.type) {
                let scope: WatchQueue.Scope = movie.type == .playlist ? .playlist : .collection
                if WatchQueue.canShuffle(members, scope: scope) {
                    shuffleButton(scope) { room.shuffle(members, scope: scope) }
                }
            } else if movie.type == .series || movie.type == .season {
                let episodes = activeEpisodes
                if let era = selectedEra, eras.contains(era) {
                    if WatchQueue.canShuffle(episodes, scope: .era(era)) {
                        shuffleButton(.era(era)) { room.shuffle(episodes, scope: .era(era)) }
                    }
                } else if !seasons.isEmpty {
                    if let key = showCheckKey {
                        if checkedShow == key && canShuffleShow {
                            shuffleButton(.show) { room.shuffleShow(movie.id) }
                        }
                    } else if WatchQueue.canShuffle(episodes) {
                        shuffleButton(.show) { room.shuffleShow(movie.id) }
                    }
                } else {
                    let scope: WatchQueue.Scope = movie.type == .season ? .season(movie.name) : .show
                    if WatchQueue.canShuffle(episodes, scope: scope) {
                        shuffleButton(scope) { room.shuffle(episodes, scope: scope) }
                    }
                }
            }
        }
    }

    private var heroActionBar: some View {
        HStack(spacing: 18) {
            if movie.playable {
                Button {
                    room.play(movie)
                } label: {
                    Label(
                        movie.position > 0 ? "Resume · \(stamp(movie.position))" : "Play",
                        systemImage: "play.fill"
                    )
                }
                .buttonStyle(TheatrePrimaryButtonStyle())
                .focused($heroFocus, equals: .primary)
                .accessibilityIdentifier("playTitle")

                if movie.type == .episode { shuffleAction }
                if movie.position > 0 {
                    Button {
                        room.play(movie, fromStart: true)
                    } label: {
                        Label("Start Over", systemImage: "backward.end.fill")
                    }
                    .buttonStyle(TheatreGlassButtonStyle())
                }

                if versions.count > 1 {
                    Button {
                        showVersionsSheet = true
                    } label: {
                        Label("Versions", systemImage: "square.stack.3d.up")
                    }
                    .buttonStyle(TheatreGlassButtonStyle())
                }
            } else if let nextEp = nextPlayableEpisode {
                Button {
                    room.play(nextEp)
                } label: {
                    let tag = nextEp.episode.map { " \($0)" } ?? ""
                    let verb = nextEp.position > 0 ? "Resume\(tag)" : "Play\(tag)"
                    Label(verb, systemImage: "play.fill")
                }
                .buttonStyle(TheatrePrimaryButtonStyle())
                .focused($heroFocus, equals: .primary)
                .accessibilityIdentifier("playTitle")

                shuffleAction
                if activeEpisodes.count > 25 {
                    Menu("Jump to episode") {
                        ForEach(Array(stride(from: 0, to: activeEpisodes.count, by: 25)), id: \.self) { start in
                            let end = min(start + 25, activeEpisodes.count)
                            let first = activeEpisodes[start]
                            let last = activeEpisodes[end - 1]
                            Button((first.episode ?? "E\(start + 1)") + " – " + (last.episode ?? "E\(end)")) {
                                requestedEpisode = first.id
                            }
                        }
                    }.buttonStyle(TheatreGlassButtonStyle())
                        .accessibilityIdentifier("episode.jumps")
                }

                if eras.count > 1 {
                    Menu(selectedEra.map { "Era · " + $0 } ?? "Browse eras") {
                        Picker("Era", selection: $selectedEra) {
                            Text("All eras").tag(nil as String?)
                            ForEach(eras, id: \.self) { era in Text(era).tag(Optional(era)) }
                        }.pickerStyle(.inline)
                    }
                    .buttonStyle(TheatreGlassButtonStyle(compact: true))
                    .accessibilityIdentifier("episode.eras")
                }
            } else if reading || loadingSeason {
                ProgressView().tint(Color.linen)
            } else {
                shuffleAction
            }

            Button {
                mark(true)
            } label: {
                Image(systemName: movie.favorite ? "heart.fill" : "heart")
            }
            .buttonStyle(TheatreIconPillStyle(active: movie.favorite, accent: .amber))
            .focused($heroFocus, equals: .favorite)
            .overlay(alignment: .bottom) { iconCaption(.favorite) }
            .accessibilityLabel(movie.favorite ? "Remove favorite" : "Favorite")

            if movie.type != .person {
                Button {
                    if [.series, .season, .boxSet, .playlist].contains(movie.type) { pendingHistoryChange = movie }
                    else { mark(false) }
                } label: {
                    Image(systemName: movie.watched ? "checkmark.circle.fill" : "checkmark.circle")
                }
                .buttonStyle(TheatreIconPillStyle(active: movie.watched, accent: .sea))
                .focused($heroFocus, equals: .watched)
                .overlay(alignment: .bottom) { iconCaption(.watched) }
                .accessibilityLabel(movie.watched ? "Mark unwatched" : "Mark watched")
                .accessibilityIdentifier("title.watched")
                .confirmationDialog(
                    historyQuestion,
                    isPresented: Binding(get: { pendingHistoryChange != nil },
                                         set: { if !$0 { pendingHistoryChange = nil } }),
                    titleVisibility: .visible,
                    presenting: pendingHistoryChange
                ) { snapshot in
                    Button(snapshot.watched ? "Mark all unwatched" : "Mark all watched", role: .destructive) {
                        guard movie.id == snapshot.id, movie.watched == snapshot.watched else { return }
                        mark(false)
                    }
                    Button("Cancel", role: .cancel) {}
                } message: { snapshot in
                    let prefix = snapshot.type == .season ? snapshot.series.map { $0 + " · " } ?? "" : ""
                    Text(prefix + snapshot.name + "\nThis changes watch history for " + room.jelly.profile.name + ".")
                }
            }

            if let info = archiveInfo, room.archive.canManage {
                cloudMenu(info)
            }

            if movie.playable && !room.restricted && !room.party.joined {
                if room.together.joined {
                    Button {
                        room.together.leave()
                    } label: {
                        Image(systemName: "shareplay.slash")
                    }
                    .buttonStyle(TheatreIconPillStyle(active: true, accent: .sea))
                    .focused($heroFocus, equals: .sharePlay)
                    .overlay(alignment: .bottomTrailing) { iconCaption(.sharePlay) }
                    .accessibilityLabel("Leave SharePlay")
                } else {
                    Button {
                        Task {
                            do {
                                try await room.together.activate(movie, server: room.jelly.profile.serverID)
                            } catch {
                                room.error = "Start a FaceTime call to use SharePlay."
                            }
                        }
                    } label: {
                        Image(systemName: "shareplay")
                    }
                    .buttonStyle(TheatreIconPillStyle())
                    .focused($heroFocus, equals: .sharePlay)
                    .overlay(alignment: .bottomTrailing) { iconCaption(.sharePlay) }
                    .accessibilityLabel("SharePlay")
                }
            }

            if movie.type == .episode && room.privateTools {
                if versions.count > 1 && !matching {
                    Menu {
                        ForEach(versions.indices, id: \.self) { index in
                            Button(versions[index].name ?? "Version \(index + 1)") {
                                analysisVersion = versions[index].id
                                matching = true
                            }
                        }
                    } label: {
                        Label("Detect Intro", systemImage: "waveform.badge.magnifyingglass")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(TheatreIconPillStyle())
                    .accessibilityLabel("Detect Intro")
                } else {
                    Button {
                        analysisVersion = nil
                        matching.toggle()
                    } label: {
                        HStack(spacing: 10) {
                            if matching {
                                ProgressView().scaleEffect(0.75)
                                Text("Cancel Scan")
                            } else {
                                Image(systemName: "waveform.badge.magnifyingglass")
                                Text("Detect Intro")
                            }
                        }
                    }
                    .buttonStyle(TheatreGlassButtonStyle(selected: matching, compact: true))
                }
            }
        }
    }

    private func cloudMenu(_ info: ArchiveContext) -> some View {
        let series = info.kind == "series"
        let action = info.pinned ? (series ? "Unpin show" : "Unpin movie") : (series ? "Pin show" : "Pin movie")
        return Menu {
            Button(action + "…") { confirmPin = true }
            Button("Move to cloud…") { room.path.append(CloudRoute.move(.title(movie.id))) }
            if !info.episodes.isEmpty {
                Button("Archived episodes") {
                    let ids = Set(info.episodes.map(\.archive))
                    if ids.count == 1, let id = ids.first { room.path.append(CloudRoute.detail(id)) }
                    else { room.path.append(CloudRoute.filtered(info.title)) }
                }
            }
        } label: {
            Label(info.pinned ? "Pinned" : "Cloud", systemImage: info.pinned ? "pin.fill" : "icloud")
        }
        .buttonStyle(TheatreGlassButtonStyle(compact: true))
        .accessibilityIdentifier("title.cloud")
        .confirmationDialog(action + " · " + info.title + "?", isPresented: $confirmPin, titleVisibility: .visible) {
            Button("Cancel", role: .cancel) {}
            Button(action, role: info.pinned ? .destructive : nil) {
                Task {
                    do {
                        try await room.archive.configure(target: .title(movie.id), enabled: !info.pinned)
                        archiveInfo = try await room.archive.context(movie.id)
                    } catch { room.error = explain(error) }
                }
            }
        } message: {
            let scope = series ? "This applies to the whole show, including future episodes." : "This applies to everyone on this server."
            Text((info.pinned ? "Watched titles can be archived automatically. " : "Keep this title out of automatic archiving. ") + scope)
        }
    }

    // MARK: - Below-the-Fold Visual Rails

    @ViewBuilder
    private var belowTheFoldSections: some View {
        // 1. Episodes / Seasons / Collection items
        if !movie.playable {
            if !seasons.isEmpty || !activeEpisodes.isEmpty {
                episodesSection
            } else if !members.isEmpty {
                collectionItemsSection
            } else if !reading {
                Text("No episodes or titles available.")
                    .font(.system(size: 26))
                    .foregroundStyle(TheatreTheme.mutedText)
            }
        }

        // 2. Cast & Crew visual portrait rail
        if !people.isEmpty {
            VStack(alignment: .leading, spacing: 26) {
                TheatreSectionHeader(title: "Cast & Crew")
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 34) {
                        ForEach(0 ..< min(people.count, 18), id: \.self) { index in
                            let person = people[index]
                            if let id = person.id {
                                TheatrePersonCard(person: person, jelly: room.jelly) {
                                    Task { await room.byID(id) }
                                }
                            }
                        }
                    }
                    .padding(.vertical, 16)
                }
                .scrollClipDisabled()
                .scrollIndicators(.hidden)
                .focusSection()
            }
        }

        // 3. More Like This visual poster rail
        if !recommendations.isEmpty {
            VStack(alignment: .leading, spacing: 26) {
                TheatreSectionHeader(title: "More Like This")
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 34) {
                        ForEach(recommendations) { rec in
                            VStack(alignment: .leading, spacing: 12) {
                                Button {
                                    room.open(rec)
                                } label: {
                                    PosterTile(film: rec, jelly: room.jelly, width: 236)
                                }
                                .buttonStyle(ArtFocus())
                                .accessibilityIdentifier("film." + rec.id)
                                .onPlayPauseCommand { room.play(rec) }

                                Text(rec.title)
                                    .font(.system(size: 23, weight: .medium))
                                    .foregroundStyle(Color.linen.opacity(0.88))
                                    .lineLimit(1)
                                    .frame(width: 236, alignment: .leading)
                            }
                        }
                    }
                    .padding(.vertical, 16)
                }
                .scrollClipDisabled()
                .scrollIndicators(.hidden)
                .focusSection()
            }
        }

        // 4. Restrained Technical Dossier footer (for playable items with media streams)
        if movie.playable, let source = versions.first {
            technicalDossier(for: source)
        }
    }

    private var episodeCount: String? {
        let rows = activeEpisodes
        let archived = rows.filter { $0.cloud != nil }.count
        if archived > 0 { return "\(rows.count) · \(archived) archived" }
        return rows.isEmpty ? nil : String(rows.count)
    }

    private var episodesSection: some View {
        VStack(alignment: .leading, spacing: 26) {
            TheatreSectionHeader(
                title: "Episodes",
                detail: episodeCount
            )

            if seasons.count > 1 {
                HStack(spacing: 24) {
                    // Decide from the season list alone. The shuffle action can
                    // disappear while episodes load without replacing the picker.
                    if seasons.count <= 5 && seasons.allSatisfy({ $0.name.count <= 12 }) {
                        HStack(spacing: 14) {
                            ForEach(seasons) { season in
                                Button(season.name) { selectedSeasonID = season.id }
                                    .buttonStyle(TheatreGlassButtonStyle(selected: selectedSeasonID == season.id, compact: true))
                                    .accessibilityIdentifier("season." + season.id)
                            }
                        }
                        .lineLimit(1).minimumScaleFactor(0.85)
                    } else {
                        Menu {
                            Picker("Season", selection: $selectedSeasonID) {
                                ForEach(seasons) { season in Text(season.name).tag(Optional(season.id)) }
                            }.pickerStyle(.inline)
                        } label: {
                            Label(seasons.first { $0.id == selectedSeasonID }?.name ?? "Seasons",
                                  systemImage: "chevron.up.chevron.down").lineLimit(1)
                        }
                        .buttonStyle(TheatreGlassButtonStyle(compact: true))
                        .accessibilityIdentifier("season.picker")
                        .frame(maxWidth: 480, alignment: .leading)
                    }
                    if room.canShuffle, selectedEra == nil,
                       let season = seasons.first(where: { $0.id == selectedSeasonID }),
                       WatchQueue.canShuffle(activeEpisodes, scope: .season(season.name)) {
                        Button {
                            room.shuffle(activeEpisodes, scope: .season(season.name))
                        } label: {
                            Label(season.name.count <= 18 ? "Shuffle " + season.name : "Shuffle season", systemImage: "shuffle")
                                .lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .buttonStyle(TheatreGlassButtonStyle(compact: true))
                        .accessibilityLabel("Shuffle " + season.name)
                        .accessibilityIdentifier("season.shuffle")
                        .layoutPriority(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 8)
                .focusSection()
            }

            if loadingSeason && activeEpisodes.isEmpty {
                HStack(spacing: 16) {
                    ProgressView().tint(Color.linen)
                    Text("Loading episodes…")
                        .font(.system(size: 24))
                        .foregroundStyle(TheatreTheme.secondaryText)
                }
                .padding(.vertical, 40)
            } else if let seasonFailed, activeEpisodes.isEmpty {
                HStack(spacing: 20) {
                    Text(seasonFailed)
                        .font(.system(size: 24))
                        .foregroundStyle(Color.amber)
                    Button("Retry season") { seasonRetry += 1 }
                        .buttonStyle(TheatreGlassButtonStyle(compact: true))
                }
                .padding(.vertical, 28)
            } else if activeEpisodes.isEmpty {
                Text("No episodes available in this season.")
                    .font(.system(size: 24))
                    .foregroundStyle(TheatreTheme.mutedText)
                    .padding(.vertical, 24)
            } else if activeEpisodes.count > 20 {
                EpisodeList(
                    rows: activeEpisodes,
                    room: room,
                    memory: episodeFocus,
                    initialEpisodeID: nextPlayableEpisode?.id,
                    request: $requestedEpisode
                )
                .frame(height: 740)
            } else {
                // Crisp 16:9 horizontal episode still cards for standard seasons.
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 34) {
                        ForEach(activeEpisodes) { episode in
                            TheatreEpisodeCard(
                                episode: episode,
                                jelly: room.jelly,
                                width: 440,
                                onSelect: { room.open(episode) },
                                onPlay: { room.play(episode) }
                            )
                        }
                    }
                    .padding(.vertical, 16)
                }
                .scrollClipDisabled()
                .scrollIndicators(.hidden)
                .focusSection()
            }
        }
    }

    private var collectionItemsSection: some View {
        let columns = Array(repeating: GridItem(.fixed(250), spacing: 34), count: 6)
        return VStack(alignment: .leading, spacing: 26) {
            TheatreSectionHeader(
                title: movie.type == .playlist ? "Playlist" : "Titles",
                detail: "\(members.count) title\(members.count == 1 ? "" : "s")"
            )
            LazyVGrid(columns: columns, alignment: .leading, spacing: 42) {
                ForEach(members) { child in
                    VStack(alignment: .leading, spacing: 12) {
                        Button {
                            room.open(child)
                        } label: {
                            PosterTile(film: child, jelly: room.jelly, width: 250)
                        }
                        .buttonStyle(ArtFocus())
                        .accessibilityIdentifier("film." + child.id)
                        .onPlayPauseCommand { room.play(child) }

                        Text(child.title)
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(Color.linen.opacity(0.88))
                            .lineLimit(1)
                            .frame(width: 250, alignment: .leading)
                    }
                }
            }
            .focusSection()
        }
    }

    // MARK: - Person Filmography Layout (Zero Dead Ends)

    private var personHeader: some View {
        HStack(alignment: .center, spacing: 52) {
            ZStack {
                Circle().fill(TheatreTheme.surface)
                FoyerImage(id: movie.id, type: "Primary", width: 420, jelly: room.jelly)
                    .frame(width: 220, height: 220)
            }
            .frame(width: 220, height: 220)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(Color.amber.opacity(0.35), lineWidth: 2))

            VStack(alignment: .leading, spacing: 18) {
                Text(movie.name)
                    .font(.system(size: 64, weight: .medium, design: .serif))
                    .foregroundStyle(Color.linen)
                if !movie.synopsis.isEmpty {
                    Text(movie.synopsis)
                        .font(.system(size: 25))
                        .foregroundStyle(TheatreTheme.secondaryText)
                        .lineLimit(4)
                        .frame(maxWidth: 1100, alignment: .leading)
                }
                Button {
                    mark(true)
                } label: {
                    Label(movie.favorite ? "Favorited" : "Favorite", systemImage: movie.favorite ? "heart.fill" : "heart")
                }
                .buttonStyle(TheatreGlassButtonStyle(selected: movie.favorite, compact: true))
            }
            Spacer()
        }
        .padding(.top, 70)
    }

    private var personFilmographySection: some View {
        let columns = Array(repeating: GridItem(.fixed(250), spacing: 34), count: 6)
        return VStack(alignment: .leading, spacing: 26) {
            TheatreSectionHeader(
                title: "In Your Library",
                detail: members.isEmpty ? nil : "\(members.count) title\(members.count == 1 ? "" : "s")"
            )
            if reading && members.isEmpty {
                ProgressView().tint(Color.linen)
            } else if members.isEmpty {
                Text("No matching films or series found in this library.")
                    .font(.system(size: 25))
                    .foregroundStyle(TheatreTheme.mutedText)
            } else {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 42) {
                    ForEach(members) { title in
                        VStack(alignment: .leading, spacing: 12) {
                            Button {
                                room.open(title)
                            } label: {
                                PosterTile(film: title, jelly: room.jelly, width: 250)
                            }
                            .buttonStyle(ArtFocus())
                            .accessibilityIdentifier("film." + title.id)
                            .onPlayPauseCommand { room.play(title) }

                            Text(title.title)
                                .font(.system(size: 22, weight: .medium))
                                .foregroundStyle(Color.linen.opacity(0.88))
                                .lineLimit(1)
                                .frame(width: 250, alignment: .leading)
                            if let year = title.year {
                                Text(String(year))
                                    .font(.system(size: 19))
                                    .foregroundStyle(TheatreTheme.mutedText)
                            }
                        }
                    }
                }
                .focusSection()
            }
        }
    }

    // MARK: - Quiet Technical Dossier Footer

    private func technicalDossier(for source: MediaSourceInfo) -> some View {
        let streams = source.mediaStreams ?? []
        let video = streams.first { $0.type == .video }
        let audios = streams.filter { $0.type == .audio }
        let subs = streams.filter { $0.type == .subtitle }

        let videoSummary = [
            video?.width.flatMap { w in video?.height.map { "\(w)×\($0)" } },
            video?.codec?.uppercased(),
            TheatreMediaSpecs.formattedBitrate(source.bitrate),
            source.container?.uppercased(),
            TheatreMediaSpecs.formattedSize(source.size),
        ].compactMap { $0 }.joined(separator: "  ·  ")

        let audioLanguages = Array(Set(audios.map { languageName($0.language) })).sorted()
        let subLanguages = Array(Set(subs.map { languageName($0.language) })).sorted()

        return VStack(alignment: .leading, spacing: 20) {
            Rectangle().fill(TheatreTheme.hairline).frame(height: 1)

            HStack(alignment: .top, spacing: 64) {
                if !videoSummary.isEmpty {
                    dossierColumn(title: "Media", value: videoSummary)
                }
                if !audioLanguages.isEmpty {
                    dossierColumn(title: "Audio (\(audios.count))", value: audioLanguages.prefix(6).joined(separator: ", "))
                }
                if !subLanguages.isEmpty {
                    dossierColumn(title: "Subtitles (\(subs.count))", value: subLanguages.prefix(8).joined(separator: ", "))
                }
            }
        }
        .padding(.top, 16)
    }

    private func dossierColumn(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.system(size: 17, weight: .bold))
                .tracking(1.1)
                .foregroundStyle(TheatreTheme.mutedText)
            Text(value)
                .font(.system(size: 22))
                .foregroundStyle(TheatreTheme.secondaryText)
                .lineLimit(2)
        }
        .frame(maxWidth: 520, alignment: .leading)
    }

    // MARK: - Data Loading

    private func loadTitleData() async {
        reading = true
        failed = nil
        do {
            let dto = try await room.jelly.full(item.id)
            try Task.checkCancellation()
            fullDTO = dto
            full = Film(dto)
            versions = dto.mediaSources ?? []
            people = (dto.people ?? []).filter { $0.id != nil && $0.name != nil }

            let current = full ?? item
            if !current.playable {
                let kids = try await room.jelly.children(current)
                try Task.checkCancellation()
                members = kids
                if current.type == .series, kids.first?.type == .season {
                    seasons = kids
                    if selectedSeasonID == nil || !kids.contains(where: { $0.id == selectedSeasonID }) {
                        let preferred = kids.first(where: { !$0.watched }) ?? kids.first
                        selectedSeasonID = preferred?.id
                    }
                } else {
                    seasons = []
                    seasonEpisodes = []
                }
            }

            if current.type == .movie || current.type == .series {
                recommendations = (try? await room.jelly.similar(current.id)) ?? []
            }
        } catch {
            if !Task.isCancelled { failed = explain(error) }
        }
        reading = false
    }

    private func loadSeasonEpisodes(seriesID: String, seasonID: String) async {
        loadingSeason = true
        seasonFailed = nil
        defer { if !Task.isCancelled { loadingSeason = false } }
        do {
            let eps = try await room.jelly.episodes(seriesID, season: seasonID)
            guard !Task.isCancelled, selectedSeasonID == seasonID else { return }
            loadedSeasonID = seasonID
            seasonEpisodes = eps
            seasonFailed = nil
        } catch {
            if !Task.isCancelled, selectedSeasonID == seasonID {
                seasonEpisodes = []
                seasonFailed = explain(error)
            }
        }
    }

    private func mark(_ favorite: Bool) {
        guard !savingMark else { return }
        savingMark = true
        let target = movie
        Task {
            defer { savingMark = false }
            do {
                full = try await room.jelly.mark(target, favorite: favorite)
                room.revision += 1
            } catch {
                room.error = explain(error)
            }
        }
    }
}

// MARK: - Clean Full-Plot Reader Sheet

private struct SynopsisSheet: View {
    let film: Film
    let metadata: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            TheatreTheme.obsidian.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 28) {
                Text(film.title)
                    .font(.system(size: 56, weight: .medium, design: .serif))
                    .foregroundStyle(Color.linen)
                if !metadata.isEmpty {
                    Text(metadata)
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(Color.amber)
                }
                ScrollView {
                    Text(film.synopsis)
                        .font(.system(size: 31, weight: .regular))
                        .lineSpacing(8)
                        .foregroundStyle(Color.linen.opacity(0.92))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Button("Done") { dismiss() }
                    .buttonStyle(TheatrePrimaryButtonStyle())
            }
            .padding(84)
            .frame(maxWidth: 1320)
        }
    }
}

// MARK: - Cinema Version Picker Sheet

private struct VersionPickerSheet: View {
    let film: Film
    let versions: [MediaSourceInfo]
    let onSelect: (String?) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            TheatreTheme.obsidian.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 30) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Choose a version")
                        .font(.system(size: 50, weight: .medium, design: .serif))
                        .foregroundStyle(Color.linen)
                    Text(film.title)
                        .font(.system(size: 25))
                        .foregroundStyle(Color.amber)
                }

                ScrollView {
                    VStack(spacing: 18) {
                        ForEach(versions.indices, id: \.self) { index in
                            let source = versions[index]
                            let badges = TheatreMediaSpecs.badges(for: source)
                            let detail = [
                                source.container?.uppercased(),
                                TheatreMediaSpecs.formattedSize(source.size),
                                TheatreMediaSpecs.formattedBitrate(source.bitrate),
                            ].compactMap { $0 }.joined(separator: "  ·  ")

                            Button {
                                onSelect(source.id)
                            } label: {
                                HStack(spacing: 24) {
                                    VStack(alignment: .leading, spacing: 10) {
                                        Text(source.name ?? "Version \(index + 1)")
                                            .font(.system(size: 28, weight: .semibold))
                                            .lineLimit(1)
                                        if !detail.isEmpty {
                                            Text(detail)
                                                .font(.system(size: 22))
                                                .opacity(0.76)
                                        }
                                    }
                                    Spacer()
                                    if !badges.isEmpty {
                                        TheatreMediaBadgeRow(badges: badges)
                                    }
                                }
                            }
                            .buttonStyle(TheatreRowButtonStyle())
                        }
                    }
                    .padding(.vertical, 8)
                }

                Button("Cancel") { dismiss() }
                    .buttonStyle(TheatreGlassButtonStyle())
            }
            .padding(84)
            .frame(maxWidth: 1420)
        }
    }
}
