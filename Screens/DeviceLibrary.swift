import SwiftUI
import ImageIO

private enum Device {
    #if os(iOS)
    static let name = "iPhone"
    #else
    static let name = "Mac"
    #endif

    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount:count,countStyle:.file)
    }
}

struct DeviceShortcut: View {
    let room: ScreeningRoom

    var body: some View {
        Button { room.showCopies = true } label: {
            Image(systemName:room.copies.running == nil ? "arrow.down.circle" : "arrow.down.circle.fill")
                #if os(iOS)
                .font(.system(size:25,weight:.medium))
                .frame(width:44,height:44)
                .background(.white.opacity(0.09),in:.circle)
                #else
                .font(.title2).frame(width:31,height:31)
                #endif
        }
        .buttonStyle(.plain)
        .help("On this \(Device.name)").accessibilityLabel("On this \(Device.name)")
    }
}

struct DeviceAction: View {
    @Environment(ViewerLink.self) private var viewer
    let room: ScreeningRoom
    let item: Title
    var compact = false

    @ViewBuilder var body: some View {
        if item.play && (viewer.canRemember || viewer.saved != nil) {
            let shelf = room.copies
            let entry = shelf.entries.first { $0.id == item.id }
            let active = shelf.running == item.id || shelf.queue.contains(item.id)
            let size = item.downloadBytes
            let download = "Download to \(Device.name)" + (size.map { " · " + Device.bytes($0) } ?? "")
            let label = entry?.ready == true ? "On this \(Device.name)" :
                active ? (shelf.running == item.id ? "Downloading" : "Queued") : entry == nil ? download : entry?.problem == nil ? "View download" : "Check download"
            Button {
                if entry != nil { room.showCopies = true }
                else if viewer.saved?.device != room.library.account.device {
                    room.issue = "Turn on Stay signed in when you connect to keep downloads on this \(Device.name)."
                } else if !room.permitted {
                    room.issue = "Offline viewing needs Jellyfin download permission and a profile without viewing hours."
                } else {
                    shelf.save(item)
                }
            } label: {
                Label(label,systemImage:entry?.ready == true ? "checkmark.circle.fill" :
                        active ? "arrow.down.circle.fill" : "arrow.down.circle")
                    .labelStyle(DeviceLabel(compact:compact))
            }
            .accessibilityLabel(label)
            .help(label)
        }
    }

    private struct DeviceLabel: LabelStyle {
        let compact: Bool
        func makeBody(configuration: Configuration) -> some View {
            HStack {
                configuration.icon
                if !compact { configuration.title }
            }
        }
    }
}

struct DeviceLibrary: View {
    @Environment(ViewerLink.self) private var viewer
    let room: ScreeningRoom
    @State private var reconnecting = false
    @State private var unreachable = false
    @State private var signout = false

