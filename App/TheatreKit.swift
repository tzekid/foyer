import JellyfinAPI
import SwiftUI

// MARK: - Theatre Surface Tokens

enum TheatreTheme {
    static let obsidian = Color(red: 0.024, green: 0.056, blue: 0.068)
    static let surface = Color(red: 0.072, green: 0.122, blue: 0.142)
    static let elevated = Color(red: 0.115, green: 0.180, blue: 0.205)
    static let hairline = Color.white.opacity(0.11)
    static let secondaryText = Color.linen.opacity(0.72)
    static let mutedText = Color.linen.opacity(0.48)
}

/// The native tvOS field switches from a dark surface to a light one on focus.
struct TheatreField: View {
    let title: LocalizedStringKey
    @Binding var text: String
    var secure = false
    @FocusState private var focused: Bool

    var body: some View {
        let prompt = Text(title).foregroundColor(focused ? TheatreTheme.obsidian.opacity(0.75) : .white.opacity(0.75))
        Group {
            if secure { SecureField(title, text: $text, prompt: prompt) }
            else { TextField(title, text: $text, prompt: prompt) }
        }.focused($focused)
    }
}

// MARK: - Focus-Native Cinema Button Styles

/// Dominant high-contrast primary action (Play / Resume) anchored on hero surfaces.
struct TheatrePrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Face(label: configuration.label, pressed: configuration.isPressed)
    }

    private struct Face<Label: View>: View {
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        let label: Label
        let pressed: Bool

        var body: some View {
            label
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(focused ? Color.theatre : Color.linen)
                .padding(.horizontal, 38)
                .padding(.vertical, 21)
                .background(
                    focused ? Color.linen : TheatreTheme.elevated.opacity(0.95),
                    in: Capsule()
                )
                .overlay {
                    Capsule().strokeBorder(focused ? Color.white.opacity(0.85) : Color.linen.opacity(0.32),
                                           lineWidth: focused ? 2 : 1)
                }
                .shadow(
                    color: Color.black.opacity(focused ? 0.58 : 0.35),
                    radius: focused ? 22 : 12,
                    y: focused ? 10 : 5
                )
                .scaleEffect(reduceMotion ? 1 : (pressed ? 0.965 : focused ? 1.035 : 1))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: focused)
        }
    }
}

/// Translucent Liquid Glass pill button for secondary actions, tabs, and HUD controls.
struct TheatreGlassButtonStyle: ButtonStyle {
    var selected: Bool = false
    var destructive: Bool = false
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        Face(
            label: configuration.label,
            pressed: configuration.isPressed,
            selected: selected,
            destructive: destructive,
            compact: compact
        )
    }

    private struct Face<Label: View>: View {
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        let label: Label
        let pressed: Bool
        let selected: Bool
        let destructive: Bool
        let compact: Bool

        private var foreground: Color {
            if focused {
                return destructive ? Color(red: 0.45, green: 0.06, blue: 0.04) : Color.theatre
            }
            if destructive { return Color(red: 1, green: 0.66, blue: 0.58) }
            if selected { return Color.amber }
            return Color.linen
        }

        var body: some View {
            label
                .font(.system(size: compact ? 24 : 27, weight: selected ? .semibold : .medium))
                .foregroundStyle(foreground)
                .padding(.horizontal, compact ? 24 : 30)
                .padding(.vertical, compact ? 15 : 19)
                .background {
                    if focused {
                        Capsule().fill(destructive ? Color(red: 1, green: 0.80, blue: 0.74) : Color.linen)
                    } else {
                        Capsule()
                            .fill(selected ? Color.amber.opacity(0.16) : TheatreTheme.surface.opacity(0.76))
                            .overlay(
                                Capsule().strokeBorder(
                                    selected ? Color.amber.opacity(0.55) : TheatreTheme.hairline,
                                    lineWidth: selected ? 1.5 : 1
                                )
                            )
                    }
                }
                .shadow(
                    color: focused ? Color.black.opacity(0.45) : .clear,
                    radius: focused ? 18 : 0,
                    y: focused ? 8 : 0
                )
                .scaleEffect(reduceMotion ? 1 : (pressed ? 0.965 : focused ? 1.04 : 1))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: focused)
        }
    }
}

/// Compact circular icon action for Hero secondary toggles (Favorite, Watched, SharePlay).
struct TheatreIconPillStyle: ButtonStyle {
    var active: Bool = false
    var accent: Color = .amber

    func makeBody(configuration: Configuration) -> some View {
        Face(label: configuration.label, pressed: configuration.isPressed, active: active, accent: accent)
    }

