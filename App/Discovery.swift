import SwiftUI

struct Discover: View {
    @Environment(Room.self) var room
    @State private var term = ""
    @State private var history: [String] = []
    var historyKey: String { "recent.search." + room.jelly.profile.id }
    @State private var local: [Film] = []
    @State private var page: CatalogPage?
    @State private var filters = [String: String]()
    @State private var requests = false
    @State private var failure: String?
    @State private var remoteError: String?
    @State private var chosen: CatalogTitle?
    @State private var loading = false
    @State private var more = false
    @State private var again = 0
    var identity: String {
        [term, filters.keys.sorted().map { filters[$0] ?? "" }.joined(separator: "|"), String(again)].joined(separator: "/") }

    var linked: Bool { room.privateTools }
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 18) {
                TextField("Search films and series", text: $term).accessibilityIdentifier("find").autocorrectionDisabled()
                    .frame(maxWidth: 630).onSubmit { remember() }
                if linked {
                    filter("Media", "media", [("Movies", "movie"), ("Series", "series")])
                    filter("Quality", "quality", [("4K", "2160p"), ("1080p", "1080p"), ("720p or less", "small")])
                    filter("Size", "size", [("5 GB", "5"), ("15 GB", "15"), ("30 GB", "30")])
                    filter("Sort", "sort", [("Smallest", "smallest"), ("Seeds", "seeds"), ("Recent", "recent"), ("Year", "year")])
                    Menu("More") {
                        Button(filters["free"] == nil ? "Freeleech only" : "Any ratio") {
                            filters["free"] = filters["free"] == nil ? "1" : nil }
                        Button(filters["new"] == nil ? "Missing titles only" : "Include library") {
                            filters["new"] = filters["new"] == nil ? "1" : nil }
                        Button("Clear filters") { filters = [:] }
                    }
                }
                if !room.restricted && room.desk.connected { Button("Seerr") { requests = true }.buttonStyle(FoyerButton()) }
            }.focusSection()
            if term.isEmpty, !history.isEmpty, !room.restricted {
                HStack(spacing: 17) {
                    Text("Recent").font(.caption).foregroundStyle(Color.amber)
                    ForEach(history.prefix(4),id:\.self) { value in
                        Button { term = value } label: { Text(value).lineLimit(1) }.frame(maxWidth: 300)
                    }
                    Button("Clear") { history = []; UserDefaults.standard.removeObject(forKey:historyKey) }
                }.buttonStyle(FoyerButton()).focusSection()
            }
            HStack(alignment: .top, spacing: 54) {
                VStack(alignment: .leading) {
                    Text(term.isEmpty ? "Recently added" : "In your library").font(.title2)
                    if let failure { Text(failure) }
                    ScrollView {
                        LazyVStack(spacing: 15) {
                            ForEach(local) { f in FilmRow(item: f) { remember(); room.open(f) }.onPlayPauseCommand { remember(); room.play(f) }}
                            if !loading && local.isEmpty { Text("No matches in your library.") }
                        }.padding(17)
                    }
                }.frame(maxWidth: linked ? 730 : .infinity).focusSection()
                if linked {
                    VStack(alignment: .leading) {
                        HStack { Text("FileList").font(.title2)
                            if loading { ProgressView() }}
                        if let remoteError { Text(remoteError)
                            Button("Try again") { again += 1 }.buttonStyle(FoyerButton()) }
                        ScrollView {
                            LazyVStack(spacing: 14) {
                                ForEach(page?.movies ?? []) { item in
                                    Button { remember(); chosen = item } label: {
                                        VStack(alignment: .leading, spacing: 6) {
                                            Text(item.title).font(.system(size: 34, weight: .semibold)).lineLimit(1)
                                            Text([
                                                item.year.map(String.init),
                                                item.media_type == "series" ? "Series" : "Film",
                                                item.available == nil ? nil : "Library match",
                                                String(item.releases.count) + " versions",
                                                item.releases.map(\.size_gb).min().map { "From " + gigabytes($0) }
                                            ].compactMap { $0 }.joined(separator: " · ")).font(.caption).lineLimit(1)
                                        }.frame(maxWidth: .infinity, alignment: .leading)
                                    }.buttonStyle(FoyerButton())
                                }
                                if
                                    let cursor = page?
                                        .next_cursor {
                                    Button(more ? "Loading…" : "More releases") { Task { await loadMore(cursor) }}.disabled(more)
                                        .buttonStyle(FoyerButton()) } else if !loading && page?.movies.isEmpty == true { Text("No matching releases.") }
                            }.padding(18)
                        }
                    }.frame(maxWidth: .infinity).focusSection()
                }
            }
        }
        .onAppear { if !room.restricted { history = UserDefaults.standard.stringArray(forKey:historyKey) ?? [] } }
        .task(id: identity) { await search() }
        .navigationDestination(isPresented: $requests) { Requests(term: term) }
        .navigationDestination(item: $chosen) { v in Versions(initial: v) }
    }

    func filter(_ label: String, _ key: String, _ choices: [(String, String)]) -> some View {
        Menu(choices.first { $0.1 == filters[key] }?.0 ?? label) {
            Button("Default") { filters[key] = nil }
            ForEach(choices.indices, id: \.self) { i in Button(choices[i].0) { filters[key] = choices[i].1 }}
        }
    }

    func remember() {
        let q = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !room.restricted,!q.isEmpty,q.count <= 120 else { return }
        history = Array(([q] + history.filter { $0.caseInsensitiveCompare(q) != .orderedSame }).prefix(4))
        UserDefaults.standard.set(history,forKey:historyKey)
    }

    func search() async {
        loading = true
        failure = nil
        remoteError = nil
        page = nil
        local = []
        let query = term.trimmingCharacters(in: .whitespacesAndNewlines)
        try? await Task.sleep(for: .milliseconds(480))
        guard !Task.isCancelled else { return }
        do { let result = try await room.jelly.library(.movies, query: query, limit: 65)
            try Task.checkCancellation()
            local = result } catch { if !Task.isCancelled { failure = explain(error) }}
        if linked && !Task.isCancelled {
            do { let result = try await room.downloads.api.catalog(query, filters: filters)
                try Task.checkCancellation()
                page = result } catch { if !Task.isCancelled { remoteError = explain(error) }}
        }
        if !Task.isCancelled { loading = false }
    }

    func loadMore(_ cursor: String) async {
        more = true
        defer { more = false }
        do {
            let value = try await room.downloads.api.catalog("", cursor: cursor)
            if page?.next_cursor == cursor { page = page?.appending(value) }
        } catch { remoteError = explain(error) }
    }
}

