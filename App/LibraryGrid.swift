import SwiftUI

@MainActor
private final class ShelfCountCache {
    static let shared = ShelfCountCache()
    private var profileID: String?
    private var revision: Int = -1
    private var totals: [Shelf: Int] = [:]

    func total(for shelf: Shelf, profileID: String, revision: Int) -> Int? {
        guard self.profileID == profileID, self.revision == revision else { return nil }
        return totals[shelf]
    }

    func store(_ total: Int, for shelf: Shelf, profileID: String, revision: Int) {
        if self.profileID != profileID || self.revision != revision {
            self.profileID = profileID
            self.revision = revision
            totals.removeAll()
        }
        totals[shelf] = total
    }
}

struct LibraryShelves: View {
    @Environment(Room.self) private var room
    @Environment(\.sectionStep) private var step
    @FocusState private var selected: Shelf?
    let enter: Int

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                ForEach(Shelf.allCases) { shelf in
                    Button { room.path.append(shelf) } label: {
                        ShelfPreview(shelf: shelf)
                    }
                    .buttonStyle(ArtFocus(radius: 22))
                    .accessibilityLabel(shelf.rawValue)
                    .focused($selected, equals: shelf)
                    .onMoveCommand { heading in
                        if heading == .left { step(-1) }
                        if heading == .right { step(1) }
                    }
                    if shelf == .shows, room.archive.canManage {
                        Button { room.path.append(CloudRoute.archived) } label: {
                            HStack(spacing: 24) {
                                Label("Archived", systemImage: "icloud").font(.system(size: 32, weight: .semibold))
                                Text(room.archive.summary)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Image(systemName: "chevron.right")
                            }
                        }
                        .buttonStyle(TheatreRowButtonStyle())
                        .accessibilityIdentifier("library.archived")
                        .onMoveCommand { heading in
                            if heading == .left { step(-1) }
                            if heading == .right { step(1) }
                        }
                    }
                }
            }.padding(.horizontal, 48).padding(.vertical, 16)
        }
        .scrollIndicators(.hidden)
        .focusSection()
        .onChange(of: selected) { _, value in if let value { room.home.shelf = value } }
        .onChange(of: enter) { _, _ in selected = room.home.shelf }
    }
}

private struct ShelfPreview: View {
    private static let previewLimit = 9

    @Environment(Room.self) private var room
    let shelf: Shelf
    @State private var loaded = false
    @State private var failed = false
    @State private var totalCount: Int?

    private var cachedTotal: Int? {
        totalCount ?? ShelfCountCache.shared.total(
            for: shelf,
            profileID: room.jelly.profile.id,
            revision: room.revision
        )
    }

    private var films: [Film] { room.home.snapshots[shelf] ?? [] }
    private var isCompactEmpty: Bool { films.isEmpty && (loaded || cachedTotal == 0) }
    private var symbol: String {
        switch shelf {
        case .movies: "film"
        case .shows: "tv"
        case .favorites: "heart"
        case .collections: "rectangle.stack"
        case .playlists: "list.bullet.rectangle"
        }
    }

    private var countLabel: String? {
        guard let count = cachedTotal else { return nil }
        if count == 0 { return "Empty" }
        let unit: String = switch shelf {
        case .movies: count == 1 ? "movie" : "movies"
        case .shows: "series"
        case .favorites: count == 1 ? "favorite" : "favorites"
        case .collections: count == 1 ? "collection" : "collections"
        case .playlists: count == 1 ? "playlist" : "playlists"
        }
        return "\(count) \(unit)"
    }