    private struct Face<Label: View>: View {
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        let label: Label
        let pressed: Bool
        let active: Bool
        let accent: Color

        var body: some View {
            label
                .font(.system(size: 27, weight: .semibold))
                .foregroundStyle(focused ? Color.theatre : (active ? accent : Color.linen))
                .frame(width: 72, height: 72)
                .background {
                    if focused {
                        Circle().fill(Color.linen)
                    } else {
                        Circle()
                            .fill(active ? accent.opacity(0.18) : TheatreTheme.surface.opacity(0.78))
                            .overlay(
                                Circle().strokeBorder(
                                    active ? accent.opacity(0.55) : TheatreTheme.hairline,
                                    lineWidth: active ? 1.5 : 1
                                )
                            )
                    }
                }
                .shadow(
                    color: focused ? Color.black.opacity(0.45) : .clear,
                    radius: focused ? 18 : 0,
                    y: focused ? 8 : 0
                )
                .scaleEffect(reduceMotion ? 1 : (pressed ? 0.95 : focused ? 1.07 : 1))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: focused)
        }
    }
}

/// Uniform full-width row style for Settings & Split Navigation panes (eliminates jagged widths).
struct TheatreRowButtonStyle: ButtonStyle {
    var selected: Bool = false
    var destructive: Bool = false
    var inset: CGFloat = 21

    func makeBody(configuration: Configuration) -> some View {
        Face(
            label: configuration.label,
            pressed: configuration.isPressed,
            selected: selected,
            destructive: destructive,
            inset: inset
        )
    }

    private struct Face<Label: View>: View {
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        let label: Label
        let pressed: Bool
        let selected: Bool
        let destructive: Bool
        let inset: CGFloat

        private var foreground: Color {
            if focused {
                return destructive ? Color(red: 0.45, green: 0.06, blue: 0.04) : Color.theatre
            }
            if destructive { return Color(red: 1, green: 0.66, blue: 0.58) }
            return Color.linen
        }

        var body: some View {
            label
                .font(.system(size: 28, weight: selected ? .semibold : .medium))
                .foregroundStyle(foreground)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 28)
                .padding(.vertical, inset)
                .background {
                    if focused {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(destructive ? Color(red: 1, green: 0.80, blue: 0.74) : Color.linen)
                    } else {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(selected ? Color.amber.opacity(0.14) : TheatreTheme.surface.opacity(0.68))
                            .overlay(alignment: .leading) {
                                if selected {
                                    Capsule()
                                        .fill(Color.amber)
                                        .frame(width: 4, height: 30)
                                        .padding(.leading, 8)
                                }
                            }
                            .overlay(
                                RoundedRectangle(cornerRadius: 20, style: .continuous)
                                    .strokeBorder(
                                        selected ? Color.amber.opacity(0.45) : TheatreTheme.hairline,
                                        lineWidth: selected ? 1.5 : 1
                                    )
                            )
                    }
                }
                .shadow(
                    color: focused ? Color.black.opacity(0.45) : .clear,
                    radius: focused ? 20 : 0,
                    y: focused ? 8 : 0
                )
                .scaleEffect(reduceMotion ? 1 : (pressed ? 0.985 : focused ? 1.022 : 1))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: focused)
        }
    }
}

/// Uniform toggle row for dark-theatre Settings panes with high-contrast focus adaptation.
struct TheatreToggleRow: View {
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            ToggleRowFace(title: title, subtitle: subtitle, isOn: isOn)
        }
        .buttonStyle(TheatreRowButtonStyle())
    }

    private struct ToggleRowFace: View {
        @Environment(\.isFocused) private var focused
        let title: String
        let subtitle: String?
        let isOn: Bool

        var body: some View {
            HStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 21))
                            .opacity(0.72)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 16)
                HStack(spacing: 10) {
                    ZStack(alignment: isOn ? .trailing : .leading) {
                        Capsule()
                            .fill(
                                focused
                                    ? (isOn ? Color.theatre : Color.theatre.opacity(0.22))
                                    : (isOn ? Color.sea : Color.white.opacity(0.16))
                            )
                            .frame(width: 54, height: 30)
                        Circle()
                            .fill(
                                focused
                                    ? Color.linen
                                    : (isOn ? Color.theatre : Color.linen.opacity(0.78))
                            )
                            .frame(width: 22, height: 22)
                            .padding(4)
                    }
                    Text(isOn ? "On" : "Off")
                        .font(.system(size: 23, weight: .semibold))
                        .foregroundStyle(
                            focused
                                ? Color.theatre
                                : (isOn ? Color.sea : TheatreTheme.secondaryText)
                        )
                        .frame(minWidth: 38, alignment: .leading)
                }
                .animation(.easeOut(duration: 0.14), value: isOn)
            }
        }
    }
}

