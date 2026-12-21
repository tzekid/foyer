import Foundation
import JellyfinAPI

enum Quality: String, CaseIterable, Identifiable, Sendable {
    case original = "Original"
    case automatic = "Automatic"
    case lean = "Original video · one audio track"
    case high = "20 Mbps"
    case medium = "8 Mbps"
    case low = "4 Mbps"
    case travel = "1.5 Mbps"

    var id: String { rawValue }
    var budget: Int? {
        switch self {
        case .high: 20_000_000
        case .medium: 8_000_000
        case .low: 4_000_000
        case .travel: 1_500_000
        default: nil
        }
    }

    static func saved(_ account: Account) -> Self {
        Self(rawValue: UserDefaults.standard.string(forKey: "quality." + account.id) ?? "") ?? .original
    }

}

struct Delivery: Sendable {
    enum Mode: String, Sendable {
        case original = "Direct Play"
        case remux = "Remux"
        case transcode = "Transcode"
    }

    var preference = Quality.original
    var mode = Mode.original
    var measured: Int?
    var cap: Int?
    var audioIndex: Int?
    var hls: Bool { mode != .original }
    var method: PlayMethod {
        switch mode {
        case .original: .directPlay
        case .remux: .directStream
        case .transcode: .transcode
        }
    }
    static func sourceRate(_ source: MediaSourceInfo) -> Int? {
        if let rate = source.bitrate, rate > 0 { return rate }
        guard let bytes = source.size, let ticks = source.runTimeTicks, bytes > 0, ticks > 0 else { return nil }
        let rate = Double(bytes) * 80_000_000 / Double(ticks)
        return rate > 0 && rate < 10_000_000_000 ? Int(rate) : nil
    }

    static func choose(_ quality: Quality, source: MediaSourceInfo, audio: Int?, measured: Int?, ceiling: Int?) -> Delivery {
        let streams = source.mediaStreams ?? []
        let tracks = streams.filter { $0.type == .audio && $0.isExternal != true }
        let preferred = audio ?? source.defaultAudioStreamIndex
        let track = tracks.first { $0.index == preferred } ?? tracks.first { $0.isDefault == true } ?? tracks.first
        let video = streams.first { $0.type == .video }
        let gross = sourceRate(source) ?? 0
        let unused = tracks.filter { $0.index != track?.index }.reduce(0) { $0 + max($1.bitRate ?? 0, 0) }
        let canCopy = ["h264", "hevc"].contains(video?.codec?.lowercased() ?? "")
            && ["aac", "ac3", "eac3", "mp3"].contains(track?.codec?.lowercased() ?? "")
        // Use the entire file estimate first. Only subtract tracks represented in
        // Jellyfin's rate when an independent video estimate also fits.
        let retained = max(gross - unused, (video?.bitRate ?? 0) + (track?.bitRate ?? 0))
        var plan = Delivery(preference: quality, measured: measured, audioIndex: track?.index)
        if quality == .original || (quality == .automatic && gross == 0) { return plan }
        if quality == .lean {
            if tracks.count > 1 && canCopy { plan.mode = .remux }
            return plan
        }
        let available = quality == .automatic ? (ceiling ?? measured.map { max(750_000, Int(Double($0) * 0.72)) }) : quality.budget
        guard let available else { return plan }
        plan.cap = available
        if gross > 0 && gross <= available { return plan }
        if gross > 0 && canCopy && unused > 0 && retained > 0 && retained <= available {
            plan.mode = .remux
        } else {
            plan.mode = .transcode
        }
        return plan
    }
}

extension Jelly {
    func measureLink() async throws -> Int {
        let clock = ContinuousClock()
        if let sample = linkSample, sample.when.duration(to:clock.now) < .seconds(300) { return sample.rate }
        _ = try await client.data(for: Paths.getBitrateTestBytes(size: 32_768))
        let start = clock.now
        let bytes = try await client.data(for: Paths.getBitrateTestBytes(size: 1_048_576)).value.count
        let elapsed = max(0.001, start.duration(to: clock.now).secondsValue)
        guard bytes == 1_048_576 else { throw Failure("The server did not return the network sample.") }
        let speed = Int(Double(bytes) * 8 / elapsed)
        linkSample = (clock.now, speed)
        return speed
    }

    /// Jellyfin returns an authenticated variant URL inside its master playlist.
    /// Keep its access token out of the media URL. mpv uses the existing header.
    private func cleanHLS(_ raw: String, base: URL, item: String, session: String) throws -> URL {
        let home = profile.server
        let denied = Failure("The server returned an unexpected streaming address.")
        guard let resolved = URL(string: raw, relativeTo: base)?.absoluteURL,
              resolved.scheme == home.scheme, resolved.host == home.host, resolved.port == home.port,
              resolved.user == nil, resolved.password == nil, resolved.fragment == nil,
              var c = URLComponents(url: resolved, resolvingAgainstBaseURL: true) else { throw denied }
        let parts = resolved.path.split(separator: "/").map { $0.lowercased() }
        guard parts.count >= 3, parts[parts.count-3] == "videos",
              parts[parts.count-2].replacingOccurrences(of: "-", with: "") == item.lowercased().replacingOccurrences(of: "-", with: ""),
              ["master.m3u8", "main.m3u8"].contains(parts.last!),
              Array(parts.dropLast(3)) == home.path.split(separator: "/").map({ $0.lowercased() }) else { throw denied }
        c.queryItems = (c.queryItems ?? []).filter {
            !["api_key", "apikey", "token", "access_token", "subtitlestreamindex", "subtitlemethod"].contains($0.name.lowercased())
        }
        guard let url = c.url, !url.absoluteString.contains(profile.token),
              c.queryItems?.first(where: { $0.name.lowercased() == "playsessionid" })?.value == session else { throw denied }
        return url
    }

