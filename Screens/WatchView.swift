import SwiftUI

struct WatchView: View {
    let room: ScreeningRoom
    #if os(iOS)
    @State private var remote = false
    #endif
    @State private var feed: Tonight?
    @State private var recommendations: [WatchShelf] = []
    @State private var selected: String?
    @State private var hidden: Set<String> = []
    @State private var undo: Title?
    @State private var problem: String?
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var shelves: [WatchShelf] {
        feed?.shelves(more:recommendations,hidden:hidden) ?? []
    }

    var body: some View {
        GeometryReader { geo in
            let rows = shelves
            ScrollView {
                VStack(alignment:.leading,spacing:22) {
                    #if os(iOS)
                    HStack {
                        Text("Watch").font(.marquee(39)).accessibilityAddTraits(.isHeader)
                        Spacer()
                        #if FOYER_HOUSEHOLD
                        if room.library.account.server.hasHousehold {
                            Button { room.downloads() } label: {
                                Image(systemName:"arrow.down.circle")
                                    .font(.system(size:25,weight:.medium))
                                    .frame(width:44,height:44)
                                    .background(.white.opacity(0.09),in:.circle)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Downloads")
                        }
                        #endif
                        Button { remote = true } label: {
                            Image(systemName:"appletvremote.gen4")
                                .font(.system(size:23,weight:.medium))
                                .frame(width:44,height:44)
                                .background(.white.opacity(0.09),in:.circle)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("TV Remote")
                        settings
                    }
                    .padding(.horizontal,18)
                    #endif
                    if let first = rows.first {
                        if first.name.isEmpty {
                            selection(first.items,width:max(270,geo.size.width-36))
                                .padding(.horizontal,18)
                        }
                        if let undo {
                            HStack {
                                Text("\(undo.headline) hidden").lineLimit(1)
                                Spacer()
                                Button("Undo") { restore(undo) }
                                    .buttonStyle(CinemaButton(compact:true))
                            }.padding(.horizontal,18)
                        }
                        ForEach(rows.filter { !$0.name.isEmpty },id:\.name) { row in
                            Lineup(shelf:row,room:room)
                        }
                    } else if let problem {
                        RetryView(text:problem) { room.refresh += 1 }
                    } else if let feed {
                        let empty = feed.picks.isEmpty
                        RetryView(text:empty ? "No films or series are available for this viewer." : "Everything is hidden.",
                                  label:empty ? "Refresh" : "Show all again") {
                            if empty { room.refresh += 1 }
                            else { HiddenFromWatch.restore(room.library.account); hidden = []; undo = nil }
                        }
                    } else {
                        ProgressView("Opening Watch…")
                            .frame(maxWidth:.infinity,minHeight:254)
                    }
                }
                .padding(.top,10).padding(.bottom,36)
                .frame(maxWidth:.infinity,alignment:.leading)
            }
            .refreshable { await load() }
        }
        .background(Light.backdrop(cool:true))
        .task(id:room.refresh) { await load() }
        #if os(iOS)
        .sheet(isPresented:$remote) { TVRemote(room:room) }
        #endif
    }

    private var settings: some View {
        Button { room.settings = true } label: {
            Image(systemName:"person.crop.circle")
                .font(.system(size:26,weight:.medium))
                .frame(width:44,height:44)
                .background(.white.opacity(0.09),in:.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Settings")
    }

    private func load() async {
        hidden = HiddenFromWatch.list(room.library.account)
        if let undo,!hidden.contains(undo.showID) { self.undo = nil }
        problem = nil
        do {
            let next = try await room.library.home()
            try Task.checkCancellation()
            feed = next
            let rows = try await room.library.browseAfter(next)
            try Task.checkCancellation()
            recommendations = rows
        } catch {
            if Task.isCancelled { return }
            if error as? Failure == .expired || feed != nil { room.report(error) }
            else { problem = Failure.message(error) }
        }
    }

    @ViewBuilder private func selection(_ items: [Title],width:CGFloat) -> some View {
        let active = items.first(where:{ $0.showID == selected }) ?? items[0]
        #if os(macOS)
        let amount = min(items.count,width < 971 ? 3 : width < 1070 ? 4 : 5)
        let open = amount == 1 ? width : max(480,width*0.53)
        let gap: CGFloat = 9
        let passive = max(116,(width-open)/CGFloat(max(1,amount-1))-gap)
        let height = min(455,max(308,width*0.33))
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                HStack(spacing:gap) {
                    ForEach(items,id:\.id) { title in
                        Group {
                            if title.id == active.id {
                                Hero(title:title,room:room,reason:reason(title),hide:{ hide(title) })
                                    .frame(width:open,height:height)
                            } else {
                                Button {
                                    withAnimation(reduced || room.preferences.reducedMotion ? nil : .easeInOut(duration:0.19)) {
                                        selected = title.showID
                                        reader.scrollTo(title.id,anchor:.center)
                                    }
                                } label: {
                                    CompactStory(title:title,room:room)
                                        .frame(width:passive,height:height)
                                }.buttonStyle(.plain)
                            }
                        }.id(title.id)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .onAppear { reader.scrollTo(active.id,anchor:.leading) }
        }
        #else
        VStack(alignment:.leading,spacing:11) {
            Hero(title:active,room:room,reason:reason(active),hide:{ hide(active) })
                .frame(minHeight:326)
            ForEach(items.filter { $0.id != active.id },id:\.id) { title in
                Button { room.present(title) } label: {
                    CompactStory(title:title,room:room)
                        .frame(maxWidth:.infinity)
                        .frame(minHeight:95)
                }
                .buttonStyle(.plain)
                .contextMenu { storyMenu(title) }
            }
        }
        #endif
    }

    @ViewBuilder private func storyMenu(_ title: Title) -> some View {
        if title.play {
            Button(title.start > 0 ? "Resume" : "Play") { room.start(title) }
            if title.start > 0 { Button("Start over") { room.start(title,from:0) } }
        }
        Button("Hide from Watch") { hide(title) }
    }

    private func reason(_ item: Title) -> String {
        if let data = feed { return data.reason(for:item) }
        return item.line
    }

    private func hide(_ item: Title) {
        HiddenFromWatch.hide(item.showID,for:room.library.account)
        hidden = HiddenFromWatch.list(room.library.account)
        undo = item
        selected = nil
    }

    private func restore(_ item: Title) {
        HiddenFromWatch.show(item.showID,for:room.library.account)
        hidden.remove(item.showID)
        undo = nil
        selected = item.showID
    }
}

struct RetryView: View {
    let text: String
    var label = "Try again"
    let retry: () -> Void
    var body: some View {
        VStack(spacing:16) {
            Text(text).font(.headline).multilineTextAlignment(.center)
            Button(label,action:retry).buttonStyle(CinemaButton(primary:true))
        }.padding(24).frame(maxWidth:.infinity,minHeight:240)
    }
}

private struct CompactStory: View {
    let title: Title
    let room: ScreeningRoom
    var body: some View {
        Color.clear
            .background(Light.cold)
            .overlay {
                if let wide = title.landscape {
                    ArtworkView(wide,in:room.gallery,width:700)
                } else if let art = title.poster {
                    #if os(macOS)
                    GeometryReader { geo in
                        ArtworkView(art,in:room.gallery,width:421,fit:true)
                            .frame(height:geo.size.height*0.68)
                            .padding(.top,10)
                    }
                    #else
                    HStack {
                        ArtworkView(art,in:room.gallery,width:190,fit:true).frame(width:62).padding(.leading,8)
                        Spacer()
                    }
                    #endif
                }
            }
            .overlay {
                #if os(macOS)
                LinearGradient(colors:[.clear,.black.opacity(0.10),.black.opacity(0.9)],startPoint:.top,endPoint:.bottom)
                #else
                LinearGradient(colors:[.black.opacity(0.82),.black.opacity(0.22),.black.opacity(0.56)],startPoint:.leading,endPoint:.trailing)
                #endif
            }
            .overlay(alignment:.bottomLeading) {
                #if os(macOS)
                VStack(alignment:.leading,spacing:5) {
                    Text(title.headline).font(.headline).lineLimit(4).minimumScaleFactor(0.82)
                    Text(subtitle).font(.caption).foregroundStyle(Light.quieter).lineLimit(2)
                }.padding(11)
                #else
                HStack(alignment:.lastTextBaseline,spacing:8) {
                    if title.landscape == nil && title.poster != nil { Color.clear.frame(width:51,height:1) }
                    Text(title.headline).font(.headline).lineLimit(2)
                    Spacer(minLength:0)
                    Text(subtitle).font(.subheadline).lineLimit(1)
                }.padding(14)
                #endif
            }
            .clipShape(.rect(cornerRadius:10))
            .contentShape(.rect)
            .accessibilityElement(children:.combine)
    }
    private var subtitle: String {
        if title.start > 0 { return FilmTime.length(title.remaining) + " left" }
        if title.episode { return title.number }
        if title.series { return title.Genres?.first ?? "Series" }
        return title.duration > 0 ? FilmTime.length(title.duration) : title.Genres?.first ?? "Film"
    }
}

private struct Hero: View {
    let title: Title
    let room: ScreeningRoom
    let reason: String
    let hide: () -> Void

    var body: some View {
        VStack(alignment:.leading,spacing:9) {
            if title.landscape == nil, let poster = title.poster {
                HStack(alignment:.center,spacing:17) {
                    ArtworkView(poster,in:room.gallery,width:405,fit:true)
                        .frame(width:94,height:139).clipShape(.rect(cornerRadius:7))
                    VStack(alignment:.leading,spacing:7) {
                        Text(reason).font(.subheadline.weight(.semibold)).foregroundStyle(Light.blue).lineLimit(2)
                        Text(title.headline).font(.marquee(32)).lineLimit(3).minimumScaleFactor(0.75)
                        if !title.line.isEmpty, title.line != reason {
                            Text(title.line).font(.footnote.weight(.medium)).lineLimit(2)
                        }
                    }
                    Spacer(minLength:0)
                }.padding(.top,18)
            } else {
                Spacer(minLength:80)
                Text(reason).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text(title.headline)
                    #if os(macOS)
                    .font(.marquee(49))
                    #else
                    .font(.marquee(34))
                    #endif
                    .lineLimit(2).minimumScaleFactor(0.7)
            }
            if !title.descriptionLine.isEmpty {
                Text(title.descriptionLine)
                    .font(.body).lineSpacing(2).lineLimit(3).frame(maxWidth:510,alignment:.leading)
            }
            #if os(macOS)
            HStack(spacing:7) {
                play(compact:true)
                details(compact:true)
                restart(compact:true)
                Button("Hide from Watch",action:hide).buttonStyle(CinemaButton(compact:true))
            }.padding(.top,5)
            if title.start > 0 { progress.frame(maxWidth:315) }
            #else
            HStack(spacing:14) {
                play(compact:false)
                if title.start > 0 { progress }
            }.padding(.top,5)
            HStack(spacing:8) {
                details(compact:true)
                restart(compact:true)
                Spacer(minLength:0)
                Menu {
                    Button("Hide from Watch",action:hide)
                } label: {
                    Image(systemName:"ellipsis").frame(width:44,height:44)
                        .background(.white.opacity(0.14),in:.circle)
                }.accessibilityLabel("More options")
            }
            #endif
        }
        .foregroundStyle(.white)
        .shadow(color:.black.opacity(0.38),radius:3,y:1)
        .padding(.horizontal,21)
        .padding(.bottom,18)
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.bottomLeading)
        .background {
            ZStack {
                Light.cold
                if let image = title.landscape { ArtworkView(image,in:room.gallery,width:1250) }
                else { Light.backdrop(cool:true) }
                LinearGradient(stops:[.init(color:.black.opacity(0.015),location:0),
                                      .init(color:.black.opacity(0.18),location:0.27),
                                      .init(color:.black.opacity(0.88),location:1)],
                               startPoint:.top,endPoint:.bottom)
                LinearGradient(colors:[.black.opacity(0.48),.clear],startPoint:.bottomLeading,endPoint:.topTrailing)
            }
        }
        .clipShape(.rect(cornerRadius:12))
    }

    private var progress: some View {
        HStack(spacing:9) {
            ProgressView(value:Double(title.start),total:Double(max(1,title.duration)))
                .tint(.white).progressViewStyle(.linear)
            Text(FilmTime.length(title.remaining) + " left")
                .font(.subheadline).monospacedDigit().fixedSize()
        }
    }

    private func play(compact:Bool) -> some View {
        Button { room.start(title) } label: {
            Label(title.start > 0 ? "Resume" : title.series ? "Episodes" : "Play",
                  systemImage:title.series ? "rectangle.stack" : "play.fill")
        }.buttonStyle(CinemaButton(primary:true,compact:compact))
    }

    private func details(compact:Bool) -> some View {
        Button("About") { room.present(title) }
            .buttonStyle(CinemaButton(compact:compact))
    }

    @ViewBuilder private func restart(compact:Bool) -> some View {
        if title.start > 0 {
            Button("Start over") { room.start(title,from:0) }
                .buttonStyle(CinemaButton(compact:compact))
        }
    }
}
