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
    private var fresh:Bool { query == phrase }

    var body: some View {
        GeometryReader { geo in
            #if os(macOS)
            HStack(spacing:0) {
                VStack(alignment:.leading,spacing:4) {
                    #if FOYER_HOUSEHOLD
                    fileList.padding(.horizontal,18)
                    #endif
                    results
                }.frame(maxWidth:.infinity)
                Divider()
                ScrollView {
                    if fresh, let selected = found.first(where:{ $0.id == selected }) ?? found.first {
                        SummaryCard(room:room,preview:selected).padding(19).id(selected.id)
                    }
                }
                .frame(width:max(337,geo.size.width*0.36))
                .background(.white.opacity(0.035))
            }
            #else
            VStack(alignment:.leading,spacing:9) {
                Text("Search").font(.marquee(39)).padding(.top,13).accessibilityAddTraits(.isHeader)
                HStack(spacing:9) {
                    Image(systemName:"magnifyingglass").foregroundStyle(Light.quieter)
                    TextField("Title, person, year or genre",text:$room.search)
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
                #if FOYER_HOUSEHOLD
                fileList
                #endif
                results
            }.padding(.horizontal,17)
            #endif
        }
        .background(Light.backdrop(cool:false))
        .task(id:Request(term:phrase,retry:retry,refresh:room.refresh)) {
            await run()
        }
    }

    #if FOYER_HOUSEHOLD
    @ViewBuilder private var fileList:some View {
        if room.library.account.server.hasHousehold {
            Button {
                keyboard = false
                room.downloads(search:phrase)
            } label: {
                Label(phrase.isEmpty ? "Browse FileList" : "Search FileList",systemImage:"magnifyingglass")
                    .font(.body.weight(.medium)).frame(minHeight:40)
            }.buttonStyle(.plain).foregroundStyle(Light.blue)
        }
    }
    #endif

    private struct Request:Hashable {
        let term:String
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
                    if phrase.isEmpty && !genres.isEmpty {
                        ScrollView(.horizontal) {
                            HStack {
                                ForEach(genres,id:\.self) { genre in
                                    Button(genre) { room.search = genre; keyboard = false }.buttonStyle(CinemaButton(compact:true))
                                }
                            }.padding(.vertical,4)
                        }.scrollIndicators(.hidden)
                    }
                    if !found.isEmpty {
                        Text(phrase.isEmpty ? "People in your library" :
                                found.count == 1 ? "One result" : "\(found.count) results")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Light.quieter).padding(.vertical,5)
                        ForEach(found) { value in result(value) }
                    } else if !phrase.isEmpty {
                        ContentUnavailableView.search(text:phrase)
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
        let text = phrase
        error = nil
        do {
            if !text.isEmpty { try await Task.sleep(for:.milliseconds(220)) }
            if genres.isEmpty {
                do { genres = try await room.library.genres() }
                catch { if error as? Failure == .expired { throw error } }
            }
            try Task.checkCancellation()
            let next = try await room.library.find(text,genres:genres)
            guard !Task.isCancelled,text == phrase else { return }
            if query != text || !next.contains(where:{ $0.id == selected }) { selected = next.first?.id }
            found = next
            query = text
        } catch {
            if Task.isCancelled || text != phrase { return }
            if error as? Failure == .expired { room.report(error) }
            else {
                self.error = Failure.message(error)
                query = text
                found = []
            }
        }
    }
}
