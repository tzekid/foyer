import SwiftUI

/// A tab change may remove the Search view. Keep results and the highlight
/// with this viewer’s window, never in global defaults or hidden views.
@MainActor @Observable
final class LookupState {
    enum Source: String, Hashable {
        case local = "Library", people = "People"
        #if FOYER_HOUSEHOLD
        case catalog = "FileList"
        #endif
    }
    var found:[Title] = []
    var genres:[String] = []
    var query:String?
    var selected:String?
    var facets = LibrarySearch.Filters()
    var initial: String?
    var peopleMatches: Int?
    var lastFilters: LibrarySearch.Filters?
    #if FOYER_HOUSEHOLD
    let catalog = CatalogState()
    var catalogFilter = House.CatalogFilter.all
    #endif
    var source = Source.local
    var role = LibrarySearch.actors
    var lastScope:LibrarySearch?
    var total:Int?
    var next:Int?
    var revision:Int?

    var prompt:String {
        switch source {
        case .local: "Title, year or genre"
        case .people: "Name"
        #if FOYER_HOUSEHOLD
        case .catalog: "Title or IMDb ID"
        #endif
        }
    }
}

struct LookupView: View {
    private typealias Source = LookupState.Source
    @Bindable private var lookup:LookupState
    init(room:ScreeningRoom) {
        self.room = room
        self.lookup = room.lookup
    }
    @Bindable var room: ScreeningRoom
    #if os(macOS)
    @FocusState private var keys: Bool
    @State private var pendingFocus = false
    #endif
    @State private var error:String?
    @State private var retry = 0
    @FocusState private var keyboard:Bool
    private var phrase:String { room.search.trimmingCharacters(in:.whitespacesAndNewlines) }
    private var fresh:Bool { lookup.query == phrase && lookup.lastScope == category && lookup.lastFilters == filters }

    private var filters: LibrarySearch.Filters { lookup.source == .people ? .init(initial:lookup.initial) : lookup.facets }
    private var filterName:String {
        #if FOYER_HOUSEHOLD
        if lookup.source == .catalog { return lookup.catalogFilter == .all ? "" : lookup.catalogFilter.rawValue }
        #endif
        return filters.label
    }

    private func clearFilters() {
        switch lookup.source {
        case .local: lookup.facets = .init()
        case .people: lookup.initial = nil
        #if FOYER_HOUSEHOLD
        case .catalog: lookup.catalogFilter = .all
        #endif
        }
    }