/// Uniform full-width Menu row label for dark-theatre Settings panes with high-contrast focus adaptation.
struct TheatreValueRowLabel: View {
    @Environment(\.isFocused) private var focused
    let title: String
    let value: String
    var accentValue: Bool = false

    var body: some View {
        HStack(spacing: 20) {
            Text(title)
            Spacer(minLength: 16)
            HStack(spacing: 10) {
                Text(value)
                    .font(.system(size: 25, weight: .semibold))
                    .foregroundStyle(
                        focused
                            ? Color.theatre
                            : (accentValue ? Color.amber : TheatreTheme.secondaryText)
                    )
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(focused ? Color.theatre.opacity(0.75) : TheatreTheme.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Subtle expandable synopsis button: transparent at rest, crisp glass rim and hint on focus.
struct TheatreSynopsisButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Face(label: configuration.label, pressed: configuration.isPressed)
    }

    private struct Face<Label: View>: View {
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        let label: Label
        let pressed: Bool

        var body: some View {
            label
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .background {
                    if focused {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(TheatreTheme.surface.opacity(0.88))
                            .overlay(
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .strokeBorder(Color.amber.opacity(0.75), lineWidth: 2)
                            )
                    }
                }
                .scaleEffect(reduceMotion ? 1 : (pressed ? 0.985 : focused ? 1.015 : 1))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: focused)
        }
    }
}

// MARK: - Cinema Section Header

struct TheatreSectionHeader: View {
    let title: String
    var detail: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 18) {
            Text(title)
                .font(.system(size: 36, weight: .semibold))
                .foregroundStyle(Color.linen)
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 23, weight: .medium))
                    .foregroundStyle(TheatreTheme.mutedText)
            }
            Spacer()
        }
    }
}

// MARK: - Technical Cinema Badges

struct TheatreMediaBadge: Identifiable, Hashable, Sendable {
    let id: String
    let text: String
    let highlight: Bool
}

enum TheatreMediaSpecs {
    static func badges(for source: MediaSourceInfo?, selectedAudio: MediaStream? = nil) -> [TheatreMediaBadge] {
        guard let streams = source?.mediaStreams else { return [] }
        let video = streams.first { $0.type == .video }
        let audio = selectedAudio ?? streams.first { $0.type == .audio && $0.isDefault == true }
            ?? streams.first { $0.type == .audio }
        var output: [TheatreMediaBadge] = []

        if let h = video?.height {
            let res: String
            if h >= 2000 { res = "4K" }
            else if h >= 1000 { res = "1080p" }
            else if h >= 700 { res = "720p" }
            else { res = "\(h)p" }
            output.append(TheatreMediaBadge(id: "res", text: res, highlight: h >= 2000))
        }

        if let range = video?.videoRangeType, range != .sdr && range != .unknown {
            let label: String?
            switch range {
            case .dovi, .doviWithHDR10, .doviWithHLG, .doviWithSDR, .doviWithEL, .doviWithHDR10Plus, .doviWithELHDR10Plus:
                label = "Dolby Vision"
            case .hdr10Plus: label = "HDR10+"
            case .hdr10: label = "HDR10"
            case .hlg: label = "HLG"
            default: label = nil
            }
            if let label {
                output.append(TheatreMediaBadge(id: "hdr", text: label, highlight: true))
            }
        } else if video?.videoRange == .hdr {
            output.append(TheatreMediaBadge(id: "hdr", text: "HDR", highlight: true))
        }

        if let codec = video?.codec?.lowercased() {
            let clean: String
            switch codec {
            case "hevc", "h265": clean = "HEVC"
            case "h264", "avc": clean = "H.264"
            case "av1": clean = "AV1"
            case "mpeg4": clean = "MPEG-4"
            default: clean = codec.uppercased()
            }
            output.append(TheatreMediaBadge(id: "vcodec", text: clean, highlight: false))
        }

        if let audio {
            var audioParts: [String] = []
            if audio.audioSpatialFormat == .dolbyAtmos
                || audio.displayTitle?.localizedCaseInsensitiveContains("atmos") == true
            {
                audioParts.append("Atmos")
            } else if let c = audio.codec?.lowercased() {
                switch c {
                case "eac3": audioParts.append("DD+")
                case "ac3": audioParts.append("Dolby Digital")
                case "truehd": audioParts.append("TrueHD")
                case "dts": audioParts.append("DTS")
                default: audioParts.append(c.uppercased())
                }
            }
            if let ch = audio.channels, ch > 0 {
                switch ch {
                case 8: audioParts.append("7.1")
                case 6: audioParts.append("5.1")
                case 2: audioParts.append("2.0")
                case 1: audioParts.append("1.0")
                default: audioParts.append("\(ch)ch")
                }
            }
            if !audioParts.isEmpty {
                let text = audioParts.joined(separator: " ")
                output.append(
                    TheatreMediaBadge(
                        id: "audio",
                        text: text,
                        highlight: text.contains("Atmos") || text.contains("TrueHD")
                    )
                )
            }
        }
        return output
    }

