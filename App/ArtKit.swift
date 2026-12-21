import SwiftUI

/// A change of profile or image must never show the previous item's label or artwork.
struct FoyerImage: View {
    let id: String?
    let type: String
    let width: Int
    let jelly: Jelly
    var tag: String? = nil
    @State private var bitmap: UIImage?
    @State private var loaded: URL?

    var body: some View {
        let address = id.map { jelly.image($0, type: type, width: width, tag: tag) }
        GeometryReader { geo in
            if let bitmap, loaded == address {
                Image(uiImage: bitmap).resizable().scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height).clipped()
            }
        }.accessibilityHidden(true)
        .task(id: address) {
            guard let address else { loaded = nil; bitmap = nil; return }
            let image = await Artwork.shared.fetch(address, profile: jelly.profile, maxWidth: width)
            guard !Task.isCancelled else { return }
            bitmap = image
            loaded = address
        }
    }
}

struct FilmTitle: View {
    let film: Film
    let jelly: Jelly
    let width: CGFloat, height: CGFloat
    @State private var logo: UIImage?
    @State private var loaded: URL?

    var body: some View {
        let pixels = Int(width * 1.6)
        let url = film.logoID.map { jelly.image($0, type: "Logo", width: pixels, tag: film.artTags["Logo"]) }
        Group {
            if let logo, loaded == url {
                Image(uiImage: logo).resizable().scaledToFit()
                    .shadow(color: .black.opacity(0.55), radius: 8, y: 3)
            } else {
                Text(film.title)
                    .font(.system(size: min(height * 0.63, 91), weight: .semibold, design: .serif))
                    .tracking(-1.5).lineLimit(2).minimumScaleFactor(0.48)
                    .foregroundStyle(Color.linen)
            }
        }.frame(width: width, height: height, alignment: .bottomLeading)
        .accessibilityElement(children: .ignore).accessibilityLabel(film.title)
        .task(id: url) {
            guard let url else { logo = nil; loaded = nil; return }
            let image = await Artwork.shared.fetch(url, profile: jelly.profile, maxWidth: pixels)
            guard !Task.isCancelled else { return }
            logo = image
            loaded = url
        }
    }
}

struct PosterTile: View {
    let film: Film
    let jelly: Jelly
    let width: CGFloat
    var body: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: [TheatreTheme.elevated, TheatreTheme.surface],
                           startPoint: .topTrailing, endPoint: .bottomLeading)
            Text(film.title).font(.system(size: width * 0.135, weight: .semibold, design: .serif))
                .foregroundStyle(.white).lineLimit(5).minimumScaleFactor(0.75).padding(20)
            FoyerImage(id: film.posterID, type: "Primary", width: Int(width * 2.0),
                       jelly: jelly, tag: film.artTags["Primary"])
            if let progress = film.progress {
                WatchLine(progress: progress).padding(12)
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom))
            }
        }.frame(width: width, height: width * 1.5)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([film.title, film.episode, film.displayYear.map(String.init)].compactMap { $0 }.joined(separator: ", "))
    }
}

struct PosterCell: View {
    @Environment(\.isFocused) var focused
    let film: Film
    let jelly: Jelly
    let width: CGFloat
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            PosterTile(film: film, jelly: jelly, width: width)
            Text(film.episode ?? film.title)
                .font(.system(size: 26, weight: focused ? .semibold : .medium))
                .foregroundStyle(focused ? Color.white : Color.linen.opacity(0.82))
                .lineLimit(1).frame(width: width, alignment: .leading)
        }.accessibilityElement(children: .ignore)
            .accessibilityLabel([film.title, film.episode, film.displayYear.map(String.init)].compactMap { $0 }.joined(separator: ", "))
    }
}

struct WatchLine: View {
    let progress: Double
    var body: some View {
        GeometryReader { geo in
            Capsule().fill(.white.opacity(0.28))
                .overlay(alignment: .leading) {
                    Capsule().fill(Color.amber).frame(width: geo.size.width * min(1, max(0, progress)))
                }
        }.frame(height: 6).accessibilityHidden(true)
    }
}

struct ArtFocus: ButtonStyle {
    var radius: CGFloat = 16
    var caption = false
    func makeBody(configuration: Configuration) -> some View {
        Tile(label: configuration.label, pressed: configuration.isPressed, radius: radius, caption: caption)
    }
    private struct Tile<Content: View>: View {
        @Environment(\.isFocused) var focused
        @Environment(\.accessibilityReduceMotion) var reduceMotion
        let label: Content
        let pressed: Bool
        let radius: CGFloat
        let caption: Bool
        var body: some View {
            label.contentShape(Rectangle())
                .overlay {
                    RoundedRectangle(cornerRadius: radius + 3, style: .continuous)
                        .inset(by: focused ? -5 : 0)
                        .strokeBorder(focused ? Color.white : Color.white.opacity(0.10), lineWidth: focused ? 5 : 1)
                        .padding(.bottom, caption ? 46 : 0)
                }
                .shadow(color: .black.opacity(focused ? 0.55 : 0.15), radius: focused ? 18 : 5, y: focused ? 12 : 4)
                .scaleEffect(reduceMotion ? 1 : (pressed ? 0.98 : focused ? 1.045 : 1))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: focused)
        }
    }
}
