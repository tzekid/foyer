import SwiftUI

struct LookupView: View {
    @Bindable var room: ScreeningRoom
    @State private var found:[Title] = []
    #if os(macOS)
    @FocusState private var keys: Bool
    @State private var pendingFocus = false
    #endif
    @State private var genres:[String] = []
    @State private var query:String?
    @State private var selected:String?
    @State private var error:String?
    @State private var retry = 0
    @FocusState private var keyboard:Bool
    private var phrase:String { room.search.trimmingCharacters(in:.whitespacesAndNewlines) }
    private var fresh:Bool { query == phrase && lastScope == category && lastFilters == filters }

    @State private var facets = LibrarySearch.Filters()
    @State private var initial: String?
    @State private var peopleMatches: Int?
    @State private var lastFilters: LibrarySearch.Filters?
    #if FOYER_HOUSEHOLD
    @State private var catalogFilter = House.CatalogFilter.all
    #endif

    private var filters: LibrarySearch.Filters { source == .people ? .init(initial:initial) : facets }
    private var filterName:String {
        #if FOYER_HOUSEHOLD
        if source == .catalog { return catalogFilter == .all ? "" : catalogFilter.rawValue }
        #endif
        return filters.label
    }

    private func clearFilters() {
        switch source {
        case .local: facets = .init()
        case .people: initial = nil
        #if FOYER_HOUSEHOLD
        case .catalog: catalogFilter = .all
        #endif
        }
    }