    static func formattedSize(_ bytes: Int?) -> String? {
        guard let bytes, bytes > 0 else { return nil }
        let gb = Double(bytes) / 1_000_000_000.0
        if gb >= 1.0 { return String(format: "%.1f GB", gb) }
        return String(format: "%.0f MB", Double(bytes) / 1_000_000.0)
    }

    static func formattedBitrate(_ bps: Int?) -> String? {
        guard let bps, bps > 0 else { return nil }
        return String(format: "%.1f Mbps", Double(bps) / 1_000_000.0)
    }
}

struct TheatreMediaBadgeRow: View {
    let badges: [TheatreMediaBadge]
    var extraLabel: String? = nil

    var body: some View {
        HStack(spacing: 10) {
            ForEach(badges) { badge in
                Text(badge.text)
                    .font(.system(size: 19, weight: .bold))
                    .tracking(0.4)
                    .foregroundStyle(badge.highlight ? Color.amber : Color.linen.opacity(0.90))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(
                        badge.highlight ? Color.amber.opacity(0.14) : Color.white.opacity(0.09),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule().strokeBorder(
                            badge.highlight ? Color.amber.opacity(0.42) : TheatreTheme.hairline,
                            lineWidth: 1
                        )
                    )
            }
            if let extraLabel, !extraLabel.isEmpty {
                Text(extraLabel)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Color.sea)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Color.sea.opacity(0.14), in: Capsule())
            }
        }
    }
}

// MARK: - Full-Bleed Cinema Hero Backdrop (No Synthetic Hills)

struct TheatreHeroBackdrop: View {
    let film: Film
    let jelly: Jelly

    private var heroID: String? {
        film.backdropID ?? film.thumbID ?? film.stillID ?? film.posterID ?? film.art
    }

    private var heroType: String {
        if film.backdropID != nil { return "Backdrop" }
        if film.thumbID != nil { return "Thumb" }
        if film.stillID != nil { return "Primary" }
        if film.posterID != nil { return "Primary" }
        return film.poster ? "Primary" : "Backdrop"
    }