    private var toolbar:some View {
        HStack(spacing:9) {
            sources
            Menu {
                switch lookup.source {
                case .local:
                    Picker("Include",selection:$lookup.facets.kind) {
                        ForEach(LibrarySearch.Filters.Kind.allCases,id:\.self) { value in
                            Text(value.rawValue).tag(value)
                        }
                    }.pickerStyle(.inline)
                    Toggle("Unwatched only",isOn:$lookup.facets.unwatched)
                    if !lookup.genres.isEmpty {
                        Picker("Genre",selection:$lookup.facets.genre) {
                            Text("All genres").tag(String?.none)
                            ForEach(lookup.genres,id:\.self) { genre in Text(genre).tag(Optional(genre)) }
                        }.pickerStyle(.menu)
                    }
                case .people:
                    Picker("Credits",selection:$lookup.role) {
                        ForEach(LibrarySearch.allCases.filter { $0 != .titles },id:\.self) { value in
                            Text(value.rawValue).tag(value)
                        }
                    }.pickerStyle(.inline)
                    Picker("Starts with",selection:$lookup.initial) {
                        Text("All names").tag(String?.none)
                        ForEach(LibrarySearch.Filters.letters,id:\.self) { letter in Text(letter).tag(Optional(letter)) }
                    }.pickerStyle(.menu)
                #if FOYER_HOUSEHOLD
                case .catalog:
                    Picker("Include",selection:$lookup.catalogFilter) {
                        ForEach(House.CatalogFilter.allCases,id:\.self) { value in Text(value.rawValue).tag(value) }
                    }.pickerStyle(.inline)
                #endif
                }
                if !filterName.isEmpty { Divider(); Button("Clear filters",action:clearFilters) }
            } label:{
                Image(systemName:filterName.isEmpty ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                    .font(.title2)
                    .frame(minWidth:42,minHeight:42)
            }
            .fixedSize()
            .accessibilityLabel("Filter search").accessibilityValue(filterName)
            .accessibilityIdentifier("Filter search")
        }
    }

    @State private var pageError:String?
    @State private var retryPage = 0
    @State private var previewWidth:CGFloat = 337

    private var category:LibrarySearch { lookup.source == .people ? lookup.role : .titles }
    private var summary:String {
        if lookup.source == .people { return lookup.role.rawValue + "  ·  " + String(lookup.total ?? lookup.found.count) }
        if phrase.isEmpty && filters.empty { return "Recently added" }
        if lookup.next != nil { return "In your library" }
        return lookup.found.count == 1 ? "One result" : "\(lookup.found.count) results"
    }

    var body: some View {
        GeometryReader { geo in
            #if os(macOS)
            VStack(alignment:.leading,spacing:9) {
                toolbar.frame(maxWidth:460).padding(.horizontal,18).padding(.top,10)
                searchContent
            }
            .onChange(of:geo.size.width,initial:true) { _,width in previewWidth = min(660,max(350,width*0.42)) }
            #else
            VStack(alignment:.leading,spacing:9) {
                Text("Search").font(.marquee(39)).padding(.top,13).accessibilityAddTraits(.isHeader)
                HStack(spacing:9) {
                    Image(systemName:"magnifyingglass").foregroundStyle(Light.quieter)
                    TextField(lookup.prompt,text:$room.search)
                        .accessibilityIdentifier("Search library")
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .submitLabel(.search).focused($keyboard)
                        .onSubmit { keyboard = false }
                    if !phrase.isEmpty {
                        Button { room.search = ""; keyboard = true } label:{
                            Image(systemName:"xmark.circle.fill").frame(width:31,height:42).contentShape(.rect)
                        }.buttonStyle(.plain).accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal,11)
                .frame(height:46)
                .background(.white.opacity(0.115),in:.rect(cornerRadius:13))
                toolbar
                searchContent
            }.padding(.horizontal,17)
            #endif
        }
        .background(Light.backdrop(cool:false))
        .task(id:Request(term:phrase,scope:category,filters:filters,retry:retry,refresh:room.refresh)) {
            #if FOYER_HOUSEHOLD
            guard lookup.source != .catalog else { return }
            #endif
            if !fresh || lookup.revision != room.refresh || error != nil { await run() }
        }
        .onChange(of:lookup.source) { _,_ in keyboard = false; retry += 1 }
    }

    private var sources:some View {
        Picker("Search in",selection:$lookup.source) {
            Text("Library").tag(Source.local)
            Text("People").tag(Source.people)
            #if FOYER_HOUSEHOLD
            if room.library.account.server.hasHousehold { Text("FileList").tag(Source.catalog) }
            #endif
        }.pickerStyle(.segmented).labelsHidden()
    }

    @ViewBuilder private var searchContent:some View {
        if !filterName.isEmpty {
            Button(action:clearFilters) {
                Label(filterName,systemImage:"xmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Light.blue)
                    .padding(.horizontal,12)
                    .frame(minHeight:38)
                    .background(Light.blue.opacity(0.13),in:.capsule)
            }.buttonStyle(.plain)
            .accessibilityLabel("Clear filters")
            .accessibilityValue(filterName)
            .padding(.horizontal,7)
        }
        switch lookup.source {
        case .local, .people:
            #if os(macOS)
            HStack(spacing:0) {
                resultColumn.frame(maxWidth:.infinity)
                Divider()
                ScrollView {
                    if fresh, let current = lookup.found.first(where:{ $0.id == lookup.selected }) ?? lookup.found.first {
                        SummaryCard(room:room,preview:current).padding(19).id(current.id)
                    }
                }
                .frame(width:previewWidth)
                .background(.white.opacity(0.035))
            }
            #else
            results
            #endif
        #if FOYER_HOUSEHOLD
        case .catalog:
            CatalogSearch(room:room,phrase:phrase,previewWidth:previewWidth,
                          filter:lookup.catalogFilter,results:lookup.catalog,endEditing:{ keyboard = false }) { film in
                guard room.transfers == nil else { return }
                keyboard = false
                room.downloads()
                room.transfers?.push(.film(film))
            }
        #endif
        }
    }

    #if os(macOS)
    private var resultColumn:some View {
        ScrollViewReader { reader in
            results
                .focusable()
                .focusEffectDisabled()
                .focused($keys)
                .onChange(of:room.chooseResult) { _,_ in
                    pendingFocus = !fresh || lookup.found.isEmpty
                    keys = true
                }
                .onChange(of:room.path[.search]?.isEmpty == false) { _, pushed in
                    if !pushed && fresh { keys = true }
                }
                .onChange(of:lookup.selected,initial:true) { _,target in
                    if let target, target != lookup.found.first?.id || keys { reader.scrollTo(target) }
                }
                .onKeyPress(keys:[.upArrow,.downArrow,.return]) { press in
                    guard room.section == .search, room.now == nil, room.path[.search]?.isEmpty != false, fresh, !lookup.found.isEmpty else { return .ignored }
                    let index = lookup.found.firstIndex { $0.id == lookup.selected } ?? 0
                    if press.key == .return {
                        room.present(lookup.found[index])
                    } else if press.key == .upArrow && index == 0 {
                        keys = false
                        room.editSearch += 1
                    } else {
                        let target = press.key == .downArrow ? index+1 : index-1
                        if lookup.found.indices.contains(target) { lookup.selected = lookup.found[target].id }
                    }
                    return .handled
                }
        }
    }
    #endif

    private struct Request:Hashable {
        let term:String
        let scope:LibrarySearch
        let filters:LibrarySearch.Filters
        let retry:Int
        let refresh:Int
    }

    @ViewBuilder private var results:some View {
        if let error, fresh {
            RetryView(text:error) { retry += 1 }
        } else if !fresh {
            ProgressView().frame(maxWidth:.infinity,minHeight:175)
        } else {
            ScrollView {
                LazyVStack(alignment:.leading,spacing:7) {
                    if lookup.source == .local && phrase.isEmpty && !lookup.genres.isEmpty {
                        ScrollView(.horizontal) {
                            HStack {
                                ForEach(lookup.genres,id:\.self) { genre in
                                    Button(genre) {
                                        lookup.facets.genre = lookup.facets.genre == genre ? nil : genre
                                        keyboard = false
                                    }.buttonStyle(CinemaButton(primary:lookup.facets.genre == genre,compact:true))
                                }
                            }.padding(.vertical,4)
                        }.scrollIndicators(.hidden)
                    }
                    if !lookup.found.isEmpty {
                        Text(summary)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Light.quieter).padding(.vertical,5)
                        ForEach(lookup.found) { value in result(value) }
                        if let next = lookup.next {
                            if let pageError {
                                RetryView(text:pageError) { self.pageError = nil; retryPage += 1 }
                            } else {
                                ProgressView().frame(maxWidth:.infinity)
                                    .id(next)
                                    .task(id:retryPage) { await append(from:next) }
                            }
                        }
                    } else if !phrase.isEmpty || lookup.source == .people || !filters.empty {
                        if !filters.empty {
                            Text("No matches with these filters.").foregroundStyle(Light.quieter)
                            Button("Clear filters",action:clearFilters).buttonStyle(CinemaButton(compact:true))
                        } else if phrase.isEmpty {
                            Text("No names here yet. Try different credits.").foregroundStyle(Light.quieter)
                        } else {
                            ContentUnavailableView.search(text:phrase)
                        }
                        if lookup.source == .local, let count = lookup.peopleMatches, count > 0 {
                            Button(count == 1 ? "One person matches" : "See \(count) people") {
                                lookup.initial = nil
                                lookup.role = .people
                                lookup.source = .people
                            }.buttonStyle(CinemaButton(compact:true))
                        }
                        #if FOYER_HOUSEHOLD
                        if lookup.source == .local && !phrase.isEmpty && room.library.account.server.hasHousehold {
                            Button("Look on FileList") { lookup.source = .catalog }
                                .buttonStyle(CinemaButton(primary:true))
                                .frame(maxWidth:.infinity)
                        }
                        #endif
                    } else if lookup.genres.isEmpty {
                        Text("Look for a title, an actor or a year.")
                            .foregroundStyle(Light.quieter)
                            .padding(.top,22)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
                #if os(macOS)
                .padding(18)
                #else
                .padding(.vertical,7)
                #endif
                .padding(.bottom,19)
            }.id(lookup.query)
                .scrollDismissesKeyboard(.immediately)
        }
    }

    private func result(_ item:Title) -> some View {
        let actor = item.Type == "Person"
        return Button {
            #if os(macOS)
            if lookup.selected == item.id { room.present(item) }
            else { lookup.selected = item.id }
            #else
            keyboard = false
            room.present(item)
            #endif
        } label:{
            HStack(spacing:13) {
                if actor {
                    Portrait(picture:item.primary,name:item.Name,gallery:room.gallery)
                        .frame(width:48,height:52).clipShape(.rect(cornerRadius:12))
                } else {
                    CinemaPoster(item:item,gallery:room.gallery,compact:true).frame(width:49,height:74)
                }
                VStack(alignment:.leading,spacing:4) {
                    Text(item.Name).font(.headline).lineLimit(2)
                    if actor {
                        Text("Person").font(.footnote).foregroundStyle(Light.quieter)
                    } else {
                        if item.episode { Text(item.headline).font(.subheadline).lineLimit(1) }
                        Text(item.line).font(.footnote).lineLimit(1).foregroundStyle(Light.quieter)
                        if !item.descriptionLine.isEmpty {
                            Text(item.descriptionLine).font(.subheadline).lineLimit(2)
                                .foregroundStyle(Light.quieter)
                        }
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength:0)
                #if os(iOS)
                Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary)
                #endif
            }.padding(9)
                #if os(macOS)
                .background(.white.opacity(lookup.selected == item.id ? 0.13 : 0),in:.rect(cornerRadius:9))
                .overlay {
                    if keys && lookup.selected == item.id {
                        RoundedRectangle(cornerRadius:9).strokeBorder(Light.blue,lineWidth:2)
                    }
                }
                #endif
                .contentShape(.rect)
        }.buttonStyle(.plain)
            .accessibilityIdentifier("result." + item.Name)
            .id(item.id)
    }

    private func run() async {
        let text = phrase, section = category, active = filters
        lookup.peopleMatches = nil
        error = nil
        pageError = nil
        do {
            if !text.isEmpty { try await Task.sleep(for:.milliseconds(220)) }
            if section == .titles && lookup.genres.isEmpty {
                do { lookup.genres = try await room.library.genres() }
                catch { if error as? Failure == .expired { throw error } }
            }
            try Task.checkCancellation()
            let page = try await room.library.lookup(text,in:section,genres:lookup.genres,from:0,filters:active)
            guard !Task.isCancelled,text == phrase,section == category,active == filters else { return }
            let keep = fresh && page.next != nil && lookup.found.count > page.items.count &&
                lookup.found.prefix(page.items.count).map(\.id) == page.items.map(\.id)
            if !keep { lookup.next = page.next }
            lookup.total = page.total
            lookup.lastScope = section
            lookup.lastFilters = active
            if keep { lookup.found.replaceSubrange(0..<page.items.count,with:page.items) }
            else { lookup.found = page.items }
            if lookup.query != text || !lookup.found.contains(where:{ $0.id == lookup.selected }) { lookup.selected = lookup.found.first?.id }
            lookup.revision = room.refresh
            lookup.query = text
            #if os(macOS)
            if pendingFocus { pendingFocus = false; keys = true }
            #endif
            if lookup.found.isEmpty && section == .titles && !text.isEmpty {
                let hits = try? await room.library.matchingPeople(text)
                guard !Task.isCancelled, text == phrase, section == category, active == filters else { return }
                lookup.peopleMatches = hits
            }
        } catch {
            if Task.isCancelled || text != phrase { return }
            if error as? Failure == .expired { room.report(error) }
            else {
                lookup.lastScope = section
                lookup.lastFilters = active
                self.error = Failure.message(error)
                lookup.query = text
                lookup.revision = nil
                lookup.found = []
            }
        }
    }

    private func append(from offset:Int) async {
        let text = phrase, section = category, active = filters
        do {
            let page = try await room.library.lookup(text,in:section,genres:lookup.genres,from:offset,filters:active)
            guard !Task.isCancelled, text == phrase, section == category, active == filters, lookup.next == offset else { return }
            var known = Set(lookup.found.map(\.id))
            let rows = page.items.filter { known.insert($0.id).inserted }
            lookup.found += rows
            lookup.next = rows.isEmpty ? nil : page.next
        } catch {
            if Task.isCancelled { return }
            if error as? Failure == .expired { room.report(error) }
            else { pageError = Failure.message(error) }
        }
    }
}
