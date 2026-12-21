import Foundation
import FoyerMarkers
import JellyfinAPI
import CryptoKit

/// Compares short mono windows off the UI thread, never via an audio output device.
actor MarkerScan {
    let jelly: Jelly
    private var running = false
    init(_ jelly: Jelly) { self.jelly = jelly }

    struct Endpoint: Sendable {
        let id: String
        let source: String
        let etag: String?
        let duration: Double
        var revision: String { source + "|" + (etag ?? "") + "|" + String(duration) }
    }

    private func endpoint(_ film: Film, version: String? = nil) async throws -> Endpoint {
        let dto = try await jelly.full(film.id)
        guard
            let source = dto.mediaSources?.first(where: { version == nil || $0.id == version }),
            let id = source.id else { throw Failure("This version is no longer available.") }
        let state = try await jelly.fileList.source(item: film.id, source: id)
        guard
            state.state == "complete",
            let ticks = state.duration_ticks else { throw Failure("Wait until both episodes are saved.") }
        let seconds = Double(ticks) / 1e7
        guard seconds > 80 && seconds < 86400 else { throw Failure("These episodes don’t have enough timing information.") }
        return Endpoint(id: film.id, source: id, etag: source.eTag, duration: seconds)
    }

    private func cache(_ endpoint: Endpoint, kind: String) -> URL {
        let key = kind == "result" ? endpoint.source : endpoint.revision
        let text = "v2|" + jelly.profile.id + "|" + endpoint.id + "|" + key + "|" + kind
        let id = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        return URL.cachesDirectory.appending(path: "episode-" + id)
    }

    func saved(_ id: String, source: MediaSourceInfo) -> [MediaSegmentDto] {
        let key = Endpoint(id: id, source: source.id ?? id, etag: source.eTag, duration: 0)
        guard
            let data = try? Data(contentsOf: cache(key, kind: "result")),
            let record = try? JSONDecoder().decode(Memo.self, from: data),
            record.validUntil > Date(), record.etag == source.eTag || record.etag == nil,
            source.runTimeTicks.map({ abs(Double($0) / 1e7 - record.seconds) < 2 }) ?? true else { return [] }
        return record.segments
    }

    struct Memo: Codable { let validUntil: Date
        let etag: String?
        let seconds: Double
        let segments: [MediaSegmentDto] }

    private func fingerprint(_ ep: Endpoint, kind: MarkerKind) async throws -> EpisodeFingerprint {
        let cached = cache(ep, kind: kind.rawValue)
        if
            let bytes = try? Data(contentsOf: cached),
            let print = try? JSONDecoder().decode(EpisodeFingerprint.self, from: bytes) { return print }
        let bounds = MarkerDetector.recommendedScanWindow(kind: kind, episodeDurationSeconds: ep.duration)
        let value = try await jelly.fileList.fingerprint(item: ep.id, source: ep.source, kind: kind)
        try Task.checkCancellation()
        guard
            value.kind == kind, abs(value.hopSeconds - 0.0512) < 0.00001,
            value.hashes.count == value.activeMask.count, (1 ... 11720).contains(value.frameCount),
            abs(value.windowStartSeconds - bounds.lowerBound) < 0.1,
            value.windowDurationSeconds <= bounds.upperBound - bounds.lowerBound + 0.1,
            abs(value.windowDurationSeconds - Double(value.frameCount) * value.hopSeconds) < 0.6
        else { throw Failure("Unexpected fingerprint for this version.") }
        try? JSONEncoder().encode(value).write(to: cached, options: .atomic)
        return value
    }

    func compare(_ item: Film, version: String? = nil) async throws -> Int {
        guard !running else { throw Failure("Another episode is being analyzed.") }
        running = true
        defer { running = false }
        guard let series = item.seriesID, let season = item.episode else { throw Failure("Open a series episode first.") }
        let episodes = try await jelly.episodes(series)
        guard
            let i = episodes.firstIndex(where: { $0.id == item.id }),
            let partner = [i + 1, i - 1]
                .first(where: {
                    episodes.indices.contains($0) && episodes[$0].episode?.split(separator: " ").first == season
                        .split(separator: " ")
                        .first }) else { throw Failure("Another episode in this season is needed.") }
        let other = episodes[partner]
        let a = try await endpoint(item, version: version), b = try await endpoint(other)
        var left = [MediaSegmentDto](), right = [MediaSegmentDto]()
        for kind in MarkerKind.allCases {
            try Task.checkCancellation()
            let x = try await fingerprint(a, kind: kind)
            let y = try await fingerprint(b, kind: kind)
            guard case .matched(let result) = MarkerDetector.match(kind: kind, fingerprintA: x, fingerprintB: y) else { continue }
            func marker(_ range: ClosedRange<Double>, ep: Endpoint) -> MediaSegmentDto? {
                guard range.lowerBound >= 0, range.upperBound <= ep.duration + 0.5 else { return nil }
                if kind == .credits && range.upperBound < ep.duration - 10 { return nil }
                var dto = MediaSegmentDto()
                dto.itemID = ep.id
                dto.type = kind == .intro ? .intro : .outro
                dto.startTicks = Int(range.lowerBound * 1e7)
                dto.endTicks = Int(min(ep.duration, range.upperBound) * 1e7)
                return dto
            }
            if let v = marker(result.episodeARange, ep: a) { left.append(v) }
            if let v = marker(result.episodeBRange, ep: b) { right.append(v) }
        }
        for (ep, items) in [(a, left), (b, right)] {
            let key = ep
            let record = Memo(
                validUntil: Date().addingTimeInterval(30 * 86400),
                etag: ep.etag,
                seconds: ep.duration,
                segments: items
            )
            try JSONEncoder().encode(record).write(to: cache(key, kind: "result"), options: .atomic)
        }
        return left.count
    }
}
