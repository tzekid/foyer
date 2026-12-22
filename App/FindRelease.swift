import SwiftUI

struct Versions: View {
    @Environment(Room.self) private var room
    @Environment(\.dismiss) private var dismiss
    let initial: CatalogTitle
    @State private var details: CatalogTitle?
    @State private var match: Film?
    @State private var selection: Release?
    @State private var season: String?
    @State private var failed: String?
    @State private var expired = false
    @State private var restore: String?
    @FocusState private var focusedRelease: String?

    init(initial: CatalogTitle) {
        self.initial = initial
        _season = State(initialValue: initial.groups.first)
    }

    private var title: CatalogTitle { details ?? initial }
    private var local: Film? { match ?? room.find.libraryMatch(title) }
    private var groups: [String] { title.groups }
    private var active: String? {
        if let season, groups.contains(season) { return season }
        return groups.first
    }
    private var shown: [Release] {
        title.releases.filter { active == nil || $0.season_group == active }
    }

    var body: some View {
        Group {
            if expired {
                VStack(spacing: 24) {
                    Text(initial.title).font(.title2).lineLimit(2)
                    Text("This selection has expired. Return to Find for current versions.")
                    Button("Back to Find") { dismiss() }.buttonStyle(TheatreGlassButtonStyle())
                }
            } else if initial.releases.count == 1, let only = initial.releases.first {
                // A sole release is already an exact choice. The confirmation still runs all server checks.
                ReleasePage(movie: title, release: only, match: local, direct: true)
            } else {
                HStack(alignment: .center, spacing: 68) {
                    FindTitleInfo(movie: title, film: local)
                        .frame(maxWidth: 774, alignment: .leading)
                    VStack(alignment: .leading, spacing: 16) {
                        Text("FileList").font(.caption).foregroundStyle(Color.amber)
                        TheatreSectionHeader(title: "Versions", detail: remainingSpace)
                        if let id = local?.id ?? title.available?.id ?? initial.available?.id {
                            Button("Open in library") { Task { await room.byID(id) } }
                                .buttonStyle(TheatreGlassButtonStyle())
                        }
                        if groups.count > 1 { seasonPicker }
                        if let failed { Text(failed).font(.caption).foregroundStyle(Color.amber) }
                        releaseList
                    }
                    .frame(maxHeight: shown.count <= 2 ? CGFloat(442 + shown.count * 192) : .infinity)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .focusSection()
                }
                .padding(.horizontal, 34).padding(.vertical, 40)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(EmptyStage())
                .task { await room.downloads.refresh() }
            }
        }
        .task {
            do {
                let info = try await room.downloads.api.details(initial.id)
                guard !Task.isCancelled, info.id == initial.id else { return }
                details = info
                failed = nil
                room.find.previews[initial.id] = info
            } catch SelectionIssue.changed {
                if !Task.isCancelled {
                    expired = true
                    room.find.needsRefresh = true
                }
            } catch { if !Task.isCancelled { failed = explain(error) } }
        }
        .task(id: title.available?.id) {
            guard let id = title.available?.id, room.find.libraryMatch(title) == nil else { return }
            let film = try? await room.jelly.film(id)
            if !Task.isCancelled { match = film }
        }
        .navigationDestination(item: $selection) { release in
            ReleasePage(movie: title, release: release, match: local, direct: false)
        }
    }

    private var remainingSpace: String? {
        guard room.downloads.failure == nil, let space = room.downloads.state?.downloadable_gb else { return nil }
        return gigabytes(space) + " available"
    }

    private func groupName(_ s: String) -> String {
        switch s {
        case "boxset": "Box sets"
        case "0": "Specials"
        default: "Season " + s
        }
    }