    var body: some View {
        HStack(spacing: 18) {
            if isCompactEmpty {
                HStack(spacing: 16) {
                    Image(systemName: symbol)
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(Color.amber.opacity(0.88))
                        .frame(width: 36)
                    Text(shelf.rawValue)
                        .font(.system(size: 32, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.84)
                }
                .frame(width: 268, alignment: .leading)
                .padding(.leading, 32)

                Text(failed ? "Try again" : "Empty")
                    .font(.system(size: 23, weight: .medium))
                    .foregroundStyle(failed ? Color.amber : TheatreTheme.secondaryText)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Image(systemName: symbol)
                        .font(.system(size: 32))
                        .foregroundStyle(Color.amber)
                    Text(shelf.rawValue)
                        .font(.system(size: 38, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                    if let countLabel {
                        Text(countLabel)
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(TheatreTheme.secondaryText)
                            .monospacedDigit()
                    } else if films.isEmpty && !loaded {
                        Text("Loading…")
                            .font(.system(size: 21))
                            .foregroundStyle(TheatreTheme.mutedText)
                    }
                }
                .frame(width: 268, alignment: .leading)
                .padding(.leading, 32)

                if films.isEmpty && !loaded {
                    ProgressView()
                } else {
                    HStack(spacing: 16) {
                        ForEach(films.prefix(Self.previewLimit)) { film in
                            PosterTile(film: film, jelly: room.jelly, width: 106)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(Color.linen.opacity(isCompactEmpty ? 0.62 : 0.85))
                .padding(.trailing, 28)
        }
        .frame(maxWidth: .infinity, minHeight: isCompactEmpty ? 88 : 192, alignment: .leading)
        .foregroundStyle(Color.linen)
        .background(
            isCompactEmpty ? TheatreTheme.surface.opacity(0.66) : TheatreTheme.surface,
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
        .accessibilityValue(countLabel ?? "")
        .task(id: room.revision) {
            if let cached = ShelfCountCache.shared.total(
                for: shelf,
                profileID: room.jelly.profile.id,
                revision: room.revision
            ) {
                totalCount = cached
            }
            do {
                try await Task.sleep(for: .milliseconds(films.isEmpty ? 90 : 160))
                let page = try await room.jelly.libraryPage(shelf, limit: Self.previewLimit)
                try Task.checkCancellation()
                room.home.snapshots[shelf] = page.films
                let total = page.total ?? page.films.count
                totalCount = total
                ShelfCountCache.shared.store(
                    total,
                    for: shelf,
                    profileID: room.jelly.profile.id,
                    revision: room.revision
                )
                failed = false
            } catch {
                if Task.isCancelled { return }
                failed = true
            }
            loaded = true
        }
    }
}

struct LibraryGrid: View {
    @Environment(Room.self) private var room
    let shelf: Shelf

    @State private var order = Ordering.latest
    @State private var mixing = false
    @State private var onlyNew = false
    @State private var grouped = false
    @State private var genres: [String] = []
    @State private var genre: String?
    @State private var decade: Int?
    @State private var minimum: Double?
    @State private var films: [Film] = []
    @State private var totalCount: Int?
    @State private var failed: String?
    @State private var offset = 0
    @State private var lastQueryKey = ""
    @State private var fetching = true
    @State private var hasLoadedOnce = false
    @State private var more = false
    @State private var reload = 0
    @State private var focusModel = GridFocusModel()
    @Namespace private var gridScope

    private var filterCount: Int {
        [onlyNew, grouped, genre != nil, decade != nil, minimum != nil].filter { $0 }.count
    }

    private var queryKey: String {
        "\(shelf)-\(order)-\(onlyNew)-\(grouped)-\(genre ?? "")-\(decade ?? 0)-\(minimum ?? 0)"
    }

    private var identity: String {
        "\(queryKey)-\(reload)-\(room.revision)"
    }

    private var countText: String? {
        if let total = totalCount {
            return String(total)
        }
        guard !films.isEmpty else { return nil }
        return more ? "\(films.count) loaded" : String(films.count)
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

            VStack(alignment: .leading, spacing: 14) {
                headerBar

                if films.isEmpty && failed == nil {
                    if fetching || !hasLoadedOnce {
                        ProgressView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ContentUnavailableView {
                            Label(
                                filterCount > 0 ? "Nothing matches these filters" : "No \(shelf.rawValue.lowercased()) yet",
                                systemImage: "rectangle.stack"
                            )
                        } actions: {
                            if filterCount > 0 {
                                Button("Clear filters") { clearFilters() }
                                    .buttonStyle(TheatreGlassButtonStyle())
                            } else {
                                Button("Refresh") { reload += 1 }
                                    .buttonStyle(TheatreGlassButtonStyle())
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else if films.isEmpty, let failed {
                    ContentUnavailableView {
                        Label("Couldn’t load \(shelf.rawValue.lowercased())", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(failed)
                    } actions: {
                        Button("Try again") { reload += 1 }
                            .buttonStyle(TheatreGlassButtonStyle())
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    PosterGrid(
                        films: films,
                        jelly: room.jelly,
                        hasMore: more,
                        fetchingMore: fetching,
                        loadFailure: failed,
                        focusModel: focusModel,
                        onSelect: { room.open($0) },
                        onPlay: { room.play($0) },
                        onLoadMore: { Task { await load(add: true) } },
                        onRetry: { Task { await load(add: true) } }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .focusSection()
                    .prefersDefaultFocus(true, in: gridScope)
                }
            }
        }
        .focusScope(gridScope)
        .task(id: identity) { mixing = false; await load(add: false) }
        .task(id: mixing) {
            guard mixing else { return }
            let key = identity
            defer { if !Task.isCancelled { mixing = false } }
            do {
                var rows = films
                var start = offset
                var hasMore = more
                var ids = Set(rows.map(\.id))
                while hasMore {
                    let page = try await room.jelly.libraryPage(shelf, order: order, offset: start, limit: 200,
                        genre: genre, year: decade, unwatched: onlyNew, rating: minimum, grouped: grouped)
                    try Task.checkCancellation()
                    guard key == identity else { return }
                    let additions = page.films.filter { ids.insert($0.id).inserted }
                    guard !additions.isEmpty else { break }
                    rows.append(contentsOf: additions)
                    start += page.films.count
                    hasMore = page.total.map { start < $0 } ?? (page.films.count == 200)
                }
                try Task.checkCancellation()
                room.shuffle(rows, scope: .movies)
            } catch { if !Task.isCancelled { room.error = explain(error) } }
        }
        .task { genres = (try? await room.jelly.genres(shelf)) ?? [] }
    }

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 24) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(shelf.rawValue)
                    .font(.system(size: 46, weight: .bold))
                    .foregroundStyle(Color.linen)
                if let countText {
                    Text(countText)
                        .font(.system(size: 25, weight: .medium))
                        .foregroundStyle(Color.linen.opacity(0.68))
                        .monospacedDigit()
                }
            }
            .fixedSize(horizontal: true, vertical: false)

            // Isolated observer so focus moves update the full-title readout without re-rendering LibraryGrid.
            GridFocusHeader(focusModel: focusModel)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 14) {
                if shelf == .movies, !grouped, room.canShuffle, more || WatchQueue.canShuffle(films) {
                    if mixing { ProgressView("Loading movies…").font(.caption) }
                    Button { mixing.toggle() } label: {
                        Image(systemName: mixing ? "xmark" : "shuffle")
                    }
                    .disabled(fetching && !mixing)
                    .accessibilityLabel(mixing ? "Cancel shuffle" : "Shuffle movies")
                    .accessibilityIdentifier("movies.shuffle")
                }
                Menu(order.rawValue) {
                    ForEach(Ordering.allCases) { value in
                        Button {
                            order = value
                        } label: {
                            if order == value {
                                Label(value.rawValue, systemImage: "checkmark")
                            } else {
                                Text(value.rawValue)
                            }
                        }
                    }
                }
                filterMenu
            }
            .buttonStyle(TheatreGlassButtonStyle(compact: true))
            .disabled(!hasLoadedOnce)
            .opacity(!hasLoadedOnce ? 0.55 : 1)
            .fixedSize(horizontal: true, vertical: false)
        }
        .frame(height: 68)
        .padding(.horizontal, 28)
        .focusSection()
    }

    private func load(add: Bool) async {
        let requestID = identity
        let currentQuery = queryKey
        if add && (fetching || mixing) { return }
        if !add && lastQueryKey != currentQuery {
            offset = 0
            totalCount = nil
            lastQueryKey = currentQuery
        }
        fetching = true
        failed = nil
        let start = add ? offset : 0
        let count = add ? 78 : max(offset, 78)
        defer {
            if requestID == identity {
                fetching = false
                hasLoadedOnce = true
            }
        }
        do {
            let page = try await room.jelly.libraryPage(
                shelf,
                order: order,
                offset: start,
                limit: count,
                genre: genre,
                year: decade,
                unwatched: onlyNew,
                rating: minimum,
                grouped: grouped
            )
            try Task.checkCancellation()
            guard requestID == identity else { return }
            films = add ? (films + page.films).distinct : page.films
            offset = start + page.films.count
            totalCount = page.total
            if let total = page.total {
                more = offset < total && !page.films.isEmpty
            } else {
                more = page.films.count == count
            }
            if films.isEmpty {
                focusModel.focusedFilm = nil
            }
            room.ambience.updateCatalog(films)
        } catch {
            if !Task.isCancelled && requestID == identity {
                failed = explain(error)
            }
        }
    }

    private var filterMenu: some View {
        Menu(filterCount == 0 ? "Filter" : "Filter (\(filterCount))") {
            Toggle("Unwatched", isOn: $onlyNew)
            if shelf == .movies { Toggle("Group collections", isOn: $grouped) }
            if !genres.isEmpty {
                Menu(genre ?? "Genre") {
                    Button("All genres") { genre = nil }
                    ForEach(genres, id: \.self) { name in Button(name) { genre = name } }
                }
            }
            Menu(decade.map { String($0) + "s" } ?? "Decade") {
                Button("Any decade") { decade = nil }
                ForEach(
                    Array(stride(from: Calendar.current.component(.year, from: Date()) / 10 * 10, through: 1900, by: -10)),
                    id: \.self
                ) { y in Button(String(y) + "s") { decade = y } }
            }
            Menu(minimum.map { "★ " + String(Int($0)) + "+" } ?? "Rating") {
                Button("All ratings") { minimum = nil }
                ForEach([9, 8, 7, 6, 5], id: \.self) { n in Button("★ \(n)+") { minimum = Double(n) } }
            }
            Button("Clear filters") { clearFilters() }
        }
    }
}

/// Observes only `GridFocusModel` so moving through hundreds of posters never invalidates `LibraryGrid.body`.
private struct GridFocusHeader: View {
    let focusModel: GridFocusModel

    var body: some View {
        if let film = focusModel.focusedFilm {
            HStack(spacing: 18) {
                Rectangle()
                    .fill(Color.white.opacity(0.24))
                    .frame(width: 1.5, height: 40)

                VStack(alignment: .leading, spacing: 3) {
                    Text(film.title)
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(focusModel.isGridFocused ? Color.linen : Color.linen.opacity(0.72))
                        .lineLimit(1)
                        .minimumScaleFactor(0.84)

                    let facts = baseFacts(for: film)
                    let accent = accentFacts(for: film)
                    if !facts.isEmpty || !accent.isEmpty {
                        HStack(spacing: 14) {
                            if !facts.isEmpty {
                                Text(facts)
                                    .foregroundStyle(focusModel.isGridFocused ? Color.linen.opacity(0.78) : TheatreTheme.mutedText)
                            }
                            if !accent.isEmpty {
                                Text(accent)
                                    .foregroundStyle(focusModel.isGridFocused ? Color.amber : Color.amber.opacity(0.68))
                                    .monospacedDigit()
                            }
                        }
                        .font(.system(size: 20, weight: .medium))
                        .lineLimit(1)
                    }
                }
            }
            .accessibilityHidden(true)
        }
    }

    private func baseFacts(for film: Film) -> String {
        var parts = [String]()
        if let ep = film.episode { parts.append(ep) }
        if !film.metadata.isEmpty { parts.append(film.metadata) }
        return parts.joined(separator: "   ·   ")
    }

    private func accentFacts(for film: Film) -> String {
        var parts = [String]()
        if let rating = film.rating, !rating.isEmpty { parts.append("★ " + rating) }
        if let progress = film.progress, progress > 0, film.duration > film.position {
            parts.append(minutes(film.duration - film.position) + " left")
        }
        return parts.joined(separator: "   ·   ")
    }
}
