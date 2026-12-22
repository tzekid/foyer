import SwiftUI

struct FindCriteria: Equatable {
    let query: String
    let filters: [String: String]
}

// Jellyfin can return hundreds of episodes ahead of the first matching film.
// Keep independent offsets so a title never competes with an episode for a place.
@MainActor @Observable
final class LibraryMatches {
    let kind: SearchKind
    private(set) var films = [Film]()
    private(set) var total: Int?
    private(set) var query: String?
    private(set) var failure: String?
    private(set) var loadingMore = false
    private(set) var moreFailure: String?
    private var offset = 0
    private var generation = 0
    private var limit = 60
    // Jellyfin's search provider caps the candidate set at three times the
    // requested limit before ranking. That count can be a lower bound.
    private var capped: Bool { query?.isEmpty == false && total == limit * 3 }
    var countLabel: String { String(total ?? films.count) + (capped ? "+" : "") }
    var hasMore: Bool { (total ?? offset) > offset }

    init(_ kind: SearchKind) { self.kind = kind }

    func load(_ jelly: Jelly, term: String, browse: Bool = false) async {
        guard term != query else { return }
        generation += 1
        let request = generation
        query = nil
        failure = nil
        films = []
        total = nil
        offset = 0
        limit = 60
        loadingMore = false
        moreFailure = nil
        guard !term.isEmpty || browse else { query = term; return }
        do {
            if !term.isEmpty { try await Task.sleep(for: .milliseconds(210)) }
            let page = try await jelly.libraryPage(.movies, query: term, limit: limit, matching: kind)
            guard !Task.isCancelled, request == generation else { return }
            films = page.films
            offset = films.count
            total = films.isEmpty ? 0 : page.total
            query = term
        } catch {
            if !Task.isCancelled, request == generation { failure = explain(error) }
        }
    }

    func next(_ jelly: Jelly) async -> String? {
        guard !loadingMore, hasMore, let term = query else { return nil }
        let request = generation
        loadingMore = true
        moreFailure = nil
        defer { if request == generation { loadingMore = false } }
        do {
            // Widening changes the ranking, even on page one. Re-read the
            // prefix and append unseen IDs without moving existing results.
            var start = capped ? 0 : offset
            var size = capped ? limit + 60 : limit
            var page = try await jelly.libraryPage(.movies, query: term, offset: start, limit: size, matching: kind)
            guard !Task.isCancelled, request == generation else { return nil }
            if !term.isEmpty, start > 0, films.count == start,
               !Set(films.map(\.id)).isDisjoint(with: page.films.map(\.id)) {
                // A changing result order can repeat part of an earlier page.
                // Reconcile the entire prefix so a skipped row stays reachable.
                size += start
                start = 0
                page = try await jelly.libraryPage(.movies, query: term, limit: size, matching: kind)
                guard !Task.isCancelled, request == generation else { return nil }
            }
            let prior = films.count
            films = (films + page.films).distinct
            limit = size
            offset = start + page.films.count
            total = films.count == prior ? offset : page.total
            return films.dropFirst(prior).first?.id
        } catch {
            if !Task.isCancelled, request == generation { moreFailure = explain(error) }
            return nil
        }
    }
}

// Owned by the room, so leaving Find and coming back keeps the search and pages on this profile.
@MainActor @Observable
final class FindSession {
    var term = ""
    var filters = [String: String]()
    var history = [String]()
    fileprivate var selection: FindTarget?
    fileprivate var scope: SearchScope = .all
    let titles = LibraryMatches(.titles)
    let episodes = LibraryMatches(.episodes)
    var matches: LibraryMatches {
        if scope == .episodes || (scope == .all && !query.isEmpty && titles.query == query && titles.films.isEmpty) {
            return episodes
        }
        return titles
    }
    var local: [Film] { matches.films }
    var localKey: String? { matches.query }
    var page: CatalogPage?
    var previews = [String: CatalogTitle]()
    var catalogFailure: String?
    var pageFailure: String?
    var pageKey: FindCriteria?
    var more = false
    var needsRefresh = false
    var query: String { term.trimmingCharacters(in: .whitespacesAndNewlines) }
    var criteria: FindCriteria { FindCriteria(query: query, filters: filters) }

    private(set) var results: [CatalogTitle] = []

    private func replacePage(_ value: CatalogPage?) {
        page = value
        let movies = value?.movies ?? []
        results = filters["sort"] == "year"
            ? movies.sorted { ($0.year ?? 0) > ($1.year ?? 0) }
            : movies
    }

    func libraryMatch(_ title: CatalogTitle) -> Film? {
        guard titles.query == query else { return nil }
        let local = titles.films
        if let id = title.available?.id, let match = local.first(where: { $0.id == id }) { return match }
        guard let imdb = title.imdb, !imdb.isEmpty else { return nil }
        let matches = local.filter {
            $0.imdb == imdb && $0.type == (title.media_type == "series" ? .series : .movie)
        }
        return matches.count == 1 ? matches.first : nil
    }

    func loadLibrary(_ jelly: Jelly, linked: Bool) async {
        let term = query
        async let names: Void = titles.load(jelly, term: term, browse: !linked)
        async let episodeMatches: Void = episodes.load(jelly, term: term)
        _ = await (names, episodeMatches)
    }

    func loadCatalog(_ api: FileList) async {
        let key = criteria
        guard key != pageKey || needsRefresh else { return }
        needsRefresh = false
        pageKey = nil
        replacePage(nil)
        previews.removeAll()
        if case .title = selection { selection = nil }
        catalogFailure = nil
        pageFailure = nil
        more = false
        do {
            if !key.query.isEmpty { try await Task.sleep(for: .milliseconds(390)) }
            let result = try await api.catalog(key.query, filters: key.filters)
            guard !Task.isCancelled, key == criteria else { return }
            replacePage(result)
            pageKey = key
        } catch {
            if !Task.isCancelled, key == criteria { catalogFailure = explain(error) }
        }
    }