    private var seasonPicker: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 17) {
                ForEach(groups, id: \.self) { key in
                    Button(groupName(key)) { season = key }
                        .buttonStyle(TheatreGlassButtonStyle(selected: key == active, compact: true))
                        .accessibilityAddTraits(key == active ? .isSelected : [])
                        .accessibilityIdentifier("find.season." + key)
                }
            }.padding(.horizontal, 12).padding(.vertical, 10)
        }.scrollIndicators(.hidden).focusSection()
    }

    private var releaseList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 17) {
                if shown.isEmpty {
                    Text("No versions available.").font(.body)
                    Button("Back to Find") { dismiss() }.buttonStyle(TheatreGlassButtonStyle())
                }
                LazyVStack(spacing: 17) {
                    ForEach(shown) { release in versionRow(release) }
                }
                MoreVersions(title: title)
            }.padding(16)
        }
        .id(active)
        .onAppear {
            if let restore { focusedRelease = restore; self.restore = nil }
        }
    }

    private func versionRow(_ release: Release) -> some View {
        Button {
            restore = release.id
            selection = release
        } label: {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text(release.format.isEmpty ? (release.coverage ?? "Original") : release.format)
                        .lineLimit(1).minimumScaleFactor(0.82)
                    Spacer()
                    Text(gigabytes(release.size_gb)).monospacedDigit().fixedSize()
                }
                if !release.format.isEmpty, let scope = release.coverage, !release.release.hasPrefix(scope) {
                    Text(scope).font(.system(size: 24, weight: .semibold)).lineLimit(2)
                }
                Text(release.release).font(.system(size: 23)).lineLimit(2).opacity(0.85)
                HStack {
                    Text(release.peers)
                    Spacer()
                    if let space = room.downloads.state?.downloadable_gb,
                       room.downloads.failure == nil, release.size_gb > space {
                        Text("Needs " + gigabytes(release.size_gb - space) + " more")
                    }
                }.font(.system(size: 23, weight: .medium))
            }
        }
        .buttonStyle(TheatreRowButtonStyle())
        .focused($focusedRelease, equals: release.id)
        .accessibilityIdentifier("find.version." + release.id)
    }
}

// A first catalog page can hold just one season of a much larger series.
private struct MoreVersions: View {
    @Environment(Room.self) private var room
    let title: CatalogTitle
    @State private var loading = false
    @State private var note: String?
    @State private var other: CatalogTitle?

    var body: some View {
        if let id = title.imdb, !id.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Button(loading ? "Looking for versions…" : "Find more versions") { loading = true }
                    .buttonStyle(TheatreGlassButtonStyle(compact: true))
                if let note { Text(note).font(.caption).foregroundStyle(TheatreTheme.secondaryText) }
            }
            .task(id: loading) {
                guard loading else { return }
                defer { loading = false }
                note = nil
                do {
                    let page = try await room.downloads.api.catalog(id, filters: ["media": title.media_type])
                    guard !Task.isCancelled else { return }
                    let current = Set(title.releases.map(\.release))
                    if let result = page.movies.first(where: { $0.imdb == id && $0.media_type == title.media_type }),
                       result.releases.contains(where: { !current.contains($0.release) }) {
                        other = result
                    } else { note = "No other versions found." }
                } catch { if !Task.isCancelled { note = explain(error) } }
            }
            .navigationDestination(item: $other) { Versions(initial: $0) }
        }
    }
}

private struct ReleasePage: View {
    @Environment(Room.self) private var room
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    let movie: CatalogTitle
    let release: Release
    let match: Film?
    let direct: Bool
    @State private var summary: ReleaseContents?
    @State private var contentsFailure = false
    @State private var retry = 0
    @State private var episodes = false
    @State private var review = false
    @State private var watch = false
    @State private var storage = false
    @State private var makeRoom = false
    @State private var jobID: String?
    @State private var failed: String?
    @State private var uncertain = false
    @State private var expired = false
    @State private var checking = true

    private var q: Acquisition { room.downloads }
    private var job: Job? {
        guard let jobs = q.state?.jobs else { return nil }
        if let jobID { return jobs.first { $0.hash == jobID } }
        let candidates = jobs.filter { $0.release == release.release }
        return candidates.count == 1 ? candidates.first : nil
    }
    private var back: String { direct ? "Back to Find" : "Back to versions" }
    private var confirmation: String {
        let name = [movie.title, release.coverage].compactMap { $0 }.joined(separator: " · ")
        return name + "\n" + gigabytes(release.size_gb) + (watch ? " · Download and watch" : " · Download for later")
    }

    private var hasDetails: Bool {
        match != nil || movie.poster != nil || movie.overview?.isEmpty == false || movie.cast?.isEmpty == false
            || !movie.scores.isEmpty || summary?.synopsis?.isEmpty == false
    }