extension CatalogTitle: Hashable {
    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

struct Versions: View {
    @Environment(Room.self) var room
    let initial: CatalogTitle
    @State var details: CatalogTitle?
    @State var selection: Release?
    @State var failed: String?
    @State var season = ""
    var title: CatalogTitle { details ?? initial }
    var body: some View {
        ZStack {
            EmptyStage()
            HStack(spacing: 64) {
                VStack(alignment: .leading, spacing: 20) {
                    Text("FileList").foregroundStyle(Color.amber)
                    Text(title.title).font(.system(size: 68, design: .serif)).lineLimit(3)
                    Text(title.overview ?? "").font(.body).lineLimit(7)
                    if
                        let info = room.downloads
                            .state { Text(gigabytes(info.downloadable_gb) + " available").foregroundStyle(Color.sea) }
                    if let id = title.available?.id ?? initial.available?.id {
                        Button("Open library match") { Task { await room.byID(id) }}.buttonStyle(FoyerButton())
                    }
                    if let failed { Text(failed) }
                }.frame(width: 700, alignment: .leading)
                VStack(alignment: .leading) {
                    let groups = Array(Set(title.releases.compactMap(\.season_group)))
                        .sorted { ($0 as NSString).localizedStandardCompare($1) == .orderedAscending }
                    if !groups.isEmpty {
                        Menu(season.isEmpty ? "Choose a season" : seasonLabel(season)) {
                            ForEach(groups, id: \.self) { s in Button(seasonLabel(s)) { season = s }}
                        }
                    } else { Text("Choose a version").font(.title2) }
                    ScrollView {
                        LazyVStack(spacing: 14) {
                            ForEach(title.releases.filter { groups.isEmpty || $0.season_group == season }) { r in
                                Button { selection = r } label: {
                                    VStack(alignment: .leading, spacing: 8) {
                                        Text(r.release).lineLimit(2).font(.system(size: 27, weight: .semibold))
                                        Text(gigabytes(r.size_gb) + " · " + r.subtitle).font(.system(size: 24))
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                }.buttonStyle(FoyerButton())
                            }
                        }.padding(19)
                    }
                }
            }.padding(.horizontal, 30)
        }.task {
            await room.downloads.refresh()
            do { details = try await room.downloads.api.details(initial.id) } catch { failed = explain(error) }
        }
        .navigationDestination(item: $selection) { r in ReleasePage(movie: title, release: r) }
    }

    func seasonLabel(_ s: String) -> String { s == "boxset" ? "Complete pack" : "Season " + s }
}

extension Release: Hashable {
    static func == (a: Self, b: Self) -> Bool { a.selection == b.selection }
    func hash(into h: inout Hasher) { h.combine(selection) }
}

struct ReleasePage: View {
    @Environment(Room.self) var room
    @Environment(\.dismiss) var dismiss
    let movie: CatalogTitle
    let release: Release
    @State private var summary: ReleaseContents?
    @State private var review = false
    @State private var watch = false
    @State private var storage = false
    @State private var jobID: String?
    @State private var failed: String?
    @State private var uncertain = false
    @State private var expired = false
    @State private var checking = true
    var q: Acquisition { room.downloads }
    var job: Job? {
        guard let jobs = q.state?.jobs else { return nil }
        if let jobID { return jobs.first { $0.hash == jobID }}
        let candidates = jobs.filter { $0.release == release.release }
        return candidates.count == 1 ? candidates.first : nil
    }