    func loadMore(_ api: FileList, cursor: String) async -> String? {
        let key = criteria
        guard !more, key == pageKey, let old = page, old.next_cursor == cursor else { return nil }
        more = true
        pageFailure = nil
        defer { if key == pageKey { more = false } }
        do {
            let next = try await api.catalog("", cursor: cursor)
            guard key == criteria, key == pageKey, cursor == page?.next_cursor else { return nil }
            let updated = old.appending(next)
            // The server can append a release to a card we already saw.
            // Retain every other preview when advancing to the next page.
            let prior = Dictionary(old.movies.map { ($0.id, $0.releases) }, uniquingKeysWith: { first, _ in first })
            for movie in next.movies where prior[movie.id] != movie.releases {
                previews[movie.id] = nil
            }
            replacePage(updated)
            return updated.movies.dropFirst(old.movies.count).first?.id
        } catch {
            if key == criteria, cursor == page?.next_cursor { pageFailure = explain(error) }
            return nil
        }
    }

    func preview(_ item: CatalogTitle, api: FileList) async {
        let request = criteria
        guard previews[item.id] == nil, pageKey == request else { return }
        do {
            try await Task.sleep(for: .milliseconds(175))
            let value = try await api.details(item.id)
            guard !Task.isCancelled, item.id == value.id, pageKey == request, request == criteria else { return }
            previews[item.id] = value
        } catch {
            // A missing synopsis or poster must leave the catalog row actionable.
        }
    }
}

private enum FindTarget: Hashable {
    case search, library(String), title(String), more, moreLocal, showAll, retryLibrary, retryFiles, recovery, requests
}

private enum SearchScope: String, CaseIterable {
    case all = "All titles"
    case library = "Library"
    case episodes = "Episodes"
    case fileList = "FileList"
}

struct Discover: View {
    @Environment(Room.self) private var room
    @Environment(\.sectionStep) private var sectionStep
    @Environment(\.sectionEntry) private var sectionEntry
    @FocusState private var focus: FindTarget?
    @State private var restore: FindTarget?
    @State private var requests = false
    @State private var chosen: CatalogTitle?
    private var find: FindSession { room.find }
    private var linked: Bool { room.privateTools }
    private var historyKey: String { "recent.search." + room.jelly.profile.id }
    private var showLocal: Bool { !linked || (!find.query.isEmpty && find.scope != .fileList) }
    private var showFiles: Bool { linked && (find.scope == .all || find.scope == .fileList || find.query.isEmpty) }
    private var compactMatches: Bool {
        showFiles && find.scope == .all && !find.query.isEmpty && find.local.count > 6 &&
        !(find.pageKey == find.criteria && find.results.isEmpty) && find.catalogFailure == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            controls
            if !linked && find.query.isEmpty {
                libraryGrid
            } else {
                results
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 18)
        .onAppear {
            if !room.restricted {
                find.history = UserDefaults.standard.stringArray(forKey: historyKey) ?? []
            }
        }
        .task(id: find.query) { await find.loadLibrary(room.jelly, linked: linked) }
        .task(id: find.criteria) { if linked { await find.loadCatalog(room.downloads.api) } }
        .onChange(of: find.query) { _, _ in
            find.selection = nil
            if find.query.isEmpty { find.scope = .all }
        }
        .onChange(of: find.scope) { _, _ in find.selection = nil }
        .onChange(of: find.filters) { _, _ in
            find.selection = nil
            if !showFiles { find.scope = .all }
        }
        .onChange(of: sectionEntry) { _, _ in focus = .search }
        .onChange(of: focus) { _, target in
            switch target {
            case .title, .library: find.selection = target
            default: break
            }
        }
        .navigationDestination(isPresented: $requests) { Requests(term: find.query) }
        .onChange(of: requests) { _, showing in
            if !showing && room.desk.connected { focus = .requests }
        }
        .navigationDestination(item: $chosen) { Versions(initial: $0) }
    }

    private var controls: some View {
        @Bindable var model = find
        return HStack(spacing: 21) {
            TextField("Search", text: $model.term,
                      prompt: Text(linked ? "Search Jellyfin and FileList" : "Search movies and series")
                          .foregroundColor(focus == .search ? TheatreTheme.obsidian.opacity(0.7) : .white.opacity(0.7)))
                .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.search)
                .accessibilityIdentifier("find")
                .focused($focus, equals: .search).onSubmit { remember() }
                .overlay(Capsule().strokeBorder(.white.opacity(0.25), lineWidth: 1.5).allowsHitTesting(false))
            if !find.term.isEmpty {
                Button { find.term = ""; focus = .search } label: { Image(systemName: "xmark") }
                    .accessibilityLabel("Clear search").buttonStyle(TheatreGlassButtonStyle())
            } else if !find.history.isEmpty && !room.restricted {
                Menu("Recent") {
                    ForEach(find.history.prefix(4), id: \.self) { value in
                        Button(value) { find.term = value; focus = .search }
                    }
                    Button("Clear history") {
                        find.history = []
                        UserDefaults.standard.removeObject(forKey: historyKey)
                        focus = .search
                    }
                }.buttonStyle(TheatreGlassButtonStyle())
            }
            if !find.query.isEmpty {
                Menu {
                    Picker("Search in", selection: $model.scope) {
                        ForEach(linked ? SearchScope.allCases : [.all, .episodes], id: \.self) { source in
                            Text(scopeName(source)).tag(source)
                        }
                    }.pickerStyle(.inline)
                } label: {
                    Label(find.scope.rawValue, systemImage: "chevron.up.chevron.down")
                }.buttonStyle(TheatreGlassButtonStyle()).accessibilityIdentifier("find.source")
            }
            if showFiles { FindFilters(filters: $model.filters) }
            if room.archive.canManage && !find.query.isEmpty {
                let hits = room.archive.items.filter {
                    $0.status == "archived" && ($0.title + " " + $0.scope).localizedCaseInsensitiveContains(find.query)
                }.count
                if hits > 0 {
                    Button("Archived (\(hits))") { room.path.append(CloudRoute.filtered(find.query)) }
                        .buttonStyle(TheatreGlassButtonStyle(compact: true))
                }
            }
            if !room.restricted && room.desk.connected {
                Button("Request via Seerr") { remember(); requests = true }
                    .buttonStyle(TheatreGlassButtonStyle())
                    .focused($focus, equals: .requests)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 81, alignment: .leading).padding(.horizontal, 15).focusSection()
        .onMoveCommand { heading in
            guard heading == .down else { return }
            // Controls over the non-interactive preview need a route into the list.
            if showLocal, find.localKey == find.query, let first = find.local.first {
                focus = .library(first.id)
            } else if showLocal, find.matches.failure != nil {
                focus = .retryLibrary
            } else if showFiles, find.pageKey == find.criteria, let first = find.results.first {
                focus = .title(first.id)
            } else if showFiles, find.catalogFailure != nil {
                focus = .retryFiles
            } else if (!showLocal || find.localKey == find.query) && (!showFiles || find.pageKey == find.criteria) {
                focus = .recovery
            }
        }
    }

