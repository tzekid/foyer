import SwiftUI

struct FindCriteria: Equatable {
    let query: String
    let filters: [String: String]
}

// Owned by the room, so leaving Find and coming back keeps the search and pages on this profile.
@MainActor @Observable
final class FindSession {
    var term = ""
    var filters = [String: String]()
    var history = [String]()
    var currentID: String?
    var local = [Film]()
    var page: CatalogPage?
    var previews = [String: CatalogTitle]()
    var localFailure: String?
    var catalogFailure: String?
    var pageFailure: String?
    var localKey: String?
    var pageKey: FindCriteria?
    var more = false
    var needsRefresh = false
    var query: String { term.trimmingCharacters(in: .whitespacesAndNewlines) }
    var criteria: FindCriteria { FindCriteria(query: query, filters: filters) }

    var results: [CatalogTitle] {
        let values = page?.movies ?? []
        guard filters["sort"] == "year" else { return values }
        return values.sorted { ($0.year ?? 0) > ($1.year ?? 0) }
    }

    func libraryMatch(_ title: CatalogTitle) -> Film? {
        guard localKey == query else { return nil }
        if let id = title.available?.id, let match = local.first(where: { $0.id == id }) { return match }
        guard let imdb = title.imdb, !imdb.isEmpty else { return nil }
        let matches = local.filter {
            $0.imdb == imdb && $0.type == (title.media_type == "series" ? .series : .movie)
        }
        return matches.count == 1 ? matches.first : nil
    }

    func loadLibrary(_ jelly: Jelly, linked: Bool) async {
        let key = query
        guard key != localKey else { return }
        localKey = nil
        localFailure = nil
        local = []
        guard !key.isEmpty || !linked else { localKey = key; return }
        do {
            if !key.isEmpty { try await Task.sleep(for: .milliseconds(210)) }
            let items = try await jelly.library(.movies, query: key, limit: 65)
            guard !Task.isCancelled, key == query else { return }
            local = items
            localKey = key
        } catch {
            if !Task.isCancelled, key == query { localFailure = explain(error) }
        }
    }

    func loadCatalog(_ api: FileList) async {
        let key = criteria
        guard key != pageKey || needsRefresh else { return }
        needsRefresh = false
        pageKey = nil
        page = nil
        previews.removeAll()
        currentID = nil
        catalogFailure = nil
        pageFailure = nil
        more = false
        do {
            if !key.query.isEmpty { try await Task.sleep(for: .milliseconds(390)) }
            let result = try await api.catalog(key.query, filters: key.filters)
            guard !Task.isCancelled, key == criteria else { return }
            page = result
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
            page = updated
            previews.removeAll()
            return updated.movies.dropFirst(old.movies.count).first?.id
        } catch {
            if key == criteria, cursor == page?.next_cursor { pageFailure = explain(error) }
            return nil
        }
    }

    func preview(_ item: CatalogTitle, api: FileList) async {
        guard previews[item.id] == nil else { return }
        do {
            try await Task.sleep(for: .milliseconds(350))
            let value = try await api.details(item.id)
            guard !Task.isCancelled, item.id == value.id, pageKey == criteria else { return }
            previews[item.id] = value
        } catch {
            // A missing synopsis or poster must leave the catalog row actionable.
        }
    }
}

struct Discover: View {
    private enum Target: Hashable {
        case search, library(String), title(String), more
    }

