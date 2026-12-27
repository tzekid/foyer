import SwiftUI

struct WatchView: View {
    let room: ScreeningRoom
    #if os(iOS)
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var remote = false
    @State private var shelfPick: String?
    @State private var reveal: String?
    #endif
    @State private var feed: Tonight?
    @State private var recommendations: [WatchShelf] = []
    @State private var hidden: Set<String> = []
    @State private var undo: Title?
    @State private var problem: String?
    @Environment(\.accessibilityReduceMotion) private var reduced

    #if os(macOS)
    @FocusState private var keys: Bool

    private var reading: Bool {
        room.section == .watch && room.path[.watch]?.isEmpty != false && room.now == nil
    }

    private func move(_ press:KeyPress, rows:[WatchShelf]) -> KeyPress.Result {
        guard reading, !rows.isEmpty else { return .ignored }
        let row = rows.firstIndex { $0.name == room.watchRow } ?? 0
        let available = rows[row].items
        guard !available.isEmpty else { return .ignored }
        let currentID = rows[row].name.isEmpty ? room.watchChoice : room.watchPoster
        let column = available.firstIndex { $0.showID == currentID } ?? 0
        if press.key == .return {
            room.present(available[column])
            return .handled
        }
        let vertical = press.key == .downArrow ? 1 : press.key == .upArrow ? -1 : 0
        let horizontal = press.key == .rightArrow ? 1 : press.key == .leftArrow ? -1 : 0
        let targetRow = row+vertical
        guard rows.indices.contains(targetRow), !rows[targetRow].items.isEmpty else { return .ignored }
        let next = rows[targetRow]
        let index = vertical != 0 && next.name.isEmpty
            ? next.items.firstIndex { $0.showID == room.watchChoice } ?? 0
            : min(next.items.count-1,max(0,column+horizontal))
        room.watchRow = next.name
        if next.name.isEmpty { room.watchChoice = next.items[index].showID }
        else { room.watchPoster = next.items[index].showID }
        return .handled
    }

    private func rowArrow(_ step:Int, items:[Title], index:Int) -> some View {
        let target = index + step
        let title = step < 0 ? "Previous title" : "Next title"
        return Button {
            guard items.indices.contains(target) else { return }
            room.watchRow = ""
            room.watchChoice = items[target].showID
            keys = true
        } label:{
            Image(systemName:step < 0 ? "chevron.left" : "chevron.right").font(.title3.bold())
                .frame(width:28,height:60).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!items.indices.contains(target))
        .help(title).accessibilityLabel(title)
    }