    private func scopeName(_ source: SearchScope) -> String {
        switch source {
        case .all: return source.rawValue
        case .library, .episodes:
            let group = source == .library ? find.titles : find.episodes
            guard group.query == find.query else { return source.rawValue }
            return "\(source.rawValue) (\(group.countLabel))"
        case .fileList: return find.pageKey == find.criteria ? "FileList (\(find.results.count)\(find.page?.next_cursor == nil ? "" : "+"))" : source.rawValue
        }
    }

    private var results: some View {
        HStack(alignment: .top, spacing: 44) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 18) {
                    if find.query.isEmpty {
                        Text(find.filters.isEmpty ? "New on FileList" : "FileList").font(.system(size: 31, weight: .semibold))
                    } else {
                        if showLocal && find.matches === find.titles { Text(scopeName(.library)) }
                        if showLocal && (find.matches === find.episodes || (find.scope == .all && !find.episodes.films.isEmpty)) {
                            Text(scopeName(.episodes))
                        }
                        if showFiles { Text(scopeName(.fileList)) }
                    }
                    if !find.filters.isEmpty && showFiles {
                        Text(FindFilters.summary(find.filters)).foregroundStyle(Color.amber)
                    }
                }
                .font(.system(size: 25, weight: .semibold)).lineLimit(1)
                .frame(height: 37, alignment: .leading).padding(.horizontal, 16)

