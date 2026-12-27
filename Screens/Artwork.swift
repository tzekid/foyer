import SwiftUI

struct ArtworkView: View {
    private struct Request: Hashable {
        let artwork: Artwork?
        let alternative: Artwork?
        let episode: String?
        let width: Int
    }
    let artwork: Artwork?
    let alternative: Artwork?
    let gallery: Gallery
    let episode: Title?
    let width: Int
    var fit = false
    @State private var displayed: Request?
    @State private var picture: CGImage?

    init(_ image: Artwork?, in gallery:Gallery, width:Int = 720, fallback:Artwork? = nil, fit:Bool = false, episode:Title? = nil) {
        self.episode = episode
        artwork = image
        self.gallery = gallery
        self.width = width
        self.alternative = fallback
        self.fit = fit
    }

    var body: some View {
        let key = Request(artwork:artwork,alternative:alternative,episode:episode?.id,width:width)
        Color.clear
            .overlay {
                if displayed == key, let picture {
                    Image(decorative:picture,scale:1)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode:fit ? .fit : .fill)
                }
            }
            .clipped()
            .accessibilityHidden(true)
            .task(id:key) {
                guard key != displayed || picture == nil else { return }
                var next: CGImage?
                if let artwork { next = await gallery.image(artwork,width:width) }
                if next == nil, !Task.isCancelled, let alternative, alternative != artwork {
                    next = await gallery.image(alternative,width:width)
                }
                guard !Task.isCancelled else { return }
                displayed = key
                picture = next
                if let episode, let still = await gallery.episodeStill(episode), !Task.isCancelled {
                    picture = still
                }
            }
    }
}

struct CinemaPoster: View {
    let item: Title
    let gallery: Gallery
    var compact = false

    var body: some View {
        let color = item.id.utf8.reduce(0) { ($0 + Int($1)) % 6 }
        let tones = [Color(red:0.31,green:0.20,blue:0.12),Color(red:0.04,green:0.24,blue:0.28),
                     Color(red:0.29,green:0.16,blue:0.22), Color(red:0.13,green:0.20,blue:0.25),
                     Color(red:0.15,green:0.21,blue:0.12), Color(red:0.20,green:0.12,blue:0.08)]
        Rectangle().fill(LinearGradient(colors:[tones[color],tones[color].opacity(0.35)],startPoint:.topLeading,endPoint:.bottomTrailing))
            .aspectRatio(2/3,contentMode:.fit)
            .overlay {
                if compact {
                    Image(systemName:item.series || item.episode ? "tv" : "film")
                        .font(.system(size:19,weight:.medium)).foregroundStyle(Light.quieter)
                } else {
                    VStack(alignment:.leading,spacing:4) {
                        Text(item.headline).font(.marquee(21)).lineLimit(5).minimumScaleFactor(0.66)
                        Spacer(minLength:0)
                        if let year = item.ProductionYear {
                            Text(String(year)).font(.caption).foregroundStyle(Light.quieter)
                        }
                    }
                    .frame(maxWidth:.infinity,alignment:.leading).padding(10)
                }
                ArtworkView(item.poster,in:gallery,width:compact ? 166 : 408)
            }
            .overlay(alignment:.bottom) {
                if item.start > 0 {
                    GeometryReader { proxy in
                        ZStack(alignment:.leading) {
                            Color.black.opacity(0.54)
                            Light.paper.frame(width:proxy.size.width * CGFloat(item.start)/CGFloat(max(item.duration,1)))
                        }
                    }.frame(height:4).clipped()
                }
            }
            .clipShape(.rect(cornerRadius:7))
            .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(.white.opacity(0.09)))
            .accessibilityElement(children:.ignore)
            .accessibilityLabel(item.headline)
            .accessibilityValue(item.line)
    }
}

struct Lineup: View {
    let shelf: WatchShelf
    let room: ScreeningRoom
    var chosen: String?
    let choose: (Title) -> Void

    var body: some View {
        VStack(alignment:.leading,spacing:11) {
            HStack(alignment:.firstTextBaseline,spacing:10) {
                Text(shelf.name).font(.headline)
                if !shelf.subtitle.isEmpty {
                    Text(shelf.subtitle).foregroundStyle(Light.quieter).font(.subheadline)
                }
            }.padding(.horizontal,18)
            ScrollViewReader { reader in
            ScrollView(.horizontal) {
                LazyHStack(spacing:10) {
                    ForEach(shelf.items,id:\.id) { title in
                        Button { choose(title) } label: {
                            CinemaPoster(item:title,gallery:room.gallery)
                                #if os(macOS)
                                .frame(width:115)
                                .overlay {
                                    if chosen == title.showID {
                                        RoundedRectangle(cornerRadius:7).strokeBorder(Light.blue,lineWidth:3)
                                    }
                                }
                                #else
                                .frame(width:117)
                                .overlay {
                                    if chosen == title.showID {
                                        RoundedRectangle(cornerRadius:7).strokeBorder(.black.opacity(0.78),lineWidth:6)
                                        RoundedRectangle(cornerRadius:7).strokeBorder(Light.blue,lineWidth:3)
                                        Image(systemName:"checkmark.circle.fill")
                                            .font(.title3.bold()).symbolRenderingMode(.palette)
                                            .foregroundStyle(Light.dark,Light.blue).shadow(radius:2).padding(7)
                                            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
                                            .accessibilityHidden(true)
                                    }
                                }
                                #endif
                        }.buttonStyle(.plain).id(title.showID)
                        #if os(iOS)
                        .accessibilityAddTraits(chosen == title.showID ? .isSelected : [])
                        .accessibilityHint(chosen == title.showID ? "Closes the preview." : "Shows a preview below this row.")
                        #endif
                    }
                }.padding(.horizontal,18)
            }.scrollIndicators(.hidden)
            #if os(macOS)
            .onChange(of:chosen,initial:true) { _,item in if let item { reader.scrollTo(item) } }
            #endif
            }
        }
    }
}
