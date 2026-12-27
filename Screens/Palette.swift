import SwiftUI

extension Font {
    static func marquee(_ size: CGFloat) -> Font {
        .system(size:size,weight:.heavy).width(.condensed)
    }
}

enum Light {
    static let paper = Color(red:0.99,green:0.977,blue:0.946)
    static let blue = Color(red:0.70,green:0.88,blue:0.98)
    static let quieter = Color.white.opacity(0.78)
    static let warm = Color(red:0.17,green:0.122,blue:0.091)
    static let cold = Color(red:0.012,green:0.104,blue:0.157)
    static let dark = Color(red:0.043,green:0.042,blue:0.047)

    static func backdrop(cool:Bool) -> some View {
        LinearGradient(colors:cool ?
            [Color(red:0.012,green:0.043,blue:0.069),cold,Color(red:0.024,green:0.073,blue:0.106)] :
            [Color(red:0.060,green:0.043,blue:0.034),warm,Color(red:0.116,green:0.080,blue:0.052)],
            startPoint:.topLeading,endPoint:.bottomTrailing).ignoresSafeArea()
    }
}

// Occupy the final layout immediately. Only slower loads need a busy cue.
struct WaitIndicator: View {
    let label:String
    var delay:Int = 750
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var visible = false

    var body: some View {
        Color.clear.frame(width:32,height:32)
            .overlay {
                if visible || voiceOver {
                    ProgressView().controlSize(.small).accessibilityLabel(label)
                }
            }
            .task {
                do { try await Task.sleep(for:.milliseconds(delay)) } catch { return }
                visible = true
            }
    }
}

struct PendingTile: View {
    var body: some View {
        RoundedRectangle(cornerRadius:13).fill(.white.opacity(0.055))
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct CinemaButton: ButtonStyle {
    var primary = false
    var compact = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration:Configuration) -> some View {
        configuration.label
            .font(.system(.body,weight:.semibold))
            .padding(.horizontal,compact ? 12 : 16)
            .frame(minHeight:compact ? 32 : 44)
            .contentShape(.rect)
            .foregroundStyle(primary ? Light.dark : Light.paper)
            .background(primary ? Light.paper : .white.opacity(0.107),in:.capsule)
            .opacity(configuration.isPressed || !enabled ? 0.62 : 1)
    }
}
