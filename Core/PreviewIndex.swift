import Foundation

/// A sheet belongs to one media source. Other cuts of the same movie can
/// have different timings. Optional preview data must never block Play.
struct PreviewIndex: Codable, Sendable {
    struct Grid: Codable, Sendable {
        let Width, Height, TileWidth, TileHeight, ThumbnailCount, Interval: Int

        var usable: Bool {
            (1...2048).contains(Width) && (1...2048).contains(Height) &&
            (1...64).contains(TileWidth) && (1...64).contains(TileHeight) &&
            Width * TileWidth * Height * TileHeight <= 16_777_216 &&
            (1...10_000_000).contains(ThumbnailCount) && (1...3_600_000).contains(Interval)
        }

        func location(_ ticks: Int64) -> (sheet:Int, column:Int, row:Int) {
            let frame = min(ThumbnailCount-1, Int(max(0,ticks) / 10_000) / Interval)
            return (frame / (TileWidth * TileHeight),frame % TileWidth,frame / TileWidth % TileHeight)
        }
    }

    private let sources: [String:[String:Grid]]

    init(from decoder: Decoder) throws {
        sources = (try? [String:[String:Grid]](from:decoder)) ?? [:]
    }

    func encode(to encoder: Encoder) throws { try sources.encode(to:encoder) }

    func grid(for id: String) -> Grid? {
        guard id.isServiceID, let options = sources[id] else { return nil }
        return options.values.filter(\.usable).min { abs($0.Width - 320) < abs($1.Width - 320) }
    }
}
