import SwiftUI

struct EpisodeBrowser: View {
    let room: ScreeningRoom
    let show: Title
    let choice:EpisodeChoice
    private var guide:EpisodeGuide? { choice.guide }
    private var selected:String? {
        get { choice.id }
        nonmutating set { choice.id = newValue }
    }
    #if os(macOS)
    @FocusState private var episodeKeys:Bool
    #endif
    @Environment(ViewerLink.self) private var viewer
    @State private var downloading = false
    @State private var shuffle = false
    @State private var updatingFavorite = false
    @State private var problem:String?
    @State private var attempt = 0
    @State private var choosingSeason = false
    @State private var choosingEpisode = false
    @State private var requested:String?
    #if FOYER_HOUSEHOLD
    @State private var managedID:String?
    #endif
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var item:Title { choice.series ?? show }
    private var current: Title? { guide?.episodes.first { $0.id == selected } }

    var body: some View {
        GeometryReader { geo in
            if let guide,!guide.episodes.isEmpty {
                ScrollViewReader { reader in
                    #if os(macOS)
                    HStack(alignment:.top,spacing:0) {
                        ScrollView {
                            introduction(guide)
                            if !item.cast.isEmpty {
                                CastList(people:item.cast,room:room,title:"Series cast").padding(.horizontal,26)
                            }
                        }.frame(width:min(664,max(367,geo.size.width*0.46)))
                        Divider()
                        VStack(spacing:4) {
                            if guide.seasons.count > 1 || guide.episodes.count > 36 { seasonPicker(guide).padding(.vertical,9) }
                            ScrollView { episodes(guide) }
                                .focusable().focusEffectDisabled().focused($episodeKeys)
                                .onKeyPress(keys:[.return,.upArrow,.downArrow,.leftArrow,.rightArrow]) {
                                    move($0,in:guide)
                                }
                                .onChange(of:room.now == nil && !shuffle && !choosingSeason && !choosingEpisode,
                                          initial:true) { _,available in
                                    if available { episodeKeys = true }
                                }
                        }
                    }
                    .task(id:guide.following?.id) {
                        guard let key = selected,guide.position(key) != nil else { return }
                        await Task.yield()
                        reader.scrollTo(key,anchor:.center)
                    }
                    .onChange(of:requested) { _,next in jump(next,in:reader) }
                    .onExitCommand { room.back() }
                    #else
                    ScrollView {
                        LazyVStack(alignment:.leading,spacing:0,pinnedViews:.sectionHeaders) {
                            introduction(guide)
                            Section {
                                episodes(guide)
                                if !item.cast.isEmpty {
                                    CastList(people:item.cast,room:room,title:"Series cast")
                                        .padding(18)
                                        .id("showCast")
                                }
                            } header: {
                                if guide.seasons.count > 1 || guide.episodes.count > 36 {
                                    seasonPicker(guide).padding(.vertical,9)
                                        .background(.ultraThinMaterial)
                                }
                            }
                        }
                    }
                    .onChange(of:requested) { _,next in jump(next,in:reader) }
                    #endif
                }
                .sheet(isPresented:$downloading) {
                    EpisodeDownloads(room:room,guide:guide,starting:current ?? guide.following)
                        #if os(iOS)
                        .presentationDetents([.large])
                        .presentationDragIndicator(.visible)
                        #else
                        .frame(minWidth:460,idealWidth:520,minHeight:475,idealHeight:640)
                        #endif
                }
                .sheet(isPresented:$shuffle) {
                    ShuffleSheet(room:room,show:item,guide:guide)
                        #if os(iOS)
                        .presentationDetents([.fraction(0.76),.large])
                        .presentationDragIndicator(.visible)
                        #else
                        .frame(width:493,height:533)
                        #endif
                        .preferredColorScheme(.dark)
                }
            } else if let problem {
                RetryView(text:problem) { attempt += 1 }
            } else if guide != nil {
                RetryView(text:"This show doesn’t have any episodes for this viewer yet.",label:"Refresh") { attempt += 1 }
            } else {
                #if os(macOS)
                HStack(alignment:.top,spacing:0) {
                    ScrollView { introduction(nil) }.frame(width:min(664,max(367,geo.size.width*0.46)))
                    Divider()
                    pendingEpisodes
                }
                .onExitCommand { room.back() }
                #else
                ScrollView {
                    introduction(nil)
                    pendingEpisodes
                }
                #endif
            }
        }
        .task(id:room.refresh+attempt) { await populate() }
        #if FOYER_HOUSEHOLD
        .task(id:item.id) {
            managedID = nil
            let title = item
            guard await room.library.household.managed(title), !Task.isCancelled else { return }
            managedID = title.id
        }
        #endif
    }