    var body: some View {
        ZStack {
            TheatreTheme.obsidian

            // Subtle radial warmth behind missing-art titles — restrained, never cartoonish.
            RadialGradient(
                colors: [
                    Color(red: 0.08, green: 0.17, blue: 0.20).opacity(0.55),
                    TheatreTheme.obsidian,
                ],
                center: .topTrailing,
                startRadius: 80,
                endRadius: 1200
            )

            if let heroID {
                FoyerImage(id: heroID, type: heroType, width: 1920, jelly: jelly)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .id("\(heroID)-\(heroType)")
                    .transition(.opacity)
            }

            // Directional cinema scrim: protects bottom-left typography while keeping upper-right key art illuminated.
            LinearGradient(
                stops: [
                    .init(color: TheatreTheme.obsidian.opacity(0.95), location: 0.0),
                    .init(color: TheatreTheme.obsidian.opacity(0.76), location: 0.28),
                    .init(color: TheatreTheme.obsidian.opacity(0.24), location: 0.56),
                    .init(color: .clear, location: 0.80),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )

            LinearGradient(
                stops: [
                    .init(color: TheatreTheme.obsidian.opacity(0.45), location: 0.0),
                    .init(color: .clear, location: 0.24),
                    .init(color: TheatreTheme.obsidian.opacity(0.22), location: 0.54),
                    .init(color: TheatreTheme.obsidian.opacity(0.94), location: 0.86),
                    .init(color: TheatreTheme.obsidian, location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

// MARK: - 16:9 Visual Episode Still Card

struct TheatreEpisodeCard: View {
    let episode: Film
    let jelly: Jelly
    let width: CGFloat
    let onSelect: () -> Void
    let onPlay: () -> Void

    private var height: CGFloat { (width * 9.0 / 16.0).rounded() }

    private var imageID: String? {
        episode.stillID ?? episode.thumbID ?? episode.backdropID ?? episode.art
    }

    private var imageType: String {
        if episode.stillID != nil { return "Primary" }
        if episode.thumbID != nil { return "Thumb" }
        if episode.backdropID != nil { return "Backdrop" }
        return episode.poster ? "Primary" : "Backdrop"
    }

    private var progress: Double? {
        guard episode.duration > 0, episode.position > 0 else { return nil }
        return min(1, max(0, episode.position / episode.duration))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button(action: onSelect) {
                ZStack(alignment: .bottomLeading) {
                    if let cloud = episode.cloud {
                        CloudPoster(id: cloud.archive, title: episode.name, width: width, episode: cloud)
                            .opacity(0.55)
                    } else {
                        FoyerImage(id: imageID, type: imageType, width: Int(width * 1.4), jelly: jelly)
                            .frame(width: width, height: height)
                    }

                    LinearGradient(
                        colors: [.clear, Color.black.opacity(0.72)],
                        startPoint: .center,
                        endPoint: .bottom
                    )

                    HStack(alignment: .bottom) {
                        if let tag = episode.episode {
                            Text(tag)
                                .font(.system(size: 20, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(Color.linen)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(Color.black.opacity(0.62), in: Capsule())
                        }
                        Spacer()
                        if episode.cloud != nil {
                            Label("Archived", systemImage: "icloud")
                                .font(.system(size: 20, weight: .semibold)).padding(8)
                                .background(.black.opacity(0.85), in: Capsule())
                        } else if episode.watched {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 24))
                                .foregroundStyle(Color.sea)
                                .shadow(color: .black.opacity(0.7), radius: 6)
                        } else if episode.duration > 0 {
                            Text(minutes(episode.duration))
                                .font(.system(size: 19, weight: .semibold))
                                .foregroundStyle(Color.linen.opacity(0.9))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Color.black.opacity(0.55), in: Capsule())
                        }
                    }
                    .padding(14)

                    if let progress {
                        GeometryReader { proxy in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(Color.white.opacity(0.24))
                                Rectangle()
                                    .fill(Color.amber)
                                    .frame(width: proxy.size.width * progress)
                            }
                        }
                        .frame(height: 5)
                    }
                }
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .buttonStyle(ArtFocus())
            .onPlayPauseCommand(perform: onPlay)
            .accessibilityIdentifier("episode." + episode.id)
            .accessibilityHint(episode.cloud == nil ? "Select for details." : "Archived. Select to review restoring this episode.")

            VStack(alignment: .leading, spacing: 5) {
                Text(episode.name)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(Color.linen)
                    .lineLimit(1)

                if !episode.synopsis.isEmpty {
                    Text(episode.synopsis)
                        .font(.system(size: 20))
                        .foregroundStyle(TheatreTheme.secondaryText)
                        .lineLimit(2)
                } else if !episode.summary.isEmpty {
                    Text(episode.summary)
                        .font(.system(size: 20))
                        .foregroundStyle(TheatreTheme.secondaryText)
                        .lineLimit(1)
                }
            }
            .frame(width: width, alignment: .leading)
        }
    }
}

// MARK: - Circular Cast & Crew Portrait Card

struct TheatrePersonCard: View {
    let person: BaseItemPerson
    let jelly: Jelly
    let action: () -> Void

    private var initials: String {
        let words = (person.name ?? "").split(separator: " ")
        let letters = words.prefix(2).compactMap(\.first).map(String.init).joined()
        return letters.isEmpty ? "•" : letters.uppercased()
    }

    var body: some View {
        VStack(spacing: 14) {
            Button(action: action) {
                ZStack {
                    LinearGradient(
                        colors: [TheatreTheme.elevated, TheatreTheme.obsidian],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Text(initials)
                        .font(.system(size: 48, weight: .medium, design: .serif))
                        .foregroundStyle(Color.amber.opacity(0.85))

                    if person.primaryImageTag != nil, let id = person.id {
                        FoyerImage(id: id, type: "Primary", width: 320, jelly: jelly)
                            .frame(width: 170, height: 170)
                    }
                }
                .frame(width: 170, height: 170)
                .clipShape(Circle())
                .overlay(
                    Circle().strokeBorder(TheatreTheme.hairline, lineWidth: 1.5)
                )
            }
            .buttonStyle(ArtFocus())

            VStack(spacing: 4) {
                Text(person.name ?? "")
                    .font(.system(size: 23, weight: .semibold))
                    .foregroundStyle(Color.linen)
                    .lineLimit(1)
                if let role = person.role ?? person.type?.rawValue, !role.isEmpty {
                    Text(role)
                        .font(.system(size: 19))
                        .foregroundStyle(TheatreTheme.mutedText)
                        .lineLimit(1)
                }
            }
            .frame(width: 186)
            .multilineTextAlignment(.center)
        }
    }
}
