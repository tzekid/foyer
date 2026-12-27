import SwiftUI

struct CollectionView: View {
    let room: ScreeningRoom
    let shows: Bool
    private var data: Shelves { shows ? room.shows : room.films }
    @State private var choosing = false
    @State private var old = Selection()
    @State private var letter: String?
    @FocusState private var keys: Bool

    private var label: String {
        let amount = data.filters == Selection() ? data.total ?? data.titles.count : data.titles.count
        let unit = shows ? (amount == 1 ? "show" : "shows") : (amount == 1 ? "film" : "films")
        return "\(amount) " + unit
    }

    var body: some View {
        @Bindable var data = data
        GeometryReader { proxy in
            #if os(macOS)
            let side = min(514,max(340,proxy.size.width*0.335))
            let width = proxy.size.width-side-1
            HStack(spacing:0) {
                main(width:width)
                    .frame(width:width)
                Divider()
                if let title = data.current {
                    ScrollView {
                        SummaryCard(room:room,preview:title)
                            .padding(19)
                    }
                    .id(title.id)
                    .frame(width:side)
                    .background(.white.opacity(0.035))
                } else { Color.clear.frame(width:side) }
            }
            #else
            main(width:proxy.size.width)
            #endif
        }
        .background(Light.backdrop(cool:false))
        .task(id:room.changes) {
            await data.load(room,shows:shows)
            #if os(macOS)
            if room.path[room.section]?.isEmpty != false && room.now == nil { keys = true }
            #endif
        }
        #if os(macOS)
        .onChange(of:room.path[shows ? .shows : .films]?.isEmpty) { _, empty in
            if empty == true && room.section == (shows ? .shows : .films) { keys = true }
        }
        #endif
        .sheet(isPresented:$choosing) {
            SelectionSheet(value:$data.filters,genres:data.genres,decades:data.decades,
                           shows:shows,count:label,old:old)
                .presentationDetents([.medium,.large])
                .presentationDragIndicator(.visible)
                .preferredColorScheme(.dark)
        }
    }

