import SwiftUI

struct LookupView: View {
    @Bindable var room: ScreeningRoom
    @State private var found:[Title] = []
    @State private var genres:[String] = []
    @State private var query:String?
    @State private var selected:String?
    @State private var error:String?
    @State private var retry = 0
    @FocusState private var keyboard:Bool
    private var phrase:String { room.search.trimmingCharacters(in:.whitespacesAndNewlines) }
    private var fresh:Bool { query == phrase && lastScope == category }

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
        if phrase.isEmpty { return "Recently added" }
        if next != nil { return "In your library" }
        return found.count == 1 ? "One result" : "\(found.count) results"
    }

    var body: some View {
        GeometryReader { geo in
            #if os(macOS)
            VStack(alignment:.leading,spacing:9) {
                sources.frame(maxWidth:410).padding(.horizontal,18)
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
                sources
                searchContent
            }.padding(.horizontal,17)
            #endif
        }
        .background(Light.backdrop(cool:false))
        .task(id:Request(term:phrase,scope:category,retry:retry,refresh:room.refresh)) {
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
        switch source {
        case .local, .people:
            #if os(macOS)
            HStack(spacing:0) {
                results.frame(maxWidth:.infinity)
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
            CatalogSearch(room:room,phrase:phrase,previewWidth:previewWidth) { id in
                guard room.transfers == nil else { return }
                keyboard = false
                room.downloads()
                room.transfers?.push(.film(id))
            }
        #endif
        }
    }

    private struct Request:Hashable {
        let term:String
        let scope:LibrarySearch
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
                                    Button(genre) { room.search = genre; keyboard = false }.buttonStyle(CinemaButton(compact:true))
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
                    } else if !phrase.isEmpty || source == .people {
                        ContentUnavailableView.search(text:phrase)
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
                #endif
                .contentShape(.rect)
        }.buttonStyle(.plain)
            .accessibilityIdentifier("result." + item.Name)
    }

    private func run() async {
        let text = phrase, section = category
        error = nil
        pageError = nil
        do {
            if !text.isEmpty { try await Task.sleep(for:.milliseconds(220)) }
            if section == .titles && genres.isEmpty {
                do { genres = try await room.library.genres() }
                catch { if error as? Failure == .expired { throw error } }
            }
            try Task.checkCancellation()
            let page = try await room.library.lookup(text,in:section,genres:genres,from:0)
            guard !Task.isCancelled,text == phrase,section == category else { return }
            self.next = page.next
            total = page.total
            lastScope = section
            let next = page.items
            if query != text || !next.contains(where:{ $0.id == selected }) { selected = next.first?.id }
            found = next
            query = text
        } catch {
            if Task.isCancelled || text != phrase { return }
            if error as? Failure == .expired { room.report(error) }
            else {
                lastScope = section
                self.error = Failure.message(error)
                query = text
                found = []
            }
        }
    }

    private func append(from offset:Int) async {
        let text = phrase, section = category
        do {
            let page = try await room.library.lookup(text,in:section,genres:genres,from:offset)
            guard !Task.isCancelled, text == phrase, section == category, next == offset else { return }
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