    private var toolbar:some View {
        HStack(spacing:9) {
            sources
            Menu {
                switch source {
                case .local:
                    Picker("Include",selection:$facets.kind) {
                        ForEach(LibrarySearch.Filters.Kind.allCases,id:\.self) { value in
                            Text(value.rawValue).tag(value)
                        }
                    }.pickerStyle(.inline)
                    Toggle("Unwatched only",isOn:$facets.unwatched)
                    if !genres.isEmpty {
                        Picker("Genre",selection:$facets.genre) {
                            Text("All genres").tag(String?.none)
                            ForEach(genres,id:\.self) { genre in Text(genre).tag(Optional(genre)) }
                        }.pickerStyle(.menu)
                    }
                case .people:
                    Picker("Credits",selection:$role) {
                        ForEach(LibrarySearch.allCases.filter { $0 != .titles },id:\.self) { value in
                            Text(value.rawValue).tag(value)
                        }
                    }.pickerStyle(.inline)
                    Picker("Starts with",selection:$initial) {
                        Text("All names").tag(String?.none)
                        ForEach(LibrarySearch.Filters.letters,id:\.self) { letter in Text(letter).tag(Optional(letter)) }
                    }.pickerStyle(.menu)
                #if FOYER_HOUSEHOLD
                case .catalog:
                    Picker("Include",selection:$catalogFilter) {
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

    @State private var source = Source.local
    @State private var role = LibrarySearch.actors
    @State private var lastScope:LibrarySearch?
    @State private var next:Int?
    @State private var total:Int?
    @State private var pageError:String?
    @State private var retryPage = 0
    @State private var previewWidth:CGFloat = 337

    private var category:LibrarySearch { source == .people ? role : .titles }
    private var summary:String {
        if source == .people { return role.rawValue + "  ·  " + String(total ?? found.count) }
        if phrase.isEmpty && filters.empty { return "Recently added" }
        if next != nil { return "In your library" }
        return found.count == 1 ? "One result" : "\(found.count) results"
    }

    var body: some View {
        GeometryReader { geo in
            #if os(macOS)
            VStack(alignment:.leading,spacing:9) {
                toolbar.frame(maxWidth:460).padding(.horizontal,18)
                searchContent
            }
            .onChange(of:geo.size.width,initial:true) { _,width in previewWidth = max(337,width*0.36) }
            #else
            VStack(alignment:.leading,spacing:9) {
                Text("Search").font(.marquee(39)).padding(.top,13).accessibilityAddTraits(.isHeader)
                HStack(spacing:9) {
                    Image(systemName:"magnifyingglass").foregroundStyle(Light.quieter)
                    TextField(source == .people ? "Name" : "Title, year or genre",text:$room.search)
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
            guard source != .catalog else { return }
            #endif
            await run()
        }
        .onChange(of:source) { _,_ in keyboard = false; retry += 1 }
    }

    private enum Source: String, Hashable {
        case local = "Library", people = "People"
        #if FOYER_HOUSEHOLD
        case catalog = "FileList"
        #endif
    }

    private var sources:some View {
        Picker("Search in",selection:$source) {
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
        switch source {
        case .local, .people:
            #if os(macOS)
            HStack(spacing:0) {
                resultColumn.frame(maxWidth:.infinity)
                Divider()
                ScrollView {
                    if fresh, let selected = found.first(where:{ $0.id == selected }) ?? found.first {
                        SummaryCard(room:room,preview:selected).padding(19).id(selected.id)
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
            CatalogSearch(room:room,phrase:phrase,previewWidth:previewWidth,filter:catalogFilter) { id in
                guard room.transfers == nil else { return }
                keyboard = false
                room.downloads()
                room.transfers?.push(.film(id))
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
                    pendingFocus = !fresh || found.isEmpty
                    keys = true
                }
                .onChange(of:room.path[.search]?.isEmpty == false) { _, pushed in
                    if !pushed && fresh { keys = true }
                }
                .onChange(of:selected) { _,target in
                    if keys, let target { reader.scrollTo(target) }
                }
                .onKeyPress(keys:[.upArrow,.downArrow,.return]) { press in
                    guard fresh, !found.isEmpty else { return .ignored }
                    let index = found.firstIndex { $0.id == selected } ?? 0
                    if press.key == .return {
                        room.present(found[index])
                    } else if press.key == .upArrow && index == 0 {
                        keys = false
                        room.editSearch += 1
                    } else {
                        let target = press.key == .downArrow ? index+1 : index-1
                        if found.indices.contains(target) { selected = found[target].id }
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
                    if source == .people {
                        Picker("Credits",selection:$role) {
                            ForEach(LibrarySearch.allCases.filter { $0 != .titles },id:\.self) { value in
                                Text(value.rawValue).tag(value)
                            }
                        }.pickerStyle(.menu)
                    } else if phrase.isEmpty && !genres.isEmpty {
                        ScrollView(.horizontal) {
                            HStack {
                                ForEach(genres,id:\.self) { genre in
                                    Button(genre) {
                                        facets.genre = facets.genre == genre ? nil : genre
                                        keyboard = false
                                    }.buttonStyle(CinemaButton(primary:facets.genre == genre,compact:true))
                                }
                            }.padding(.vertical,4)
                        }.scrollIndicators(.hidden)
                    }
                    if !found.isEmpty {
                        Text(summary)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Light.quieter).padding(.vertical,5)
                        ForEach(found) { value in result(value) }
                        if let next {
                            if let pageError {
                                RetryView(text:pageError) { self.pageError = nil; retryPage += 1 }
                            } else {
                                ProgressView().frame(maxWidth:.infinity)
                                    .id(next)
                                    .task(id:retryPage) { await append(from:next) }
                            }
                        }
                    } else if !phrase.isEmpty || source == .people || !filters.empty {
                        if !filters.empty {
                            Text("No matches with these filters.").foregroundStyle(Light.quieter)
                            Button("Clear filters",action:clearFilters).buttonStyle(CinemaButton(compact:true))
                        } else if phrase.isEmpty {
                            Text("No names here yet. Try another role.").foregroundStyle(Light.quieter)
                        } else {
                            ContentUnavailableView.search(text:phrase)
                        }
                        if source == .local, let peopleMatches, peopleMatches > 0 {
                            Button(peopleMatches == 1 ? "One person matches" : "See \(peopleMatches) people") {
                                initial = nil
                                role = .people
                                source = .people
                            }.buttonStyle(CinemaButton(compact:true))
                        }
                        #if FOYER_HOUSEHOLD
                        if source == .local && !phrase.isEmpty && room.library.account.server.hasHousehold {
                            Button("Look on FileList") { source = .catalog }
                                .buttonStyle(CinemaButton(primary:true))
                                .frame(maxWidth:.infinity)
                        }
                        #endif
                    } else if genres.isEmpty {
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
            }.id(query)
                .scrollDismissesKeyboard(.immediately)
        }
    }

    private func result(_ item:Title) -> some View {
        let actor = item.Type == "Person"
        return Button {
            #if os(macOS)
            if selected == item.id { room.present(item) }
            else { selected = item.id }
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
                    CinemaPoster(item:item,gallery:room.gallery).frame(width:49,height:74)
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
                .background(.white.opacity(selected == item.id ? 0.13 : 0),in:.rect(cornerRadius:9))
                .overlay {
                    if keys && selected == item.id {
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
        peopleMatches = nil
        error = nil
        pageError = nil
        do {
            if !text.isEmpty { try await Task.sleep(for:.milliseconds(220)) }
            if section == .titles && genres.isEmpty {
                do { genres = try await room.library.genres() }
                catch { if error as? Failure == .expired { throw error } }
            }
            try Task.checkCancellation()
            let page = try await room.library.lookup(text,in:section,genres:genres,from:0,filters:active)
            guard !Task.isCancelled,text == phrase,section == category,active == filters else { return }
            self.next = page.next
            total = page.total
            lastScope = section
            lastFilters = active
            let next = page.items
            if query != text || !next.contains(where:{ $0.id == selected }) { selected = next.first?.id }
            found = next
            query = text
            #if os(macOS)
            if pendingFocus { pendingFocus = false; keys = true }
            #endif
            if next.isEmpty && section == .titles && !text.isEmpty {
                let hits = try? await room.library.matchingPeople(text)
                guard !Task.isCancelled, text == phrase, section == category, active == filters else { return }
                peopleMatches = hits
            }
        } catch {
            if Task.isCancelled || text != phrase { return }
            if error as? Failure == .expired { room.report(error) }
            else {
                lastScope = section
                lastFilters = active
                self.error = Failure.message(error)
                query = text
                found = []
            }
        }
    }

    private func append(from offset:Int) async {
        let text = phrase, section = category, active = filters
        do {
            let page = try await room.library.lookup(text,in:section,genres:genres,from:offset,filters:active)
            guard !Task.isCancelled, text == phrase, section == category, active == filters, next == offset else { return }
            var known = Set(found.map(\.id))
            let rows = page.items.filter { known.insert($0.id).inserted }
            found += rows
            next = rows.isEmpty ? nil : page.next
        } catch {
            if Task.isCancelled { return }
            if error as? Failure == .expired { room.report(error) }
            else { pageError = Failure.message(error) }
        }
    }
}
