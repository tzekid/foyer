#if FOYER_HOUSEHOLD
import SwiftUI

/// The Search tab and the Downloads sheet each own their last result set.
@MainActor @Observable
final class CatalogState {
    struct Query:Hashable {
        let term:String
        let filter:House.CatalogFilter
    }
    var query:Query?
    var entries:[House.Film] = []
    var selected:String?
    var cursor:String?
    var problem:String?
    var expired = false
    var loading = false
    private(set) var request = 0

    func more() {
        guard !loading else { return }
        loading = true
        request += 1
    }

    func restart(_ next:Query) {
        query = next
        entries = []
        selected = nil
        cursor = nil
        problem = nil
        expired = false
    }
}

struct CatalogSearch:View {
    let room:ScreeningRoom
    let phrase:String
    let previewWidth:CGFloat
    let filter:House.CatalogFilter
    let results:CatalogState
    let endEditing:() -> Void
    let open:(House.Film) -> Void
    #if os(macOS)
    @FocusState private var keys:Bool
    @State private var advanceFrom:String?
    #endif

    private var query:CatalogState.Query { .init(term:phrase,filter:filter) }

    var body:some View {
        HStack(spacing:0) {
            ScrollViewReader { reader in
                ScrollView {
                    if results.query == query { list }
                }
                .frame(maxWidth:.infinity)
                .scrollDismissesKeyboard(.interactively)
                .onChange(of:results.selected,initial:true) { _,id in
                    guard let id, results.query == query else { return }
                    #if os(iOS)
                    reader.scrollTo(id,anchor:.top)
                    #else
                    if id != results.entries.first?.id || keys { reader.scrollTo(id) }
                    #endif
                }
                #if os(macOS)
                .focusable().focusEffectDisabled().focused($keys)
                .onChange(of:room.chooseResult) { _,_ in keys = true }
                .onChange(of:room.transfers == nil) { _,closed in
                    if closed && results.selected != nil { keys = true }
                }
                .onKeyPress(keys:[.upArrow,.downArrow,.return]) { move($0.key) }
                #endif
            }
            #if os(macOS)
            Divider()
            ScrollView {
                if results.query == query, let film = results.entries.first(where:{ $0.id == results.selected }) {
                    story(film).padding(10)
                }
            }.frame(width:previewWidth).background(.white.opacity(0.035))
            #endif
        }
        .task(id:Request(query:query,page:results.request)) {
            if results.query != query {
                #if os(macOS)
                advanceFrom = nil
                #endif
                results.restart(query)
            } else if !results.loading { return }
            await fetch()
        }
    }

    private struct Request:Equatable {
        let query:CatalogState.Query
        let page:Int
    }

    private var list:some View {
        LazyVStack(alignment:.leading,spacing:9) {
            if !results.entries.isEmpty {
                Text(phrase.isEmpty ? "Recently added" : "FileList results")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Light.quieter)
            }
            ForEach(results.entries) { film in
                VStack(alignment:.leading,spacing:0) {
                    result(film)
                    #if os(iOS)
                    if results.selected == film.id { story(film) }
                    #endif
                }.id(film.id)
            }
            if results.loading {
                ProgressView().frame(maxWidth:.infinity)
            } else if let problem = results.problem {
                RetryView(text:problem,label:results.expired ? "Refresh results" : "Try again") {
                    results.more()
                }
            } else if results.entries.isEmpty {
                Text("No matches. Try a shorter title or an IMDb ID.")
            } else if results.cursor != nil {
                Button("Show more titles") { results.more() }.buttonStyle(CinemaButton())
            }
        }.padding(16)
    }

    private func result(_ film:House.Film) -> some View {
        let current = results.selected == film.id
        return Button {
            endEditing()
            #if os(macOS)
            keys = true
            #endif
            if current { open(film) }
            else { results.selected = film.id }
        } label:{
            HStack {
                VStack(alignment:.leading,spacing:6) {
                    Text(film.title).font(.headline)
                    Text(film.subtitle).foregroundStyle(Light.blue)
                }
                Spacer(minLength:5)
                #if os(iOS)
                Image(systemName:current ? "chevron.right" : "chevron.down").foregroundStyle(Light.quieter)
                #endif
            }
            .padding(12)
            .background(.white.opacity(current ? 0.13 : 0.047),in:.rect(cornerRadius:12))
            #if os(macOS)
            .overlay {
                if current && keys { RoundedRectangle(cornerRadius:12).strokeBorder(Light.blue,lineWidth:2) }
            }
            #endif
            .contentShape(.rect).multilineTextAlignment(.leading)
        }.buttonStyle(.plain).accessibilityLabel(film.title).accessibilityValue(film.subtitle)
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityHint(current ? "View versions" : "Preview title")
    }

    #if os(macOS)
    private func move(_ key:KeyEquivalent) -> KeyPress.Result {
        guard results.query == query else { return .ignored }
        let index = results.entries.firstIndex { $0.id == results.selected } ?? 0
        if key == .upArrow && index == 0 {
            keys = false
            room.editSearch += 1
        } else if key == .return, let film = results.entries.first(where:{ $0.id == results.selected }) {
            open(film)
        } else if key == .downArrow && index+1 >= results.entries.count {
            if !results.loading && (results.cursor != nil || results.problem != nil) {
                advanceFrom = results.selected
                results.more()
            }
        } else if key == .downArrow, results.entries.indices.contains(index+1) {
            results.selected = results.entries[index+1].id
        } else if key == .upArrow && index > 0 {
            results.selected = results.entries[index-1].id
        } else { return .ignored }
        return .handled
    }
    #endif

    private func fetch() async {
        if results.expired { results.restart(query) }
        results.loading = true
        results.problem = nil
        let cursor = results.cursor
        do {
            if cursor == nil && !phrase.isEmpty { try await Task.sleep(for:.milliseconds(220)) }
            let batch = try await room.library.household.catalog(phrase,filter:filter,cursor:cursor)
            try Task.checkCancellation()
            var seen = Set(results.entries.map(\.id))
            let added = batch.movies.filter { seen.insert($0.id).inserted }
            results.entries += added
            #if os(macOS)
            if results.selected == nil || results.selected == advanceFrom, let first = added.first { results.selected = first.id }
            #endif
            results.cursor = cursor == batch.next_cursor || added.isEmpty || batch.next_cursor?.isEmpty == true ? nil : batch.next_cursor
        } catch {
            guard !Task.isCancelled else { return }
            results.expired = error as? HouseIssue == .expiredPage
            results.problem = HouseIssue.message(error)
        }
        #if os(macOS)
        advanceFrom = nil
        #endif
        results.loading = false
    }

    private func story(_ film:House.Film) -> some View {
        CatalogStory(room:room,match:film,show:open)
            .id("preview." + film.id)
    }
}

