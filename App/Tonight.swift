import SwiftUI

extension EnvironmentValues {
    @Entry var sectionStep = SectionStep()
    @Entry var sectionEntry = 0
}

struct SectionStep: Sendable {
    var perform: @MainActor @Sendable (Int) -> Void = { _ in }
    @MainActor func callAsFunction(_ offset: Int) { perform(offset) }
}

struct TopTab: ButtonStyle {
    let active: Bool
    func makeBody(configuration: Configuration) -> some View {
        Face(content: configuration.label, pressed: configuration.isPressed, active: active)
    }
    private struct Face<Content: View>: View {
        @Environment(\.isFocused) var focused
        @Environment(\.accessibilityReduceMotion) var reduceMotion
        let content: Content
        let pressed, active: Bool
        var body: some View {
            content.font(.system(size: 28, weight: active || focused ? .semibold : .medium))
                .foregroundStyle(focused ? TheatreTheme.obsidian : active ? Color.linen : .white.opacity(0.78))
                .padding(.horizontal, 28).frame(height: 60)
                .background(focused ? Color.linen : active ? .white.opacity(0.16) : .clear, in: Capsule())
                .scaleEffect(reduceMotion ? 1 : (pressed ? 0.96 : focused ? 1.03 : 1))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: focused)
        }
    }
}

@Observable @MainActor final class HomeSelection {
    var lineup = TonightLineup()
    var selectedID: String?
    var returnToID: String?
    var shelf: Shelf = .movies
    var snapshots: [Shelf:[Film]] = [:]
    var revision = -1
    var current: Film? { lineup.films.first { $0.id == selectedID } ?? lineup.films.first }
}

struct Tonight: View {
    @Environment(Room.self) private var room
    @Environment(\.sectionStep) private var step
    @FocusState private var cursor: String?
    @State private var failure: String?
    @State private var refresh = 0
    @State private var fetching = false
    let enter: Int
    private var home: HomeSelection { room.home }

