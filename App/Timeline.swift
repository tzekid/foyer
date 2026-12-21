import SwiftUI
import JellyfinAPI

extension ScreenModel {
    var skipTo: Double? {
        for s in video.segments where s.type == .intro || s.type == .recap || s.type == .outro {
            guard let a = s.startTicks, let b = s.endTicks else { continue }
            if confirmed >= Double(a) / 1e7 && confirmed < Double(b) / 1e7 - 1 { return Double(b) / 1e7 }
        }
        return nil
    }

    func thumbnail(at t: Double) {
        guard
            let meta = video.preview, let width = meta.width, let height = meta.height, let tw = meta.tileWidth,
            let th = meta.tileHeight,
            let interval = meta.interval,
            let count = meta.thumbnailCount,
            width > 0, width < 8192, height > 0, height < 8192, tw > 0, tw < 500, th > 0, th < 500, interval > 0,
            count > 0 else { return }
        let frame = min(count - 1, Int(t * 1000) / interval)
        if frame == imageKey { return }
        imageKey = frame
        thumbnailTask?.cancel()
        thumbnailTask = Task {
            try? await Task.sleep(for: .milliseconds(85))
            guard !Task.isCancelled else { return }
            let tile = frame / (tw * th), slot = frame % (tw * th)
            let u = jelly.profile.server.appending(path: "Videos/\(video.film.id)/Trickplay/\(width)/\(tile).jpg")
                .appending(queryItems: [.init(
                    name: "mediaSourceId",
                    value: sourceID
                )])
            guard
                let image = await Artwork.shared.fetch(u, profile: jelly.profile, maxWidth: min(width * tw, 4096))?.cgImage,
                !Task.isCancelled else { return }
            let k = CGFloat(image.width) / CGFloat(width * tw)
            let rect = CGRect(
                x: CGFloat(slot % tw * width) * k,
                y: CGFloat(slot / tw * height) * k,
                width: CGFloat(width) * k,
                height: CGFloat(height) * k
            )
            if let cropped = image.cropping(to: rect) { preview = UIImage(cgImage: cropped) }
        }
    }
}

struct Timeline: View {
    let m: ScreenModel
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if
                let img = m
                    .preview {
                Image(uiImage: img).resizable().scaledToFit().frame(width: 324, height: 202)
                    .clipShape(RoundedRectangle(cornerRadius: 12)) }
            Text(m.video.film.title).font(.system(size: 47, weight: .semibold, design: .serif))
            if let subtitle = m.video.film.episode { Text(subtitle + "  ·  " + m.video.film.name) }
            if m.growing, let prefix = m.savedPrefix {
                Text("Saving   ·   " + prefix.formatted(.percent.precision(.fractionLength(1))) + " of file contiguous")
                    .font(.caption).foregroundStyle(Color.sea)
            }
            HStack {
                Text(stamp(m.confirmed)).monospacedDigit()
                GeometryReader { g in
                    let length = max(m.length, 1)
                    let barWidth = g.size.width
                    let ahead = m.player.bufferStatus.bufferedDurationAhead.secondsValue
                    let buffer = Double(m.confirmed) + max(0, ahead)
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.31))
                        Capsule().fill(Color.sea.opacity(0.8)).frame(width: barWidth * min(1, max(0, buffer / length)))
                        Capsule().fill(.white).frame(width: barWidth * min(1, max(0, m.confirmed / length)))
                        if let target = m.ghost {
                            Circle().fill(Color.amber).frame(width: 26, height: 26).position(
                                x: barWidth * min(1, target / length),
                                y: 5
                            )
                        }
                    }
                }.frame(height: 10)
                Text(m.length > 0 ? stamp(m.length) : "–:––").monospacedDigit()
            }
            if let target = m.checkingTarget {
                Text("Checking " + stamp(target) + " on the server   •   Back to cancel").foregroundStyle(Color.amber)
            } else if let t = m.ghost {
                Text((m.growing ? "Saving · " : "") + "Preview " + stamp(t) +
                    "    •    Select to go there    •    Back to cancel").foregroundStyle(Color.amber)
            } else {
                Text((m.player.isPaused ? "▶  Play" : "Ⅱ  Pause") + "     ←  10s  →     ↓  Audio, subtitles and more")
                    .font(.system(
                        size: 27,
                        weight: .medium
                    ))
            }
        }.foregroundStyle(Color.linen).padding(88)
    }
}
