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
    @ObservationIgnored var firstVisibleRow = 0
    var shelf: Shelf = .movies
    var snapshots: [Shelf:[Film]] = [:]
    var revision = -1
    var current: Film? { lineup.films.first { $0.id == selectedID } ?? lineup.films.first }
}

struct Tonight: View {
    @Environment(Room.self) private var room
    @Environment(\.sectionStep) private var step
    @State private var failure: String?
    @State private var refresh = 0
    @State private var fetching = false
    let enter: Int
    private var home: HomeSelection { room.home }

    var body: some View {
        HStack(spacing: 0) {
            if !home.lineup.films.isEmpty {
                TonightFocusInfo(failure: failure)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(.bottom, 68)
                TonightQueue(enter: enter)
            } else if let failure {
                ContentUnavailableView {
                    Label("Couldn’t load Tonight", systemImage: "wifi.exclamationmark")
                } description: { Text(failure) } actions: {
                    Button("Try again") { refresh += 1 }.buttonStyle(TheatreGlassButtonStyle())
                }
            } else if fetching || home.revision < 0 {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("No titles yet", systemImage: "film")
                } description: { Text("Movies and shows you add to Jellyfin will appear here.") } actions: {
                    Button("Find a title") { step(1) }.buttonStyle(TheatreGlassButtonStyle())
                }
            }
        }
        .task(id: "\(room.revision)-\(refresh)") { await reload() }
    }

    private struct TonightFocusInfo: View {
        @Environment(Room.self) var room
        var failure: String?
        var body: some View {
            if let film = room.home.current {
                hero(film)
            }
        }

        private func hero(_ film: Film) -> some View {
            VStack(alignment: .leading, spacing: 22) {
                if let label = room.home.lineup.labels[film.id] {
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


/// A focus change updates only the preview and the two rows whose focus changed.
/// Navigation, presenting the player and listening for remote sessions stay independent.
struct TonightBackdrop: View {
    @Environment(Room.self) private var room
    var body: some View {
        Backdrop(item: room.home.current, jelly: room.jelly)
            .overlay {
                LinearGradient(stops: [
                    .init(color: .clear, location: 0.53),
                    .init(color: .black.opacity(0.13), location: 0.63),
                    .init(color: .black.opacity(0.62), location: 1)
                ], startPoint: .leading, endPoint: .trailing).ignoresSafeArea()
            }.allowsHitTesting(false)
    }
}

/// Preserve tvOS velocity and only adjust the stopping point to a complete row.
struct RowStops: ScrollTargetBehavior {
    let pitch: CGFloat
    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        guard pitch > 0 else { return }
        let last = max(0, context.contentSize.height - context.containerSize.height)
        let y = (target.rect.origin.y / pitch).rounded() * pitch
        target.rect.origin.y = min(last, max(0, y))
    }
}

private struct TonightQueue: View {
    @Environment(Room.self) var room
    @Environment(\.sectionStep) var step
    @FocusState private var cursor: String?
    @State private var position = ScrollPosition(edge: .top)
    let enter: Int

    private func reveal(_ id: String, pitch: CGFloat) {
        let home = room.home
        guard let index = home.lineup.films.firstIndex(where: { $0.id == id }) else { return }
        // Six rows fit. Centering one would cut a row in half at both edges.
        let previous = home.firstVisibleRow
        let first = (previous..<(previous + 6)).contains(index) ? previous : index - 2
        let limited = min(max(0, first), max(0, home.lineup.films.count - 6))
        position.scrollTo(y: CGFloat(limited) * pitch)
    }

    var body: some View {
        let home = room.home
        GeometryReader { bounds in
            let row = floor((bounds.size.height - 2 * 15 - 5 * 12) / 6)
            let pitch = row + 12
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(home.lineup.films) { film in
                        Button { room.open(film) } label: {
                            QueueLine(film: film, height: row)
                        }
                        .buttonStyle(QueueStyle())
                        .focused($cursor, equals: film.id)
                        .accessibilityIdentifier("film." + film.id)
                        .accessibilityLabel([film.title, film.episode, film.displayYear.map(String.init)].compactMap { $0 }.joined(separator: ", "))
                        .accessibilityHint(film.playable ? "Select for details. Play Pause starts playback." : "Select for episodes.")
                        .onPlayPauseCommand { room.play(film) }
                        .onMoveCommand { heading in
                            if heading == .right { step(1) }
                            if heading == .up && film.id == home.lineup.films.first?.id { step(0) }
                        }
                        .id(film.id)
                    }
                }.padding(15)
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(RowStops(pitch: pitch))
            .scrollPosition($position)
            .onScrollGeometryChange(for: Int.self) { geometry in
                Int((geometry.contentOffset.y / max(1, pitch)).rounded())
            } action: { _, first in
                // The new scroll view reports zero before restoring its content.
                // Only a viewer moving through the queue should replace this value.
                if cursor != nil { home.firstVisibleRow = max(0, first) }
            }
            .focusSection()
            .onAppear { if let id = home.selectedID { reveal(id, pitch: pitch) } }
            .onChange(of: enter) { _, _ in
                guard let id = home.current?.id else { return }
                reveal(id, pitch: pitch)
                cursor = id
            }
            .onChange(of: cursor) { previous, id in
                guard let id else { return }
                // tvOS may enter through the nearest visible row, even when
                // the viewer left this section on a different title.
                if previous == nil, let saved = home.selectedID, id != saved,
                   home.lineup.films.contains(where: { $0.id == saved }) {
                    cursor = saved
                    return
                }
                home.selectedID = id
            }
            .task(id: home.revision) {
                // When a movie moves to Continue Watching its old cell can disappear.
                guard room.playing == nil, home.revision == room.revision,
                      let previous = home.returnToID else { return }
                defer { home.returnToID = nil }
                guard let id = home.lineup.films.first(where: { $0.id == previous })?.id
                        ?? home.lineup.films.first?.id else { return }
                home.selectedID = id
                reveal(id, pitch: pitch)
                await Task.yield()
                guard !Task.isCancelled, room.playing == nil, room.path.isEmpty else { return }
                cursor = id
            }
        }.frame(width: 570).clipped()
    }
}

private struct QueueLine: View {
    @Environment(Room.self) var room
    let film: Film
    let height: CGFloat

    private var detail: String {
        if film.progress != nil {
            return [film.episode, minutes(film.duration - film.position) + " left"].compactMap { $0 }.joined(separator: "   ·   ")
        }
        if let episode = film.episode { return episode + "   " + film.name }
        let kind = film.type == .series ? "Series" : film.duration > 0 ? minutes(film.duration) : "Movie"
        return [film.displayYear.map(String.init), kind].compactMap { $0 }.joined(separator: "   ·   ")
    }

    var body: some View {
        let type = film.stillID != nil ? "Primary" : film.backdropID != nil ? "Backdrop" : film.thumbID != nil ? "Thumb" : "Primary"
        let id = film.stillID ?? film.backdropID ?? film.thumbID ?? film.posterID
        HStack(spacing: 21) {
            ZStack(alignment: .bottomLeading) {
                TheatreTheme.elevated
                Image(systemName: film.type == .series ? "tv" : "film")
                    .font(.system(size: 32, weight: .medium))
                    .foregroundStyle(Color.linen.opacity(0.8))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                FoyerImage(id: id, type: type, width: 350, jelly: room.jelly,
                           tag: film.artTags[film.stillID == nil ? type : "Still"])
                if let progress = film.progress {
                    WatchLine(progress: progress)
                        .padding(9)
                        .background(LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom))
                }
            }.frame(width: 151, height: 85).clipShape(RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 7) {
                Text(film.title).font(.system(size: 28, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.9)
                Text(detail).font(.system(size: 23, weight: .medium)).lineLimit(1).opacity(0.78)
            }
            Spacer(minLength: 0)
            if film.watched { Image(systemName: "checkmark.circle.fill").font(.system(size: 23)) }
        }
        .padding(.leading, 14).padding(.trailing, 22)
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
        .contentShape(Rectangle())
    }
}

private struct QueueStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Face(content: configuration.label, pressed: configuration.isPressed)
    }

    private struct Face<Content: View>: View {
        @Environment(\.isFocused) var focused
        @Environment(\.accessibilityReduceMotion) var reduceMotion
        let content: Content
        let pressed: Bool
        var body: some View {
            content.foregroundStyle(focused ? TheatreTheme.obsidian : .white)
                .background(focused ? Color.linen : TheatreTheme.obsidian.opacity(0.71), in: RoundedRectangle(cornerRadius: 20))
                .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(.white.opacity(focused ? 1 : 0.13), lineWidth: 1))
                .scaleEffect(reduceMotion ? 1 : pressed ? 0.98 : focused ? 1.02 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: focused)
        }
    }
}