                // Library and catalog share one scroll viewport. The inspector
                // occupies a separate column and never participates in row layout.
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 9) {
                            if showLocal {
                                if find.localKey == find.query {
                                    ForEach(find.local.prefix(compactMatches ? 5 : find.local.count)) { film in
                                        localRow(film).id(FindTarget.library(film.id))
                                    }
                                    if compactMatches { expandLibrary(reader) }
                                    else { moreLocal(reader) }
                                } else { localStatus }
                            }
                            if showFiles {
                                if find.pageKey == find.criteria {
                                    ForEach(find.results) { item in
                                        fileRow(item).id(FindTarget.title(item.id))
                                    }
                                    if let failure = find.pageFailure {
                                        Text(failure).font(.caption).foregroundStyle(Color.amber)
                                        Button("Refresh results") {
                                            find.needsRefresh = true
                                            focus = .search
                                            Task { await find.loadCatalog(room.downloads.api) }
                                        }.buttonStyle(TheatreRowButtonStyle())
                                    } else if let cursor = find.page?.next_cursor {
                                        Button(find.more ? "Loading…" : "More titles") {
                                            Task {
                                                if let id = await find.loadMore(room.downloads.api, cursor: cursor), focus == .more {
                                                    let target = FindTarget.title(id)
                                                    reader.scrollTo(target, anchor: .center)
                                                    await Task.yield()
                                                    focus = target
                                                }
                                            }
                                        }.buttonStyle(TheatreRowButtonStyle()).focused($focus, equals: .more)
                                    }
                                } else if let message = find.catalogFailure {
                                    Text(message).font(.caption)
                                    Button("Retry FileList") { Task { await find.loadCatalog(room.downloads.api) } }
                                        .buttonStyle(TheatreGlassButtonStyle()).focused($focus, equals: .retryFiles)
                                } else { ProgressView("Searching FileList…").font(.caption) }
                            }
                            if (!showLocal || (find.localKey == find.query && find.local.isEmpty)) &&
                                (!showFiles || (find.pageKey == find.criteria && find.results.isEmpty && find.page?.next_cursor == nil)) {
                                noResults
                            } else if showFiles && find.pageKey == find.criteria && find.results.isEmpty && !find.filters.isEmpty {
                                Button("Clear FileList filters") { find.filters = [:]; focus = .search }
                                    .buttonStyle(TheatreGlassButtonStyle())
                            }
                        }.padding(.horizontal, 16).padding(.vertical, 11)
                    }
                    .scrollIndicators(.hidden)
                    .scrollTargetBehavior(RowStops(pitch: 100))
                    .frame(maxHeight: 713, alignment: .top)
                    .clipped()
                    .focusSection()
                    .onAppear { restoreFocus(reader) }
                    .onMoveCommand { direction in
                        if direction == .left { sectionStep(-1) }
                        if direction == .right { sectionStep(1) }
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            FindInspector(session: find, local: showLocal, files: showFiles)
                .frame(width: 710, alignment: .leading)
                .frame(maxHeight: .infinity, alignment: .center)
        }.focusSection()
    }

    private func restoreFocus(_ reader: ScrollViewProxy) {
        guard let target = restore else { return }
        restore = nil
        if find.needsRefresh { focus = .search; return }
        reader.scrollTo(target)
        focus = target
    }

    @ViewBuilder private var localStatus: some View {
        if let message = find.matches.failure {
            Text(message).font(.caption)
            Button("Retry library") { Task { await find.matches.load(room.jelly, term: find.query, browse: !linked) } }
                .buttonStyle(TheatreGlassButtonStyle()).focused($focus, equals: .retryLibrary)
        } else { ProgressView("Searching library…").font(.caption) }
    }

    private var noResults: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(find.query.isEmpty ? "No titles here yet" : "No results for “\(find.query)”")
                .font(.title2).lineLimit(2)
            if showFiles && !find.filters.isEmpty {
                Button("Clear FileList filters") { find.filters = [:]; focus = .search }
            } else if find.scope != .all {
                Button(linked ? "Search both sources" : "Search all titles") { find.scope = .all; focus = .search }
            } else if !find.term.isEmpty {
                Button("Clear search") { find.term = ""; focus = .search }
            } else {
                Button("Search by title") { focus = .search }
            }
        }.buttonStyle(TheatreGlassButtonStyle()).padding(.top, 40)
            .focused($focus, equals: .recovery)
    }

    private func expandLibrary(_ reader: ScrollViewProxy) -> some View {
        let group = find.matches
        let label = group === find.episodes ? "episodes" : "library titles"
        return Button {
            guard group.films.count > 5 else { return }
            let next = FindTarget.library(group.films[5].id)
            find.scope = group === find.episodes ? .episodes : .library
            Task { @MainActor in
                await Task.yield()
                reader.scrollTo(next)
                focus = next
            }
        } label: {
            FindLine(title: "See all \(group.countLabel) \(label)", detail: "",
                     trailing: "", symbol: "chevron.right")
        }
        .buttonStyle(FindLineStyle()).focused($focus, equals: .showAll)
        .accessibilityIdentifier("find.allLocal")
    }

    @ViewBuilder private func moreLocal(_ reader: ScrollViewProxy) -> some View {
        if find.matches.hasMore {
            if let error = find.matches.moreFailure { Text(error).font(.caption).foregroundStyle(Color.amber) }
            Button(find.matches.loadingMore ? "Loading…" : "More from your library") {
                let group = find.matches
                Task {
                    let loaded = await group.next(room.jelly)
                    guard find.matches === group, focus == .moreLocal,
                          let id = loaded ?? (group.hasMore ? nil : group.films.last?.id) else { return }
                    let target = FindTarget.library(id)
                    reader.scrollTo(target)
                    await Task.yield()
                    focus = target
                }
            }.buttonStyle(TheatreRowButtonStyle()).focused($focus, equals: .moreLocal)
        }
    }

    private var libraryGrid: some View {
        ScrollViewReader { reader in
            ScrollView {
                if find.localKey != find.query { localStatus }
                else if find.local.isEmpty { noResults }
                else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 22), count: 6), spacing: 30) {
                        ForEach(find.local) { film in
                            Button { open(film) } label: {
                                PosterCell(film: film, jelly: room.jelly, width: 191)
                            }
                            .buttonStyle(ArtFocus(caption: true)).focused($focus, equals: .library(film.id))
                            .onPlayPauseCommand { remember(); room.play(film) }
                            .accessibilityIdentifier("find.library." + film.id)
                            .id(FindTarget.library(film.id))
                        }
                    }.padding(.horizontal, 16).padding(.vertical, 20)
                    moreLocal(reader)
                }
            }.clipped().focusSection().onAppear { restoreFocus(reader) }
        }
    }

    private func open(_ item: Film) {
        remember()
        restore = .library(item.id)
        room.open(item)
    }

    private func localRow(_ film: Film) -> some View {
        Button { open(film) } label: {
            FindLine(title: film.searchTitle, detail: film.searchDetail,
                     trailing: "Library", symbol: film.playable ? "play.fill" : film.type == .series ? "tv" : "rectangle.stack.fill")
        }
        .buttonStyle(FindLineStyle())
        .focused($focus, equals: .library(film.id))
        .onPlayPauseCommand { remember(); room.play(film) }
        .accessibilityIdentifier("find.library." + film.id)
        .accessibilityHint(film.playable ? "Select for details. Play Pause starts playback." : "Select to browse.")
    }

    private func fileRow(_ item: CatalogTitle) -> some View {
        let title = find.previews[item.id] ?? item
        let quality = title.releases.count == 1 ? title.releases.first?.profile?.label : nil
        let detail = [title.year.map(String.init), title.kind, title.releaseLabel,
                      title.available == nil ? quality : "In library"]
            .compactMap { $0 }.joined(separator: " · ")
        return Button {
            remember()
            restore = .title(item.id)
            chosen = title
        } label: {
            FindLine(title: title.title, detail: detail, trailing: title.sizeLabel, symbol: "arrow.down.circle")
        }
        .buttonStyle(FindLineStyle()).focused($focus, equals: .title(item.id))
        .accessibilityIdentifier("find.title." + item.id)
    }

    private func remember() {
        let query = find.query
        guard !room.restricted, !query.isEmpty, query.count <= 120 else { return }
        find.history = Array(([query] + find.history.filter { $0.caseInsensitiveCompare(query) != .orderedSame }).prefix(4))
        UserDefaults.standard.set(find.history, forKey: historyKey)
    }
}

private extension Film {
    // Episode names distinguish consecutive hits from the same series.
    var searchTitle: String { type == .episode ? name : title }
    var searchDetail: String {
        guard type == .episode else { return metadata }
        let remaining = progress.map { _ in minutes(duration - position) + " left" }
        return [series, episode, remaining].compactMap { $0 }.joined(separator: " · ")
    }
}

private struct FindLine: View {
    let title: String
    let detail: String
    let trailing: String
    let symbol: String
    var body: some View {
        HStack(spacing: 19) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 30, weight: .semibold)).lineLimit(1)
                if !detail.isEmpty {
                    Text(detail).font(.system(size: 23, weight: .regular)).opacity(0.80).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if trailing.isEmpty { Image(systemName: symbol).font(.system(size: 23, weight: .medium)) }
            else {
                Label(trailing, systemImage: symbol).font(.system(size: 23, weight: .medium))
                    .monospacedDigit().fixedSize()
            }
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, minHeight: 91, maxHeight: 91, alignment: .leading)
        .contentShape(Rectangle())
    }
}

struct FindLineStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Face(content: configuration.label, pressed: configuration.isPressed)
    }
    private struct Face<Content: View>: View {
        @Environment(\.isFocused) var focused
        @Environment(\.accessibilityReduceMotion) var reduceMotion
        let content: Content
        let pressed: Bool
        var body: some View {
            content.foregroundStyle(focused ? TheatreTheme.obsidian : Color.linen)
                .background(focused ? Color.linen : TheatreTheme.surface.opacity(0.76), in: RoundedRectangle(cornerRadius: 16))
                .scaleEffect(reduceMotion ? 1 : pressed ? 0.985 : focused ? 1.018 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: focused)
        }
    }
}

