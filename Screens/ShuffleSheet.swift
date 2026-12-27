import SwiftUI

struct ShuffleSheet: View {
    let room: ScreeningRoom
    let show: Title
    let guide: EpisodeGuide
    @Environment(\.dismiss) private var dismiss
    @State private var choices:[Title] = []
    @State private var section:EpisodeGuide.Season?

    var body: some View {
        VStack(alignment:.leading,spacing:17) {
            HStack(spacing:12) {
                if show.poster != nil {
                    ArtworkView(show.poster,in:room.gallery,width:164)
                        .frame(width:45,height:61)
                        .clipShape(.rect(cornerRadius:7))
                }
                VStack(alignment:.leading,spacing:2) {
                    Text("Shuffle episodes").font(.marquee(29))
                    Text(show.Name).font(.subheadline).foregroundStyle(Light.quieter).lineLimit(1)
                }
                Spacer()
                Button { dismiss() } label:{
                    Image(systemName:"xmark").font(.headline).frame(width:42,height:42).background(.white.opacity(0.11),in:.circle)
                }.buttonStyle(.plain)
                    .accessibilityLabel("Close shuffle")
                    .keyboardShortcut(.cancelAction)
            }
            let scopes = guide.shuffleSeasons
            if !scopes.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing:8) {
                        scope(nil)
                        ForEach(scopes,id:\.first) { season in scope(season) }
                    }
                }.scrollIndicators(.hidden)
            }
            ScrollView {
                if let title = choices.first {
                    VStack(alignment:.leading,spacing:13) {
                        HStack(spacing:13) {
                            if let photo = title.primary {
                                ArtworkView(photo,in:room.gallery,width:319)
                                    .frame(width:92,height:63).clipShape(.rect(cornerRadius:8))
                            }
                            VStack(alignment:.leading,spacing:2) {
                                Text(title.number + (title.duration > 0 ? "   ·   "+FilmTime.length(title.duration) : ""))
                                    .font(.subheadline.weight(.medium)).foregroundStyle(Light.blue)
                                Text(title.Name).font(.marquee(28)).lineLimit(3).accessibilityIdentifier("First in shuffle")
                            }
                        }
                        HStack(spacing:10) {
                            Button {
                                let queue = choices
                                dismiss()
                                room.start(title,from:0,order:EpisodeOrder(guide:guide,queue:queue))
                            } label:{
                                Label("Play",systemImage:"play.fill").frame(maxWidth:.infinity)
                            }.buttonStyle(CinemaButton(primary:true)).accessibilityIdentifier("Play shuffle")
                            if choices.count > 1 {
                                Button {
                                    choices = guide.shuffle(section,avoiding:title.id)
                                } label: { Label("Shuffle again",systemImage:"shuffle").fixedSize() }
                                    .buttonStyle(CinemaButton())
                            }
                        }
                        if choices.count > 1 {
                            Text("Up next").font(.headline).padding(.top,5)
                            ForEach(choices.dropFirst().prefix(4)) { item in
                                HStack(alignment:.firstTextBaseline,spacing:12) {
                                    Text(item.number).font(.caption.monospacedDigit()).foregroundStyle(Light.quieter)
                                    Text(item.Name).lineLimit(1)
                                    Spacer(minLength:0)
                                }.padding(.vertical,4)
                                Divider()
                            }
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                } else {
                    Text("The remaining episodes here are already in progress or next in order.").foregroundStyle(Light.quieter)
                }
            }.scrollBounceBehavior(.basedOnSize)
            if let next = guide.following,guide.established {
                Text("Next in order   " + next.number + "  " + next.Name)
                    .font(.footnote.weight(.medium)).foregroundStyle(Light.quieter).lineLimit(2)
            }
        }
        .padding(19)
        .padding(.top,6)
        .background(Light.backdrop(cool:false))
        .onAppear { if choices.isEmpty { choices = guide.shuffle(nil) } }
    }

    private func scope(_ season:EpisodeGuide.Season?) -> some View {
        let active = section?.first == season?.first
        return Button(season?.name ?? "Whole show") {
            section = season
            choices = guide.shuffle(season,avoiding:choices.first?.id)
        }.buttonStyle(CinemaButton(primary:active))
            .accessibilityAddTraits(active ? .isSelected : [])
    }
}
