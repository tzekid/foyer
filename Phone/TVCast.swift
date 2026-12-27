import SwiftUI

/// The TV remains in charge of playback. This view only reads an authorized
/// session and its credits. The time shown is the last report from Jellyfin.
struct TVCast: View {
    let room: ScreeningRoom
    let session: TVSession
    @Environment(\.dismiss) private var dismiss
    @State private var item: Title?
    @State private var series: Title?
    @State private var track: SceneCredits?
    @State private var person: Credit?
    @State private var held: Int64?
    @State private var retry = 0
    @State private var issue: String?

    private var moment: Int64 { held ?? session.position }

    var body: some View {
        VStack(spacing:0) {
            HStack {
                if person != nil {
                    Button { person = nil } label:{ Label("Cast",systemImage:"chevron.left") }
                        .accessibilityLabel("Back to cast")
                } else {
                    Label(session.item.Name,systemImage:"tv").font(.headline).lineLimit(1)
                }
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(CinemaButton(primary:true,compact:true))
            }.padding(.horizontal,20).padding(.vertical,16)
            if let issue {
                RetryView(text:issue) { retry += 1 }
                    .frame(maxWidth:.infinity,maxHeight:.infinity)
            } else if let item {
                ScrollView {
                    VStack(alignment:.leading,spacing:15) {
                        if let person {
                            PortraitStory(person:person,room:room)
                        } else {
                            credits(item)
                        }
                    }
                    .padding(.horizontal,20).padding(.bottom,24)
                    .frame(maxWidth:580,alignment:.leading).frame(maxWidth:.infinity)
                }.id(person?.Id ?? "credits")
            } else {
                ProgressView("Loading cast…").frame(maxWidth:.infinity,maxHeight:.infinity)
            }
        }
        .background(Light.backdrop(cool:true))
        .foregroundStyle(Light.paper).preferredColorScheme(.dark)
        .task(id:retry) { await load() }
    }

    @ViewBuilder private func credits(_ item:Title) -> some View {
        let scene = session.hasTime ? (track?.people(at:moment) ?? []) : []
        if !scene.isEmpty || held != nil {
            HStack {
                Text("At " + FilmTime.stamp(moment)).font(.marquee(30)).monospacedDigit()
                Spacer()
                if held != nil {
                    Button("Follow TV") { held = nil }.buttonStyle(CinemaButton(compact:true))
                } else if !session.paused {
                    Button("Hold time") { held = session.position }.buttonStyle(CinemaButton(compact:true))
                }
            }.accessibilityAddTraits(.isHeader)
            ForEach(Array(scene.enumerated()),id:\.offset) { _, actor in row(actor) }
        }
        if item.cast.isEmpty && series?.cast.isEmpty != false {
            ContentUnavailableView("No cast listed",systemImage:"person.2",
                                   description:Text("Jellyfin has no cast information for this title."))
        } else {
            let main = item.cast.isEmpty ? (series?.cast ?? []) : item.cast
            let here = Set(scene.compactMap(\.Id))
            let rest = main.filter { !here.contains($0.Id ?? "") }
            if !rest.isEmpty {
                Text(item.cast.isEmpty ? "Series cast" : item.episode ? "Episode cast" : "Cast")
                    .font(.marquee(30)).padding(.top,scene.isEmpty ? 0 : 14)
                    .accessibilityAddTraits(.isHeader)
                LazyVStack(spacing:12) {
                    ForEach(Array(rest.enumerated()),id:\.offset) { _, actor in row(actor) }
                }
            }
        }
    }

    private func row(_ actor:Credit) -> some View {
        Button {
            if track != nil, session.hasTime, held == nil { held = session.position }
            person = actor
        } label:{
            CastLine(person:actor,gallery:room.gallery)
        }.buttonStyle(.plain)
            .accessibilityLabel([actor.Name,actor.Role].compactMap{$0}.joined(separator:", "))
            .accessibilityIdentifier(actor.Name)
    }

    private func load() async {
        issue = nil
        let library = room.library
        do {
            let film = try await library.title(session.item.id,includingLocal:false)
            try Task.checkCancellation()
            if film.episode, film.cast.isEmpty, let id = film.SeriesId, id.isServiceID {
                let show = try await library.title(id,includingLocal:false)
                if show.series { series = show }
            }
            try Task.checkCancellation()
            item = film
            guard let id = session.sourceID, session.hasTime, film.duration == session.item.duration,
                  let media = film.MediaSources?.first(where: { $0.Id == id && $0.canStreamStatically }),
                  let duration = media.RunTimeTicks, duration == session.item.duration,
                  let size = media.Size, let tag = media.ETag else { return }
            let edition = SceneCredits.Edition(server:library.account.serverID,item:film.id,
                                               source:id,tag:tag,size:size,duration:duration)
            let map = await SceneCredits.load(for:edition,media:media,title:film,in:library)
            if !Task.isCancelled { track = map }
        } catch {
            if Task.isCancelled { return }
            if error as? Failure == .expired { room.expire?() }
            else { issue = Failure.message(error) }
        }
    }
}
