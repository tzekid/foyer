import SwiftUI

struct PosterLinks: View {
    let room: ScreeningRoom
    let titles:[Title]
    var body: some View {
        LazyVGrid(columns:[GridItem(.adaptive(minimum:91,maximum:165),spacing:12,alignment:.top)],spacing:14) {
            ForEach(titles) { title in
                Button { room.present(title) } label:{
                    VStack(alignment:.leading,spacing:4) {
                        CinemaPoster(item:title,gallery:room.gallery)
                        Text(title.episode ? title.number + "  " + title.Name : title.Name)
                            .font(.caption.weight(.medium)).lineLimit(2)
                    }.multilineTextAlignment(.leading)
                }.buttonStyle(.plain)
                    .accessibilityLabel(title.Name)
                    .help(title.Name)
            }
        }
    }
}

struct CastList: View {
    let people:[Credit]
    let room: ScreeningRoom
    let title: String
    @State private var complete = false

    var body: some View {
        VStack(alignment:.leading,spacing:11) {
            HStack {
                Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                if people.count > 4 {
                    Button(complete ? "Show fewer" : "See all") { complete.toggle() }
                        .buttonStyle(.plain).foregroundStyle(Light.blue)
                }
            }
            if complete {
                ForEach(Array(people.enumerated()),id:\.offset) { _,person in
                    Button { room.open(Route(person)) } label:{
                        CastLine(person:person,gallery:room.gallery)
                    }.buttonStyle(.plain).disabled(person.Id?.isServiceID != true)
                }
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(alignment:.top,spacing:10) {
                        ForEach(Array(people.enumerated()),id:\.offset) { _,person in
                            Button { room.open(Route(person)) } label:{
                                VStack(alignment:.leading,spacing:4) {
                                    Portrait(picture:person.portrait,name:person.Name,gallery:room.gallery)
                                        .frame(width:91,height:121)
                                        .clipShape(.rect(cornerRadius:8))
                                    Text(person.Name).font(.subheadline.weight(.semibold)).lineLimit(2)
                                        .fixedSize(horizontal:false,vertical:true)
                                    if let role = person.Role {
                                        Text(role).font(.caption).lineLimit(2).foregroundStyle(Light.quieter)
                                            .fixedSize(horizontal:false,vertical:true)
                                    }
                                }.multilineTextAlignment(.leading)
                                    .frame(width:91,alignment:.leading)
                            }.buttonStyle(.plain)
                                .disabled(person.Id?.isServiceID != true)
                                .accessibilityLabel([person.Name,person.Role].compactMap{$0}.joined(separator:", "))
                                .accessibilityIdentifier(person.Name)
                        }
                    }
                }
            }
        }
    }
}

struct PersonPage: View {
    let room: ScreeningRoom
    let person: Credit

    var body: some View {
        ScrollView {
            PersonInfo(room:room,person:person,expanded:true)
                .padding(23)
                .frame(maxWidth:915,alignment:.leading)
        }
        .frame(maxWidth:.infinity)
        .background(Light.backdrop(cool:true))
        #if os(macOS)
        .onExitCommand { room.back() }
        #endif
    }
}

struct PersonInfo:View {
    let room: ScreeningRoom
    let person: Credit
    let expanded:Bool
    @State private var work:[Title] = []
    @State private var loading = true
    @State private var problem:String?
    @State private var attempt = 0

    var body: some View {
        VStack(alignment:.leading,spacing:20) {
            #if os(macOS)
            PortraitStory(person:person,room:room,expanded:expanded)
            #else
            PortraitStory(person:person,room:room)
            #endif
            if !work.isEmpty {
                Text("In your library").font(.title3.bold())
                PosterLinks(room:room,titles:work)
            } else if let problem {
                RetryView(text:problem) { attempt += 1 }
            } else if loading {
                ProgressView()
            } else {
                Text("No other titles for this viewer.").foregroundStyle(Light.quieter)
            }
        }
        .task(id:attempt) {
            guard let id = person.Id else { return }
            loading = true
            problem = nil
            do {
                let credits = try await room.library.credits(id)
                if !Task.isCancelled { work = credits }
            } catch {
                if error as? Failure == .expired { room.report(error) }
                else if !Task.isCancelled { problem = Failure.message(error) }
            }
            if !Task.isCancelled { loading = false }
        }
    }
}

struct MediaInfo: View {
    let sources:[Media]
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded:$expanded) {
            VStack(alignment:.leading,spacing:14) {
                ForEach(Array(sources.enumerated()),id:\.offset) { n,source in
                    let tracks = source.MediaStreams ?? []
                    if sources.count > 1 {
                        Text(source.Name ?? "Version \(n+1)").font(.headline)
                    }
                    ForEach(Array(tracks.enumerated()),id:\.offset) { _,track in
                        HStack(alignment:.firstTextBaseline,spacing:12) {
                            Text(track.Type == "Audio" ? "Sound" : track.Type ?? "Track")
                                .font(.subheadline).foregroundStyle(Light.quieter)
                                .frame(width:74,alignment:.leading)
                            Text(track.label ?? track.Codec?.uppercased() ?? "Unlabeled").fixedSize(horizontal:false,vertical:true)
                                .multilineTextAlignment(.leading)
                        }
                    }
                }
            }.frame(maxWidth:.infinity,alignment:.leading).padding(.top,10)
        } label:{
            Text("Picture, sound and subtitles").font(.headline)
        }.padding(15)
            .background(.white.opacity(0.063),in:.rect(cornerRadius:13))
    }
}

struct Moments: View {
    let room: ScreeningRoom
    let item: Title

    var body: some View {
        if let chapters = item.Chapters, chapters.count > 1 && item.play {
            Text("Chapters").font(.title3.bold())
            LazyVGrid(columns:[GridItem(.adaptive(minimum:141),spacing:10)],spacing:12) {
                ForEach(Array(chapters.enumerated()),id:\.offset) { index,chapter in
                    if let frame = chapter.StartPositionTicks, frame >= 0,frame < item.duration {
                        Button { room.start(item,from:frame) } label:{
                            VStack(alignment:.leading,spacing:4) {
                                Light.cold.aspectRatio(16/9,contentMode:.fit)
                                    .overlay { ArtworkView(Artwork(item.id,"Chapter",chapter.ImageTag,index:index),in:room.gallery,width:380) }
                                    .overlay(alignment:.bottomLeading) {
                                        Text(FilmTime.stamp(frame)).font(.caption.monospacedDigit())
                                            .padding(.horizontal,6).padding(.vertical,4)
                                            .background(.black.opacity(0.74),in:.rect(cornerRadius:6)).padding(5)
                                    }.clipShape(.rect(cornerRadius:8))
                                if let name = chapter.Name { Text(name).font(.caption).lineLimit(2) }
                            }
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
    }
}