private struct FindInspector: View {
    @Environment(Room.self) private var room
    let session: FindSession
    let local: Bool
    let files: Bool

    private var target: FindTarget? {
        let chosen = session.selection
        switch chosen {
        case .library(let id) where local && session.local.contains(where: { $0.id == id }): return chosen
        case .title(let id) where files && session.results.contains(where: { $0.id == id }): return chosen
        default:
            if local, session.localKey == session.query, let film = session.local.first { return .library(film.id) }
            if files, session.pageKey == session.criteria, let item = session.results.first { return .title(item.id) }
            return nil
        }
    }

    @ViewBuilder var body: some View {
        switch target {
        case .library(let id):
            if let film = session.local.first(where: { $0.id == id }) {
                VStack(alignment: .leading, spacing: 20) {
                    Text("In your library").foregroundStyle(Color.amber).font(.system(size: 26, weight: .semibold))
                    HStack(alignment: .center, spacing: 32) {
                        PosterTile(film: film, jelly: room.jelly, width: 214)
                        VStack(alignment: .leading, spacing: 20) {
                            Text(film.searchTitle).font(.system(size: 46, weight: .semibold, design: .serif))
                                .lineLimit(4).minimumScaleFactor(0.68)
                            Text(film.type == .episode ? film.searchDetail : film.summary)
                                .font(.system(size: 26)).lineLimit(3).foregroundStyle(TheatreTheme.secondaryText)
                            if film.playable {
                                Label(film.progress == nil ? "Play" : "Resume", systemImage: "playpause.circle")
                                    .font(.system(size: 25, weight: .medium))
                            }
                        }
                    }
                    if !film.synopsis.isEmpty {
                        Text(film.synopsis).lineLimit(5).lineSpacing(5).font(.system(size: 27))
                            .foregroundStyle(Color.linen.opacity(0.90))
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        case .title(let id):
            if let item = session.results.first(where: { $0.id == id }) {
                let info = session.previews[id] ?? item
                VStack(alignment: .leading, spacing: 20) {
                    Text("FileList").foregroundStyle(Color.amber).font(.system(size: 26, weight: .semibold))
                    FindTitleInfo(movie: info, film: session.libraryMatch(info), compact: true)
                    if !info.releases.isEmpty {
                        Label(info.releases.count == 1 ? "Review download" : "Compare versions", systemImage: "circle.inset.filled")
                            .font(.system(size: 25, weight: .medium))
                    }
                }
                .task(id: item.id) { await session.preview(item, api: room.downloads.api) }
            }
        default: Color.clear
        }
    }
}


private struct FindFilters: View {
    @Binding var filters: [String: String]
    private static let options: [(String, String, [(String, String)])] = [
        ("media", "Type", [("movie", "Movies"), ("series", "Series")]),
        ("quality", "Quality", [("2160p", "4K"), ("1080p", "1080p"), ("small", "720p or less")]),
        ("size", "Size", [("5", "Up to 5 GB"), ("15", "Up to 15 GB"), ("30", "Up to 30 GB")]),
        ("sort", "Sort", [("smallest", "Smallest"), ("seeds", "Most seeds"), ("recent", "Recent uploads"), ("year", "Release year")])
    ]

    static func summary(_ filters: [String: String]) -> String {
        var labels = options.compactMap { key, _, choices in choices.first { $0.0 == filters[key] }?.1 }
        if filters["free"] != nil { labels.append("Freeleech") }
        if filters["new"] != nil { labels.append("Missing titles") }
        return labels.joined(separator: " · ")
    }

    var body: some View {
        Menu {
            ForEach(Self.options.indices, id: \.self) { i in
                let (key, name, choices) = Self.options[i]
                Menu(name) {
                    Button(key == "sort" ? "Default" : "Any") { filters[key] = nil }
                    ForEach(choices.indices, id: \.self) { j in
                        let (value, label) = choices[j]
                        Button { filters[key] = value } label: {
                            if filters[key] == value { Label(label, systemImage: "checkmark") }
                            else { Text(label) }
                        }
                    }
                }
            }
            flag("free", "Freeleech only")
            flag("new", "Missing titles only")
            if !filters.isEmpty { Button("Clear filters") { filters = [:] } }
        } label: {
            Label(filters.isEmpty ? "FileList filters" : "FileList filters (\(filters.count))",
                  systemImage: "slider.horizontal.3")
        }.buttonStyle(TheatreGlassButtonStyle(selected: !filters.isEmpty))
    }

    private func flag(_ key: String, _ label: String) -> some View {
        Button { filters[key] = filters[key] == nil ? "1" : nil } label: {
            if filters[key] != nil { Label(label, systemImage: "checkmark") }
            else { Text(label) }
        }
    }
}

struct Downloads: View {
    var switchTo: (Place) -> Void = { _ in }
    private enum Target: Hashable { case refresh, storage, job(String) }
    @Environment(\.sectionEntry) private var enter
    @FocusState private var target: Target?
    @State private var refreshing = false
    @State private var updated: Date?
    @State private var choices: Job?
    @Environment(Room.self) var room
    @State private var cancel: Job?
    @State private var storage = false
    @Environment(\.scenePhase) var phase
    var q: Acquisition { room.downloads }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Downloads").font(.system(size: 50, weight: .bold))
                    if let state = q.state {
                        Text(gigabytes(state.downloadable_gb) + " available for downloads")
                            .font(.system(size: 26, weight: .medium)).foregroundStyle(TheatreTheme.secondaryText)
                    }
                }
                Spacer()
                if refreshing { ProgressView() }
                else if let updated {
                    Text("Updated \(updated.formatted(date: .omitted, time: .shortened))")
                        .foregroundStyle(TheatreTheme.secondaryText).font(.caption)
                }
                if room.archive.canManage {
                    Button { room.path.append(CloudRoute.archived) } label: {
                        Label(room.archive.moving ? "Transfers" : "Archived", systemImage: "icloud")
                    }
                    .accessibilityIdentifier("downloads.archived")
                }
                if q.state?.can_manage_storage == true {
                    Button { storage = true } label: { Label("Storage", systemImage: "externaldrive") }
                        .focused($target, equals: .storage)
                }
                Button { refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .focused($target, equals: .refresh)
            }
            .buttonStyle(TheatreGlassButtonStyle())
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 35).focusSection()
            if let error = q.failure {
                if q.state == nil {
                    ContentUnavailableView {
                        Label("Couldn’t load downloads", systemImage: "wifi.exclamationmark")
                    } description: { Text(error) } actions: {
                        Button("Try again") { refresh() }.buttonStyle(TheatreGlassButtonStyle())
                    }
                } else {
                    Text(error).font(.body).foregroundStyle(Color.amber).padding(.horizontal, 35)
                }
            }
            if let state = q.state {
                if state.jobs.isEmpty {
                    ContentUnavailableView {
                        Label("No downloads yet", systemImage: "arrow.down.circle")
                    } description: {
                        Text("Choose a title in Find to see its available versions.")
                    } actions: {
                        Button("Go to Find") { switchTo(.find) }.buttonStyle(TheatrePrimaryButtonStyle())
                    }
                } else {
                    jobList(state)
                }
            } else if q.failure == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: enter) { _, _ in
            target = q.state?.can_manage_storage == true ? .storage : .refresh
        }
        .onChange(of: q.state?.jobs.map(\.id)) { _, rows in
            if case let .job(id) = target, rows?.contains(id) == false { target = .refresh }
        }
        .task(id: phase) { if phase == .active { await q.monitor() }}
        .navigationDestination(isPresented: $storage) { StoragePage(required: nil) }
        .confirmationDialog(choices?.name ?? "Download", isPresented: Binding(
            get: { choices != nil }, set: { if !$0 { choices = nil } }
        ), titleVisibility: .visible, presenting: choices) { job in
            if let id = job.watch {
                Button("Watch") { Task { await room.byID(id, autoplay: true) } }
            }
            Button("Review cancellation") { cancel = job }
            Button("Back", role: .cancel) {}
        }
        .fullScreenCover(item: $cancel) { j in RemovalView(id: j.hash, cancel: true) { _ in cancel = nil
            Task { await q.refresh() }}.environment(room) }
    }

    private func jobList(_ state: QueueState) -> some View {
        GeometryReader { bounds in
            let gap: CGFloat = 14
            let pitch = floor((bounds.size.height - 34 + gap) / 5)
            let height = max(124, pitch - gap)
            ScrollView {
                LazyVStack(spacing: gap) {
                    ForEach(state.jobs) { job in
                        jobButton(job, in: state, height: height)
                    }
                }.padding(.horizontal, 34).padding(.vertical, 17)
            }
            .scrollTargetBehavior(RowStops(pitch: height + gap))
            .scrollIndicators(.hidden)
            .focusSection()
        }.clipped()
    }

    private func jobButton(_ job: Job, in state: QueueState, height: CGFloat) -> some View {
        let canCancel = state.can_cancel_downloads && ((job.progress_percent ?? 0) < 100 || job.cancellation != nil)
        let play = job.media_type == "series" && job.stream?.watch == nil ? "Episodes" : "Play"
        let action = canCancel ? (job.watch == nil ? "Manage" : "Options") : (job.watch == nil ? "Refresh" : play)
        return Button {
            if canCancel && job.watch == nil { cancel = job }
            else if canCancel { choices = job }
            else if let id = job.watch { Task { await room.byID(id, autoplay: true) } }
            else { Task { await q.refresh() } }
        } label: {
            DownloadRow(job: job, action: action).frame(height: height - 22)
        }
        .buttonStyle(TheatreRowButtonStyle(inset: 11))
        .focused($target, equals: .job(job.id))
        .accessibilityIdentifier("download." + job.id)
        .contextMenu {
            if room.archive.canManage && (job.progress_percent ?? 0) >= 100 &&
                job.available != nil && job.deleting != true && job.cancellation == nil {
                Button("Move to cloud…") { room.path.append(CloudRoute.move(.job(job.id))) }
            }
        }
        .onPlayPauseCommand {
            if let id = job.watch { Task { await room.byID(id, autoplay: true) } }
        }
        .onMoveCommand { direction in
            if direction == .left { switchTo(.library) }
            if direction == .right { switchTo(.settings) }
        }
    }

    private func refresh() {
        guard !refreshing else { return }
        refreshing = true
        Task {
            await q.refresh()
            if q.failure == nil { updated = .now }
            refreshing = false
        }
    }
}

