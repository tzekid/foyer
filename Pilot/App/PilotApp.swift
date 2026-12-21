import AVFoundation
import FoyerPilotEngine
import SwiftUI
import UIKit

/// Shared display surface exposed to E2E tests so `AVSampleBufferVideoRenderer` runs
/// attached to a live, visible tvOS layer inside the simulator window.
@MainActor
public final class PilotDisplayHostRegistry: ObservableObject {
    public static let shared = PilotDisplayHostRegistry()

    @Published public var displayLayer: AVSampleBufferDisplayLayer
    @Published public var statusLine: String = "Foyer C23 Playback Pilot Ready"

    private init() {
        self.displayLayer = Self.createLayer()
    }

    public func makeFreshDisplayLayer() -> AVSampleBufferDisplayLayer {
        let fresh = Self.createLayer()
        self.displayLayer = fresh
        return fresh
    }

    private static func createLayer() -> AVSampleBufferDisplayLayer {
        let layer = AVSampleBufferDisplayLayer()
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = UIColor.black.cgColor
        return layer
    }
}

final class PilotDisplayContainerView: UIView {
    private var videoLayer: AVSampleBufferDisplayLayer

    init(videoLayer: AVSampleBufferDisplayLayer) {
        self.videoLayer = videoLayer
        super.init(frame: .zero)
        backgroundColor = .black
        layer.addSublayer(videoLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func replaceVideoLayer(_ next: AVSampleBufferDisplayLayer) {
        guard videoLayer !== next else { return }
        videoLayer.removeFromSuperlayer()
        videoLayer = next
        videoLayer.frame = bounds
        layer.addSublayer(videoLayer)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        videoLayer.frame = bounds
    }
}

struct PilotDisplayLayerView: UIViewRepresentable {
    let displayLayer: AVSampleBufferDisplayLayer

    func makeUIView(context: Context) -> PilotDisplayContainerView {
        PilotDisplayContainerView(videoLayer: displayLayer)
    }

    func updateUIView(_ uiView: PilotDisplayContainerView, context: Context) {
        uiView.replaceVideoLayer(displayLayer)
        uiView.setNeedsLayout()
    }
}

struct PilotRootView: View {
    @ObservedObject var registry = PilotDisplayHostRegistry.shared

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            PilotDisplayLayerView(displayLayer: registry.displayLayer)
                .ignoresSafeArea()
            Text(registry.statusLine)
                .font(.caption.monospaced())
                .foregroundStyle(.white.opacity(0.85))
                .padding(16)
                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
                .padding(32)
        }
    }
}

@main
struct FoyerPilotApp: App {
    var body: some Scene {
        WindowGroup {
            PilotRootView()
        }
    }
}