    @Environment(Room.self) private var room
    @Environment(\.sectionStep) private var sectionStep
    @Environment(\.sectionEntry) private var sectionEntry
    @FocusState private var focus: Target?
    @State private var restore: Target?
    @State private var requests = false
    @State private var chosen: CatalogTitle?
    private var find: FindSession { room.find }
    private var linked: Bool { room.privateTools }
    private var historyKey: String { "recent.search." + room.jelly.profile.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            controls
            if find.query.isEmpty, !find.history.isEmpty, !room.restricted { recent }
            if !linked || !find.query.isEmpty { library }
            if linked { catalog }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 22)
        .onAppear {
            if !room.restricted {
                find.history = UserDefaults.standard.stringArray(forKey: historyKey) ?? []
            }
            if let restore {
                focus = find.needsRefresh ? .search : restore
                self.restore = nil
            }
        }
        .task(id: find.query) { await find.loadLibrary(room.jelly, linked: linked) }
        .task(id: find.criteria) { if linked { await find.loadCatalog(room.downloads.api) } }
        .onChange(of: sectionEntry) { _, _ in focus = .search }
        .onChange(of: focus) { _, target in
            if case let .title(id) = target { find.currentID = id }
        }
        .navigationDestination(isPresented: $requests) { Requests(term: find.query) }
        .navigationDestination(item: $chosen) { Versions(initial: $0) }
    }

    private var controls: some View {
        @Bindable var model = find
        return HStack(spacing: 24) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(TheatreTheme.secondaryText)
                    .padding(.leading, 24).accessibilityHidden(true)
                TextField(linked ? "Search your library and FileList" : "Search movies and series", text: $model.term)
                    .accessibilityIdentifier("find").autocorrectionDisabled().submitLabel(.search)
                    .focused($focus, equals: .search).onSubmit { remember() }
            }
            .frame(maxWidth: linked ? .infinity : 1040)
            .background(TheatreTheme.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(TheatreTheme.hairline, lineWidth: 1).allowsHitTesting(false))
            if !find.term.isEmpty {
                Button("Clear") { find.term = ""; focus = .search }
                    .buttonStyle(TheatreGlassButtonStyle())
            }
            if linked { FindFilters(filters: $model.filters) }
            if !room.restricted && room.desk.connected {
                Button("Request via Seerr") { remember(); requests = true }
                    .buttonStyle(TheatreGlassButtonStyle())
            }
        }.frame(maxWidth: .infinity, alignment: .leading).focusSection()
    }

    private var recent: some View {
        HStack(spacing: 18) {
            Text("Recent searches").font(.caption).foregroundStyle(TheatreTheme.secondaryText)
            ForEach(find.history.prefix(4), id: \.self) { value in
                Button { find.term = value; focus = .search } label: {
                    Text(value).lineLimit(1).frame(maxWidth: 232)
                }
            }
            Button("Clear history") {
                find.history = []
                UserDefaults.standard.removeObject(forKey: historyKey)
                focus = .search
            }
        }.buttonStyle(TheatreGlassButtonStyle(compact: true)).focusSection()
    }

    @ViewBuilder private var library: some View {
        if let message = find.localFailure {
            HStack {
                Text(message).font(.caption)
                Button("Retry library") { Task { await find.loadLibrary(room.jelly, linked: linked) } }
                    .buttonStyle(TheatreGlassButtonStyle(compact: true))
            }
        } else if find.localKey != find.query {
            ProgressView("Searching library…").font(.caption)
        } else if find.local.isEmpty {
            Text(find.query.isEmpty ? "Search by movie or series title." : "No matches in your library.")
                .font(.caption).foregroundStyle(TheatreTheme.secondaryText)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                TheatreSectionHeader(title: find.query.isEmpty ? "Movies in your library" : "In your library")
                if linked {
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 28) {
                            ForEach(find.local) { item in libraryTile(item) }
                        }.padding(.horizontal, 16).padding(.vertical, 12)
                    }.frame(height: 168).scrollIndicators(.hidden).focusSection()
                } else {
                    ScrollView {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 30), count: 6), spacing: 38) {
                            ForEach(find.local) { item in libraryTile(item) }
                        }.padding(18)
                    }.focusSection()
                }
            }
        }
    }

    private func libraryTile(_ item: Film) -> some View {
        Button {
            remember()
            restore = .library(item.id)
            room.open(item)
        } label: {
            if linked {
                HStack(spacing: 20) {
                    PosterTile(film: item, jelly: room.jelly, width: 96)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(item.title).font(.system(size: 28, weight: .semibold)).lineLimit(2)
                        Text(item.summary).font(.system(size: 23)).foregroundStyle(TheatreTheme.secondaryText).lineLimit(2)
                    }.frame(width: 335, alignment: .leading)
                }.padding(.trailing, 20).background(TheatreTheme.surface, in: RoundedRectangle(cornerRadius: 16))
            } else {
                PosterCell(film: item, jelly: room.jelly, width: 231)
            }
        }
        .buttonStyle(ArtFocus(caption: !linked)).focused($focus, equals: .library(item.id))
        .onPlayPauseCommand { remember(); room.play(item) }
        .accessibilityIdentifier("find.library." + item.id)
    }

    private var catalog: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                TheatreSectionHeader(title: find.query.isEmpty && find.filters["sort"] == nil
                                     ? "New on FileList" : "Download from FileList")
                if !find.filters.isEmpty {
                    Text(FindFilters.summary(find.filters)).font(.caption).lineLimit(1)
                        .foregroundStyle(Color.amber).layoutPriority(1)
                }
            }
            if let message = find.catalogFailure {
                HStack(spacing: 30) {
                    Text(message).font(.body)
                    Button("Retry FileList") { Task { await find.loadCatalog(room.downloads.api) } }
                        .buttonStyle(TheatreGlassButtonStyle())
                }
            } else if find.pageKey != find.criteria {
                ProgressView("Loading FileList…").padding(.top, 28)
            } else if find.page?.movies.isEmpty == true && find.page?.next_cursor == nil {
                HStack(spacing: 30) {
                    Text("No matching downloads.").font(.body).foregroundStyle(TheatreTheme.secondaryText)
                    if !find.filters.isEmpty {
                        Button("Clear filters") { find.filters = [:] }.buttonStyle(TheatreGlassButtonStyle())
                    }
                }
            } else {
                catalogResults
            }
        }
    }

    private var catalogResults: some View {
        let rows = find.results
        let highlighted = rows.first(where: { $0.id == find.currentID }) ?? rows.first
        return HStack(alignment: .top, spacing: 52) {
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 14) {
                        ForEach(rows) { item in
                            result(item).id(item.id)
                        }
                        if let failure = find.pageFailure {
                            Text(failure).font(.caption).foregroundStyle(Color.amber)
                            Button("Refresh results") {
                                find.pageKey = nil
                                Task { await find.loadCatalog(room.downloads.api) }
                            }.buttonStyle(TheatreRowButtonStyle())
                        }
                        if let cursor = find.page?.next_cursor {
                            Button(find.more ? "Loading…" : "More titles") {
                                Task {
                                    if let id = await find.loadMore(room.downloads.api, cursor: cursor), focus == .more {
                                        reader.scrollTo(id, anchor: .center)
                                        focus = .title(id)
                                    }
                                }
                            }.buttonStyle(TheatreRowButtonStyle()).focused($focus, equals: .more)
                        }
                    }.padding(.vertical, 14).padding(.horizontal, 18)
                }.focusSection()
                .onAppear {
                    if let id = find.currentID { reader.scrollTo(id, anchor: .center) }
                }
            }
            .onMoveCommand { direction in
                if direction == .left { sectionStep(-1) }
                if direction == .right { sectionStep(1) }
            }

            if let item = highlighted {
                let title = find.previews[item.id] ?? item
                FindTitleInfo(movie: title, film: find.libraryMatch(title), compact: true)
                    .padding(.top, 16)
                    .frame(width: 696, alignment: .leading)
                    .task(id: item.id) { await find.preview(item, api: room.downloads.api) }
            }
        }
    }

    private func result(_ item: CatalogTitle) -> some View {
        let title = find.previews[item.id] ?? item
        let match = title.available != nil || find.libraryMatch(title) != nil
        let quality = title.releases.count == 1 ? title.releases.first?.profile?.label : nil
        return Button {
            remember()
            restore = .title(item.id)
            chosen = title
        } label: {
            HStack(spacing: 22) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(title.title).font(.system(size: 30, weight: .semibold)).lineLimit(1)
                    Text([title.year.map(String.init), title.kind, title.releaseLabel,
                          match ? "In library" : quality]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 23)).lineLimit(1).opacity(0.82)
                }
                Spacer(minLength: 4)
                Text(title.sizeLabel).font(.system(size: 24, weight: .medium)).fixedSize()
                Image(systemName: "chevron.right").font(.system(size: 21, weight: .semibold))
            }
        }
        .buttonStyle(TheatreRowButtonStyle(selected: find.currentID == item.id))
        .focused($focus, equals: .title(item.id))
        .accessibilityIdentifier("find.title." + item.id)
    }

    private func remember() {
        let query = find.query
        guard !room.restricted, !query.isEmpty, query.count <= 120 else { return }
        find.history = Array(([query] + find.history.filter { $0.caseInsensitiveCompare(query) != .orderedSame }).prefix(4))
        UserDefaults.standard.set(find.history, forKey: historyKey)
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
            if let error = q.failure { Text(error).font(.body).padding(.horizontal, 35) }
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
                ScrollView {
                    LazyVStack(spacing: 16) {
                        ForEach(state.jobs) { job in
                            let canCancel = state.can_cancel_downloads && ((job.progress_percent ?? 0) < 100 || job.cancellation != nil)
                            let play = job.media_type == "series" && job.stream?.watch == nil ? "Episodes" : "Play"
                            Button {
                                if canCancel && job.watch == nil { cancel = job }
                                else if canCancel { choices = job }
                                else if let id = job.watch { Task { await room.byID(id, autoplay: true) } }
                                else { Task { await q.refresh() } }
                            } label: {
                                DownloadRow(job: job, action: canCancel ? (job.watch == nil ? "Manage" : "Options") : (job.watch == nil ? "Refresh" : play))
                            }
                            .buttonStyle(TheatreRowButtonStyle())
                            .focused($target, equals: .job(job.id))
                            .accessibilityIdentifier("download." + job.id)
                            .onPlayPauseCommand {
                                if let id = job.watch { Task { await room.byID(id, autoplay: true) } }
                            }
                            .onMoveCommand { direction in
                                if direction == .left { switchTo(.library) }
                                if direction == .right { switchTo(.settings) }
                            }
                        }
                    }.padding(.horizontal, 34).padding(.vertical, 17)
                }.focusSection()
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
            if let seconds = job.seeding_seconds, seconds > 0 { parts.append("Shared for " + minutes(seconds)) }
            return parts.joined(separator: "   ·   ")
        }
        return job.summary
    }

    var body: some View {
        HStack(spacing: 32) {
            Group {
                if let still, stillID == job.watch {
                    Image(uiImage: still).resizable().scaledToFill().frame(width: 191, height: 108)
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
                    }.frame(width: 65, height: 65).frame(width: 92, height: 108)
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
            VStack(alignment: .leading, spacing: 8) {
                Text(job.name).font(.system(size: 34, weight: .semibold)).lineLimit(1)
                Text(detail).font(.system(size: 26)).opacity(0.82).lineLimit(1)
                if !complete && still != nil {
                    ProgressView(value: progress).tint(.primary).frame(maxWidth: 620)
                }
                if let release = job.release, !release.isEmpty {
                    Text(release).font(.system(size: 23)).opacity(0.75).lineLimit(1).truncationMode(.middle)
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
                if let message { Text(message) }
                if working { ProgressView() }
                if let items {
                    ScrollView {
                        LazyVStack(spacing: 15) {
                            ForEach(items.items) { entry in
                                Button { chosen = entry } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 6) {
                                            Text(entry.title + " · " + entry.scope).lineLimit(1)
                                            Text(entry.problem ?? entry.notes?
                                                .joined(separator: " ") ?? "Review what would be removed.").font(.caption)
                                                .lineLimit(2)
                                        }
                                        Spacer()
                                        VStack(alignment:.trailing) {
                                            Text("≈ " + gigabytes(entry.reclaimable_bytes / 1e9) + " recoverable")
                                            Text(gigabytes(entry.stored_bytes / 1e9) + " stored").font(.caption)
                                        }
                                    }
                                }.buttonStyle(TheatreRowButtonStyle()).disabled(!entry.deletable || working)
                                    .focused($selectedItem, equals: entry.id)
                                    .accessibilityIdentifier("storage." + entry.id)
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
                selectedItem = items?.items.first(where: \.deletable)?.id
            }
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
            Color.theatre.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 26) {
                if let plan {
                    Text(plan.title + "  ·  " + plan.scope).font(.title).lineLimit(2)
                    Text((cancel ? "Cancel this download?" : "Remove this from the server?")).font(.title2)
                    Text("Estimated recovery " + gigabytes(plan.reclaimable_bytes / 1e9)).foregroundStyle(Color.amber)
                    if !plan.notes.isEmpty {
                        ScrollView {
                            Text(plan.notes.joined(separator: "\n")).frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(maxHeight: min(250, 58 * CGFloat(plan.notes.count + 1)))
                    }
                    Text("Removal is permanent. Any listed downloads will stop seeding.").font(.headline)
                    HStack {
                        Button(cancel ? "Keep downloading" : "Keep this title") { close(false) }.buttonStyle(FoyerButton())
                        Button(cancel ? "Stop and remove…" : "Remove permanently…") { confirm = true }
                            .buttonStyle(FoyerButton(destructive: true))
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
        .confirmationDialog("Permanently remove " + (plan?.title ?? "") + "?", isPresented: $confirm, titleVisibility: .visible) {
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
