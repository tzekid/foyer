import Foundation

struct MediaSource: Decodable, Sendable {
    struct Stream: Decodable, Sendable {
        let Index: Int
        let `Type`: String
        let Language, Codec, DisplayTitle: String?
        let IsExternal: Bool?
    }
    let Id: String
    let Name, Container: String?
    let RunTimeTicks: Int64?
    let MediaStreams: [Stream]?
    let SupportsDirectPlay, RequiresOpening: Bool?
}

struct Stream: Sendable {
    let title: Title
    let file: MediaSource
    let session: String
    let url: URL

    var length: Double? {
        let seconds = (file.RunTimeTicks ?? 0) > 0 ? Double(file.RunTimeTicks ?? 0) / 10_000_000 : title.duration
        return seconds > 0 ? seconds : nil
    }
}

extension Library {
    private struct Options: Encodable {
        let UserId: String
        let EnableDirectPlay = true
        let EnableDirectStream = false
        let EnableTranscoding = false
        let MaxStreamingBitrate = 1_000_000_000
        let MediaSourceId: String?
    }
    private struct Available: Decodable {
        let MediaSources: [MediaSource]
        let PlaySessionId: String?
    }

    func stream(for title: Title, version: String? = nil) async throws -> Stream {
        guard title.playable else { throw Problem.unsupported }
        let query = Options(UserId: profile.userID, MediaSourceId: version)
        let answer: Available = try await api.request("Items/\(title.id)/PlaybackInfo",
            post: JSONEncoder().encode(query))
        guard let session = answer.PlaySessionId, !session.isEmpty,
              let file = answer.MediaSources.first(where: {
                  $0.SupportsDirectPlay == true && $0.RequiresOpening != true && !$0.Id.isEmpty &&
                  (version == nil || $0.Id == version)
              }) else { throw Problem.unsupported }
        let url = try api.endpoint("Videos/\(title.id)/stream", [
            "Static": "true", "MediaSourceId": file.Id, "PlaySessionId": session, "DeviceId": profile.device
        ])
        return Stream(title: title, file: file, session: session, url: url)
    }
}

struct Receipt: Codable, Sendable {
    let ItemId, MediaSourceId, PlaySessionId: String
    let PositionTicks: Int64
    let CanSeek, IsPaused: Bool
    let unknownRuntime: Bool
    let AudioStreamIndex, SubtitleStreamIndex: Int?

    init(_ stream: Stream, position: Double, seekable: Bool, paused: Bool,
         audio: Int?, subtitles: Int?) {
        unknownRuntime = stream.title.duration <= 0
        ItemId = stream.title.id
        MediaSourceId = stream.file.Id
        PlaySessionId = stream.session
        PositionTicks = Int64(max(0, min(position, 31_536_000)) * 10_000_000)
        CanSeek = seekable
        IsPaused = paused
        AudioStreamIndex = audio
        SubtitleStreamIndex = subtitles
    }
}

extension Library {
    func post(_ receipt: Receipt, as report: Report) async throws {
        let path: String
        switch report {
        case .none: return
        case .start: path = "Sessions/Playing"
        case .progress: path = "Sessions/Playing/Progress"
        case .stop: path = "Sessions/Playing/Stopped"
        }
        var body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(receipt)) as? [String: Any] ?? [:]
        body.removeValue(forKey: "unknownRuntime")
        body["PlayMethod"] = "DirectPlay"
        if receipt.unknownRuntime {
            // Jellyfin 12.3 marks durationless videos watched on the first position.
            // End tracking without automatic completion and save the actual position separately.
            body.removeValue(forKey: "PositionTicks")
            if report == .stop { body["Failed"] = true }
        }
        let payload = try JSONSerialization.data(withJSONObject: body)
        try await api.send(path, method: "POST", body: payload, timeout: 5)
        if receipt.unknownRuntime && report == .stop {
            struct Resume: Encodable {
                let PlaybackPositionTicks: Int64
                let LastPlayedDate: String
            }
            let data = Resume(PlaybackPositionTicks: receipt.PositionTicks, LastPlayedDate: Date.now.ISO8601Format())
            try await api.send("UserItems/\(receipt.ItemId)/UserData", ["UserId": profile.userID],
                               method: "POST", body: JSONEncoder().encode(data))
        }
    }
}

