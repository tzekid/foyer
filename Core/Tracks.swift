import Foundation

/// Server stream numbers include separate files. The decoder has its own numbering.
struct Tracks: Sendable {
    struct Sidecar: Sendable {
        let url: URL
        let track: Track
        let format: String
    }

    private let embedded: [Int:Track]
    let files: [Sidecar]
    let externalBase: Int
    let video: Track?

    init(_ source: FilmSource, externalBase: Int) {
        self.externalBase = externalBase
        let streams = (source.media.MediaStreams ?? []).filter { ($0.Index ?? -1) >= 0 }
            .sorted { ($0.Index ?? 0) < ($1.Index ?? 0) }
        let external = Set(streams.compactMap { $0.IsExternal == true ? $0.Index : nil })
        var local: [Int:Track] = [:]
        for track in streams where track.IsExternal != true {
            guard let index = track.Index, !external.contains(index) else { continue }
            let decoder = index - external.lazy.filter { $0 < index }.count
            if decoder >= 0 && decoder < externalBase { local[decoder] = track }
        }
        embedded = local
        video = streams.first { $0.Type == "Video" && $0.IsExternal != true }
        files = streams.compactMap { track in
            guard track.Type == "Subtitle", track.IsExternal == true, let index = track.Index else { return nil }
            let format: String
            switch track.Codec?.lowercased() {
            case "ass", "ssa": format = "ass"
            case "webvtt", "vtt": format = "vtt"
            case "hdmv_pgs_subtitle", "pgssub", "pgs", "sup": format = "sup"
            case "srt", "subrip": format = "srt"
            default:
                guard track.IsTextSubtitleStream == true else { return nil }
                format = "srt"
            }
            if source.url.isFileURL {
                let url = source.url.deletingLastPathComponent().appendingPathComponent("track-\(index).\(format)")
                guard FileManager.default.fileExists(atPath:url.path) else { return nil }
                return Sidecar(url:url,track:track,format:format)
            }
            let path = "Videos/\(source.edition.item)/\(source.edition.source)/Subtitles/\(index)/Stream.\(format)"
            guard let url = try? source.server.endpoint(path,query:[:]) else { return nil }
            return Sidecar(url:url,track:track,format:format)
        }
    }

    func decoderIndex(_ server: Int?, kind: String) -> Int? {
        guard let server, server >= 0 else { return nil }
        if kind == "Subtitle", let i = files.firstIndex(where: { $0.track.Index == server }) { return externalBase+i }
        return embedded.first { $0.value.Index == server && $0.value.Type == kind }?.key
    }

    func track(_ index: Int?, kind: String) -> Track? {
        guard let index, index >= 0 else { return nil }
        if index >= externalBase {
            guard kind == "Subtitle", files.indices.contains(index - externalBase) else { return nil }
            return files[index-externalBase].track
        }
        guard let result = embedded[index], result.Type == kind else { return nil }
        return result
    }
}

extension Track {
    var label: String? {
        let language = Language.flatMap { value in
            value == "und" ? nil : (Locale.current.localizedString(forLanguageCode:value) ?? value.uppercased())
        }
        let kind = [IsForced == true ? "Forced" : nil,
                    IsHearingImpaired == true ? "SDH" : nil,
                    IsCommentary == true ? "Commentary" : nil].compactMap { $0 }
        guard let language else { return DisplayTitle }
        return ([language]+kind).joined(separator:" · ")
    }
}