    @Environment(\.scenePhase) private var phase
    private var content: some View {
        ZStack {
            EmptyStage()
            HStack(spacing: 78) {
                VStack(alignment: .leading, spacing: 19) {
                    Text(movie.title).font(.system(size: 72, design: .serif)).lineLimit(3)
                    Text(release.release).font(.body)
                    Text(gigabytes(release.size_gb) + " · " + release.subtitle).foregroundStyle(Color.amber)
                    if let episode = summary?.episode_count { Text("\(episode) episodes") }
                    if let summary { Text(summary.synopsis ?? "").lineLimit(3) }
                    if let failed { Text(failed).foregroundStyle(Color.amber) }
                }.frame(width: 820, alignment: .leading)
                VStack(alignment: .leading, spacing: 28) {
                    if expired {
                        Text("This exact version is no longer available. Return to Find for current versions.")
                        Button("Back to versions") { dismiss() }
                    } else if let job {
                        Text(job.summary)
                        ProgressView(value: min(1, max(0, (job.progress_percent ?? 0) / 100)))
                        if let id = job.watch { Button("Open in library") { Task { await room.byID(id) }}}
                        Button("Back to versions") { watch = false
                            dismiss() }
                    } else if jobID != nil || uncertain {
                        Text(uncertain ? "The result is uncertain. Check Downloads before taking further action." :
                            "Waiting for the server…")
                        Button("Refresh status") { Task { await q.refresh() }}
                    } else if checking || q.busy { ProgressView("Checking the server…") }
                    else if let snapshot = q.state, q.failure == nil {
                        let space = snapshot.downloadable_gb
                        if release.size_gb > space {
                            Text("Need " + gigabytes(release.size_gb - space) + " more").font(.title2)
                            if snapshot.can_manage_storage { Button("Review storage") { storage = true }}
                            Button("Choose another version") { dismiss() }
                        } else {
                            Text(gigabytes(space) + " available")
                            if snapshot.watch_downloads_enabled { Button("Download & watch") { watch = true
                                review = true }}
                            Button("Save for later") { watch = false
                                review = true }
                            Text("Downloads continue seeding after import.").font(.caption)
                        }
                    } else {
                        Text(q.failure ?? "Unable to check storage.")
                        Button("Check again") { Task { await q.refresh() }}
                    }
                }.frame(width: 660, alignment: .leading).buttonStyle(FoyerButton())
            }
        }
    }

    private func checkRelease() async {
            await q.refresh()
            checking = false
            summary = try? await q.api.contents(movie.id, selection: release.selection)
    }

    private func awaitArrival() async {
            guard jobID != nil else { return }
            while !Task.isCancelled {
                await q.refresh()
                if q.failure == nil, let id = job?.watch, watch, phase == .active,!Task.isCancelled, room.playing == nil,!room.preparing {
                    watch = false
                    await room.byID(id, autoplay: true)
                    return
                }
                try? await Task.sleep(for: .seconds(5))
            }
    }

    private var confirmation: String {
        [watch ? "Download & watch" : "Save for later", release.release, gigabytes(release.size_gb), release.subtitle].joined(separator: " · ")
    }

