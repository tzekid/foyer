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