    private func jump(_ id:String?,in reader:ScrollViewProxy) {
        guard let id else { return }
        Task { @MainActor in
            await Task.yield()
            guard requested == id else { return }
            #if os(macOS)
            episodeKeys = true
            #endif
            withAnimation(reduced || room.preferences.reducedMotion ? nil : .easeInOut(duration:0.19)) {
                reader.scrollTo(id,anchor:.center)
            }
            requested = nil
        }
    }

    private var pendingEpisodes: some View {
        VStack(spacing:12) {
            HStack {
                Text("Episodes").font(.headline)
                Spacer()
                WaitIndicator(label:"Loading episodes")
            }
            ForEach(0..<5,id:\.self) { _ in PendingTile().frame(height:82) }
        }.padding(18)
    }

    private func introduction(_ guide:EpisodeGuide?) -> some View {
        let hero = item.landscape ?? guide?.following?.landscape ?? guide?.episodes.first?.primary
        return VStack(alignment:.leading,spacing:13) {
            if let hero {
                Light.warm.aspectRatio(16/9,contentMode:.fit)
                    .overlay { ArtworkView(hero,in:room.gallery,width:1350,fallback:item.poster) }
                    .overlay { LinearGradient(colors:[.clear,Light.warm],startPoint:.center,endPoint:.bottom) }
                    .padding(.bottom,-52)
            }
            VStack(alignment:.leading,spacing:15) {
                HStack(alignment:.top,spacing:10) {
                    Text(item.Name)
                        #if os(macOS)
                        .font(.marquee(51))
                        #else
                        .font(.marquee(38))
                        #endif
                        .minimumScaleFactor(0.78)
                        .fixedSize(horizontal:false,vertical:true)
                        .shadow(color:.black.opacity(0.45),radius:3,y:1)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength:0)
                    FavoriteButton(room:room,item:item,updating:$updatingFavorite)
                }
                if let guide {
                    let n = guide.episodes.count
                    Text([item.Genres?.first,item.ProductionYear.map(String.init),n == 1 ? "One episode" : "\(n) episodes"]
                        .compactMap { $0 }.joined(separator:"   "))
                        .font(.subheadline.weight(.medium)).foregroundStyle(Light.quieter)
                    if guide.established, let next = guide.following, guide.episodes.count > 1 {
                        Button {
                            selected = next.id
                            requested = next.id
                        } label: {
                            HStack(alignment:.center,spacing:11) {
                                if let photo = next.primary ?? next.episodeBackground {
                                    ArtworkView(photo,in:room.gallery,width:298,fallback:next.episodeBackground,episode:next).frame(width:92,height:61)
                                        .clipShape(.rect(cornerRadius:7))
                                }
                                VStack(alignment:.leading,spacing:3) {
                                    Text(next.Name).font(.headline).lineLimit(2)
                                    let detail = next.descriptionLine.isEmpty ? next.line : next.descriptionLine
                                    Text(detail).font(.subheadline).lineLimit(3).foregroundStyle(Light.quieter)
                                }
                                Spacer(minLength:0)
                                Image(systemName:"chevron.down").foregroundStyle(Light.blue)
                            }.contentShape(.rect)
                        }.buttonStyle(.plain)
                            .accessibilityLabel("Go to " + next.number + ", " + next.Name)
                    } else if !item.descriptionLine.isEmpty {
                        Text(item.descriptionLine).font(.body).lineSpacing(3).foregroundStyle(Light.quieter)
                            .lineLimit(5).fixedSize(horizontal:false,vertical:true)
                    }
                    if let following = guide.following {
                        Button { play(following,guide) } label:{
                            Label((following.start > 0 ? "Resume " : "Play ") + following.number,systemImage:"play.fill")
                                .frame(maxWidth:.infinity)
                        }.buttonStyle(CinemaButton(primary:true))
                    }
                    ViewThatFits(in:.horizontal) {
                        HStack { actions(guide) }
                        VStack(alignment:.leading) { actions(guide) }
                    }
                    RatingLinks(item:item)
                    #if FOYER_HOUSEHOLD
                    if managedID == item.id {
                        Button("Manage on server",systemImage:"internaldrive") { room.manage(item) }
                            .buttonStyle(CinemaButton(compact:true))
                    }
                    #endif
                } else if !item.descriptionLine.isEmpty {
                    Text(item.descriptionLine).foregroundStyle(Light.quieter).lineLimit(5)
                }
            }
            .padding(.horizontal,20).padding(.bottom,20)
        }
        .background(LinearGradient(colors:[Light.warm,Light.warm,.clear],startPoint:.top,endPoint:.bottom))
    }

    @ViewBuilder private func actions(_ guide:EpisodeGuide) -> some View {
        if guide.canShuffle {
            Button { shuffle = true } label:{
                Label("Shuffle episodes",systemImage:"shuffle")
            }.buttonStyle(CinemaButton())
                .accessibilityIdentifier("Shuffle episodes")
        }
        if guide.episodes.lazy.filter(\.play).prefix(2).count > 1,
           room.permitted, viewer.saved?.device == room.library.account.device {
            Button { downloading = true } label: {
                Label("Download episodes",systemImage:"arrow.down.circle")
            }.buttonStyle(CinemaButton())
        }
        if let following = guide.following,guide.episodes.count > 1, !guide.established {
            Button("Go to " + following.number) {
                selected = following.id
                requested = following.id
            }.buttonStyle(CinemaButton())
        }
    }

    @ViewBuilder private func seasonPicker(_ guide:EpisodeGuide) -> some View {
        let groups = guide.seasons
        let here = groups.firstIndex { $0.number == current?.ParentIndexNumber } ?? 0
        if !groups.isEmpty {
            HStack(spacing:7) {
                if groups.count > 4 {
                    Button { pick(groups[max(0,here-1)],in:guide) } label:{
                        Image(systemName:"chevron.left").frame(width:42,height:42).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(here==0)
                    .accessibilityLabel("Previous season")
                    Button { choosingSeason = true } label:{
                        HStack(spacing:9) {
                            Text(groups[here].name).lineLimit(1)
                            Image(systemName:"chevron.down").font(.footnote.weight(.semibold))
                        }.frame(maxWidth:.infinity)
                    }.buttonStyle(CinemaButton(primary:true))
                        .accessibilityIdentifier("Choose season")
                    Button { pick(groups[min(groups.count-1,here+1)],in:guide) } label:{
                        Image(systemName:"chevron.right").frame(width:42,height:42).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(here==groups.count-1)
                    .accessibilityLabel("Next season")
                } else if groups.count > 1 {
                    ScrollViewReader { strip in
                        ScrollView(.horizontal) {
                            HStack(spacing:7) {
                                ForEach(groups,id:\.first) { season in
                                    let chosen = groups[here].first == season.first
                                    Button { pick(season,in:guide) } label:{
                                        Text(season.name).lineLimit(1).font(.subheadline)
                                    }.buttonStyle(CinemaButton(primary:chosen))
                                        .accessibilityAddTraits(chosen ? .isSelected : [])
                                        .accessibilityValue("\(season.count) episodes")
                                        .id(season.first)
                                }
                            }
                        }
                        .scrollIndicators(.hidden)
                        .onChange(of:here,initial:true) { _,_ in strip.scrollTo(groups[here].first) }
                    }
                } else {
                    Text("Episodes").font(.headline)
                    Spacer()
                }
                if guide.episodes.count > 36 {
                    Button { choosingEpisode = true } label:{
                        Image(systemName:"magnifyingglass").frame(width:43,height:43)
                            .background(.white.opacity(0.10),in:.circle)
                    }.buttonStyle(.plain)
                        .help("Find an episode")
                        .accessibilityLabel("Find an episode")
                }
            }
            .padding(.horizontal,13)
            .sheet(isPresented:$choosingSeason) { seasons(guide) }
            .sheet(isPresented:$choosingEpisode) { EpisodeLookup(guide:guide) { episode in
                selected = episode.id
                requested = episode.id
            }}
        }
    }

    private func seasons(_ guide:EpisodeGuide) -> some View {
        VStack {
            HStack {
                Text("Choose a season").font(.marquee(30))
                Spacer()
                Button("Cancel") { choosingSeason = false }.buttonStyle(CinemaButton(compact:true))
            }.padding(.horizontal,18).padding(.top,18)
            ScrollView {
                LazyVGrid(columns:[GridItem(.adaptive(minimum:91,maximum:160),spacing:8)],spacing:9) {
                    ForEach(guide.seasons,id:\.first) { season in
                        let chosen = current?.ParentIndexNumber == season.number
                        Button {
                            choosingSeason = false
                            pick(season,in:guide)
                        } label:{
                            VStack(spacing:3) {
                                Text(season.name).lineLimit(2).font(.body.weight(.medium)).minimumScaleFactor(0.78)
                                Text(season.count == 1 ? "1 episode" : "\(season.count) episodes").font(.caption)
                            }
                            .frame(maxWidth:.infinity,minHeight:65)
                            .foregroundStyle(chosen ? Light.dark : Light.paper)
                            .background(chosen ? .white : Color.white.opacity(0.109),in:.rect(cornerRadius:10))
                        }.buttonStyle(.plain)
                            .accessibilityLabel(season.name)
                            .accessibilityAddTraits(chosen ? .isSelected : [])
                    }
                }.padding(.horizontal,15).padding(.bottom,19)
            }
        }
        .background(Light.backdrop(cool:false))
        #if os(macOS)
        .frame(width:533,height:406)
        #else
        .presentationDragIndicator(.visible)
        #endif
    }

    #if os(macOS)
    private func move(_ press:KeyPress,in guide:EpisodeGuide) -> KeyPress.Result {
        guard room.now == nil, !choosingSeason, !choosingEpisode, !shuffle,
              press.modifiers.intersection([.command,.shift,.option,.control]).isEmpty,
              let index = guide.position(selected) else { return .ignored }
        let episode = guide.episodes[index]
        switch press.key {
        case .return:
            guard press.phase == .down else { break }
            if episode.play { play(episode,guide) }
            else { room.present(episode) }
        case .leftArrow,.rightArrow:
            guard let here = guide.seasons.firstIndex(where:{ $0.number == episode.ParentIndexNumber }) else { break }
            let target = here + (press.key == .rightArrow ? 1 : -1)
            if guide.seasons.indices.contains(target) { pick(guide.seasons[target],in:guide) }
        case .upArrow,.downArrow:
            let target = index + (press.key == .downArrow ? 1 : -1)
            if guide.episodes.indices.contains(target) {
                selected = guide.episodes[target].id
                requested = selected
            }
        default: return .ignored
        }
        return .handled
    }
    #endif

    private func pick(_ season:EpisodeGuide.Season,in guide:EpisodeGuide) {
        let next = guide.episodes[guide.jump(season)]
        selected = next.id
        requested = next.id
    }

    private func episodes(_ guide:EpisodeGuide) -> some View {
        LazyVStack(alignment:.leading,spacing:6) {
            let visible = guide.episodes.filter { $0.ParentIndexNumber == current?.ParentIndexNumber }
            ForEach(visible) { episode in
                let active = episode.id == selected
                VStack(alignment:.leading,spacing:10) {
                    Button { selected = episode.id; requested = episode.id } label:{
                        HStack(alignment:.center,spacing:12) {
                            if let photo = episode.primary ?? episode.episodeBackground {
                                ArtworkView(photo,in:room.gallery,width:active ? 420 : 225,fallback:episode.episodeBackground,episode:episode)
                                    .frame(width:active ? 111 : 83,height:active ? 76 : 51)
                                    .clipShape(.rect(cornerRadius:7))
                            }
                            VStack(alignment:.leading,spacing:4) {
                                let progress = episode.start > 0 ? episode.progressLabel :
                                    episode.UserData?.seen == true ? "Watched" : episode.duration > 0 ? FilmTime.length(episode.duration) : ""
                                Text([episode.number,progress].filter{!$0.isEmpty}.joined(separator:"   "))
                                    .font(.caption.weight(.medium)).foregroundStyle(active ? Light.blue : Light.quieter)
                                Text(episode.Name).lineLimit(active ? 3 : 2)
                                    .font(active ? .title3.bold() : .body.weight(.medium))
                                if episode.start > 0 { ProgressView(value:episode.fraction).tint(.white).frame(maxWidth:133) }
                            }
                            Spacer(minLength:0)
                        }
                        .contentShape(.rect)
                        .multilineTextAlignment(.leading)
                    }.buttonStyle(.plain)
                        .accessibilityLabel(episode.number + ", " + episode.Name)
                        .accessibilityIdentifier("Episode " + episode.number)
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .contextMenu {
                            if episode.play { Button("Play") { play(episode,guide) } }
                            DeviceAction(room:room,item:episode)
                            Button("About this episode") { room.present(episode) }
                        }
                        #if os(macOS)
                        .onHover { inside in
                            if inside && requested == nil { highlighted = episode.id }
                            else if !inside && highlighted == episode.id { highlighted = nil }
                        }
                        #endif
                    if active {
                        if !episode.descriptionLine.isEmpty {
                            Text(episode.descriptionLine).foregroundStyle(Light.quieter)
                                .lineSpacing(2).lineLimit(5).fixedSize(horizontal:false,vertical:true)
                        }
                        HStack(spacing:12) {
                            if episode.play {
                                Button { play(episode,guide) } label:{
                                    Label(episode.start > 0 ? "Resume" : "Play",systemImage:"play.fill")
                                }.buttonStyle(CinemaButton(primary:true))
                                    .accessibilityIdentifier("Play " + episode.number)
                            }
                            DeviceAction(room:room,item:episode,compact:true).buttonStyle(CinemaButton(compact:true))
                            Button("About") { room.present(episode) }.buttonStyle(CinemaButton())
                                .accessibilityLabel("About this episode")
                        }
                    }
                }
                .padding(11)
                .background(.white.opacity(active ? 0.118 : highlighted == episode.id ? 0.058 : 0),in:.rect(cornerRadius:13))
                .overlay {
                    #if os(macOS)
                    if active && episodeKeys { RoundedRectangle(cornerRadius:13).strokeBorder(Light.blue,lineWidth:2) }
                    #endif
                    RoundedRectangle(cornerRadius:13).strokeBorder(.white.opacity(active ? 0.21 : 0))
                }
                .id(episode.id)
            }
        }.padding(.horizontal,10).padding(.bottom,24)
    }

    @State private var highlighted:String?

    private func play(_ item:Title,_ guide:EpisodeGuide) {
        room.start(item,order:EpisodeOrder(guide:guide,queue:nil))
    }

    private func populate() async {
        problem = nil
        do {
            async let detail = room.library.title(show.id)
            let fresh = try await room.library.guide(show.id)
            try Task.checkCancellation()
            choice.guide = fresh
            if fresh.position(selected) == nil { selected = fresh.following?.id ?? fresh.episodes.first?.id }
            if room.shuffleID == show.id { room.shuffleID = nil; shuffle = fresh.canShuffle }
            let title = try await detail
            try Task.checkCancellation()
            choice.series = title
        } catch {
            if Task.isCancelled { return }
            if error as? Failure == .expired { room.report(error) }
            else if guide == nil { problem = Failure.message(error) }
            else if attempt > 0 { room.report(error) }
        }
    }
}
private struct EpisodeLookup:View {
    let guide: EpisodeGuide
    let choose: (Title)->Void
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    var body: some View {
        let word = input.trimmingCharacters(in:.whitespacesAndNewlines)
        let matches = guide.episodes.filter { title in
            word.isEmpty || title.Name.localizedCaseInsensitiveContains(word) ||
                title.number.localizedCaseInsensitiveContains(word) ||
                (Int(word) != nil && Int(word) == title.IndexNumber)
        }
        VStack(spacing:12) {
            HStack {
                Text("Find an episode").font(.marquee(29))
                Spacer()
                Button("Close") { dismiss() }.buttonStyle(CinemaButton(compact:true))
            }
            TextField("Episode title or number",text:$input).textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("Find by title or number")
            if matches.isEmpty { ContentUnavailableView.search(text:input) }
            ScrollView {
                LazyVStack(alignment:.leading,spacing:6) {
                    ForEach(matches) { title in
                        Button { choose(title); dismiss() } label:{
                            HStack {
                                Text(title.number).foregroundStyle(Light.blue).font(.caption.weight(.medium))
                                    .frame(width:72,alignment:.leading)
                                Text(title.Name).lineLimit(2).multilineTextAlignment(.leading)
                                Spacer()
                            }.frame(minHeight:43)
                                .contentShape(.rect)
                        }.buttonStyle(.plain)
                            .accessibilityIdentifier("Find " + title.number)
                        Divider()
                    }
                }
            }
        }.padding(17)
            .background(Light.backdrop(cool:false))
            #if os(macOS)
            .frame(width:511,height:476)
            #endif
    }
}