    var body: some View {
        content
        .task { await checkRelease() }
        .task(id: jobID) { await awaitArrival() }
        .onChange(of: phase) { _, value in if value == .background { watch = false }}
        .onChange(of: room.playing?.id) { _, id in if id != nil { watch = false } }
        .onDisappear { watch = false }
        .navigationDestination(isPresented: $storage) { StoragePage(required: release.size_gb) }
        .confirmationDialog(confirmation,
            isPresented: $review,
            titleVisibility: .visible
        ) {
            Button("Cancel", role: .cancel) {}
            Button("Confirm this release") { submit() }
        }
    }

    func submit() {
        guard !q.busy, jobID == nil,!uncertain else { return }
        q.busy = true
        let auto = watch
        Task {
            defer { q.busy = false }
            do {
                let result = try await q.api.submit(movie.id, release, watch: auto)
                jobID = result.hash
            } catch SelectionIssue.changed {
                expired = true
            } catch SelectionIssue.insufficient {
                failed = "Free space changed. Review the current budget."
                await q.refresh()
            } catch SelectionIssue.unavailable {
                failed = "Couldn’t recheck the release. Nothing was submitted."
                await q.refresh()
            } catch { failed = explain(error)
                uncertain = true
                await q.refresh() }
        }
    }
}

struct Downloads: View {
    var switchTo: (Place) -> Void = { _ in }
    @State private var choices: Job?
    @Environment(Room.self) var room
    @State private var cancel: Job?
    @State private var storage = false
    @Environment(\.scenePhase) var phase
    var q: Acquisition { room.downloads }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 45) {
                Text("Downloads").font(.title)
                if let state = q.state {
                    Text(gigabytes(state.downloadable_gb) + " available").foregroundStyle(Color.sea)
                    if state.can_manage_storage { Button("Storage") { storage = true }.buttonStyle(FoyerButton()) }
                }
                Button("Refresh") { Task { await q.refresh() }}.buttonStyle(FoyerButton())
            }.frame(maxWidth: .infinity, alignment: .leading).focusSection()
            if let error = q.failure { Text(error) }
            if let state = q.state {
                if state.jobs.isEmpty { Text("No downloads yet. Find a film to get started.") }
                ScrollView {
                    LazyVStack(spacing: 16) {
                        ForEach(state.jobs) { job in
                            let canCancel = state.can_cancel_downloads && ((job.progress_percent ?? 0) < 100 || job.cancellation != nil)
                            let play = job.media_type == "series" && job.stream?.watch == nil ? "Episodes" : "Play"
                            Button {
                                if canCancel { choices = job }
                                else if let id = job.watch { Task { await room.byID(id, autoplay: true) } }
                                else { Task { await q.refresh() } }
                            } label: {
                                HStack(spacing: 35) {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(job.name).font(.headline).lineLimit(1)
                                        Text(job.summary).font(.caption).lineLimit(1)
                                        Text(job.release ?? "").font(.caption2).lineLimit(1)
                                    }
                                    Spacer(minLength: 20)
                                    Text(canCancel ? "Options" : (job.watch == nil ? "Refresh" : play))
                                        .fixedSize()
                                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(FoyerButton())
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
            } else if q.failure == nil { ProgressView() }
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
}

struct StoragePage: View {
    @Environment(Room.self) var room
    @Environment(\.dismiss) private var dismiss
    let required: Double?
    @State private var items: Inventory?
    @State private var chosen: Stored?
    @State private var message: String?
    @State private var working = false
    var body: some View {
        ZStack {
            Color.theatre.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 24) {
                HStack(spacing: 36) {
                    Text("Storage").font(.title)
                    if let items {
                        Text(gigabytes(items.free_bytes / 1e9) + " free of " + gigabytes(items.total_bytes / 1e9))
                    }
                    if
                        let s = room.downloads
                            .state { Text(gigabytes(s.downloadable_gb) + " available").foregroundStyle(Color.sea) }
                }
                if let required, let space = room.downloads.state?.downloadable_gb {
                    Text(required > space ? "Need another " + gigabytes(required - space) : "This version fits now.")
                        .foregroundStyle(Color.amber)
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
                                }.buttonStyle(FoyerButton()).disabled(!entry.deletable || working)
                            }
                        }.padding(20)
                    }
                }
                Button("Refresh inventory") { Task { await refresh() }}.buttonStyle(FoyerButton())
            }.padding(.horizontal, 45)
        }
        .task { await refresh() }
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
                    ScrollView { Text(plan.notes.joined(separator: "\n")).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(maxHeight: 260)
                    Text("This is permanent. Any listed downloads will stop seeding.").font(.headline)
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
