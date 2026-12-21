import SwiftUI

struct LibraryShelves: View {
    @Environment(Room.self) private var room
    @Environment(\.sectionStep) private var step
    @FocusState private var selected: Shelf?
    let enter: Int

    var body: some View {
        ScrollView {
            VStack(spacing: 26) {
                ForEach(Shelf.allCases) { shelf in
                    Button { room.path.append(shelf) } label: {
                        ShelfPreview(shelf: shelf)
                    }
                    .buttonStyle(ArtFocus(radius: 24))
                    .accessibilityLabel(shelf.rawValue)
                    .focused($selected, equals: shelf)
                    .onMoveCommand { heading in
                        if heading == .left { step(-1) }
                        if heading == .right { step(1) }
                    }
                }
            }.padding(.horizontal, 48).padding(.vertical, 22)
        }
        .scrollIndicators(.hidden)
        .focusSection()
        .onChange(of: selected) { _, value in if let value { room.home.shelf = value } }
        .onChange(of: enter) { _, _ in selected = room.home.shelf }
    }
}

private struct ShelfPreview: View {
    @Environment(Room.self) private var room
    let shelf: Shelf
    @State private var loaded = false
    @State private var failed = false
    private var films: [Film] { room.home.snapshots[shelf] ?? [] }
    private var symbol: String {
        switch shelf {
        case .movies: "film"
        case .shows: "tv"
        case .favorites: "heart"
        case .collections: "rectangle.stack"
        case .playlists: "list.bullet.rectangle"
        }
    }

    var body: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 16) {
                Image(systemName: symbol).font(.system(size: 36)).foregroundStyle(Color.amber)
                Text(shelf.rawValue).font(.system(size: 42, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.82)
                if films.isEmpty && loaded {
                    Text(failed ? "Try again" : "Empty").font(.caption).foregroundStyle(.secondary)
                }
            }.frame(width: 280, alignment: .leading).padding(.leading, 32)
            if films.isEmpty && !loaded { ProgressView() }
            ForEach(films.prefix(8)) { film in
                PosterTile(film: film, jelly: room.jelly, width: 130)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.system(size: 26, weight: .semibold)).padding(.trailing, 28)
        }.frame(maxWidth: .infinity, minHeight: 229, alignment: .leading)
            .foregroundStyle(Color.linen)
            .background(TheatreTheme.surface, in: RoundedRectangle(cornerRadius: 24))
            .task(id: room.revision) {
                do {
                    try await Task.sleep(for: .milliseconds(210))
                    let rows = try await room.jelly.library(shelf, limit: 8)
                    try Task.checkCancellation()
                    room.home.snapshots[shelf] = rows
                    failed = false
                } catch { if Task.isCancelled { return }; failed = true }
                loaded = true
            }
    }
}

struct LibraryGrid: View {
    @Environment(Room.self) private var room
    let shelf: Shelf
    @State private var order = Ordering.latest
    @State private var onlyNew = false
    @State private var grouped = false
    @State private var genres: [String] = []
    @State private var genre: String?
    @State private var decade: Int?
    @State private var minimum: Double?
    @State private var films: [Film] = []
    @State private var failed: String?
    @State private var offset = 0
    @State private var fetching = false
    @State private var more = false
    @State private var reload = 0
    @State private var lastSelection: String?
    @FocusState private var selected: String?
    private var filterCount: Int { [onlyNew, grouped, genre != nil, decade != nil, minimum != nil].filter { $0 }.count }
    private var identity: String {
        "\(shelf)-\(order)-\(onlyNew)-\(reload)-\(room.revision)-\(grouped)-\(genre ?? "")-\(decade ?? 0)-\(minimum ?? 0)"
    }
    private func clearFilters() {
        onlyNew = false
        grouped = false
        genre = nil
        decade = nil
        minimum = nil
    }

    var body: some View {
        ZStack {
            TheatreTheme.obsidian.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 24) {
                    Text(shelf.rawValue).font(.system(size: 53, weight: .bold))
                    if !films.isEmpty {
                        Text(more ? "\(films.count) loaded" : String(films.count))
                            .font(.system(size: 27, weight: .medium))
                            .foregroundStyle(TheatreTheme.secondaryText)
                    }
                    Spacer()
                    Menu(order.rawValue) { ForEach(Ordering.allCases) { v in Button(v.rawValue) { order = v } } }
                    filterMenu
                }.buttonStyle(FoyerButton()).padding(.horizontal, 28).focusSection()
                if films.isEmpty && failed == nil {
                    if fetching { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
                    else {
                        ContentUnavailableView {
                            Label(filterCount > 0 ? "Nothing matches these filters" : "No \(shelf.rawValue.lowercased()) yet",
                                  systemImage: "rectangle.stack")
                        } actions: {
                            if filterCount > 0 { Button("Clear filters") { clearFilters() }.buttonStyle(FoyerButton()) }
                            else { Button("Refresh") { reload += 1 }.buttonStyle(FoyerButton()) }
                        }
                    }
                }
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 32), count: 6), spacing: 34) {
                            ForEach(films) { film in
                                Button { lastSelection = film.id; room.open(film) } label: {
                                    PosterCell(film: film, jelly: room.jelly, width: 231)
                                }.buttonStyle(ArtFocus(caption: true))
                                .focused($selected, equals: film.id)
                                .accessibilityIdentifier("film." + film.id)
                                .onPlayPauseCommand { room.play(film) }
                                .id(film.id)
                            }
                        }.padding(.horizontal, 25).padding(.vertical, 24)
                        if let failed {
                            Text(failed)
                            Button("Try again") { reload += 1 }.buttonStyle(FoyerButton())
                        } else if more {
                            Button(fetching ? "Loading…" : "Show more") { Task { await load(add: true) } }
                                .buttonStyle(FoyerButton()).disabled(fetching)
                        }
                    }.focusSection()
                    .onAppear { if let lastSelection { reader.scrollTo(lastSelection, anchor: .center) } }
                }
                if let item = films.first(where: { $0.id == selected }) {
                    Text([item.title, item.episode, item.metadata].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "   ·   "))
                        .font(.system(size: 28, weight: .semibold)).lineLimit(1).padding(.leading, 28)
                } else { Color.clear.frame(height: 34) }
            }
        }
        .task(id: identity) { await load(add: false) }
        .task { genres = (try? await room.jelly.genres(shelf)) ?? [] }
        .onChange(of: selected) { _, id in if let id { lastSelection = id } }
    }

    private func load(add: Bool) async {
        let requestID = identity
        if add && fetching { return }
        fetching = true
        failed = nil
        let start = add ? offset : 0
        let count = add ? 78 : max(offset, 78)
        defer { if requestID == identity { fetching = false } }
        do {
            let result = try await room.jelly.library(shelf, order: order, offset: start, limit: count, genre: genre,
                                                      year: decade, unwatched: onlyNew, rating: minimum, grouped: grouped)
            try Task.checkCancellation()
            guard requestID == identity else { return }
            films = add ? (films + result).distinct : result
            offset = start + result.count
            more = result.count == count
            room.ambience.updateCatalog(films)
        } catch { if !Task.isCancelled && requestID == identity { failed = explain(error) } }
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
}