private struct DownloadRow: View {
    @Environment(Room.self) private var room
    let job: Job
    let action: String

    @State private var still: UIImage?
    @State private var stillID: String?
    private var complete: Bool { (job.progress_percent ?? 0) >= 100 }
    private var progress: Double { max(0, min(1, (job.progress_percent ?? 0) / 100)) }
    private var detail: String {
        if complete && job.deleting != true && job.cancellation == nil {
            if job.available == nil { return "Adding to your library" }
            var parts = ["In your library"]
            if let ratio = job.ratio, ratio > 0 { parts.append(String(format: "Ratio %.2f", ratio)) }
            if let seconds = job.seeding_seconds, seconds > 0 {
                let elapsed = Duration.seconds(seconds).formatted(.units(allowed: [.days, .hours, .minutes],
                                                                       width: .abbreviated, maximumUnitCount: 2))
                parts.append("Shared for " + elapsed)
            }
            return parts.joined(separator: "   ·   ")
        }
        return job.summary
    }

    var body: some View {
        HStack(spacing: 32) {
            Group {
                if let still, stillID == job.watch {
                    Image(uiImage: still).resizable().scaledToFill().frame(width: 164, height: 92)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                } else {
                    ZStack {
                        if !complete {
                            Circle().stroke(.primary.opacity(0.18), lineWidth: 6)
                            Circle().trim(from: 0, to: progress)
                                .stroke(.primary, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }
                        Image(systemName: complete ? (job.watch != nil ? "checkmark.circle.fill" : "clock") : "arrow.down")
                            .font(.system(size: complete ? 52 : 30, weight: .semibold))
                    }.frame(width: 65, height: 65).frame(width: 164, height: 92)
                }
            }
            .accessibilityHidden(true)
            .task(id: job.watch) {
                guard let id = job.watch else { still = nil; stillID = nil; return }
                let api = room.jelly
                for type in ["Backdrop", "Primary"] {
                    if Task.isCancelled { return }
                    let image = await Artwork.shared.fetch(api.image(id, type: type, width: 360),
                                                            profile: api.profile, maxWidth: 420)
                    guard !Task.isCancelled else { return }
                    if let image { still = image; stillID = id; return }
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(job.name).font(.system(size: 31, weight: .semibold)).lineLimit(1)
                Text(detail).font(.system(size: 25)).opacity(0.85).lineLimit(1)
                if !complete && still != nil {
                    ProgressView(value: progress).tint(.primary).frame(maxWidth: 620)
                }
                if let release = job.release, !release.isEmpty {
                    Text(release).font(.system(size: 21)).opacity(0.75).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            Label(action, systemImage: action == "Play" ? "play.fill" : action == "Refresh" ? "arrow.clockwise" : "chevron.right")
                .fixedSize()
        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
}

struct StoragePage: View {
    @Environment(Room.self) var room
    @Environment(\.dismiss) private var dismiss
    let required: Double?
    var releaseTitle: String? = nil
    @FocusState private var selectedItem: String?
    @State private var items: Inventory?
    @State private var chosen: Stored?
    @State private var pinChange: Stored?
    @State private var moveTarget: ArchiveTarget?
    @State private var message: String?
    @State private var working = false
    var body: some View {
        ZStack {
            TheatreTheme.obsidian.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 24) {
                HStack(spacing: 28) {
                    Button { dismiss() } label: { Image(systemName: "chevron.left") }.accessibilityLabel("Back")
                    Text("Storage").font(.system(size: 50, weight: .bold))
                    Spacer()
                    Button("Refresh inventory") { Task { await refresh() } }
                }.buttonStyle(TheatreGlassButtonStyle()).focusSection()
                if let items, items.total_bytes > 0 {
                    VStack(alignment: .leading, spacing: 16) {
                        ProgressView(value: min(1, max(0, items.used_bytes / items.total_bytes))).tint(Color.amber)
                        HStack {
                            Text(gigabytes(items.free_bytes / 1e9) + " free of " + gigabytes(items.total_bytes / 1e9))
                            Spacer()
                            if let room = room.downloads.state {
                                Text(gigabytes(room.downloadable_gb) + " available after reservations")
                            }
                        }.font(.system(size: 26)).foregroundStyle(TheatreTheme.secondaryText)
                    }.padding(.vertical, 16)
                }
                if let required, let space = room.downloads.state?.downloadable_gb {
                    let detail = releaseTitle.map { " for " + $0 } ?? ""
                    Text(required > space ? "Need another " + gigabytes(required - space) + detail : "This version fits now.")
                        .foregroundStyle(Color.amber).lineLimit(1).truncationMode(.tail)
                }
                if let message {
                    if items == nil {
                        ContentUnavailableView {
                            Label("Storage unavailable", systemImage: "externaldrive.badge.exclamationmark")
                        } description: { Text(message) } actions: {
                            Button("Try again") { Task { await refresh() } }.buttonStyle(TheatreGlassButtonStyle())
                        }
                    } else { Text(message).foregroundStyle(Color.amber) }
                }
                if working && items == nil { ProgressView() }
                if let items {
                    ScrollView {
                        LazyVStack(spacing: 15) {
                            ForEach(items.titles) { title in
                                storageRow(title)
                            }
                        }.padding(.horizontal, 27).padding(.vertical, 16)
                    }.focusSection()
                    if items.items.isEmpty && !working { Text("No items to manage.").foregroundStyle(TheatreTheme.secondaryText) }
                }
            }.padding(.horizontal, 45)
        }
        .task {
            let firstVisit = items == nil
            await refresh()
            if firstVisit, required != nil, !Task.isCancelled {
                selectedItem = items?.titles.first(where: \.canReview)?.id
            }
        }
        .navigationDestination(item: $moveTarget) { CloudMove(target: $0) }
        .onChange(of: moveTarget) { _, value in if value == nil { Task { await refresh() } } }
        .confirmationDialog(pinChange.map { ($0.pinned == true ? "Unpin " : "Pin ") + $0.title + "?" } ?? "",
                            isPresented: Binding(get: { pinChange != nil }, set: { if !$0 { pinChange = nil } }),
                            titleVisibility: .visible, presenting: pinChange) { entry in
            Button("Cancel", role: .cancel) {}
            Button(entry.pinned == true ? "Unpin" : "Pin to server", role: entry.pinned == true ? .destructive : nil) {
                Task {
                    do {
                        try await room.archive.configure(target: .storage(entry.id), enabled: entry.pinned != true)
                        await refresh()
                    } catch { message = explain(error) }
                }
            }
        } message: { entry in
            Text(entry.pinned == true ? "Automatic archiving can move this title after it’s watched." :
                "Automatic archiving will skip this title for everyone, including future episodes of a show.")
        }
        .fullScreenCover(item: $chosen) { v in
            RemovalView(id: v.id, cancel: false) { removed in
                chosen = nil
                if removed { Task { await refresh()
                    if
                        let required, room.downloads.failure == nil, let space = room.downloads.state?.downloadable_gb,
                        space >= required { dismiss() }}}
            }.environment(room)
        }
    }

    @ViewBuilder
    private func storageRow(_ title: Inventory.Title) -> some View {
        Group {
            if room.archive.canManage {
                Menu {
                    if title.item.kind == "series" || title.item.kind == "movie" {
                        Button(title.item.pinned == true ? "Unpin…" : "Pin to server…") { pinChange = title.item }
                    }
                    if title.seasons.isEmpty {
                        Button("Move to cloud…") { moveTarget = .storage(title.id) }.disabled(!title.item.deletable)
                        Button("Review removal…") { chosen = title.item }.disabled(!title.item.deletable)
                    } else {
                        Menu("Move to cloud…") {
                            ForEach(title.seasons) { entry in moveOption(entry) }
                            Divider()
                            moveOption(title.item)
                        }
                        Menu("Review removal…") {
                            ForEach(title.seasons) { entry in reviewOption(entry) }
                            Divider()
                            reviewOption(title.item)
                        }
                    }
                } label: { storageLabel(title) }
            } else if title.seasons.isEmpty {
                Button { chosen = title.item } label: { storageLabel(title) }
            } else {
                Menu {
                    ForEach(title.seasons) { entry in reviewOption(entry) }
                    Divider()
                    reviewOption(title.item)
                } label: { storageLabel(title) }
            }
        }
        .buttonStyle(TheatreRowButtonStyle())
        .disabled(working || (!title.canReview && !(room.archive.canManage && ["movie","series"].contains(title.item.kind ?? ""))))
        .focused($selectedItem, equals: title.id)
        .accessibilityIdentifier("storage." + title.id)
    }

    private func moveOption(_ entry: Stored) -> some View {
        let detail = entry.deletable ? gigabytes(entry.reclaimable_bytes / 1e9) : entry.problem ?? "Unavailable"
        return Button(entry.scope + " · " + detail) { moveTarget = .storage(entry.id) }
            .disabled(!entry.deletable)
    }

    private func reviewOption(_ entry: Stored) -> some View {
        let detail = entry.deletable ? gigabytes(entry.reclaimable_bytes / 1e9) : entry.problem ?? "Unavailable"
        return Button(entry.scope + " · " + detail) { chosen = entry }
            .disabled(!entry.deletable)
    }

    private func storageLabel(_ title: Inventory.Title) -> some View {
        let entry = title.item
        let options = !title.seasons.isEmpty
        let count = title.seasons.count
        let scope = options ? (count == 1 ? "1 season" : "\(count) seasons") : entry.scope
        return HStack(spacing: 28) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    if entry.pinned == true { Image(systemName: "pin.fill").accessibilityLabel("Pinned") }
                    Text(entry.title + " · " + scope).lineLimit(1)
                }
                Text(title.reviewHint).font(.caption).lineLimit(2)
            }
            Spacer(minLength: 10)
            VStack(alignment: .trailing) {
                if let recoverable = title.maximumRecovery {
                    Text((options ? "Up to " : "≈ ") + gigabytes(recoverable / 1e9) + " recoverable")
                    if abs(entry.stored_bytes - recoverable) >= 10_000_000 {
                        Text(gigabytes(entry.stored_bytes / 1e9) + " stored").font(.caption)
                    }
                } else {
                    Text(gigabytes(entry.stored_bytes / 1e9) + " stored")
                }
            }.fixedSize()
            if options { Image(systemName: "chevron.up.chevron.down").font(.caption) }
        }
    }

    func refresh() async {
        guard !working else { return }
        working = true
        defer { working = false }
        do { items = try await room.downloads.api.inventory()
            message = nil
            await room.downloads.refresh() } catch { message = explain(error) }
    }
}

struct RemovalView: View {
    @Environment(Room.self) var room
    let id: String
    let cancel: Bool
    let close: (Bool) -> Void
    @State private var plan: Removal?
    @State private var expires: Date?
    @State private var failed: String?
    @State private var sending = false
    @State private var confirm = false
    var body: some View {
        ZStack {
            EmptyStage()
            VStack(alignment: .leading, spacing: 26) {
                if let plan {
                    Text(plan.title).font(.system(size: 59, weight: .semibold, design: .serif)).lineLimit(2)
                    Text(plan.scope).font(.body).foregroundStyle(TheatreTheme.secondaryText)
                    Text((cancel ? "Cancel this download?" : "Remove this from the server?")).font(.title2)
                    Text("Estimated recovery " + gigabytes(plan.reclaimable_bytes / 1e9)).foregroundStyle(Color.amber)
                    if !plan.notes.isEmpty {
                        ScrollView {
                            Text(plan.notes.joined(separator: "\n")).frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(maxHeight: min(250, 58 * CGFloat(plan.notes.count + 1)))
                    }
                    Text(plan.notes.contains { $0.localizedCaseInsensitiveContains("seed") }
                         ? "Removal is permanent." : "Removal is permanent. Any listed downloads will stop seeding.")
                        .font(.headline)
                    HStack {
                        Button(cancel ? "Keep downloading" : "Keep this title") { close(false) }.buttonStyle(TheatreGlassButtonStyle())
                        Button(cancel ? "Stop and remove…" : "Remove permanently…") { confirm = true }
                            .buttonStyle(TheatreGlassButtonStyle(destructive: true))
                    }.disabled(sending)
                } else if let failed {
                    Text(failed)
                    Button("Back to review") { close(true) }.buttonStyle(FoyerButton())
                } else { ProgressView("Checking files…") }
            }.frame(maxWidth: 1200)
        }.task {
            do { let result = try await room.downloads.api.review(id, cancel: cancel)
                plan = result
                expires = Date().addingTimeInterval(Double(result.expires_in_seconds)) } catch { failed = explain(error) }
        }
        .interactiveDismissDisabled(sending)
        .confirmationDialog("Permanently remove " + (plan.map { $0.title + " · " + $0.scope } ?? "this selection") + "?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Keep", role: .cancel) {}
            Button("Remove permanently", role: .destructive) { commit() }
        }
    }

    func commit() {
        guard let plan,!sending, let expires, expires > Date() else { failed = "Preview expired. Review the current selection again."
            self.plan = nil
            return }
        sending = true
        Task {
            do {
                let result = try await room.downloads.api.remove(plan.token, cancel: cancel)
                guard result.deleted else { throw Failure("Removal was not confirmed. Refresh the inventory.") }
                close(true)
            } catch { failed = explain(error) + " Refresh before trying again."
                self.plan = nil
                sending = false }
        }
    }
}
