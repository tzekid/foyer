import Foundation
import ImageIO
import JellyfinAPI
import SwiftUI
import UIKit

// MARK: - Foyer Companion Palette & Brand Mark

extension Color {
    static let foyerTheatre = Color(red: 0.024, green: 0.056, blue: 0.068)
    static let foyerCard = Color(red: 0.072, green: 0.122, blue: 0.142)
    static let foyerElevated = Color(red: 0.115, green: 0.180, blue: 0.205)
    static let foyerLinen = Color(red: 1, green: 0.965, blue: 0.87)
    static let foyerAmber = Color(red: 1, green: 0.83, blue: 0.53)
    static let foyerSea = Color(red: 0.58, green: 0.90, blue: 0.82)
}

struct FoyerMark: View {
    var height: CGFloat = 24

    var body: some View {
        let width = height * (41.0 / 48.0)
        Canvas { context, size in
            let scale = size.height / 48.0
            for inset in [3.0, 11.0] {
                let scaledInset = inset * scale
                var path = Path()
                path.move(to: CGPoint(x: scaledInset, y: size.height))
                path.addArc(
                    center: CGPoint(x: size.width / 2, y: size.width / 2),
                    radius: max(1, size.width / 2 - scaledInset),
                    startAngle: .degrees(180),
                    endAngle: .degrees(0),
                    clockwise: false
                )
                path.addLine(to: CGPoint(x: size.width - scaledInset, y: size.height))
                context.stroke(path, with: .color(.foyerAmber), lineWidth: max(1.5, 5 * scale))
            }
            let dotSize = max(3, 8 * scale)
            let dotRect = CGRect(
                x: size.width / 2 - dotSize / 2,
                y: size.height - 14 * scale,
                width: dotSize,
                height: dotSize
            )
            context.fill(Path(ellipseIn: dotRect), with: .color(.foyerAmber))
        }
        .frame(width: width, height: height)
        .accessibilityHidden(true)
    }
}

// MARK: - QR Deep-Link Parsing & Consent Request

struct RemoteConsentRequest: Identifiable, Equatable, Sendable {
    let id = UUID()
    let origin: URL
    let code: String
    let receivedAt: Date
    let fromDeepLink: Bool

    var formattedCode: String {
        guard code.count == 6 else { return code }
        let split = code.index(code.startIndex, offsetBy: 3)
        return "\(code[..<split]) \(code[split...])"
    }

    func isLikelyExpired(now: Date = Date()) -> Bool {
        now.timeIntervalSince(receivedAt) >= 240
    }
}

enum RemoteDeepLink {
    /// Parses `foyer-remote://sign-in?origin=<https-url>&code=<6-digits>`.
    static func parse(_ url: URL, now: Date = Date()) -> RemoteConsentRequest? {
        guard url.scheme?.lowercased() == "foyer-remote",
              url.host?.lowercased() == "sign-in",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems,
              items.count == 2, url.user == nil, url.password == nil, url.port == nil, url.fragment == nil, url.path.isEmpty,
              let rawOrigin = items.first(where: { $0.name == "origin" })?.value,
              let origin = try? Account.parse(rawOrigin),
              let digits = items.first(where: { $0.name == "code" })?.value,
              digits.count == 6,
              digits.utf8.allSatisfy({ (48...57).contains($0) })
        else {
            return nil
        }
        return RemoteConsentRequest(
            origin: origin,
            code: digits,
            receivedAt: now,
            fromDeepLink: true
        )
    }
}

// MARK: - Same-Origin Authenticated Artwork Cache