    @ViewBuilder private func main(width:CGFloat) -> some View {
        VStack(spacing:0) {
            if let error = data.problem {
                RetryView(text:error) { Task { await data.load(room,shows:shows,reload:true) } }
            } else if data.all.isEmpty && !data.complete {
                let cols = columns(width:width,index:false)
                VStack(spacing:14) {
                    HStack {
                        Text(shows ? "Shows" : "Films").font(.headline)
                        Spacer()
                        WaitIndicator(label:shows ? "Loading shows" : "Loading films")
                    }
                    LazyVGrid(columns:cols,spacing:14) {
                        ForEach(0..<(3*cols.count),id:\.self) { _ in
                            PendingTile().aspectRatio(2/3,contentMode:.fit)
                        }
                    }
                    Spacer(minLength:0)
                }.padding(15).clipped()
            }
            if !data.all.isEmpty || data.complete {
                header(width:width)
                if data.titles.isEmpty {
                    if data.all.isEmpty { ContentUnavailableView(shows ? "No shows" : "No films",systemImage:shows ? "tv" : "film",description:Text("This viewer doesn’t have any here yet.")) }
                    else { RetryView(text:"No matches with these filters.",label:"Clear filters") { data.filters = Selection() } }
                } else { grid(width:width) }
            }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
    }

    private func header(width:CGFloat) -> some View {
        @Bindable var data = data
        return HStack(spacing:10) {
            VStack(alignment:.leading,spacing:3) {
                Text(label)
                    #if os(macOS)
                    .font(.marquee(25))
                    #else
                    .font(.marquee(34))
                    #endif
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .accessibilityAddTraits(.isHeader)
                #if os(iOS)
                Text(data.filters.labels.joined(separator:" · ")).font(.caption).lineLimit(2).foregroundStyle(Light.quieter)
                #endif
            }
            if !data.complete { ProgressView().controlSize(.small) }
            Spacer(minLength:4)
            #if os(macOS)
            Button {
                Task { await data.load(room,shows:shows,reload:true) }
            } label: { Image(systemName:"arrow.clockwise") }
                .buttonStyle(.plain)
                .accessibilityLabel("Refresh library").help("Refresh library")
                .keyboardShortcut("r",modifiers:.command)
                .disabled(!data.complete)
            if width > 755 {
                Picker("Genre",selection:$data.filters.genre) { genreList(data.genres) }
                    .labelsHidden().frame(maxWidth:133)
                Picker("Status",selection:$data.filters.status) { statusList }
                    .labelsHidden().frame(maxWidth:112)
            }
            Picker("Sort",selection:$data.filters.order) { orderList }.labelsHidden().frame(maxWidth:129)
            #endif
            Button {
                old = data.filters
                choosing = true
            } label:{
                #if os(macOS)
                let active = data.filters != Selection()
                Label(active ? "Filters on" : "Filter",systemImage:"line.3.horizontal.decrease")
                #else
                Text("Sort and filter")
                #endif
            }.buttonStyle(CinemaButton(compact:compact))
                .accessibilityIdentifier("Sort and filter")
        }.padding(.horizontal,15)
            .padding(.top,compact ? 8 : 13)
            .padding(.bottom,11)
    }

    private var compact: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    private func columns(width:CGFloat,index:Bool) -> [GridItem] {
        let useful = width - (compact ? 30 : (index ? 50 : 28))
        let count = max(2,Int((useful+10) / (compact ? 115 : 104)))
        return Array(repeating:GridItem(.flexible(minimum:65),spacing:10,alignment:.top),count:count)
    }

    private func grid(width:CGFloat) -> some View {
        @Bindable var data = data
        let index = !compact && data.titles.count >= 48 && data.letters.count > 2
        let cols = columns(width:width,index:index)
        return ScrollViewReader { reader in
            ScrollView {
                LazyVGrid(columns:cols,alignment:.leading,spacing:compact ? 13 : 17) {
                    ForEach(data.titles) { title in
                        cell(title)
                            .id(title.id)
                    }
                }
                #if os(macOS)
                .scrollTargetLayout()
                #endif
                .padding(.leading,compact ? 15 : 14)
                .padding(.trailing,compact ? 15 : index ? 36 : 14)
                .padding(.top,4)
                .padding(.bottom,24)
            }
            // NavigationStack keeps the exact touch offset. Reapplying a row
            // anchor on return would drop the partially visible row above it.
            #if os(macOS)
            .scrollPosition(id:$data.leading,anchor:.top)
            #endif
            .refreshable { await data.load(room,shows:shows,reload:true) }
            .overlay(alignment:.trailing) {
                if index { alphabet(reader) }
            }
            #if os(macOS)
            .focusable()
            .focusEffectDisabled()
            .focused($keys)
            .onKeyPress(.return) {
                guard let title = data.current else { return .ignored }
                room.present(title)
                return .handled
            }
            .onMoveCommand { step in
                let current = data.currentIndex
                let delta = switch step {
                case .left: -1
                case .right: 1
                case .down: cols.count
                case .up: -cols.count
                default: 0
                }
                let candidate = min(data.titles.count-1,max(0,current+delta))
                guard data.titles.indices.contains(candidate) else { return }
                let title = data.titles[candidate]
                data.select(title)
                reader.scrollTo(title.id)
            }
            #endif
        }
    }

    private func cell(_ title: Title) -> some View {
        let selected = compact && data.selected == title.id
        return Button {
            #if os(macOS)
            if selected { room.present(title) }
            else { data.select(title); keys = true }
            #else
            room.present(title)
            #endif
        } label:{
            VStack(alignment:.leading,spacing:5) {
                CinemaPoster(item:title,gallery:room.gallery)
                    .overlay { RoundedRectangle(cornerRadius:7).strokeBorder(selected ? Light.blue : .clear,lineWidth:3) }
                    .overlay(alignment:.topTrailing) {
                        if title.UserData?.IsFavorite == true {
                            Image(systemName:"heart.fill").font(.caption).padding(6)
                                .background(.black.opacity(0.68),in:.circle).padding(5)
                        }
                    }
                #if os(iOS)
                let facts = [title.ProductionYear.map(String.init),title.Genres?.first].compactMap{$0}.joined(separator:" · ")
                Text(title.poster == nil && !facts.isEmpty ? facts : title.Name)
                    .font(.caption.weight(.medium)).lineLimit(2).multilineTextAlignment(.leading)
                    .fixedSize(horizontal:false,vertical:true)
                #endif
            }
            .contentShape(.rect)
        }.buttonStyle(.plain)
            .accessibilityLabel(title.headline)
            .accessibilityIdentifier("library." + title.headline)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help(title.Name)
            .contextMenu {
                Button("Details") { room.present(title) }
                if title.play {
                    Button(title.start > 0 ? "Resume" : "Play") { room.start(title) }
                }
                if title.series {
                    Button("Shuffle episodes") { room.chooseShuffle(title) }
                }
            }
    }

    private func alphabet(_ reader: ScrollViewProxy) -> some View {
        let letters = data.letters
        return GeometryReader { proxy in
            let height = min(proxy.size.height-20,CGFloat(letters.count)*21)
            let y = max(0,(proxy.size.height-height)/2)
            VStack(spacing:0) {
                ForEach(letters,id:\.1) { entry in
                    Text(entry.0).font(.system(size:11,weight:.bold))
                        .frame(maxWidth:.infinity,maxHeight:.infinity).foregroundStyle(Light.blue)
                }
            }
            .frame(width:35,height:max(1,height))
            .contentShape(.rect)
            .overlay(alignment:.leading) {
                if let letter {
                    Text(letter).font(.marquee(39)).frame(width:62,height:74)
                        .background(.regularMaterial,in:.rect(cornerRadius:13))
                        .offset(x:-77).allowsHitTesting(false)
                }
            }
            .gesture(DragGesture(minimumDistance:0).onChanged { sample in
                let n = min(letters.count-1,max(0,Int(sample.location.y/max(1,height)*CGFloat(letters.count))))
                guard letters.indices.contains(n),letter != letters[n].0 else { return }
                letter = letters[n].0
                reader.scrollTo(letters[n].1,anchor:.top)
            }.onEnded { _ in letter = nil })
            .offset(y:y)
        }
        .frame(width:35)
        .accessibilityHidden(true)
    }
}

@MainActor @ViewBuilder private func genreList(_ values:[String]) -> some View {
    Text("All genres").tag(nil as String?)
    ForEach(values,id:\.self) { Text($0).tag(Optional($0)) }
}

@MainActor @ViewBuilder private var statusList: some View {
    ForEach(Selection.Status.allCases,id:\.self) { Text($0.rawValue).tag($0) }
}

@MainActor @ViewBuilder private var orderList: some View {
    ForEach(Selection.Order.allCases,id:\.self) { Text($0.rawValue).tag($0) }
}

private struct SelectionSheet: View {
    @Binding var value:Selection
    let genres:[String]
    let decades:[Int]
    let shows:Bool
    let count:String
    let old:Selection
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing:6) {
            HStack {
                Button("Cancel") { value = old; dismiss() }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Text(count).font(.headline)
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(CinemaButton(primary:true,compact:true))
                    .keyboardShortcut(.defaultAction)
            }.padding(.horizontal,18)
                .padding(.top,18)
            Form {
                Picker("Sort by",selection:$value.order) { orderList }
                Picker("Show",selection:$value.status) { statusList }
                if !genres.isEmpty { Picker("Genre",selection:$value.genre) { genreList(genres) } }
                if !decades.isEmpty {
                    Picker("Decade",selection:$value.decade) {
                        Text("Any year").tag(nil as Int?)
                        ForEach(decades,id:\.self) { year in
                            Text(String(year)+"s").tag(Optional(year))
                        }
                    }
                }
                if !shows {
                    Picker("Running time",selection:$value.length) {
                        Text("Any length").tag(nil as Int?)
                        ForEach([30,60,90,120,150],id:\.self) { n in
                            Text("Up to \(n) min").tag(Optional(n))
                        }
                    }
                }
                Button("Reset all") { value = Selection() }.disabled(value == Selection())
            }.formStyle(.grouped)
        }
        #if os(macOS)
        .frame(width:445,height:385)
        #endif
    }
}
