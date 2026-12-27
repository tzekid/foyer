import Foundation

struct Cut: Identifiable, Sendable {
    let id: String
    let name: String
    let details: String
    var description: String { details.isEmpty ? name : "\(name) · \(details)" }
}

extension Library {
    /// A remote request selects a Jellyfin item. A local version picker
    /// selects a specific file, whose ID must still match on arrival.
    func version(_ id: String, fromRemote: Bool = false) async throws -> Title {
        let detail = try await title(id)
        guard detail.play, let choice = detail.playbackMedia, choice.canStreamStatically,
              choice.Id == id || fromRemote else { throw Failure.unsupported }
        return detail
    }
}

struct ChapterPoint: Identifiable, Sendable {
    let id: Int
    let name: String
    let ticks: Int64
    let image: Artwork?
}

extension Title {
    var playbackMedia: Media? {
        guard let sources = MediaSources,
              let source = sources.first(where:{ $0.Id == id }) ?? (sources.count == 1 ? sources.first : nil),
              source.Id?.isServiceID == true else { return nil }
        return source
    }

    var cuts: [Cut] {
        guard play, let sources = MediaSources, sources.count > 1 else { return [] }
        var seen = Set<String>()
        let choices = sources.enumerated().compactMap { index,source -> Cut? in
            guard let key = source.Id, key.isServiceID, source.canStreamStatically,
                  source.SupportsDirectPlay != false,
                  seen.insert(key).inserted else { return nil }
            let name = (source.Name ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
            let duration = source.RunTimeTicks.flatMap { $0 > 0 ? FilmTime.stamp($0) : nil }
            let width = source.MediaStreams?.first { $0.Type == "Video" }?.Width
            let quality = width.map { $0 >= 3600 ? "4K" : ($0 >= 1200 ? "HD" : "SD") }
            let details = [duration,quality,source.Container?.uppercased()].compactMap { $0 }.joined(separator:" · ")
            return Cut(id:key,name:name.isEmpty ? "Version \(index+1)" : name,details:details)
        }
        guard choices.count > 1, choices.contains(where:{ $0.id == id }) else { return [] }
        return choices
    }

    var chapterPoints: [ChapterPoint] {
        guard let chapters = Chapters, chapters.count > 1 else { return [] }
        var seen = Set<Int64>()
        let points = chapters.enumerated().compactMap { index,row -> ChapterPoint? in
            guard let t = row.StartPositionTicks, t >= 0, t < duration, seen.insert(t).inserted else { return nil }
            let name = (row.Name ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
            return ChapterPoint(id:index,name:name.isEmpty ? "Chapter \(index+1)" : name,ticks:t,
                                image:Artwork(id,"Chapter",row.ImageTag,index:index))
        }.sorted { $0.ticks < $1.ticks }
        return points.count > 1 ? points : []
    }
}

struct Skip: Equatable, Sendable {
    let name: String
    let start: Int64
    let end: Int64

    func available(at time:Int64, length:Int64) -> Bool {
        Decisions.canSkip(start:start,end:end,duration:length,time:time)
    }

    /// The server may have optional media segment providers. We also understand
    /// named chapters, but never invent the end or apply one cut to another.
    static func load(_ source:FilmSource, in library:Library) async -> [Self] {
        struct List: Decodable, Sendable {
            struct Segment: Decodable, Sendable {
                let ItemId: String?
                let StartTicks: Int64?
                let EndTicks: Int64?
                let `Type`: String?
            }
            let Items: [Segment]
        }
        let edition = source.edition
        guard edition.source == edition.item, edition.item.isServiceID else { return [] }
        let list: List? = try? await library.connection.get("MediaSegments/" + edition.item)
        guard !Task.isCancelled else { return [] }
        var marks: [Self] = []
        func add(_ name:String,_ start:Int64,_ end:Int64) {
            let mark = Self(name:name,start:start,end:end)
            guard mark.available(at:start,length:edition.duration),
                  !marks.contains(where:{ $0.start < end && start < $0.end }) else { return }
            marks.append(mark)
        }
        for item in (list?.Items ?? []).prefix(128) {
            guard item.ItemId == edition.item, let start = item.StartTicks, let end = item.EndTicks else { continue }
            switch item.Type {
            case "Intro": add("Skip intro",start,end)
            case "Recap": add("Skip recap",start,end)
            case "Preview": add("Skip preview",start,end)
            default: break
            }
        }
        let chapters = source.title.chapterPoints
        for (current,next) in zip(chapters,chapters.dropFirst()) {
            switch current.name.lowercased() {
            case "intro", "opening credits", "opening titles": add("Skip intro",current.ticks,next.ticks)
            case "recap", "previously on": add("Skip recap",current.ticks,next.ticks)
            default: break
            }
        }
        return marks
    }
}
