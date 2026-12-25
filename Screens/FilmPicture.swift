import SwiftUI
import AetherEngine

#if os(macOS)
struct NativePicture: NSViewRepresentable {
    let source: Projection
    func makeNSView(context: Context) -> AetherPlayerView { source.surface }
    func updateNSView(_ view:AetherPlayerView, context:Context) {}
}
#else
struct NativePicture: UIViewRepresentable {
    let source: Projection
    func makeUIView(context: Context) -> AetherPlayerView { source.surface }
    func updateUIView(_ view:AetherPlayerView, context:Context) {}
}
#endif

/// Keep the same native Metal view alive under every player control and sheet.
struct FilmPicture: View {
    let model: Screening

    var body: some View {
        Color.black
            .overlay {
                if let source = model.projection {
                    NativePicture(source:source)
                        .id(ObjectIdentifier(source))
                        .frame(maxWidth:.infinity,maxHeight:.infinity)
                        .allowsHitTesting(false)
                }
            }
            .clipped()
    }
}

struct CaptionLayer: View {
    let model: Screening
    let clearance: CGFloat

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let settings = model.room.preferences
            let frames = CaptionLayout.rects(model.pictures,video:model.projection?.videoTrack,in:size,above:clearance)
            ZStack(alignment:.topLeading) {
                ForEach(Array(frames.indices),id:\.self) { i in
                    let image = frames[i]
                    Image(decorative:image.picture,scale:1).resizable()
                        .frame(width:image.bounds.width,height:image.bounds.height)
                        .position(x:image.bounds.midX,y:image.bounds.midY)
                }
                if !model.subtitle.isEmpty {
                    VStack(spacing:0) {
                        Spacer(minLength:0)
                        Text(model.subtitle)
                            .font(.system(size:captionSize(settings,in:size),weight:.semibold))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .shadow(color:.black,radius:2,y:1)
                            .padding(.horizontal,7).padding(.vertical,4)
                            .background(settings.shade ? .black.opacity(0.73) : .clear,in:.rect(cornerRadius:4))
                            .padding(.horizontal,12)
                    }.frame(width:size.width,height:max(0,size.height-clearance))
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func captionSize(_ choices:Preferences,in size:CGSize) -> CGFloat {
        let scale = min(1.05,max(0.35,size.width/1900))
        return max(13,choices.size.points * scale)
    }
}
