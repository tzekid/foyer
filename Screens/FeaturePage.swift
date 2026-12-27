import SwiftUI

struct FeaturePage: View {
    let room: ScreeningRoom
    let preview: Title

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                TitleStory(room:room,preview:preview,full:true,width:geo.size.width)
            }
        }
        #if os(macOS)
        .onExitCommand { room.back() }
        #endif
    }
}

struct SummaryCard: View {
    let room: ScreeningRoom
    let preview: Title

    var body: some View {
        if preview.Type == "Person" {
            PersonInfo(room:room,person:Credit(person:preview),expanded:false)
        } else {
            TitleStory(room:room,preview:preview,full:false,width:360)
        }
    }
}

struct FavoriteButton:View {
    let room:ScreeningRoom
    let item:Title
    @Binding var updating:Bool
    private var favorite:Bool { item.UserData?.IsFavorite == true }

    var body:some View {
        let label = favorite ? "Remove from favorites" : "Add to favorites"
        Button {
            guard !updating else { return }
            updating = true
            Task {
                defer { updating = false }
                do {
                    let updated = try await room.library.favorite(item,value:!favorite)
                    room.changed(item,updated:updated)
                } catch { room.report(error) }
            }
        } label:{
            Image(systemName:favorite ? "heart.fill" : "heart").font(.headline)
                .foregroundStyle(favorite ? .pink : Light.paper)
                .frame(width:44,height:44).background(.white.opacity(0.085),in:.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
        .disabled(updating)
    }
}

struct RatingLinks:View {
    let item:Title
    var body:some View {
        if let url = item.imdb {
            Link(destination:url) { HStack { Text("Open on IMDb"); Image(systemName:"arrow.up.right") } }
                .buttonStyle(.plain).foregroundStyle(Light.blue)
        }
        if let rating = item.CommunityRating, rating.isFinite, rating > 0 {
            Label(String(format:"%.1f / 10",rating) + "   Community rating",systemImage:"star.fill")
                .font(.subheadline).foregroundStyle(Light.quieter)
        }
    }
}

private struct TitleStory: View {
    let room: ScreeningRoom
    let preview: Title
    let full: Bool
    let width: CGFloat
    @State private var response: Title?
    @State private var related: [Title] = []
    @State private var problem: String?
    @State private var version: String?
    @State private var toTV:Title?
    @State private var updating = false
    @State private var loading = true
    #if FOYER_HOUSEHOLD
    @State private var managedID:String?
    #endif

    private var item:Title { response ?? preview }
    private var desktop: Bool { full && width >= 820 }
    private var wide: Bool { full && item.landscape != nil }
    private var played:Bool { item.UserData?.seen == true }
    private var padding:CGFloat { desktop ? 32 : full ? 18 : 0 }
    private var subject:String { item.episode ? "episode" : item.series ? "show" : "film" }

    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            if wide {
                heading
                    .padding(.horizontal,padding)
                    .padding(.top,69)
                    .frame(maxWidth:.infinity,alignment:.leading)
                    .background {
                        LinearGradient(stops:[.init(color:.clear,location:0),
                            .init(color:.black.opacity(0.65),location:0.36),
                            .init(color:Light.dark,location:1)],startPoint:.top,endPoint:.bottom)
                    }
                    .frame(minHeight:desktop ? min(406,width*0.302) : min(337,width*0.70),alignment:.bottomLeading)
                    .background { ArtworkView(item.landscape,in:room.gallery,width:desktop ? 1840 : 930,fallback:item.poster) }
            }
            Group {
                if desktop {
                    HStack(alignment:.top,spacing:41) {
                        information.frame(width:max(375,width*0.44),alignment:.leading)
                        additional
                    }
                } else {
                    VStack(alignment:.leading,spacing:24) { information; additional }
                }
            }
            .padding(.horizontal,padding)
            .padding(.top,wide ? 15 : full ? 26 : 0)
            .padding(.bottom,34)
        }
        .frame(maxWidth:.infinity,alignment:.leading)
        .background(full ? Light.dark : .clear)
        .sheet(item:$toTV) { chosen in PlayOnTV(room:room,item:chosen) }
        .disabled(version != nil && version != item.id)
        .overlay { if version != nil && version != item.id { ProgressView().controlSize(.large) } }
        .task(id:"\(room.refresh)|\(version ?? preview.id)") { await populate() }
        #if FOYER_HOUSEHOLD
        .task(id:item.id) {
            managedID = nil
            let title = item
            guard full, await room.library.household.managed(title), !Task.isCancelled else { return }
            managedID = title.id
        }
        #endif
    }

    private var heading:some View {
        VStack(alignment:.leading,spacing:6) {
            if item.episode,let series = item.SeriesName {
                Text(series).font(.headline).foregroundStyle(Light.blue)
            }
            Text(item.Name)
                .font(.marquee(desktop ? 58 : full ? 41 : 31))
                .lineLimit(4).minimumScaleFactor(0.75)
                .fixedSize(horizontal:false,vertical:true)
                .accessibilityAddTraits(.isHeader)
            if !item.line.isEmpty {
                Text(item.line).font(.subheadline.weight(.medium)).foregroundStyle(Light.quieter)
            }
        }
    }