    var body: some View {
        let entries = room.copies.ordered
        let saved = entries.filter(\.ready)
        let progress = entries.filter { !$0.ready }
        VStack(alignment:.leading,spacing:16) {
            HStack {
                if room.offlineOnly {
                    Button(reconnecting ? "Connecting…" : "Try online") {
                        reconnecting = true
                        Task {
                            unreachable = !(await viewer.checkIn(room))
                            reconnecting = false
                            if !unreachable { room.showCopies = false }
                        }
                    }.disabled(reconnecting)
                    Spacer()
                    Button("Sign out",role:.destructive) { signout = true }
                } else {
                    Button { room.showCopies = false } label: { Label("Back",systemImage:"chevron.left") }
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                }
            }.buttonStyle(CinemaButton(compact:true))
            VStack(alignment:.leading,spacing:5) {
                Text("On this \(Device.name)").font(.marquee(36)).accessibilityAddTraits(.isHeader)
                if !entries.isEmpty {
                    let bytes = entries.reduce(Int64.zero) { $0 + $1.received }
                    Text("\(Device.bytes(bytes)) on device  ·  \(saved.count) ready offline")
                        .foregroundStyle(Light.quieter).font(.subheadline)
                }
                if room.offlineOnly {
                    Text(unreachable ? "Still offline. Your saved videos are here." : "Offline  ·  \(room.library.account.viewer.Name)")
                        .foregroundStyle(Light.blue)
                }
            }
            if entries.isEmpty {
                ContentUnavailableView("Take a film or episode with you",systemImage:"arrow.down.circle",
                    description:Text("Choose Download on its page while connected to Wi-Fi. You can play the saved copy here without internet."))
            } else {
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:14) {
                        if !progress.isEmpty {
                            HStack {
                                Text("Downloads").font(.title3.bold())
                                Spacer()
                                if !room.offlineOnly && progress.count > 1 {
                                    if room.copies.running != nil {
                                        Button("Pause all") { room.copies.pauseAll() }
                                    } else {
                                        Button("Continue all") { room.copies.resumeAll() }
                                    }
                                }
                            }.buttonStyle(CinemaButton(compact:true))
                            if room.copies.running != nil {
                                #if os(iOS)
                                let hint = room.copies.background ? "You can leave Foyer. Stay on Wi-Fi until downloads finish." :
                                    "Keep Foyer open on Wi-Fi until downloads finish."
                                #else
                                let hint = "Keep Foyer open until downloads finish."
                                #endif
                                Text(hint).font(.subheadline).foregroundStyle(Light.quieter)
                            }
                            cards(progress)
                        }
                        if !saved.isEmpty {
                            if !progress.isEmpty { Text("Ready offline").font(.title3.bold()).padding(.top,10) }
                            cards(saved)
                        }
                    }.padding(.bottom,24)
                }
            }
        }
        .padding(.horizontal,21).padding(.top,16)
        .frame(maxWidth:1120,maxHeight:.infinity,alignment:.topLeading)
        .confirmationDialog("Remove downloads and sign out?",isPresented:$signout,titleVisibility:.visible) {
            Button("Sign out",role:.destructive) { viewer.signOut() }
        }
    }

    private func cards(_ entries: [DeviceShelf.Entry]) -> some View {
        LazyVGrid(columns:[GridItem(.adaptive(minimum:270),spacing:14)],alignment:.leading,spacing:14) {
            ForEach(entries) { entry in
                LocalCard(room:room,entry:entry)
            }
        }
    }
}

private struct LocalCard: View {
    let room: ScreeningRoom
    let entry: DeviceShelf.Entry
    @State private var removing = false
    @State private var image: CGImage?
    private var shelf: DeviceShelf { room.copies }
    private var active: Bool { shelf.running == entry.id }
    private var queued: Bool { shelf.queue.contains(entry.id) }

