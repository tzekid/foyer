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
        let cached = address.flatMap { Artwork.shared.cached($0, profile: jelly.profile, maxWidth: width) }
        let displayed = (loaded == address ? bitmap : nil) ?? cached

        Color.clear
            .overlay {
                if let displayed {
                    Image(uiImage: displayed)
                        .resizable()
                        .scaledToFill()
                }
            }
            .clipped()
            .accessibilityHidden(true)
            .task(id: address) {
                guard let address else {
                    if bitmap != nil || loaded != nil {
                        loaded = nil
                        bitmap = nil
                    }
                    return
                }
                if let hit = Artwork.shared.cached(address, profile: jelly.profile, maxWidth: width) {
                    if loaded != address || bitmap !== hit {
                        bitmap = hit
                        loaded = address
                    }
                    return
                }
                let image = await Artwork.shared.fetch(address, profile: jelly.profile, maxWidth: width)
                guard !Task.isCancelled else { return }
                bitmap = image
                loaded = address
            }
    }
}

struct FilmTitle: View {
    private struct RequestKey: Equatable {
        let profileID: String
        let url: URL?
    }

    let film: Film
    let jelly: Jelly
    let width: CGFloat, height: CGFloat
    @State private var logo: UIImage?
    @State private var loaded: URL?
    @State private var loadedProfileID: String?
    @State private var lastChange: ContinuousClock.Instant?

    var body: some View {
        let pixels = Int(width * 1.6)
        let url = film.logoID.map { jelly.image($0, type: "Logo", width: pixels, tag: film.artTags["Logo"]) }
        let key = RequestKey(profileID: jelly.profile.id, url: url)
        let cached = url.flatMap { Artwork.shared.cached($0, profile: jelly.profile, maxWidth: pixels) }
        let displayed = (loaded == url && loadedProfileID == jelly.profile.id ? logo : nil) ?? cached

        Group {
            if let displayed {
                Image(uiImage: displayed).resizable().scaledToFit()
            } else {
                Text(film.title)
                    .font(.system(size: min(height * 0.63, 91), weight: .semibold, design: .serif))
                    .tracking(-1.5).lineLimit(2).minimumScaleFactor(0.48)
                    .foregroundStyle(Color.linen)
            }
        }.frame(width: width, height: height, alignment: .bottomLeading)
        .accessibilityElement(children: .ignore).accessibilityLabel(film.title)
        .task(id: key) {
            guard let url else {
                if logo != nil || loaded != nil {
                    logo = nil
                    loaded = nil
                    loadedProfileID = nil
                }
                lastChange = nil
                return
            }
            let sameProfile = (loadedProfileID == jelly.profile.id)
            let now = ContinuousClock.now
            let rapid = sameProfile && (lastChange.map { $0.duration(to: now) < .milliseconds(220) } ?? false)
            lastChange = now

            if let hit = Artwork.shared.cached(url, profile: jelly.profile, maxWidth: pixels) {
                if !sameProfile || loaded != url || logo !== hit {
                    logo = hit
                    loaded = url
                    loadedProfileID = jelly.profile.id
                }
                return
            }
            if rapid {
                try? await Task.sleep(for: .milliseconds(160))
                guard !Task.isCancelled else { return }
            }
            let image = await Artwork.shared.fetch(url, profile: jelly.profile, maxWidth: pixels)
            guard !Task.isCancelled else { return }
            logo = image
            loaded = url
            loadedProfileID = jelly.profile.id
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
        let clamped = min(1, max(0, progress))
        Capsule()
            .fill(.white.opacity(0.28))
            .overlay {
                Color.amber
                    .scaleEffect(x: clamped, y: 1, anchor: .leading)
            }
            .clipShape(Capsule())
            .frame(height: 6)
            .accessibilityHidden(true)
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
                .shadow(color: focused ? .black.opacity(0.55) : .clear, radius: focused ? 18 : 0, y: focused ? 12 : 0)
                .scaleEffect(reduceMotion ? 1 : (pressed ? 0.98 : focused ? 1.045 : 1))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: focused)
        }
    }
}
