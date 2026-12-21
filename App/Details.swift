import SwiftUI
import JellyfinAPI

struct TitlePage: View {
    @Environment(Room.self) var room
    let item: Film
    @State private var full: Film?
    @State private var members: [Film] = []
    @State private var versions: [MediaSourceInfo] = []
    @State private var matching = false
    @State private var analysisVersion: String?
    @State private var markerResult: String?
    @State private var people: [BaseItemPerson] = []
    @State private var recommendations: [Film] = []
    @State private var failed: String?
    @State private var reading = true
    @State private var retry = 0
    @State private var focused: String?
    @State private var requestedEpisode: String?
    var movie: Film { full ?? item }
    var mediaLabel: String {
        guard let source = versions.first else { return "" }
        let streams = source.mediaStreams ?? []
        let video = streams.first { $0.type == .video }
        let audio = streams.first { $0.type == .audio }
        let summary: [String?] = [
            video?.height.map { String($0) + "p" }, video?.codec?.uppercased(),
            video?.videoRange == .hdr ? "HDR" : nil,
            audio?.codec?.uppercased(),audio?.channels.map { String($0) + " ch" }
        ]
        return summary.compactMap { $0 }.joined(separator:"   ·   ")
    }
    var body: some View {
        ZStack {
            Backdrop(item: movie, jelly: room.jelly)
            HStack(alignment: .center, spacing: 90) {
                VStack(alignment: .leading, spacing: 25) {
                    Text(movie.title).font(.system(size: 78, design: .serif)).lineLimit(3).minimumScaleFactor(0.55)
                    if movie.type == .episode { Text(movie.name).font(.title2) }
                    Text(movie.more).font(.headline).foregroundStyle(Color.amber)
                    if !mediaLabel.isEmpty { Text(mediaLabel).font(.caption).foregroundStyle(Color.sea) }
                    if !movie.synopsis.isEmpty { Text(movie.synopsis).lineLimit(6).font(.body) }
                    if !people.isEmpty {
                        Text(people.compactMap(\.name).prefix(4).joined(separator: "   ·   ")).lineLimit(2).font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Button(movie.favorite ? "Remove favorite" : "Favorite") { mark(true) }
                        if movie.type != .person { Button(movie.watched ? "Mark unwatched" : "Mark watched") { mark(false) }}
                    }.buttonStyle(FoyerButton())
                    if members.count > 16 && members.first?.type == .episode {
                        HStack {
                            Menu("Jump to episode") {
                                ForEach(Array(stride(from: 0, to: members.count, by: 20)), id: \.self) { index in
                                    let slice = Array(members[index ..< min(index + 20, members.count)])
                                    Menu((slice.first?.episode ?? "") + " – " + (slice.last?.episode ?? "")) {
                                        ForEach(slice) { ep in
                                            Button((ep.episode ?? "") + " · " + ep.name) { requestedEpisode = ep.id }
                                        }
                                    }
                                }
                            }
                            Button("Shuffle unwatched") {
                                if let ep = members.filter({ !$0.watched && $0.playable }).randomElement() { room.play(ep) }
                            }.disabled(!members.contains { !$0.watched && $0.playable })
                        }.buttonStyle(FoyerButton())
                    }
                    if !people.isEmpty || !recommendations.isEmpty {
                        HStack {
                            if !people.isEmpty {
                                Menu("Cast & crew") {
                                    ForEach(people.indices, id: \.self) { i in
                                        let p = people[i]
                                        if let id = p.id, let name = p.name {
                                            Button([name, p.role ?? p.type?.rawValue].compactMap { $0 }.joined(
                                                separator: " · "
                                            )) {
                                                Task { await room.byID(id) }}
                                        }
                                    }
                                }
                            }
                            if !recommendations.isEmpty {
                                Menu("More like this") { ForEach(recommendations) { f in Button(f.name) { room.open(f) }}}
                            }
                        }.buttonStyle(FoyerButton())
                    }
                }.frame(maxWidth: 850, alignment: .leading)
                if !movie.playable && !members.isEmpty {
                    EpisodeList(rows: members, room: room, focused: $focused, request: $requestedEpisode).frame(maxWidth: 740)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 17) {
                            if let failed {
                                Text(failed)
                                Button("Retry") { retry += 1 }
                            }
                            if movie.playable {
                                Button { room.play(movie) } label: { Label(movie.position > 0 ? "Resume at " + stamp(movie.position) : "Play",systemImage:"play.fill").frame(minWidth:300,alignment:.leading) }
                                    .accessibilityIdentifier("playTitle")
                                if movie.position > 0 { Button("Play from start") { room.play(movie, fromStart: true) }}
                                if movie.type == .episode && room.privateTools {
                                    if versions.count > 1 && !matching {
                                        Menu("Find intro and credits") {
                                            ForEach(versions.indices, id: \.self) { i in
                                                Button(versions[i].name ?? "Version \(i + 1)") { analysisVersion = versions[i].id
                                                    matching = true }
                                            }
                                        }
                                    } else {
                                        Button(matching ? "Cancel analysis" : "Find intro and credits") { analysisVersion = nil
                                            matching.toggle() }}
                                    if let markerResult { Text(markerResult).font(.caption) }
                                }
                                if !room.restricted && !room.party.joined {
                                    if room.together.joined { Button("Leave SharePlay") { room.together.leave() }}
                                    else { Button("SharePlay") { Task { do { try await room.together.activate(
                                        movie,
                                        server: room.jelly.profile.serverID
                                    ) } catch { room.error = "Start a FaceTime call to use SharePlay." }}}}
                                }
                                if versions.count > 1 {
                                    Text("Versions").font(.headline)
                                    ForEach(versions.indices, id: \.self) { i in
                                        Button(versions[i].name ?? "Version \(i + 1)") {
                                            room.play(movie, version: versions[i].id) }
                                    }
                                }
                            } else {
                                if reading { ProgressView() } else if members.isEmpty { Text("No episodes or titles available.") }
                            }
                        }.buttonStyle(FoyerButton()).padding(25)
                    }.frame(maxHeight: movie.playable ? (versions.count > 1 || movie.type == .episode ? 650 : 380) : 600)
                        .focusSection().scrollIndicators(.hidden)
                }
            }.padding(.horizontal, 45)
        }
        .onPlayPauseCommand { if movie.playable { room.play(movie) }}
        .onAppear {
            if [.movie,.series,.episode,.season].contains(movie.type) { room.ambience.enterTitlePage(film: movie) }
        }
        .onDisappear { room.ambience.leaveTitlePage(filmID: movie.id) }
        .task(id: matching) {
            guard matching else { return }
            room.ambience.stopThemeImmediately()
            do {
                let count = try await room.markers.compare(movie, version: analysisVersion)
                try Task.checkCancellation()
                markerResult = count == 0 ? "No reliable match in adjacent episodes." : "Found " + String(count) + " matching segments. Select during playback to skip."
            } catch { if !Task.isCancelled { markerResult = explain(error) }}
            matching = false
        }.onChange(of: room.preparing) { _, value in if value { matching = false }}
        .task(id: "\(retry)-\(room.revision)") {
            reading = true
            failed = nil
            do {
                let dto = try await room.jelly.full(item.id)
                full = Film(dto)
                versions = dto.mediaSources ?? []
                people = (dto.people ?? []).filter { $0.id != nil && $0.name != nil }
                if !movie.playable { members = try await room.jelly.children(movie) }
                if
                    movie.type == .movie || movie
                        .type == .series { recommendations = (try? await room.jelly.similar(movie.id)) ?? [] }
            } catch { if !Task.isCancelled { failed = explain(error) }}
            reading = false
        }
    }

    func mark(_ favorite: Bool) {
        Task {
            do { full = try await room.jelly.mark(movie, favorite: favorite)
                room.revision += 1 } catch { room.error = explain(error) }
        }
    }
}