    var body: some View {
        let item = entry.title
        VStack(alignment:.leading,spacing:11) {
            ZStack(alignment:.bottomLeading) {
                Rectangle().fill(Light.blue.opacity(0.13))
                if let image {
                    GeometryReader { proxy in
                        Image(decorative:image,scale:1).resizable().scaledToFill()
                            .frame(width:proxy.size.width,height:proxy.size.height).clipped()
                    }
                }
                LinearGradient(colors:[.clear,.black.opacity(0.91)],startPoint:.top,endPoint:.bottom)
                VStack(alignment:.leading,spacing:4) {
                    Text(item.headline).font(.title3.bold()).lineLimit(2)
                    if item.episode { Text("\(item.number)  \(item.Name)").lineLimit(2).font(.subheadline) }
                }.padding(14)
            }.frame(height:135).clipped()
            HStack {
                if let copy = entry.copy {
                    if entry.ready {
                        let _ = shelf.revision
                        let place = copy.place(for:room.library.account)
                        let time = place.ticks
                        VStack(alignment:.leading,spacing:9) {
                            Text("\(FilmTime.length(max(0,copy.edition.duration-time)))\(time > 0 ? " left" : "")  ·  \(Device.bytes(copy.total))")
                                .font(.subheadline).foregroundStyle(Light.quieter)
                            UpdateJellyfin(room:room,copy:copy,place:place)
                            if copy.missingCaptions > 0 {
                                Text("Some subtitle files weren’t available.").font(.caption)
                            }
                            Button { room.playCopy(copy) } label: {
                                Label(time > 0 ? "Resume" : "Play",systemImage:"play.fill")
                            }.buttonStyle(CinemaButton(primary:true,compact:true))
                        }
                    } else {
                        VStack(alignment:.leading,spacing:7) {
                            ProgressView(value:min(1,Double(entry.received)/Double(copy.total)))
                            Text("\(Device.bytes(entry.received)) of \(Device.bytes(copy.total))")
                                .monospacedDigit().font(.caption)
                        }
                    }
                }
                Spacer(minLength:4)
                if entry.ready, let copy = entry.copy {
                    Menu {
                        Button("Start over") { room.playCopy(copy,from:0) }
                        Button("Remove from this \(Device.name)",role:.destructive) { removing = true }
                    } label: {
                        Image(systemName:"ellipsis.circle").font(.title2).frame(width:44,height:44)
                    }.accessibilityLabel("More options for \(item.Name)")
                    #if os(macOS)
                    .menuStyle(.borderlessButton).fixedSize()
                    #endif
                }
            }.padding(.horizontal,14)
            if !entry.ready {
                VStack(alignment:.leading,spacing:10) {
                    Text(entry.problem ?? (active ? (entry.received == entry.copy?.total ? "Checking video…" :
                        entry.copy == nil ? "Checking availability…" : "Downloading…") : queued ? "Queued" : "Paused"))
                        .font(.subheadline).foregroundStyle(Light.quieter).fixedSize(horizontal:false,vertical:true)
                    HStack {
                        if active || queued {
                            Button("Pause") { shelf.stop(entry.id) }
                        } else if !room.offlineOnly {
                            Button(entry.problem == nil ? "Continue" : "Retry") {
                                shelf.save(item)
                            }
                        }
                        Button("Remove",role:.destructive) { removing = true }
                    }.buttonStyle(CinemaButton(compact:true))
                }.padding(.horizontal,14)
            }
        }
        .padding(.bottom,14)
        .background(.white.opacity(0.065),in:.rect(cornerRadius:18))
        .clipShape(.rect(cornerRadius:18))
        .confirmationDialog("Remove \(item.Name) from this \(Device.name)?",isPresented:$removing,titleVisibility:.visible) {
            Button("Remove download",role:.destructive) {
                do { try shelf.remove(entry.id) }
                catch { room.issue = "Couldn’t remove the download. Try again." }
            }
        } message: { Text("Your server copy stays in your library.") }
        .task(id:entry.copy?.date) {
            let cover = shelf.directory(entry.id).appending(path:"cover")
            guard entry.copy != nil, FileManager.default.fileExists(atPath:cover.path) else { return }
            image = await Task.detached(priority:.utility) {
                guard let src = CGImageSourceCreateWithURL(cover as CFURL,nil) else { return nil as CGImage? }
                return CGImageSourceCreateImageAtIndex(src,0,nil)
            }.value
        }
    }
}

private struct UpdateJellyfin: View {
    let room: ScreeningRoom
    let copy: DeviceCopy
    let place: DeviceCopy.Place
    @State private var syncing = false
    @State private var comparing = false
    @State private var comparison: DeviceCopy.Comparison?
    @State private var issue: String?

