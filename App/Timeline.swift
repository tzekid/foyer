import JellyfinAPI
import SwiftUI

extension ScreenModel {
    var activeSkipSegment: MediaSegmentDto? {
        for s in video.segments where s.type == .intro || s.type == .recap || s.type == .outro {
            guard let a = s.startTicks, let b = s.endTicks else { continue }
            if confirmed >= Double(a) / 1e7 && confirmed < Double(b) / 1e7 - 1 {
                return s
            }
        }
        return nil
    }

    var skipTo: Double? {
        guard let end = activeSkipSegment?.endTicks else { return nil }
        return Double(end) / 1e7
    }

    var skipLabel: String {
        switch activeSkipSegment?.type {
        case .intro: return "Skip Intro"
        case .recap: return "Skip Recap"
        case .outro: return "Skip Credits"
        default: return "Skip"
        }
    }

    func chapter(at seconds: Double) -> ChapterInfo? {
        let ticks = Int(max(0, seconds) * 1e7)
        return video.chapters.last { ($0.startPositionTicks ?? Int.max) <= ticks }
    }

    func thumbnail(at t: Double) {
        guard
            let meta = video.preview, let width = meta.width, let height = meta.height, let tw = meta.tileWidth,
            let th = meta.tileHeight,
            let interval = meta.interval,
            let count = meta.thumbnailCount,
            width > 0, width < 8192, height > 0, height < 8192, tw > 0, tw < 500, th > 0, th < 500, interval > 0,
            count > 0 else { return }
        let frame = min(count - 1, max(0, Int(t * 1000) / interval))
        if frame == imageKey { return }
        imageKey = frame
        thumbnailTask?.cancel()
        let tile = frame / (tw * th), slot = frame % (tw * th)
        let u = jelly.profile.server.appending(path: "Videos/\(video.film.id)/Trickplay/\(width)/\(tile).jpg")
            .appending(queryItems: [.init(
                name: "mediaSourceId",
                value: sourceID
            )])
        let maxW = min(width * tw, 4096)

        func crop(_ image: CGImage) -> UIImage? {
            let k = CGFloat(image.width) / CGFloat(width * tw)
            let rect = CGRect(
                x: CGFloat(slot % tw * width) * k,
                y: CGFloat(slot / tw * height) * k,
                width: CGFloat(width) * k,
                height: CGFloat(height) * k
            )
            return image.cropping(to: rect).map(UIImage.init(cgImage:))
        }

        if let cached = Artwork.shared.cached(u, profile: jelly.profile, maxWidth: maxW)?.cgImage {
            if let cropped = crop(cached) { preview = cropped }
            return
        }

        thumbnailTask = Task {
            try? await Task.sleep(for: .milliseconds(85))
            guard !Task.isCancelled else { return }
            guard
                let image = await Artwork.shared.fetch(u, profile: jelly.profile, maxWidth: maxW)?.cgImage,
                !Task.isCancelled else { return }
            if let cropped = crop(image) { preview = cropped }
        }
    }
}

/// Cinema transport bar with a playhead-anchored, edge-clamped 3-frame Trickplay filmstrip pod.
/// Keeps target frame(s), target timestamp, offset, chapter, and playhead position together in one glance
/// while keeping actual confirmed playback time visually distinct as video continues playing.
struct Timeline: View {
    let m: ScreenModel
    @State private var filmstrip = TrickplayFilmstrip()
    @State private var committingTarget: Double?

    private var activeTarget: Double? {
        m.ghost ?? m.checkingTarget ?? (m.committing ? committingTarget : nil)
    }

    private var isPreviewing: Bool {
        activeTarget != nil
    }

    private var confirmedRemaining: Double {
        guard m.length > 0 else { return 0 }
        return max(0, m.length - m.confirmed)
    }

    private var endsAtText: String? {
        guard m.length > 0, confirmedRemaining > 15 else { return nil }
        let finish = Date().addingTimeInterval(confirmedRemaining)
        return "Ends at " + finish.formatted(date: .omitted, time: .shortened)
    }