private struct CatalogStory:View {
    let room:ScreeningRoom
    let match:House.Film
    let show:(House.Film) -> Void
    @State private var detail:House.Film?
    @State private var unavailable = false
    private var film:House.Film { detail ?? match }

    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            CatalogHeader(gallery:room.gallery,film:film,versions:{ show(film) },
                          empty:detail?.releases.isEmpty == true && film.available == nil)
            if unavailable { Text("Preview unavailable. Open versions to try again.").foregroundStyle(Light.quieter) }
        }
        .padding(12)
        #if os(iOS)
        // Reserve room for the cover, copy picker and opening lines before
        // the detail request finishes. Avoid moving the list a second time.
        .frame(minHeight:detail == nil && !unavailable ? 280 : nil,alignment:.top)
        #endif
        .task {
            do {
                try await Task.sleep(for:.milliseconds(175))
                let result = try await room.library.household.details(match.id)
                if !Task.isCancelled { detail = result }
            } catch { if !Task.isCancelled { unavailable = true } }
        }
    }
}

struct CatalogHeader:View {
    let gallery:Gallery
    let film:House.Film
    var versions: (() -> Void)? = nil
    var empty = false
    @State private var artwork:CGImage?

    // In the phone list the selected title and year are immediately above.
    private var inline:Bool {
        #if os(iOS)
        versions != nil
        #else
        false
        #endif
    }

    var body:some View {
        VStack(alignment:.leading,spacing:13) {
            HStack(alignment:.top,spacing:16) {
                if film.poster != nil {
                    RoundedRectangle(cornerRadius:9)
                        .fill(.white.opacity(0.06))
                        .frame(width:inline ? 80 : 97,height:inline ? 120 : 146)
                        .overlay {
                            if let artwork {
                                Image(decorative:artwork,scale:1).resizable().scaledToFill()
                            } else {
                                Image(systemName:film.isSeries ? "tv" : "film").foregroundStyle(Light.quieter)
                            }
                        }
                        .clipShape(.rect(cornerRadius:9))
                        .accessibilityHidden(true)
                }
                VStack(alignment:.leading,spacing:6) {
                    if !inline { Text(film.title).font(.marquee(30)).accessibilityAddTraits(.isHeader) }
                    let facts = inline ? House.line(film.runtime_minutes.map{"\($0) min"},film.certificate,film.genre) : film.facts
                    if !facts.isEmpty { Text(facts).foregroundStyle(Light.quieter) }
                    if !film.scores.isEmpty { Text(film.scores).foregroundStyle(Light.blue) }
                }
            }
            if let versions {
                if empty { Text("No versions available.").foregroundStyle(Light.quieter) }
                Button(action:versions) {
                    Label(empty ? "Check again" : "View versions",
                          systemImage:empty ? "arrow.clockwise" : "rectangle.stack")
                        .frame(maxWidth:.infinity)
                }.buttonStyle(CinemaButton(primary:!empty))
            }
            if let text = film.overview, !text.isEmpty { Text(text).fixedSize(horizontal:false,vertical:true) }
            if let who = film.directors, !who.isEmpty { Text("Directed by " + who).foregroundStyle(Light.quieter) }
            if let cast = film.cast, !cast.isEmpty { Text("With " + cast).foregroundStyle(Light.quieter) }
        }.task(id:film.poster) {
            artwork = nil
            if let path = film.poster, let image = await gallery.poster(path), !Task.isCancelled { artwork = image }
        }
    }
}
#endif