    @ViewBuilder var body: some View {
        if place.pending {
            if room.offlineOnly {
                Text(place.finished ? "Watched offline" : "Position saved on this device").font(.caption)
            } else {
                Button(syncing ? "Checking…" : place.finished ? "Mark watched on Jellyfin" : "Update Jellyfin") {
                    sync()
                }.font(.subheadline).buttonStyle(.plain).foregroundStyle(Light.blue).disabled(syncing)
                .confirmationDialog("Which progress should you keep?",isPresented:$comparing,
                                    titleVisibility:.visible,presenting:comparison) { pair in
                    Button("Use this \(Device.name) · \(pair.device.label)") { sync(pair,useDevice:true) }
                    Button("Keep Jellyfin · \(pair.serverLabel)") { sync(pair,useDevice:false) }
                    Button("Cancel",role:.cancel) {}
                } message: { _ in
                    Text("This updates your place for \(copy.title.Name) on this device and Jellyfin.")
                }
                if let issue { Text(issue).font(.caption).fixedSize(horizontal:false,vertical:true) }
            }
        } else if place.finished {
            Label("Watched",systemImage:"checkmark").font(.caption)
        }
    }

    private func sync(_ choice:DeviceCopy.Comparison? = nil, useDevice:Bool = false) {
        guard !syncing else { return }
        issue = nil
        syncing = true
        Task {
            defer { syncing = false }
            do {
                if let choice {
                    try await copy.reconcile(choice,useDevice:useDevice,in:room)
                } else {
                    let pair = try await copy.compare(in:room)
                    if pair.device.matches(pair.server) {
                        try await copy.reconcile(pair,useDevice:false,in:room)
                    } else {
                        comparison = pair
                        comparing = true
                    }
                }
            } catch Failure.expired { room.expire?() }
            catch Failure.changed { issue = "Your place or this version changed. Check again." }
            catch { issue = "Couldn’t confirm the update. Your place is still on this device." }
        }
    }
}

/// A trip can be three episodes or a whole season. Confirm the exact set
/// first. An existing item, even a paused one, stays in its current state.
struct EpisodeDownloads: View {
    let room: ScreeningRoom
    let guide: EpisodeGuide
    let starting: Title?
    @Environment(\.dismiss) private var dismiss
    @State private var group: Int
    @State private var picked: Set<String> = []

    init(room: ScreeningRoom, guide: EpisodeGuide, starting: Title?) {
        self.room = room
        self.guide = guide
        self.starting = starting
        _group = State(initialValue:guide.seasons.firstIndex { $0.number == starting?.ParentIndexNumber } ?? 0)
    }

    private var season: EpisodeGuide.Season { guide.seasons[group] }
    private var rows: [Title] {
        guide.episodes.filter { $0.ParentIndexNumber == season.number && $0.play }
    }
    private var available: [Title] {
        let existing = Set(room.copies.entries.map(\.id))
        return rows.filter { !existing.contains($0.id) }
    }
    private var chosen: [Title] { available.filter { picked.contains($0.id) } }
    private var next: [Title] {
        let start = rows.firstIndex { $0.id == starting?.id } ?? 0
        let eligible = Set(available.map(\.id))
        return Array(rows.dropFirst(start).lazy.filter {
            eligible.contains($0.id) && ($0.UserData?.seen != true || $0.start > 0)
        }.prefix(3))
    }

    private func sum(_ counts:[Int64]) -> Int64 {
        counts.reduce(0) { partial,count in
            let (total,overflow) = partial.addingReportingOverflow(count)
            return overflow ? Int64.max : total
        }
    }