actor RemoteArtwork {
    static let shared = RemoteArtwork()

    private let cache = NSCache<NSString, UIImage>()
    private let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)

    init() {
        cache.totalCostLimit = 32 * 1024 * 1024
        cache.countLimit = 48
    }

    func fetch(itemID: String, type: String, width: Int, profile: Account) async -> UIImage? {
        let url = profile.server
            .appending(path: "Items/\(itemID)/Images/\(type)")
            .appending(queryItems: [
                URLQueryItem(name: "maxWidth", value: String(width)),
                URLQueryItem(name: "quality", value: "85"),
            ])
        guard url.scheme == profile.server.scheme,
              url.host == profile.server.host,
              url.port == profile.server.port
        else {
            return nil
        }

        let key = "\(profile.id)|\(url.absoluteString)" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }

        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue(profile.auth, forHTTPHeaderField: "Authorization")

        guard let (data, response) = try? await session.data(for: request),
              !Task.isCancelled,
              (response as? HTTPURLResponse)?.statusCode == 200,
              data.count <= 10_000_000,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumb = CGImageSourceCreateThumbnailAtIndex(
                source,
                0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: width,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                ] as CFDictionary
              )
        else {
            return nil
        }

        let image = UIImage(cgImage: thumb)
        cache.setObject(image, forKey: key, cost: thumb.bytesPerRow * thumb.height)
        return image
    }

    func clear() {
        cache.removeAllObjects()
    }
}

struct RemoteArtworkView: View {
    let itemID: String?
    let imageType: String
    let maxWidth: Int
    let profile: Account?
    let fallbackSymbol: String

    @State private var image: UIImage?
    @State private var loadedKey: String?
    private var imageKey: String {
        "\(profile?.id ?? "")|\(itemID ?? "")|\(imageType)|\(maxWidth)"
    }

    var body: some View {
        LinearGradient(
            colors: [Color.foyerElevated, Color.foyerTheatre],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .overlay {
            if let image, loadedKey == imageKey {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            } else {
                Image(systemName: fallbackSymbol)
                    .font(.title2)
                    .foregroundStyle(Color.foyerAmber.opacity(0.45))
            }
        }
        .clipped()
        .accessibilityHidden(true)
        .task(id: imageKey) {
            let key = imageKey
            guard let itemID, !itemID.isEmpty, let profile else {
                image = nil
                return
            }
            let loaded = await RemoteArtwork.shared.fetch(
                itemID: itemID,
                type: imageType,
                width: maxWidth,
                profile: profile
            )
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                loadedKey = key
                image = loaded
            }
        }
    }
}

// MARK: - Formatting & Media Metadata Helpers

enum RemoteFormat {
    static func timestamp(_ seconds: Double) -> String {
        let clamped = seconds.isFinite ? Int(max(0, min(seconds, 1e8))) : 0
        if clamped >= 3600 {
            return String(format: "%d:%02d:%02d", clamped / 3600, (clamped / 60) % 60, clamped % 60)
        }
        return String(format: "%d:%02d", clamped / 60, clamped % 60)
    }

    static func remaining(_ seconds: Double) -> String {
        let mins = Int(ceil(max(0, seconds) / 60.0))
        if mins >= 60 {
            return "\(mins / 60)h \(mins % 60)m left"
        }
        return "\(max(1, mins))m left"
    }

    static func episodeCode(_ item: BaseItemDto) -> String? {
        guard item.type == .episode, let ep = item.indexNumber else { return nil }
        return "S\(item.parentIndexNumber ?? 1) E\(ep)"
    }

    static func displayTitle(_ item: BaseItemDto) -> String {
        if item.type == .episode, let series = item.seriesName, !series.isEmpty {
            return series
        }
        return item.name ?? "Untitled"
    }

    static func displaySubtitle(_ item: BaseItemDto) -> String {
        if item.type == .episode {
            return [episodeCode(item), item.name].compactMap { $0 }.joined(separator: " · ")
        }
        var parts: [String] = []
        if let year = item.productionYear, item.name?.hasSuffix("(\(year))") != true {
            parts.append(String(year))
        }
        if let age = item.officialRating, !age.isEmpty { parts.append(age) }
        if let ticks = item.runTimeTicks, ticks > 0 {
            let mins = Int(round(Double(ticks) / 600_000_000.0))
            parts.append(mins >= 60 ? "\(mins / 60)h \(mins % 60)m" : "\(mins)m")
        }
        return parts.joined(separator: " · ")
    }