    private func watchStrip(_ items:[Title], active:Title, width:CGFloat) -> some View {
        let current = items.firstIndex { $0.id == active.id } ?? 0
        let span = max(1,min(items.count,Int((width-60)/171)))
        let tile = min(258,(width-72-CGFloat(span-1)*10)/CGFloat(span))
        return HStack(spacing:8) {
            rowArrow(-1,items:items,index:current)
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    LazyHStack(spacing:10) {
                        ForEach(items,id:\.id) { title in
                            let on = title.id == active.id
                            Button {
                                if on { room.present(title) }
                                else {
                                    room.watchRow = ""
                                    room.watchChoice = title.showID
                                    keys = true
                                }
                            } label:{
                                CompactStory(title:title,room:room)
                                    .frame(width:tile,height:max(94,tile*0.56))
                                    .overlay {
                                        if on {
                                            RoundedRectangle(cornerRadius:10)
                                                .strokeBorder(Light.blue,lineWidth:keys && room.watchRow.isEmpty ? 3 : 1)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(on ? .isSelected : [])
                            .help(on ? "About " + title.headline : "Preview " + title.headline)
                            .id(title.id)
                        }
                    }.scrollTargetLayout()
                }
                .scrollTargetBehavior(.viewAligned)
                .scrollIndicators(.hidden)
                .fixedSize(horizontal:false,vertical:true)
                .onChange(of:active.id,initial:true) { old,id in
                    withAnimation(old == id ? nil : expansion) { reader.scrollTo(id) }
                }
            }
            rowArrow(1,items:items,index:current)
        }
    }
    #endif

    private var shelves: [WatchShelf] {
        feed?.shelves(more:recommendations,hidden:hidden) ?? []
    }

    var body: some View {
        GeometryReader { geo in
            #if os(iOS)
            ScrollViewReader { reader in
                content(width:geo.size.width)
                    .onChange(of:room.watchChoice) { _, pick in
                        if let pick { withAnimation(expansion) { reader.scrollTo(pick,anchor:.top) } }
                    }
                    .onChange(of:reveal) { _, pick in
                        if let pick { withAnimation(expansion) { reader.scrollTo("preview." + pick) } }
                    }
            }
            .overlay(alignment:.top) {
                LinearGradient(stops:[.init(color:Light.dark,location:0),
                                      .init(color:Light.dark,location:0.83),
                                      .init(color:.clear,location:1)],startPoint:.top,endPoint:.bottom)
                    .frame(height:geo.safeAreaInsets.top+10)
                    .ignoresSafeArea(edges:.top)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            #else
            ScrollViewReader { reader in
                content(width:geo.size.width)
                    .focusable()
                    .focusEffectDisabled()
                    .focused($keys)
                    .onChange(of:reading,initial:true) { _, visible in
                        if visible { keys = true }
                    }
                    .onKeyPress(keys:[.leftArrow,.rightArrow,.upArrow,.downArrow,.return]) { move($0,rows:shelves) }
                    .onChange(of:room.watchRow) { _, name in
                        withAnimation(expansion) { reader.scrollTo(name) }
                    }
                    .onChange(of:shelves.map(\.name),initial:true) { _, rows in
                        if !room.watchRow.isEmpty && rows.contains(room.watchRow) { reader.scrollTo(room.watchRow) }
                    }
            }
            #endif
        }
        .background(Light.backdrop(cool:true))
        .safeAreaInset(edge:.bottom,spacing:0) {
            if let undo {
                HStack(spacing:14) {
                    Text("\(undo.headline) hidden").lineLimit(2)
                    Spacer(minLength:0)
                    Button("Undo") { restore(undo) }
                        .buttonStyle(CinemaButton(compact:true))
                        .frame(minHeight:44)
                }
                .padding(.horizontal,16).padding(.vertical,7)
                .background(.regularMaterial,in:.rect(cornerRadius:16))
                .frame(maxWidth:580).padding(.horizontal,15).padding(.bottom,5)
            }
        }
        .task(id:[room.refresh,room.watchVisit]) { await load() }
        #if os(iOS)
        .sheet(isPresented:$remote) { TVRemote(room:room) }
        #endif
    }

    private func content(width:CGFloat) -> some View {
        let rows = shelves
        return ScrollView {
            VStack(alignment:.leading,spacing:22) {
                #if os(iOS)
                HStack {
                    Text("Watch").font(.marquee(39)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    DeviceShortcut(room:room)
                    #if FOYER_HOUSEHOLD
                    if room.library.account.server.hasHousehold {
                        Button { room.downloads() } label: {
                            Image(systemName:"externaldrive")
                                .font(.system(size:25,weight:.medium))
                                .frame(width:44,height:44)
                                .background(.white.opacity(0.09),in:.circle)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Server downloads")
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
                if room.watchStale && feed != nil {
                    HStack {
                        Text("Watch hasn’t updated.").foregroundStyle(Light.quieter)
                        Spacer()
                        Button("Refresh") { room.watchVisit += 1 }.buttonStyle(CinemaButton(compact:true))
                    }.padding(.horizontal,18)
                }
                if let first = rows.first {
                    if first.name.isEmpty {
                        selection(first.items,width:max(270,width-36))
                            .padding(.horizontal,18)
                            .id(first.name)
                    }
                    ForEach(rows.filter { !$0.name.isEmpty },id:\.name) { row in
                        #if os(iOS)
                        VStack(alignment:.leading,spacing:12) {
                            Lineup(shelf:row,room:room,chosen:shelfPick) { story in
                                let choice = shelfPick == story.showID ? nil : story.showID
                                // Reveal the expanded card after the feed has grown. At the end
                                // of the scroll view a request against its old height is clamped.
                                withAnimation(expansion) {
                                    shelfPick = choice
                                    reveal = nil
                                } completion: {
                                    if choice == shelfPick { reveal = choice }
                                }
                            }
                            if let story = row.items.first(where:{ $0.showID == shelfPick }) {
                                Hero(title:story,room:room,reason:row.name,hide:{ hide(story) })
                                    .frame(minHeight:326)
                                    .padding(.horizontal,18)
                                    .padding(.bottom,10)
                                    .id("preview." + story.showID)
                            }
                        }
                        #else
                        let chosen = room.watchRow == row.name ? room.watchPoster : nil
                        VStack(spacing:16) {
                            Lineup(shelf:row,room:room,chosen:chosen) { story in
                                if chosen == story.showID { room.present(story) }
                                else {
                                    room.watchRow = row.name
                                    room.watchPoster = story.showID
                                    keys = true
                                }
                            }
                            if let story = row.items.first(where:{ $0.showID == chosen }) {
                                Hero(title:story,room:room,reason:row.name,hide:{ hide(story) })
                                    .frame(height:288).padding(.horizontal,18)
                            }
                        }.id(row.name)
                        #endif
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
                    VStack(spacing:16) {
                        PendingTile().frame(height:320).overlay { WaitIndicator(label:"Loading Watch") }
                        ForEach(0..<3,id:\.self) { _ in PendingTile().frame(height:108) }
                    }.padding(.horizontal,18)
                }
            }
            .padding(.top,10).padding(.bottom,36)
            .frame(maxWidth:.infinity,alignment:.leading)
        }
        .refreshable { await load() }
    }

    private var expansion: Animation? {
        reduced || room.preferences.reducedMotion ? nil : .easeInOut(duration:0.21)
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
            room.watchStale = false
            let rows = try await room.library.browseAfter(next)
            try Task.checkCancellation()
            recommendations = rows
        } catch {
            if Task.isCancelled { return }
            if error as? Failure == .expired { room.report(error) }
            else if error as? Failure == .refused { room.verify?() }
            else if feed != nil { room.watchStale = true }
            else { problem = Failure.message(error) }
        }
    }

    @ViewBuilder private func selection(_ items: [Title],width:CGFloat) -> some View {
        let active = items.first(where:{ $0.showID == room.watchChoice }) ?? items[0]
        #if os(macOS)
        VStack(spacing:12) {
            Hero(title:active,room:room,reason:reason(active),hide:{ hide(active) })
                .frame(height:min(382,max(299,width*0.29)))
            if items.count > 1 { watchStrip(items,active:active,width:width) }
        }
        #else
        if typeSize.isAccessibilitySize {
            fullWidth(items,active:active)
        } else {
            VStack(alignment:.leading,spacing:11) {
                Hero(title:active,room:room,reason:reason(active),hide:{ hide(active) })
                    .frame(minHeight:326)
                    .id(active.showID)
                if items.count > 1 {
                    // Keep the tap target under the finger when its story expands.
                    let cardWidth = min(251,(width - (items.count > 2 ? 31 : 10)) / 2)
                    ScrollView(.horizontal) {
                        LazyHStack(spacing:10) {
                            ForEach(items,id:\.showID) { title in
                                let chosen = title.showID == active.showID
                                preview(title)
                                    .frame(width:cardWidth,height:max(107,cardWidth*0.61))
                                    .overlay {
                                        if chosen {
                                            RoundedRectangle(cornerRadius:10).strokeBorder(.black.opacity(0.65),lineWidth:5)
                                            RoundedRectangle(cornerRadius:10).strokeBorder(Light.blue,lineWidth:2.5)
                                        }
                                    }
                                    .accessibilityAddTraits(chosen ? .isSelected : [])
                            }
                        }.scrollTargetLayout()
                    }
                    .scrollTargetBehavior(.viewAligned)
                    .scrollIndicators(.hidden)
                    .fixedSize(horizontal:false,vertical:true)
                }
            }
        }
        #endif
    }

    #if os(iOS)
    private func preview(_ title:Title) -> some View {
        Button {
            withAnimation(expansion) {
                shelfPick = nil
                room.watchChoice = title.showID
            }
        } label: {
            CompactStory(title:title,room:room)
                .frame(maxWidth:.infinity,minHeight:typeSize.isAccessibilitySize ? 175 : 95)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows a preview and playback options here.")
        .contextMenu { storyMenu(title) }
    }

    private func fullWidth(_ items:[Title],active:Title) -> some View {
        VStack(alignment:.leading,spacing:0) {
            ForEach(items,id:\.showID) { title in
                VStack(spacing:0) {
                    if title.showID == active.showID {
                        Hero(title:title,room:room,reason:reason(title),hide:{ hide(title) })
                            .frame(minHeight:326)
                    } else {
                        preview(title)
                    }
                }
                .padding(.bottom,11)
                .id(title.showID)
            }
        }
        .padding(.bottom,-11)
    }
    #endif

    @ViewBuilder private func storyMenu(_ title: Title) -> some View {
        if title.play {
            Button(title.start > 0 ? "Resume" : "Play") { room.start(title) }
            if title.start > 0 { Button("Start over") { room.start(title,from:0) } }
        }
        DeviceAction(room:room,item:title)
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
        #if os(iOS)
        if item.showID == shelfPick { shelfPick = nil; return }
        #endif
        if room.watchChoice == item.showID { room.watchChoice = nil }
    }

    private func restore(_ item: Title) {
        HiddenFromWatch.show(item.showID,for:room.library.account)
        hidden.remove(item.showID)
        undo = nil
        #if os(iOS)
        if shelves.first?.items.contains(where:{ $0.showID == item.showID }) == false {
            withAnimation(expansion) {
                reveal = nil
                shelfPick = item.showID
            } completion: {
                if shelfPick == item.showID { reveal = item.showID }
            }
            return
        }
        shelfPick = nil
        #endif
        room.watchChoice = item.showID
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
    @Environment(\.dynamicTypeSize) private var typeSize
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
                    HStack {
                        ArtworkView(art,in:room.gallery,width:200,fit:true).frame(width:55).padding(.leading,7)
                        Spacer()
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
                LinearGradient(colors:[.clear,.black.opacity(0.33),.black.opacity(0.91)],startPoint:.top,endPoint:.bottom)
                #endif
            }
            .overlay(alignment:.bottomLeading) {
                #if os(macOS)
                VStack(alignment:.leading,spacing:5) {
                    Text(title.headline).font(.headline).lineLimit(2).minimumScaleFactor(0.82)
                    Text(subtitle).font(.caption).foregroundStyle(Light.quieter).lineLimit(2)
                }.padding(11).padding(.leading,title.landscape == nil && title.poster != nil ? 54 : 0)
                #else
                HStack(alignment:.bottom,spacing:8) {
                    if title.landscape == nil && title.poster != nil { Color.clear.frame(width:51,height:1) }
                    VStack(alignment:.leading,spacing:3) {
                        Text(title.headline).font(.subheadline.bold()).lineLimit(2).minimumScaleFactor(0.89)
                        if !subtitle.isEmpty {
                            Text(subtitle).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
                        }
                    }
                }.padding(10)
                #endif
            }
            .clipShape(.rect(cornerRadius:10))
            .contentShape(.rect)
            .accessibilityElement(children:.combine)
    }
    private var subtitle: String {
        if title.start > 0 {
            return title.progressLabel
        }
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
    @Environment(\.dynamicTypeSize) private var typeSize

    private var facts: String {
        let count = title.series ? title.RecursiveItemCount : nil
        let amount = count.flatMap { $0 > 0 ? ($0 == 1 ? "1 episode" : "\($0) episodes") : nil }
        let length = !title.series && title.duration > 0 ? FilmTime.length(title.duration) : nil
        return [title.ProductionYear.map(String.init),length ?? amount,title.Genres?.first]
            .compactMap { $0 }.joined(separator:"  ·  ")
    }

    // Prefer a complete opening sentence when an overview won't fit on the card.
    private var summary: String {
        let copy = title.descriptionLine
        guard copy.count > 164 else { return copy }
        var end: String.Index?
        copy.enumerateSubstrings(in:copy.startIndex...,options:.bySentences) { _,range,_,stop in
            if copy.distance(from:copy.startIndex,to:range.upperBound) > 164 { stop = true }
            else { end = range.upperBound }
        }
        guard let end, copy.distance(from:copy.startIndex,to:end) >= 50 else { return copy }
        return copy[..<end].trimmingCharacters(in:.whitespacesAndNewlines)
    }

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
                #if os(macOS)
                Spacer(minLength:14)
                #else
                Spacer(minLength:80)
                #endif
                Text(reason).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text(title.headline)
                    #if os(macOS)
                    .font(.marquee(49))
                    #else
                    .font(.marquee(34))
                    #endif
                    .lineLimit(typeSize.isAccessibilitySize ? 4 : 2).minimumScaleFactor(0.7)
                    .accessibilityAddTraits([.isSelected, .isHeader])
                if title.start == 0, !facts.isEmpty, facts != reason {
                    Text(facts).lineLimit(2)
                        .font(.subheadline.weight(.medium)).foregroundStyle(.white.opacity(0.88))
                }
            }
            if !title.descriptionLine.isEmpty {
                Text(summary)
                    .font(.body).lineSpacing(2)
                    #if os(iOS)
                    .lineLimit(typeSize.isAccessibilitySize ? 6 : 4)
                    #else
                    .lineLimit(3)
                    #endif
                    .frame(maxWidth:510,alignment:.leading)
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
            ViewThatFits(in:.horizontal) {
                HStack(spacing:14) {
                    play(compact:false).fixedSize()
                    if title.start > 0 { progress }
                }
                VStack(alignment:.leading,spacing:12) {
                    if title.start > 0 { progress }
                    play(compact:false)
                }
            }.padding(.top,5)
            ViewThatFits(in:.horizontal) {
                HStack(spacing:8) {
                    details(compact:true).fixedSize().frame(minHeight:44).contentShape(.rect)
                    restart(compact:true).fixedSize().frame(minHeight:44).contentShape(.rect)
                    Spacer(minLength:0)
                    menu(restart:false)
                }
                HStack(spacing:8) {
                    details(compact:false)
                    Spacer(minLength:0)
                    menu(restart:true)
                }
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
                if let image = title.landscape {
                    #if os(macOS)
                    GeometryReader { frame in
                        ArtworkView(image,in:room.gallery,width:1560)
                            .frame(width:max(frame.size.width*0.72,frame.size.height*1.78))
                            .mask(LinearGradient(stops:[.init(color:.clear,location:0),
                                                        .init(color:.black,location:0.38)],startPoint:.leading,endPoint:.trailing))
                            .frame(maxWidth:.infinity,alignment:.trailing)
                    }
                    #else
                    ArtworkView(image,in:room.gallery,width:1250)
                    #endif
                }
                else { Light.backdrop(cool:true) }
                LinearGradient(stops:[.init(color:.black.opacity(0.015),location:0),
                                      .init(color:.black.opacity(0.35),location:0.31),
                                      .init(color:.black.opacity(0.88),location:1)],
                               startPoint:.top,endPoint:.bottom)
                LinearGradient(colors:[.black.opacity(0.48),.clear],startPoint:.bottomLeading,endPoint:.topTrailing)
            }
        }
        .clipShape(.rect(cornerRadius:12))
    }

    #if os(iOS)
    private var menuLabel: some View {
        Image(systemName:"ellipsis").frame(width:44,height:44)
            .background(.white.opacity(0.14),in:.circle)
    }

    private func menu(restart:Bool) -> some View {
        Menu {
            if restart && title.start > 0 { Button("Start over") { room.start(title,from:0) } }
            DeviceAction(room:room,item:title)
            Button("Hide from Watch",action:hide)
        } label: { menuLabel }
        .accessibilityLabel("More options")
    }
    #endif

    @ViewBuilder private var progress: some View {
        if title.remaining > 0 {
            HStack(spacing:9) {
                ProgressView(value:title.fraction)
                    .tint(.white).progressViewStyle(.linear).frame(minWidth:36)
                Text(title.progressLabel)
                    .font(.subheadline).monospacedDigit().fixedSize(horizontal:!typeSize.isAccessibilitySize,vertical:true)
            }
        } else {
            Text(title.progressLabel).font(.subheadline).monospacedDigit()
        }
    }

    private func play(compact:Bool) -> some View {
        Button { room.start(title) } label: {
            Label(title.start > 0 ? "Resume" : title.series ? "Episodes" : "Play",
                  systemImage:title.series ? "rectangle.stack" : "play.fill")
        }.buttonStyle(CinemaButton(primary:true,compact:compact))
    }

    private func details(compact:Bool) -> some View {
        Button(title.series ? "Shuffle episodes" : "About") {
            if title.series { room.chooseShuffle(title) }
            else { room.present(title) }
        }.buttonStyle(CinemaButton(compact:compact))
    }

    @ViewBuilder private func restart(compact:Bool) -> some View {
        if title.start > 0 {
            Button("Start over") { room.start(title,from:0) }
                .buttonStyle(CinemaButton(compact:compact))
        }
    }
}