    private var detail: String {
        let titles = chosen
        guard !titles.isEmpty else {
            return available.isEmpty ? "No more episodes to download here." : "Choose episodes to save on this \(Device.name)."
        }
        let sizes = titles.compactMap(\.downloadBytes)
        let size = sizes.count == titles.count ? Device.bytes(sum(sizes)) : "Size checked as each starts"
        let times = titles.map(\.duration)
        let time = times.allSatisfy { $0 > 0 } ? FilmTime.length(sum(times)) + "  ·  " : ""
        return time + size
    }

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text("Download episodes").font(.marquee(30)).lineLimit(1).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName:"xmark").font(.headline).frame(width:44,height:44)
                        .background(.white.opacity(0.1),in:.circle)
                }.buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("Close")
            }
            HStack {
                Text(rows.first?.headline ?? "Episodes").lineLimit(1)
                Spacer()
                if guide.seasons.count > 1 {
                    Picker("Season",selection:$group) {
                        ForEach(guide.seasons.indices,id:\.self) { i in
                            Text(guide.seasons[i].name).tag(i)
                        }
                    }.labelsHidden().pickerStyle(.menu).fixedSize()
                } else { Text(season.name) }
            }.font(.headline).foregroundStyle(Light.quieter)
            if !available.isEmpty {
                HStack {
                    if !next.isEmpty {
                        Button("Next \(next.count)") { picked = Set(next.map(\.id)) }
                    }
                    Button("All \(available.count)") { picked = Set(available.map(\.id)) }
                    Spacer()
                    Button("Clear") { picked.removeAll() }.disabled(picked.isEmpty)
                }.buttonStyle(CinemaButton(compact:true))
            }
            let saved = Dictionary(uniqueKeysWithValues:room.copies.entries.map { ($0.id,$0.ready) })
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:4) {
                        ForEach(rows) { episode in
                            row(episode,saved:saved[episode.id]).id(episode.id)
                        }
                    }
                }
                .onChange(of:group,initial:true) { _,_ in
                    let defaults = next
                    picked = Set(defaults.map(\.id))
                    if let first = defaults.first ?? rows.first { reader.scrollTo(first.id,anchor:.top) }
                }
            }
            Divider()
            Text(detail).font(.subheadline).foregroundStyle(Light.quieter).fixedSize(horizontal:false,vertical:true)
            Button {
                let batch = chosen
                guard !batch.isEmpty, room.permitted else { return }
                room.copies.save(batch)
                dismiss()
                room.showCopies = true
            } label: {
                Label(chosen.isEmpty ? "Download to \(Device.name)" : "Download \(chosen.count) to \(Device.name)",
                      systemImage:"arrow.down.circle.fill").frame(maxWidth:.infinity)
            }.buttonStyle(CinemaButton(primary:true)).disabled(chosen.isEmpty || !room.permitted)
        }
        .padding(20)
        .foregroundStyle(Light.paper)
        .background(Light.backdrop(cool:true))
        .preferredColorScheme(.dark)
    }

    private func row(_ episode: Title, saved: Bool?) -> some View {
        let selected = picked.contains(episode.id) && saved == nil
        let status = saved.map { $0 ? "On this \(Device.name)" : "In Downloads" }
        let meta = [episode.number,status ?? (episode.UserData?.seen == true ? "Watched" : ""),
                    episode.duration > 0 ? FilmTime.length(episode.duration) : ""]
                    .filter { !$0.isEmpty }.joined(separator:"  ·  ")
        return Button {
            if selected { picked.remove(episode.id) }
            else { picked.insert(episode.id) }
        } label: {
            HStack(spacing:12) {
                Image(systemName:saved != nil ? "arrow.down.circle.fill" : selected ? "checkmark.circle.fill" : "circle")
                    .font(.title2).foregroundStyle(selected ? Light.blue : Light.quieter)
                if let picture = episode.primary ?? episode.episodeBackground {
                    ArtworkView(picture,in:room.gallery,width:220,fallback:episode.episodeBackground,episode:episode)
                        .frame(width:74,height:48).clipShape(.rect(cornerRadius:7))
                }
                VStack(alignment:.leading,spacing:4) {
                    Text(meta).font(.caption).foregroundStyle(Light.quieter)
                    Text(episode.Name).lineLimit(2).font(.body.weight(.medium))
                }
                Spacer(minLength:0)
            }.padding(9).contentShape(.rect).multilineTextAlignment(.leading)
                .background(.white.opacity(selected ? 0.1 : 0),in:.rect(cornerRadius:12))
        }.buttonStyle(.plain).disabled(saved != nil)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private extension Title {
    var downloadBytes: Int64? {
        guard let media = playbackMedia, media.Protocol?.lowercased() == "file",
              let count = media.Size, count > 0 else { return nil }
        return count
    }
}