    static func artworkSpec(for item: BaseItemDto, preferBackdrop: Bool) -> (id: String, type: String)? {
        guard let itemID = item.id else { return nil }
        if preferBackdrop {
            if item.backdropImageTags?.isEmpty == false {
                return (itemID, "Backdrop")
            }
            if let parentBackdrop = item.parentBackdropItemID, !parentBackdrop.isEmpty {
                return (parentBackdrop, "Backdrop")
            }
        }
        if item.imageTags?["Primary"] != nil {
            return (itemID, "Primary")
        }
        if let seriesID = item.seriesID, !seriesID.isEmpty {
            return (seriesID, preferBackdrop ? "Backdrop" : "Primary")
        }
        return (itemID, "Primary")
    }

    static func languageName(_ raw: String?) -> String {
        let code = (raw ?? "").lowercased().split(separator: "-").first.map(String.init) ?? ""
        let mapped = [
            "eng": "en", "tur": "tr", "ron": "ro", "rum": "ro",
            "deu": "de", "ger": "de", "fra": "fr", "fre": "fr",
            "spa": "es", "ita": "it", "jpn": "ja", "kor": "ko",
            "por": "pt", "rus": "ru", "pol": "pl", "nld": "nl",
            "dut": "nl", "und": "",
        ][code] ?? code
        guard !mapped.isEmpty else { return "Unknown" }
        return Locale.current.localizedString(forLanguageCode: mapped)?.localizedCapitalized ?? mapped.uppercased()
    }

    static func streamTitle(_ stream: MediaStream) -> String {
        if let display = stream.displayTitle, !display.isEmpty {
            return display
        }
        var parts: [String] = [languageName(stream.language)]
        if let title = stream.title, !title.isEmpty { parts.append(title) }
        if let codec = stream.codec, !codec.isEmpty { parts.append(codec.uppercased()) }
        if let layout = stream.channelLayout, !layout.isEmpty {
            parts.append(layout)
        } else if let ch = stream.channels, ch > 0 {
            parts.append("\(ch)ch")
        }
        return parts.joined(separator: " · ")
    }

    static func streamBadges(_ stream: MediaStream) -> [String] {
        var tags: [String] = []
        if stream.isDefault == true { tags.append("Default") }
        if stream.isForced == true { tags.append("Forced") }
        if stream.isHearingImpaired == true { tags.append("SDH") }
        if stream.isExternal == true { tags.append("External") }
        return tags
    }

    static func videoSpecBadge(streams: [MediaStream]?) -> String? {
        guard let video = streams?.first(where: { $0.type == .video }) else { return nil }
        var parts: [String] = []
        if let h = video.height {
            if h >= 2000 { parts.append("4K") }
            else if h >= 1000 { parts.append("1080p") }
            else if h >= 700 { parts.append("720p") }
            else { parts.append("\(h)p") }
        }
        if let range = video.videoRangeType, range != .sdr && range != .unknown {
            switch range {
            case .dovi, .doviWithHDR10, .doviWithHLG, .doviWithSDR, .doviWithEL, .doviWithHDR10Plus, .doviWithELHDR10Plus:
                parts.append("Dolby Vision")
            case .hdr10Plus:
                parts.append("HDR10+")
            case .hdr10:
                parts.append("HDR10")
            case .hlg:
                parts.append("HLG")
            default:
                break
            }
        }
        if let codec = video.codec, !codec.isEmpty {
            parts.append(codec.uppercased())
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func playMethodLabel(_ method: PlayMethod?) -> String? {
        switch method {
        case .directPlay: return "Direct Play"
        case .directStream: return "Remux"
        case .transcode: return "Transcode"
        case nil: return nil
        }
    }

    static func isPlayable(_ item: BaseItemDto) -> Bool {
        guard let kind = item.type else { return false }
        return kind == .movie || kind == .episode || kind == .video || kind == .musicVideo
    }
}
