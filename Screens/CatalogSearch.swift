#if FOYER_HOUSEHOLD
import SwiftUI

struct CatalogSearch:View {
    let room:ScreeningRoom
    let phrase:String
    let previewWidth:CGFloat
    let open:(String) -> Void
    @State private var filter = House.CatalogFilter.all

    var body:some View {
        VStack(alignment:.leading,spacing:4) {
            Picker("Filter",selection:$filter) {
                ForEach(House.CatalogFilter.allCases,id:\.self) { value in Text(value.rawValue).tag(value) }
            }.pickerStyle(.menu).padding(.horizontal,15)
            CatalogMatches(room:room,phrase:phrase,filter:filter,previewWidth:previewWidth,open:open)
                .id(SearchKey(text:phrase,filter:filter))
        }
    }

    private struct SearchKey:Hashable {
        let text:String
        let filter:House.CatalogFilter
    }
}

private struct CatalogMatches:View {
    let room:ScreeningRoom
    let phrase:String
    let filter:House.CatalogFilter
    let previewWidth:CGFloat
    let open:(String) -> Void
    @State private var entries:[House.Film] = []
    @State private var selected:String?
    @State private var page = 0
    @State private var completed:Int?
    @State private var cursor:String?
    @State private var problem:String?
    @State private var loading = true

    var body:some View {
        HStack(spacing:0) {
            ScrollView {
                LazyVStack(alignment:.leading,spacing:9) {
                    if !entries.isEmpty {
                        Text(phrase.isEmpty ? "Recently added" : "FileList results")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Light.quieter)
                    }
                    ForEach(entries) { film in
                        Button {
                            if selected == film.id { open(film.id) }
                            else { selected = film.id }
                        } label:{
                            HStack {
                                VStack(alignment:.leading,spacing:6) {
                                    Text(film.title).font(.headline)
                                    Text(film.subtitle).foregroundStyle(Light.blue)
                                }
                                Spacer(minLength:5)
                                Image(systemName:"chevron.right").foregroundStyle(Light.quieter)
                            }
                            .padding(12)
                            .background(.white.opacity(selected == film.id ? 0.13 : 0.047),in:.rect(cornerRadius:12))
                            .contentShape(.rect).multilineTextAlignment(.leading)
                        }.buttonStyle(.plain).accessibilityLabel(film.title).accessibilityValue(film.subtitle)
                        .accessibilityAddTraits(selected == film.id ? .isSelected : [])
                        #if os(iOS)
                        if selected == film.id { story(film) }
                        #endif
                    }
                    if loading {
                        ProgressView().frame(maxWidth:.infinity)
                    } else if let problem {
                        RetryView(text:problem) { page += 1 }
                    } else if entries.isEmpty {
                        Text("No matches. Try a shorter title or an IMDb ID.")
                    } else if cursor != nil {
                        Button("Show more titles") { page += 1 }.buttonStyle(CinemaButton())
                    }
                }.padding(16)
            }.frame(maxWidth:.infinity)
            .scrollDismissesKeyboard(.interactively)
            #if os(macOS)
            Divider()
            ScrollView {
                if let film = entries.first(where:{ $0.id == selected }) { story(film).padding(10) }
            }.frame(width:previewWidth).background(.white.opacity(0.035))
            #endif
        }
        .task(id:page) {
            let request = page
            guard completed != request else { return }
            loading = true
            problem = nil
            do {
                if cursor == nil && !phrase.isEmpty { try await Task.sleep(for:.milliseconds(220)) }
                let batch = try await room.library.household.catalog(phrase,filter:filter,cursor:cursor)
                try Task.checkCancellation()
                var seen = Set(entries.map(\.id))
                let added = batch.movies.filter { seen.insert($0.id).inserted }
                entries += added
                if selected == nil { selected = added.first?.id }
                cursor = cursor == batch.next_cursor || added.isEmpty || batch.next_cursor?.isEmpty == true ? nil : batch.next_cursor
            } catch {
                guard !Task.isCancelled else { return }
                problem = HouseIssue.message(error)
            }
            completed = request
            loading = false
        }
    }

    private func story(_ film:House.Film) -> some View {
        CatalogStory(room:room,match:film) { open(film.id) }.id(film.id)
    }
}

private struct CatalogStory:View {
    let room:ScreeningRoom
    let match:House.Film
    let show:() -> Void
    @State private var detail:House.Film?
    @State private var unavailable = false
    private var film:House.Film { detail ?? match }

    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            CatalogHeader(gallery:room.gallery,film:film,versions:show)
            if unavailable { Text("Preview unavailable. Open versions to try again.").foregroundStyle(Light.quieter) }
        }
        .padding(12)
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
    @State private var artwork:CGImage?

    var body:some View {
        VStack(alignment:.leading,spacing:13) {
            HStack(alignment:.top,spacing:16) {
                if let artwork {
                    Image(decorative:artwork,scale:1).resizable().scaledToFit()
                        .frame(width:97).clipShape(.rect(cornerRadius:9))
                }
                VStack(alignment:.leading,spacing:6) {
                    Text(film.title).font(.marquee(30)).accessibilityAddTraits(.isHeader)
                    Text(film.facts).foregroundStyle(Light.quieter)
                    if !film.scores.isEmpty { Text(film.scores).foregroundStyle(Light.blue) }
                }
            }
            if let versions {
                Button(action:versions) {
                    Label("View versions",systemImage:"rectangle.stack").frame(maxWidth:.infinity)
                }.buttonStyle(CinemaButton(primary:true))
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
