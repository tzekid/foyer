import ImageIO
import SwiftUI

// Public artwork never travels through the authenticated Jellyfin or FileList sessions.
actor CatalogPosters {
    static let shared = CatalogPosters()
    private let cache = NSCache<NSURL, UIImage>()
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 10
        session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        cache.totalCostLimit = 22 * 1024 * 1024
    }

    func image(_ path: String) async -> UIImage? {
        guard let url = URL(string: path), url.scheme == "https",
              url.host == "image.tmdb.org" || url.host == "m.media-amazon.com",
              url.user == nil, url.password == nil, url.port == nil,
              url.query == nil, url.fragment == nil else { return nil }
        if let saved = cache.object(forKey: url as NSURL) { return saved }
        let address: URL
        if url.host == "image.tmdb.org", url.path.hasPrefix("/t/p/original/") {
            address = url.deletingLastPathComponent().deletingLastPathComponent()
                .appending(path: "w500").appending(component: url.lastPathComponent)
        } else { address = url }
        guard let (data, response) = try? await session.data(from: address), !Task.isCancelled,
              (response as? HTTPURLResponse)?.statusCode == 200,
              response.mimeType?.hasPrefix("image/") == true, data.count <= 16_000_000,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 720,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }
        let result = UIImage(cgImage: thumbnail)
        cache.setObject(result, forKey: url as NSURL, cost: thumbnail.bytesPerRow * thumbnail.height)
        return result
    }
}

extension CatalogTitle {
    var kind: String { media_type == "series" ? "Series" : "Movie" }
    var releaseLabel: String {
        if releases.count == 1 { return releases[0].coverage ?? "1 version" }
        return "\(releases.count) versions"
    }
    var sizeLabel: String {
        guard let minimum = releases.map(\.size_gb).min() else { return "" }
        return (releases.count > 1 ? "From " : "") + gigabytes(minimum)
    }
    var scores: [String] {
        (ratings ?? []).filter { $0.scale > 0 && $0.value > 0 }.map { rating in
            let value = String(format: rating.scale == 10 ? "%.1f" : "%.0f", rating.value)
            let percent = rating.scale == 100 && rating.source == "Rotten Tomatoes"
            return rating.source + " " + value + (percent ? "%" : "/" + String(format: "%.0f", rating.scale))
        }
    }
}

struct FindTitleInfo: View {
    @Environment(Room.self) private var room
    let movie: CatalogTitle
    let film: Film?
    var summary: ReleaseContents?
    var compact = false
    @State private var bitmap: UIImage?
    @State private var artworkPath: String?

    private var facts: String {
        var runtime: String?
        if let n = movie.runtime_minutes, n > 0 {
            runtime = minutes(Double(n) * 60) + (movie.media_type == "series" ? " per episode" : "")
        } else if let film, film.playable, film.duration > 0 { runtime = minutes(film.duration) }
        return [movie.year.map(String.init), movie.kind, movie.certificate ?? film?.age, runtime]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var synopsis: String? {
        [movie.overview, film?.synopsis, summary?.synopsis].compactMap { $0 }
            .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    var body: some View {
        let width: CGFloat = compact ? 215 : 225
        VStack(alignment: .leading, spacing: compact ? 16 : 26) {
            HStack(alignment: compact ? .center : .top, spacing: 26) {
                if let id = film?.posterID {
                    FoyerImage(id: id, type: "Primary", width: 580, jelly: room.jelly, tag: film?.artTags["Primary"])
                        .frame(width: width, height: width * 1.5)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                } else if let bitmap, artworkPath == movie.poster {
                    Image(uiImage: bitmap).resizable().scaledToFill()
                        .frame(width: width, height: width * 1.5)
                        .clipShape(RoundedRectangle(cornerRadius: 16)).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text(movie.title)
                        .font(.system(size: compact ? 44 : 59, weight: .semibold, design: .serif))
                        .lineLimit(3).minimumScaleFactor(0.7)
                    Text(facts).font(.system(size: 25, weight: .medium)).lineLimit(2)
                        .foregroundStyle(TheatreTheme.secondaryText)
                    if let genre = movie.genre ?? film?.genres.first, !genre.isEmpty {
                        Text(genre).font(.system(size: 24)).lineLimit(1)
                    }
                    if let score = movie.scores.first ?? film?.rating.map({ "★ " + $0 }) {
                        Text(score).font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(Color.amber).lineLimit(1)
                    }
                }
            }
            if let synopsis {
                Text(synopsis).font(.system(size: compact ? 27 : 29))
                    .lineSpacing(4).lineLimit(compact ? 5 : 6)
                    .foregroundStyle(Color.linen.opacity(0.9))
            } else if compact {
                if movie.releases.count == 1, let release = movie.releases.first {
                    Text(release.subtitle).font(.caption).lineLimit(3)
                } else {
                    let qualities = Set(movie.releases.compactMap { $0.profile?.label }).sorted()
                    Text(([movie.releaseLabel] + qualities).joined(separator: " · ")).font(.caption).lineLimit(2)
                }
            }
            if !compact {
                if movie.scores.count > 1 {
                    Text(movie.scores.dropFirst().joined(separator: " · ")).font(.caption).lineLimit(2)
                }
                if let director = movie.directors, !director.isEmpty {
                    Text("Directed by " + director).font(.caption).lineLimit(2)
                }
                if let cast = movie.cast, !cast.isEmpty {
                    Text(cast).font(.caption).foregroundStyle(TheatreTheme.secondaryText).lineLimit(2)
                }
            }
        }
        .foregroundStyle(Color.linen)
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: movie.poster) {
            guard film?.posterID == nil, let path = movie.poster else { return }
            let image = await CatalogPosters.shared.image(path)
            guard !Task.isCancelled else { return }
            bitmap = image
            artworkPath = path
        }
    }
}

/// Reusable unauthenticated poster tile for public catalog sources (TMDB / IMDb allowlist only).
struct PublicPoster: View {
    let path: String?
    let title: String
    var symbol: String = "film"
    var width: CGFloat = 215
    var radius: CGFloat = 16

    @State private var bitmap: UIImage?
    @State private var loadedPath: String?

    var body: some View {
        let height = width * 1.5
        ZStack {
            LinearGradient(
                colors: [TheatreTheme.elevated, TheatreTheme.surface],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            if let bitmap, loadedPath == path {
                Image(uiImage: bitmap)
                    .resizable()
                    .scaledToFill()
                    .frame(width: width, height: height)
                    .clipped()
            } else {
                VStack(spacing: 12) {
                    Spacer(minLength: 0)
                    Image(systemName: symbol)
                        .font(.system(size: max(26, width * 0.2), weight: .medium))
                        .foregroundStyle(Color.amber.opacity(0.72))
                    Text(title)
                        .font(.system(size: max(18, min(24, width * 0.11)), weight: .semibold, design: .serif))
                        .foregroundStyle(Color.linen.opacity(0.9))
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .padding(.horizontal, 14)
                    Spacer(minLength: 0)
                }
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(TheatreTheme.hairline, lineWidth: 1)
        )
        .accessibilityHidden(true)
        .task(id: path) {
            guard let path else {
                bitmap = nil
                loadedPath = nil
                return
            }
            let image = await CatalogPosters.shared.image(path)
            guard !Task.isCancelled else { return }
            bitmap = image
            loadedPath = path
        }
    }
}