// One ordered writer per signed-in profile. The journal stores no address, token or title.
// A late acknowledgement can clear only the exact checkpoint it acknowledged.
@MainActor final class ViewingHistory {
    struct Checkpoint: Codable {
        let id: UUID
        let captured: Date
        let receipt: Receipt
    }
    private let library: Library
    private var tail: Task<Void, Never>?
    private var active = true
    private var tracking: String?
    private var pending: [String: Checkpoint]
    private var key: String { Self.key(library.profile) }
    private static func key(_ profile: Account) -> String {
        "view.\(profile.serverID).\(profile.userID)"
    }

    init(_ library: Library) {
        self.library = library
        pending = UserDefaults.standard.data(forKey: Self.key(library.profile)).flatMap {
            try? JSONDecoder().decode([String: Checkpoint].self, from: $0)
        } ?? [:]
    }

    private func persist() {
        if pending.isEmpty { UserDefaults.standard.removeObject(forKey: key) }
        else if let data = try? JSONEncoder().encode(pending) { UserDefaults.standard.set(data, forKey: key) }
    }

    var unconfirmedIDs: [String] {
        pending.values.filter { $0.receipt.CanSeek && $0.receipt.PositionTicks > 10_000_000 }.sorted { $0.captured > $1.captured }.map(\.receipt.ItemId)
    }

    // Server clocks, device clocks and a deliberate rewind cannot establish a winner.
    // Reconnection alone never writes a position to Jellyfin.
    func alternative(to title: Title) -> Double? {
        guard let entry = pending[title.id], entry.receipt.CanSeek, title.duration > 0 else { return nil }
        let seconds = Double(entry.receipt.PositionTicks) / 10_000_000
        guard seconds > 1, seconds < title.duration, abs(seconds - title.position) >= 1 else { return nil }
        return seconds
    }

    func begin(_ id: String) { tracking = id }

    func leave(_ id: String) {
        if tracking == id { tracking = nil }
    }

    func clear() {
        active = false
        tail?.cancel()
        pending.removeAll()
        persist()
    }

    func accepted(_ receipt: Receipt, report: Report) {
        guard active, report != .none else { return }
        let checkpoint = Checkpoint(id: UUID(), captured: .now, receipt: receipt)
        pending[receipt.ItemId] = checkpoint
        persist()
        let previous = tail
        tail = Task { [weak self] in
            await previous?.value
            guard let self, active, !Task.isCancelled else { return }
            do {
                try await library.post(receipt, as: report)
                if report == .stop { acknowledge(checkpoint) }
            } catch {
                // Keep the last confirmed sample until the server can be reached.
            }
        }
    }

    private func acknowledge(_ entry: Checkpoint) {
        let id = entry.receipt.ItemId
        guard active, pending[id]?.id == entry.id else { return }
        pending[id] = nil
        persist()
    }

    func flush() async { await tail?.value }

    func reconcile() async {
        await flush()
        for (id, checkpoint) in pending where tracking != id {
            guard active, !Task.isCancelled else { return }
            do {
                let current = try await library.title(id)
                guard active, tracking != id, pending[id]?.id == checkpoint.id else { continue }
                let local = Double(checkpoint.receipt.PositionTicks) / 10_000_000
                // An unseekable local position cannot become an actionable choice.
                if abs(current.position - local) < 1 || !checkpoint.receipt.CanSeek ||
                   current.duration <= 0 || local <= 1 || local >= current.duration {
                    acknowledge(checkpoint)
                }
            } catch Problem.missing { acknowledge(checkpoint) }
            catch Problem.access { continue } // A single restricted title need not block the rest.
            catch { return }
        }
    }
}