    var body: some View {
        HStack(spacing: 0) {
            if let film = home.current {
                hero(film)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(.bottom, 68)
                reel
            } else if let failure {
                ContentUnavailableView {
                    Label("Couldn’t load Tonight", systemImage: "wifi.exclamationmark")
                } description: { Text(failure) } actions: {
                    Button("Try again") { refresh += 1 }.buttonStyle(FoyerButton())
                }
            } else if fetching || home.revision < 0 {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("No titles yet", systemImage: "film")
                } description: { Text("Movies and shows you add to Jellyfin will appear here.") } actions: {
                    Button("Find a title") { step(1) }.buttonStyle(FoyerButton())
                }
            }
        }
        .task(id: "\(room.revision)-\(refresh)") { await reload() }
        .onChange(of: enter) { _, _ in cursor = home.current?.id }
        .onChange(of: cursor) { _, id in if let id { home.selectedID = id } }
    }

    private func hero(_ film: Film) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            if let label = home.lineup.labels[film.id] {
                Text(label).font(.system(size: 27, weight: .semibold)).foregroundStyle(Color.amber)
            }
            FilmTitle(film: film, jelly: room.jelly, width: 775, height: 172)
            HStack(spacing: 24) {
                if !film.metadata.isEmpty { Text(film.metadata).lineLimit(1) }
                if let score = film.rating {
                    Label(score, systemImage: "star.fill").labelStyle(.titleAndIcon)
                }
            }.font(.system(size: 27, weight: .medium)).foregroundStyle(Color.linen.opacity(0.91))
            if let episode = film.episode {
                Text(episode + "   " + film.name).font(.system(size: 36, weight: .semibold)).lineLimit(1)
            }
            if !film.synopsis.isEmpty {
                Text(film.synopsis).lineLimit(3).lineSpacing(5)
                    .font(.system(size: 31)).foregroundStyle(.white.opacity(0.89))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 820, alignment: .leading)
            }
            if film.progress != nil {
                HStack(spacing: 22) {
                    WatchLine(progress: film.progress ?? 0).frame(width: 350)
                    Text(minutes(film.duration - film.position) + " left").monospacedDigit()
                }.font(.system(size: 25, weight: .medium))
            }
            HStack(spacing: 32) {
                if film.playable {
                    Label(film.progress == nil ? "Play" : "Resume", systemImage: "playpause.circle")
                }
                Label(film.type == .series ? "Episodes" : "Details", systemImage: "circle.inset.filled")
            }.font(.system(size: 27, weight: .medium)).foregroundStyle(Color.linen).padding(.top, 12)
            if let failure { Text(failure).font(.caption) }
        }.frame(width: 840, alignment: .leading).shadow(color: .black.opacity(0.42), radius: 5, y: 1)
    }

    private var reel: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 27) {
                    ForEach(home.lineup.films) { film in
                        Button { room.open(film) } label: {
                            ReelFrame(film: film)
                        }
                        .buttonStyle(ArtFocus())
                        .focused($cursor, equals: film.id)
                        .accessibilityIdentifier("film." + film.id)
                        .accessibilityLabel([film.title, film.episode].compactMap { $0 }.joined(separator: ", "))
                        .accessibilityHint(film.playable ? "Select for details. Play Pause starts playback." : "Select for episodes.")
                        .onPlayPauseCommand { room.play(film) }
                        .onMoveCommand { heading in
                            if heading == .right { step(1) }
                            if heading == .up && film.id == home.lineup.films.first?.id { step(0) }
                        }
                        .id(film.id)
                    }
                }.padding(.horizontal, 22).padding(.vertical, 22)
            }
            .scrollIndicators(.hidden)
            .frame(width: 434)
            .mask(LinearGradient(stops: [
                .init(color: .black, location: 0.88), .init(color: .clear, location: 1)
            ], startPoint: .top, endPoint: .bottom))
            .focusSection()
            .onAppear { if let id = home.selectedID { reader.scrollTo(id, anchor: .center) } }
            .task(id: home.revision) {
                // Starting a movie for the first time moves it from New Movies into
                // Continue Watching. Its old cell may no longer be on screen.
                guard room.playing == nil, home.revision == room.revision,
                      let previous = home.returnToID else { return }
                defer { home.returnToID = nil }
                guard let id = home.lineup.films.first(where: { $0.id == previous })?.id
                        ?? home.lineup.films.first?.id else { return }
                home.selectedID = id
                reader.scrollTo(id, anchor: .center)
                await Task.yield()
                guard !Task.isCancelled, room.playing == nil, room.path.isEmpty else { return }
                cursor = id
            }
        }
    }

    private func reload() async {
        guard room.revision != home.revision || refresh > 0 else { return }
        let revision = room.revision
        failure = nil
        fetching = true
        defer { fetching = false }
        do {
            var lineup = try await room.jelly.lineup()
            try Task.checkCancellation()
            home.lineup = lineup
            home.revision = revision
            room.ambience.updateCatalog(lineup.films)
            guard !room.restricted else { return }
            if room.privateTools, !Task.isCancelled,
               let state = try? await room.jelly.fileList.jobs() {
                let ids = state.jobs.compactMap { $0.stream?.watch?.id }
                if !ids.isEmpty, let early = try? await room.jelly.arrivals(ids), !Task.isCancelled {
                    lineup.add("Ready while downloading", early)
                    home.lineup = lineup
                }
            }
            if !Task.isCancelled { await TopShelf.update(lineup.films, jelly: room.jelly) }
        } catch { if !Task.isCancelled { failure = explain(error) } }
    }
}

private struct ReelFrame: View {
    @Environment(Room.self) var room
    let film: Film

    var body: some View {
        let type = film.stillID != nil ? "Primary" : film.backdropID != nil ? "Backdrop" : film.thumbID != nil ? "Thumb" : "Primary"
        let id = film.stillID ?? film.backdropID ?? film.thumbID ?? film.posterID
        ZStack(alignment: .bottomLeading) {
            TheatreTheme.elevated
            FoyerImage(id: id, type: type, width: 600, jelly: room.jelly,
                       tag: film.artTags[film.stillID == nil ? type : "Still"])
            LinearGradient(stops: [.init(color: .clear, location: 0.28),
                                   .init(color: .black.opacity(0.86), location: 1)], startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 10) {
                if let episode = film.episode {
                    Text(episode).font(.system(size: 22, weight: .medium)).foregroundStyle(Color.amber)
                }
                Text(film.title).lineLimit(2).font(.system(size: 27, weight: .semibold)).foregroundStyle(.white)
                if let progress = film.progress { WatchLine(progress: progress) }
            }.padding(.horizontal, 20).padding(.bottom, 18)
        }.frame(width: 386, height: 205)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

    }
}