    func negotiate(_ original: Viewing, quality: Quality, audio: Int? = nil, ceiling: Int? = nil, accurateSeek: Bool = false) async throws -> Viewing {
        var result = original
        var measured: Int?
        if ceiling != nil { linkSample = nil }
        if quality == .automatic && ceiling == nil && Delivery.sourceRate(original.source) != nil {
            measured = try? await measureLink()
            try Task.checkCancellation()
        }
        var plan = Delivery.choose(quality, source: original.source, audio: audio, measured: measured, ceiling: ceiling)
        // A server can generate a nominal four-second playlist for a file with
        // much longer GOPs. Keep fixed-rate limits when the copy cannot seek.
        if plan.mode == .remux && accurateSeek {
            plan.mode = quality == .lean ? .original : .transcode
        }
        result.delivery = plan
        guard plan.hls else { return result }
        let item = original.film.id
        guard let sourceID = original.source.id, original.source.isInfiniteStream != true else {
            throw Failure("This version can only play at original quality.")
        }
        if profile.hasFileList, original.source.path?.contains("/filelist/stream/") == true {
            let status = try await fileList.source(item: item, source: sourceID)
            if status.state != "complete" { result.delivery = Delivery(); return result }
        }
        let maxRate = plan.cap ?? 1_000_000_000
        let transcode = TranscodingProfile(protocol: .hls, audioCodec: "aac,ac3,eac3,mp3", container: "ts",
                                           context: .streaming, maxAudioChannels: "6", minSegments: 1,
                                           segmentLength: 4, type: .video, videoCodec: plan.mode == .remux ? "h264,hevc" : "h264")
        var request = PlaybackInfoDto()
        request.userID = profile.user
        request.mediaSourceID = sourceID
        request.enableDirectPlay = false
        request.enableDirectStream = true
        request.enableTranscoding = true
        request.allowVideoStreamCopy = plan.mode == .remux
        request.allowAudioStreamCopy = true
        request.audioStreamIndex = plan.audioIndex
        request.subtitleStreamIndex = -1
        request.maxStreamingBitrate = maxRate
        request.deviceProfile = DeviceProfile(
            directPlayProfiles: [.init(audioCodec: "ac3,aac,eac3,mp3", container: "mkv,mp4,avi", type: .video, videoCodec: "h264,hevc")],
            maxStaticBitrate: maxRate, maxStreamingBitrate: maxRate, name: "Foyer",
            subtitleProfiles: ["subrip", "srt", "ass", "ssa", "vtt"].map { SubtitleProfile(format: $0, method: .external) },
            transcodingProfiles: [transcode])
        let response = try await client.send(Paths.getPostedPlaybackInfo(itemID: item, request)).value
        guard let session = response.playSessionID, let negotiated = response.mediaSources?.first(where: { $0.id == sourceID }),
              let link = negotiated.transcodingURL, negotiated.isSupportsTranscoding == true else {
            throw Failure("The selected quality is unavailable on this server. Choose Original.")
        }
        var accepted = false
        defer { if !accepted { Task { await self.releaseEncoder(session) } } }
        let root = profile.server.appendingPathComponent("", isDirectory: true)
        let master = try cleanHLS(link, base: root, item: item, session: session)
        var r = URLRequest(url: master, timeoutInterval: 12)
        r.setValue(profile.auth, forHTTPHeaderField: "Authorization")
        let http = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
        defer { http.finishTasksAndInvalidate() }
        let (data, reply) = try await http.data(for: r)
        guard (reply as? HTTPURLResponse)?.statusCode == 200, data.count < 65536,
              let text = String(data: data, encoding: .utf8), text.hasPrefix("#EXTM3U"),
              let line = text.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) }).first(where: { !$0.isEmpty && !$0.hasPrefix("#") }) else {
            throw Failure("The server didn’t provide a playable video rendition.")
        }
        let variant = try cleanHLS(String(line), base: master, item: item, session: session)
        guard var c = URLComponents(url: variant, resolvingAgainstBaseURL: false) else { throw Failure("Invalid media URL.") }
        if plan.mode == .remux {
            var parameters = c.queryItems ?? []
            parameters.removeAll { ["videocodec", "audiocodec"].contains($0.name.lowercased()) }
            parameters += [.init(name: "VideoCodec", value: "copy"), .init(name: "AudioCodec", value: "copy")]
            c.queryItems = parameters
        } else {
            var parameters = c.queryItems ?? []
            parameters.removeAll { $0.name.lowercased() == "allowvideostreamcopy" }
            parameters.append(.init(name: "AllowVideoStreamCopy", value: "false"))
            c.queryItems = parameters
        }
        guard let chosen = c.url else { throw Failure("Invalid media parameters.") }
        result.url = chosen
        try Task.checkCancellation()
        accepted = true
        result.session = session
        return result
    }

    func releaseEncoder(_ session: String) async {
        guard !session.isEmpty else { return }
        let url = profile.server.appending(path: "Videos/ActiveEncodings").appending(queryItems: [
            .init(name: "DeviceId", value: profile.device), .init(name: "PlaySessionId", value: session)])
        var request = URLRequest(url: url, timeoutInterval: 6)
        request.httpMethod = "DELETE"
        request.setValue(profile.auth, forHTTPHeaderField: "Authorization")
        let http = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
        defer { http.finishTasksAndInvalidate() }
        _ = try? await http.data(for: request)
    }
}