    var body: some View {
        HStack(alignment: .center, spacing: 76) {
            if hasDetails {
                FindTitleInfo(movie: movie, film: match, summary: summary)
                    .frame(maxWidth: 776, alignment: .leading)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 23) {
                    if !hasDetails {
                        Text(movie.title).font(.system(size: 66, weight: .semibold, design: .serif))
                            .lineLimit(2).minimumScaleFactor(0.7)
                        Text([movie.year.map(String.init), movie.kind, movie.genre].compactMap { $0 }
                                .filter { !$0.isEmpty }.joined(separator: "   ·   "))
                            .foregroundStyle(TheatreTheme.secondaryText).font(.system(size: 27))
                        Divider().padding(.vertical, 4)
                    }
                    releaseInfo
                    if let failed { Text(failed).font(.caption).foregroundStyle(Color.amber) }
                    actions
                    if direct, let id = match?.id ?? movie.available?.id, job?.watch == nil {
                        Button("Open in library") { Task { await room.byID(id) } }
                    }
                    contents
                    if direct { MoreVersions(title: movie) }
                }
                .buttonStyle(TheatreGlassButtonStyle())
                .frame(maxWidth: .infinity, alignment: .leading).padding(28)
            }
            .defaultScrollAnchor(.center, for: .alignment)
            .frame(maxWidth: hasDetails ? .infinity : 940).focusSection()
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 34).padding(.vertical, 24)
        .background(EmptyStage())
        .task {
            checking = true
            await q.refresh()
            if !Task.isCancelled && room.archive.canCheck { await room.archive.refresh() }
            if !Task.isCancelled { checking = false }
        }
        .task(id: retry) {
            guard summary == nil else { return }
            contentsFailure = false
            do {
                let value = try await q.api.contents(movie.id, selection: release.selection)
                if !Task.isCancelled { summary = value }
            } catch { if !Task.isCancelled { contentsFailure = true } }
        }
        .task(id: jobID) { await awaitArrival() }
        .onChange(of: phase) { _, value in if value == .background { watch = false } }
        .onChange(of: room.playing?.id) { _, id in if id != nil { watch = false } }
        .onDisappear { watch = false }
        .navigationDestination(isPresented: $makeRoom) { MakeSpace(target: .download(movie, release)) }
        .navigationDestination(isPresented: $storage) { StoragePage(required: release.size_gb, releaseTitle: movie.title) }
        .navigationDestination(isPresented: $episodes) {
            IncludedEpisodes(title: movie.title, items: summary?.episodes ?? [])
        }
        .confirmationDialog(confirmation, isPresented: $review, titleVisibility: .visible) {
            Button("Cancel", role: .cancel) {}
            Button("Confirm download") { submit() }
        }
    }

    private var releaseInfo: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(release.coverage ?? "Movie download").font(.system(size: 39, weight: .semibold))
                .lineLimit(2).minimumScaleFactor(0.7)
            if !release.format.isEmpty {
                Text(release.format).font(.system(size: 29, weight: .medium)).lineLimit(2)
            }
            Text(release.release).font(.system(size: 23)).foregroundStyle(TheatreTheme.secondaryText)
                .lineLimit(2).truncationMode(.middle)
            HStack {
                Text(gigabytes(release.size_gb)).font(.system(size: 32, weight: .semibold))
                Text(release.peers).font(.caption).foregroundStyle(Color.sea)
            }
            if let summary {
                let facts = [summary.countLabel, summary.resolution, summary.formats?.joined(separator: ", ")]
                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                if !facts.isEmpty { Text(facts).font(.caption).lineLimit(2) }
            }
        }
    }

    @ViewBuilder private var contents: some View {
        if let list = summary?.episodes, !list.isEmpty {
            Button("Included episodes") { episodes = true }
        } else if contentsFailure {
            Button("Retry version details") { retry += 1 }
        } else if summary == nil {
            ProgressView("Checking contents…").font(.caption)
        }
    }

    @ViewBuilder private var actions: some View {
        if expired || !movie.includes(release) {
            Text("This exact version is no longer available. Choose a current version.")
            Button(back) { dismiss() }
        } else if let job {
            Text(job.summary)
            ProgressView(value: min(1, max(0, (job.progress_percent ?? 0) / 100)))
            if let id = job.watch { Button("Open in library") { Task { await room.byID(id) } } }
            Button(back) { watch = false; dismiss() }
        } else if jobID != nil || uncertain {
            Text(uncertain ? "The result is uncertain. Check Downloads before taking further action." :
                    "Waiting for the server…")
            Button("Refresh status") { Task { await q.refresh() } }
        } else if checking || q.busy {
            ProgressView("Checking the server…")
        } else if let snapshot = q.state, q.failure == nil {
            let space = min(snapshot.downloadable_gb, room.archive.downloadBudget ?? snapshot.downloadable_gb)
            if let request = room.archive.listing?.room, request.status == "waiting" {
                SpaceRequestRow(request: request)
            }
            if release.size_gb > space {
                VStack(alignment: .leading, spacing: 12) {
                    ProgressView(value: max(0, space / release.size_gb)).tint(Color.amber)
                    Text(gigabytes(space) + " available   ·   " + gigabytes(release.size_gb - space) + " more needed")
                        .font(.system(size: 27, weight: .medium)).foregroundStyle(Color.amber)
                }
                HStack(spacing: 22) {
                    if snapshot.can_manage_storage && room.archive.canMakeSpace {
                        Button("Make room…") { makeRoom = true }
                            .buttonStyle(TheatrePrimaryButtonStyle()).accessibilityIdentifier("release.makeRoom")
                    }
                    if snapshot.can_manage_storage {
                        if room.archive.canMakeSpace {
                            Button("Review storage") { storage = true }.buttonStyle(TheatreGlassButtonStyle())
                        } else {
                            Button("Review storage") { storage = true }.buttonStyle(TheatrePrimaryButtonStyle())
                        }
                    }
                    Button(direct ? "Back to Find" : "Choose another version") { dismiss() }
                }.focusSection()
            } else {
                Text(gigabytes(space) + " available").font(.body).foregroundStyle(Color.sea)
                if snapshot.watch_downloads_enabled {
                    Button("Download & watch") { watch = true; review = true }
                        .buttonStyle(TheatrePrimaryButtonStyle()).accessibilityIdentifier("find.watch")
                }
                Button("Download for later") { watch = false; review = true }
                    .accessibilityIdentifier("find.later")
                Text("Downloads continue seeding after import.").font(.caption)
                    .foregroundStyle(TheatreTheme.secondaryText)
            }
        } else {
            Text(q.failure ?? "Unable to check storage.")
            Button("Check again") { Task { await q.refresh() } }
        }
    }

    private func awaitArrival() async {
        guard jobID != nil else { return }
        while !Task.isCancelled {
            await q.refresh()
            if q.failure == nil, let id = job?.watch, watch, phase == .active,
               !Task.isCancelled, room.playing == nil, !room.preparing {
                watch = false
                await room.byID(id, autoplay: true)
                return
            }
            try? await Task.sleep(for: .seconds(5))
        }
    }

    private func submit() {
        guard !q.busy, jobID == nil, !uncertain, !expired else { return }
        q.busy = true
        failed = nil
        let auto = watch
        Task {
            defer { q.busy = false }
            do {
                let result = try await q.api.submit(movie.id, release, watch: auto)
                jobID = result.hash
            } catch SelectionIssue.changed {
                expired = true
                room.find.needsRefresh = true
            } catch SelectionIssue.insufficient {
                failed = "Free space changed. Review the current budget."
                await q.refresh()
            } catch SelectionIssue.unavailable {
                failed = "Couldn’t recheck the release. Nothing was submitted."
                await q.refresh()
            } catch {
                failed = explain(error)
                uncertain = true
                await q.refresh()
            }
        }
    }
}