    private var hasAnyPreviewImage: Bool {
        filmstrip.centerFrame != nil || m.preview != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Compact title & live status row (kept quiet when previewing so eyes stay on the playhead pod)
            HStack(alignment: .bottom, spacing: 24) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(m.video.film.title)
                        .font(.system(size: 40, weight: .medium, design: .serif))
                        .foregroundStyle(Color.linen)
                        .lineLimit(1)
                        .shadow(color: .black.opacity(0.75), radius: 12, y: 3)

                    HStack(spacing: 14) {
                        if let ep = m.video.film.episode {
                            Text("\(ep)  ·  \(m.video.film.name)")
                                .font(.system(size: 23, weight: .medium))
                                .foregroundStyle(Color.linen.opacity(0.84))
                                .lineLimit(1)
                        }
                        if !isPreviewing, let chapter = m.chapter(at: m.confirmed)?.name, !chapter.isEmpty {
                            Text(chapter)
                                .font(.system(size: 21))
                                .foregroundStyle(Color.amber.opacity(0.86))
                                .lineLimit(1)
                        }
                    }
                }

                Spacer()

                HStack(spacing: 12) {
                    if m.holdSpeed {
                        statusPill("2×", foreground: Color.theatre, background: Color.amber)
                    }
                    if m.growing, let prefix = m.savedPrefix {
                        statusPill(
                            "Saving · \(prefix.formatted(.percent.precision(.fractionLength(0))))",
                            foreground: Color.sea,
                            background: Color.sea.opacity(0.16)
                        )
                    }
                    if m.delivery.mode != .original {
                        statusPill(
                            m.delivery.mode.rawValue,
                            foreground: Color.linen.opacity(0.92),
                            background: Color.white.opacity(0.14)
                        )
                    }
                    if let endsAtText {
                        Text(endsAtText)
                            .font(.system(size: 22, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(Color.linen.opacity(0.76))
                    }
                }
            }
            .opacity(isPreviewing ? 0.52 : 1.0)
            .animation(.easeOut(duration: 0.16), value: isPreviewing)

            // Playhead-anchored filmstrip preview pod + precision scrubber track
            GeometryReader { geo in
                let trackWidth = max(1, geo.size.width)
                let length = max(m.length, 1)
                let confirmedFraction = min(1, max(0, m.confirmed / length))
                let ahead = m.player.bufferStatus.bufferedDurationAhead.secondsValue
                let bufferFraction = min(1, max(confirmedFraction, (m.confirmed + max(0, ahead)) / length))

                let targetFraction = activeTarget.map { min(1, max(0, $0 / length)) }
                let hasNeighbors = filmstrip.previousFrame != nil || filmstrip.nextFrame != nil
                let podWidth: CGFloat = hasAnyPreviewImage ? (hasNeighbors ? 676 : 384) : 340
                let podHeight: CGFloat = hasAnyPreviewImage ? 268 : 94

                ZStack(alignment: .bottomLeading) {
                    // 1. Composed Playhead-Anchored Preview Pod (frames + target time + delta + chapter + pointer stem)
                    if let target = activeTarget, let targetFraction {
                        let anchor = FilmstripAnchorGeometry.compute(
                            fraction: targetFraction,
                            trackWidth: trackWidth,
                            podWidth: podWidth
                        )

                        VStack(spacing: 0) {
                            anchoredPreviewPod(
                                target: target,
                                hasNeighbors: hasNeighbors,
                                podWidth: podWidth
                            )
                            .accessibilityIdentifier("player.scrub.pod")

                            // Crisp vertical amber pointer stem anchoring the pod directly onto the target playhead!
                            ZStack(alignment: .top) {
                                Rectangle()
                                    .fill(
                                        LinearGradient(
                                            colors: [Color.amber, Color.amber.opacity(0.65)],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        )
                                    )
                                    .frame(width: 3, height: 22)
                                Circle()
                                    .fill(Color.amber)
                                    .frame(width: 9, height: 9)
                                    .offset(y: -4)
                            }
                            .offset(x: anchor.stemOffsetFromPodCenter)
                        }
                        .frame(width: podWidth)
                        .position(
                            x: anchor.podCenterX,
                            y: (podHeight / 2) + 8
                        )
                        .animation(.easeOut(duration: 0.10), value: anchor.podCenterX)
                    }

                    // 2. Precision Multi-Layer Scrubber Track (confirmed white vs target amber unmistakably distinct)
                    let trackHeight: CGFloat = isPreviewing ? 12 : 9
                    ZStack(alignment: .leading) {
                        // Base unbuffered rail
                        Capsule()
                            .fill(Color.white.opacity(0.24))
                            .frame(height: trackHeight)

                        // Buffered / verified ahead region (sea-teal)
                        Capsule()
                            .fill(Color.sea.opacity(0.62))
                            .frame(width: trackWidth * bufferFraction, height: trackHeight)

                        // Confirmed played progress (pure crisp ivory)
                        Capsule()
                            .fill(Color.linen)
                            .frame(width: trackWidth * confirmedFraction, height: trackHeight)

                        // Span bridge between actual confirmed time and preview target (warm translucent amber)
                        if let targetFraction {
                            let startX = trackWidth * min(confirmedFraction, targetFraction)
                            let spanWidth = max(4, trackWidth * abs(targetFraction - confirmedFraction))
                            Capsule()
                                .fill(Color.amber.opacity(0.55))
                                .frame(width: spanWidth, height: trackHeight)
                                .offset(x: startX)
                        }

                        // Subtle chapter ticks along the track
                        if m.video.chapters.count > 1 {
                            ForEach(m.video.chapters.indices, id: \.self) { index in
                                let startSec = Double(m.video.chapters[index].startPositionTicks ?? 0) / 1e7
                                if startSec > 5 && startSec < length - 5 {
                                    let x = trackWidth * min(1, max(0, startSec / length))
                                    Rectangle()
                                        .fill(Color.black.opacity(0.58))
                                        .frame(width: 2.5, height: trackHeight)
                                        .position(x: x, y: 16)
                                }
                            }
                        }

                        // Actual Confirmed Playhead Marker (crisp pure-white vertical pill — stays live while previewing!)
                        Capsule()
                            .fill(Color.white)
                            .frame(width: isPreviewing ? 5 : 4, height: isPreviewing ? 24 : 18)
                            .shadow(color: .black.opacity(0.75), radius: 5)
                            .position(x: trackWidth * confirmedFraction, y: 16)

                        // Target Preview Playhead Orb (glowing amber, aligned vertically with the pod stem!)
                        if let targetFraction {
                            Circle()
                                .fill(Color.amber)
                                .frame(width: 24, height: 24)
                                .overlay(Circle().strokeBorder(Color.theatre, lineWidth: 3))
                                .shadow(color: Color.amber.opacity(0.75), radius: 12)
                                .position(x: trackWidth * targetFraction, y: 16)
                        }
                    }
                    .frame(height: 32)
                }
            }
            .frame(height: isPreviewing ? (hasAnyPreviewImage ? 330 : 156) : 32)
            .animation(.easeOut(duration: 0.16), value: isPreviewing)

            // Bottom timestamp row: Actual Confirmed time (white) clearly distinct from Target preview (amber above)
            HStack(alignment: .center) {
                HStack(spacing: 10) {
                    if isPreviewing {
                        Circle()
                            .fill(Color.white)
                            .frame(width: 8, height: 8)
                    }
                    Text(stamp(m.confirmed))
                        .font(.system(size: 25, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.linen)
                        .accessibilityIdentifier("player.confirmed.time")
                    if isPreviewing {
                        Text(m.player.isPaused ? "Paused" : "Playing")
                            .font(.system(size: 19, weight: .medium))
                            .foregroundStyle(Color.linen.opacity(0.62))
                    }
                }

                Spacer()

                contextualCue

                Spacer()

                Text(m.length > 0 ? "−" + stamp(confirmedRemaining) : "–:––")
                    .font(.system(size: 25, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Color.linen.opacity(0.76))
            }
        }
        .padding(.horizontal, 84)
        .padding(.bottom, 54)
        .padding(.top, 20)
        .onChange(of: m.ghost) { _, value in
            if let value {
                committingTarget = value
            } else if !m.committing {
                committingTarget = nil
            }
        }
        .onChange(of: m.committing) { _, busy in
            if !busy && m.ghost == nil {
                committingTarget = nil
            }
        }
        .onChange(of: activeTarget, initial: true) { _, target in
            updateFilmstrip(for: target)
        }
        .onChange(of: m.closing) { _, closing in
            if closing {
                Task { await Artwork.shared.clearTrickplay() }
            }
        }
        .onDisappear {
            committingTarget = nil
            filmstrip.reset()
            if m.closing {
                Task { await Artwork.shared.clearTrickplay() }
            }
        }
    }

    // MARK: - Composed Anchored Filmstrip Preview Pod

    private func anchoredPreviewPod(target: Double, hasNeighbors: Bool, podWidth: CGFloat) -> some View {
        let centerImage = filmstrip.centerFrame ?? m.preview
        let delta = target - m.confirmed
        let chapterName = m.chapter(at: target)?.name
        let isBusyTarget = (m.checkingTarget != nil) || (m.committing && m.ghost == nil)

        return VStack(spacing: 12) {
            if let centerImage {
                HStack(alignment: .center, spacing: 12) {
                    if hasNeighbors {
                        neighborThumb(filmstrip.previousFrame)
                    }

                    Image(uiImage: centerImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 344, height: 194)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color.amber, lineWidth: 2.5)
                        )

                    if hasNeighbors {
                        neighborThumb(filmstrip.nextFrame)
                    }
                }
            }

            // Target time, relative offset, and chapter unified inside the pod right under the frame
            HStack(spacing: 12) {
                if isBusyTarget {
                    ProgressView()
                        .scaleEffect(0.7)
                        .tint(Color.amber)
                }

                Text(stamp(target))
                    .font(.system(size: 27, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(Color.linen)
                    .accessibilityIdentifier("player.scrub.time")

                if abs(delta) >= 1 {
                    let sign = delta >= 0 ? "+" : "−"
                    Text("\(sign)\(stamp(abs(delta)))")
                        .font(.system(size: 20, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.theatre)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                        .background(Color.amber, in: Capsule())
                }

                if let chapterName, !chapterName.isEmpty {
                    Text(chapterName)
                        .font(.system(size: 21, weight: .medium))
                        .foregroundStyle(Color.linen.opacity(0.82))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 14)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(width: podWidth)
        .background(
            TheatreTheme.obsidian.opacity(0.92),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.amber.opacity(0.55), lineWidth: 1.5)
        )
        .shadow(color: .black.opacity(0.78), radius: 28, y: 12)
    }

    @ViewBuilder
    private func neighborThumb(_ image: UIImage?) -> some View {
        if let image {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 144, height: 81)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .opacity(0.54)
        } else {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(0.05))
                .frame(width: 144, height: 81)
        }
    }

    @ViewBuilder
    private var contextualCue: some View {
        if m.checkingTarget != nil {
            Text("Checking server availability  ·  Back to cancel")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(Color.amber)
        } else if m.ghost != nil {
            Text((m.growing ? "Saving  ·  " : "") + "Select to jump  ·  Back to cancel")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(Color.amber)
        } else if m.committing && committingTarget != nil {
            Text("Jumping to target…")
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(Color.amber.opacity(0.86))
        } else if m.player.isPaused {
            Text("▶  Resume     ·     ←  10s  →     ·     ↓  Info, Audio & Subtitles")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(Color.linen.opacity(0.78))
        } else {
            Text("↓  Info, Audio & Subtitles")
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(Color.linen.opacity(0.56))
        }
    }

    private func statusPill(_ text: String, foreground: Color, background: Color) -> some View {
        Text(text)
            .font(.system(size: 20, weight: .bold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(background, in: Capsule())
    }

    private func updateFilmstrip(for target: Double?) {
        guard let target else {
            filmstrip.reset()
            return
        }
        guard let meta = m.video.preview,
              let width = meta.width, let height = meta.height,
              let tw = meta.tileWidth, let th = meta.tileHeight,
              let interval = meta.interval, let count = meta.thumbnailCount
        else { return }

        let server = m.jelly.profile.server
        let profile = m.jelly.profile
        let filmID = m.video.film.id
        let sourceID = m.sourceID
        let maxW = min(width * tw, 4096)

        filmstrip.update(
            targetSeconds: target,
            filmID: filmID,
            sourceID: sourceID,
            width: width,
            height: height,
            tileWidth: tw,
            tileHeight: th,
            intervalMs: interval,
            thumbnailCount: count
        ) { tileIndex in
            let url = server.appending(path: "Videos/\(filmID)/Trickplay/\(width)/\(tileIndex).jpg")
                .appending(queryItems: [.init(name: "mediaSourceId", value: sourceID)])
            return await Artwork.shared.fetch(url, profile: profile, maxWidth: maxW)?.cgImage
        }
    }
}