    private var information: some View {
        VStack(alignment:.leading,spacing:17) {
            if !wide {
                HStack(alignment:.bottom,spacing:14) {
                    if let image = item.poster {
                        ArtworkView(image,in:room.gallery,width:390)
                            .frame(width:desktop ? 153 : 105,height:desktop ? 227 : 155)
                            .clipShape(.rect(cornerRadius:9))
                    }
                    heading
                }
            }
            if item.play && item.start > 0 {
                HStack(spacing:16) {
                    if item.duration > 0 { ProgressView(value:item.fraction).tint(.white).frame(maxWidth:248) }
                    Text(item.progressLabel).font(.caption.monospacedDigit())
                }
            }
            commands
            if let problem {
                HStack {
                    Text(problem).foregroundStyle(Light.quieter)
                    Button("Retry") { Task { await populate() } }
                }
            }
            if item.offline {
                Label("Your library lists this \(subject) as offline.",systemImage:"opticaldisc")
                    .font(.callout.weight(.medium)).foregroundStyle(Light.quieter)
            }
            if !item.descriptionLine.isEmpty {
                Text(item.descriptionLine).font(.body).lineSpacing(3.2)
                    .foregroundStyle(Light.quieter)
                    .fixedSize(horizontal:false,vertical:true)
                    .textSelection(.enabled)
            }
            if let director = item.director { Text("Directed by " + director).font(.subheadline.weight(.medium)) }
            RatingLinks(item:item)
            if !desktop { peopleAndMedia }
            if loading { ProgressView().controlSize(.small) }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    @ViewBuilder private var commands: some View {
        VStack(alignment:.leading,spacing:10) {
            if !item.cuts.isEmpty {
                Picker("Version",selection:Binding(get:{ item.id },set:{ version = $0 })) {
                    ForEach(item.cuts) { cut in Text(cut.description).tag(cut.id) }
                }
                .pickerStyle(.menu)
                .accessibilityLabel("Version")
                .disabled(updating)
                .tint(Light.quieter)
            }
            if item.play {
                Button { room.start(item) } label:{
                    Label(item.start > 0 ? "Resume" : played ? "Play again" : "Play",systemImage:"play.fill")
                        .frame(maxWidth:.infinity)
                }.buttonStyle(CinemaButton(primary:true))
                #if os(macOS)
                .keyboardShortcut(full && room.now == nil && !loading && problem == nil ? .defaultAction : nil)
                #endif
            }
            if item.series {
                Button("Choose an episode") { room.present(item) }.buttonStyle(CinemaButton(primary:true))
                Button("Shuffle episodes") { room.chooseShuffle(item) }.buttonStyle(CinemaButton())
            }
            if item.play && !item.offline {
                DeviceAction(room:room,item:item).buttonStyle(CinemaButton())
                Button { toTV = item } label: {
                    Label("Play on TV",systemImage:"play.tv").frame(maxWidth:.infinity)
                }.buttonStyle(CinemaButton())
            }
            if item.episode,let id = item.SeriesId {
                Button("All episodes") { openSeries(id) }.buttonStyle(CinemaButton(compact:true))
            }
            HStack(spacing:10) {
                if !full && !item.series {
                    Button("Details") { room.present(item) }.buttonStyle(CinemaButton(compact:true))
                }
                if item.start > 0 && item.play {
                    Button("Start over") { room.start(item,from:0) }.buttonStyle(CinemaButton(compact:true))
                }
                FavoriteButton(room:room,item:item,updating:$updating)
                if item.play || item.series || item.offline {
                    Menu {
                        Button(played ? "Mark as unwatched" : "Mark as watched") { togglePlayed() }
                        #if FOYER_HOUSEHOLD
                        if managedID == item.id {
                            Divider()
                            Button("Manage on server",systemImage:"internaldrive") { room.manage(item) }
                        }
                        #endif
                    } label: {
                        Image(systemName:"ellipsis").frame(width:44,height:44)
                            .background(.white.opacity(0.085),in:.circle)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize().accessibilityLabel("More options")
                    .disabled(updating)
                }
            }
        }
    }

    @ViewBuilder private var peopleAndMedia:some View {
        if !item.cast.isEmpty {
            CastList(people:item.cast,room:room,title:item.episode ? "Episode cast" : "Cast")
        }
        if let sources = item.MediaSources,!sources.isEmpty && !item.offline {
            MediaInfo(sources:sources)
        }
    }

    private var additional:some View {
        VStack(alignment:.leading,spacing:18) {
            if desktop { peopleAndMedia }
            if full { Moments(room:room,item:item) }
            if !related.isEmpty {
                Text("More like this").font(.title3.bold())
                PosterLinks(room:room,titles:related)
            }
        }
        .frame(maxWidth:.infinity,alignment:.leading)
    }

    private func openSeries(_ id:String) {
        Task {
            do {
                let show = try await room.library.title(id)
                if room.path[room.section]?.last?.code == item.id || !full { room.present(show) }
            } catch { room.report(error) }
        }
    }

    private func togglePlayed() {
        guard !updating else { return }
        updating = true
        let target = item
        Task {
            defer { updating = false }
            do {
                let changed = try await room.library.markSeen(target,value:!played)
                LocalPlace.latest(room.library.account).filter { $0.edition.item == target.id }
                    .forEach { $0.clear(for:room.library.account) }
                room.changed(target,updated:changed)
            } catch { room.report(error) }
        }
    }

    private func populate() async {
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        problem = nil
        do {
            if !full { try await Task.sleep(for:.milliseconds(170)) }
            let title: Title
            if let version { title = try await room.library.version(version) }
            else { title = try await room.library.title(preview.id) }
            try Task.checkCancellation()
            response = title
            let suggestions = try await room.library.similar(to:title)
            try Task.checkCancellation()
            related = suggestions
        } catch {
            if Task.isCancelled { return }
            if let version, item.id != version {
                self.version = item.id == preview.id ? nil : item.id
                room.report(error)
            } else if error as? Failure == .expired { room.report(error) }
            else if response == nil { problem = Failure.message(error) }
        }
    }
}