private struct IncludedEpisodes: View {
    let title: String
    let items: [ReleaseContents.Episode]
    @State private var search = ""
    @FocusState private var focused: Int?

    private func label(_ episode: ReleaseContents.Episode) -> String {
        let tag = episode.season.map { "S\($0) " } ?? ""
        return tag + episode.numbers.map { "E\($0)" }.joined(separator: ", ")
    }

    private var rows: [Int] {
        guard !search.isEmpty else { return Array(items.indices) }
        return items.indices.filter { i in
            let item = items[i]
            return [label(item), item.title, item.year.map(String.init) ?? ""]
                .contains(where: { $0.localizedCaseInsensitiveContains(search) })
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text(title).font(.title2).lineLimit(1)
            if items.count > 10 { TheatreField(title: "Search by episode, title or year", text: $search) }
            if rows.isEmpty { Text("No matching episodes.") }
            ScrollView {
                LazyVStack(spacing: 14) {
                    ForEach(rows, id: \.self) { i in
                        HStack(spacing: 28) {
                            Text(label(items[i])).monospacedDigit()
                            Text(items[i].title).lineLimit(2)
                            Spacer()
                            if let year = items[i].year { Text(String(year)) }
                        }.font(.body).padding(22)
                        .foregroundStyle(focused == i ? Color.theatre : Color.linen)
                        .background(focused == i ? Color.linen : TheatreTheme.surface, in: RoundedRectangle(cornerRadius: 16))
                        .focusable().focused($focused, equals: i)
                    }
                }.padding(14)
            }
        }.frame(maxWidth: 1400)
    }
}
