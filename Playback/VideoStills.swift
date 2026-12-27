import Foundation
import ImageIO

/// Keep one sheet for this player. Copy individual frames so a row of five
/// small previews never retains five whole sheets.
actor VideoStills {
    private let grid: PreviewIndex.Grid
    private let item: String
    private let source: String
    private let connection: Transport
    private var current: (number: Int, picture: CGImage)?
    private var failedSheet: Int?

    init?(_ title: Title, source: String, connection: Transport) {
        guard title.id.isServiceID, let grid = title.Trickplay?.grid(for: source) else { return nil }
        self.grid = grid
        self.item = title.id
        self.source = source
        self.connection = connection
    }

    #if os(iOS)
    func filmstrip(length:Int64) async -> [CGImage] {
        guard grid.ThumbnailCount >= 6, grid.Width <= 512,
              grid.Width * grid.Height * grid.TileHeight * grid.TileWidth <= 7_000_000 else { return [] }
        let times = (0..<6).map { Int64(Double(length) * ((Double($0)+0.5)/6)) }
        guard Set(times.map { grid.location($0).sheet }).count <= 2 else { return [] }
        var frames: [CGImage] = []
        for time in times {
            guard !Task.isCancelled, let cell = await image(at:time,browsing:true) else { return [] }
            frames.append(cell)
        }
        return frames
    }
    #endif

    func image(at ticks: Int64, browsing:Bool = false) async -> CGImage? {
        let position = grid.location(ticks)
        if current?.number != position.sheet {
            let path = "Videos/\(item)/Trickplay/\(grid.Width)/\(position.sheet).jpg"
            guard !Task.isCancelled, failedSheet != position.sheet else { return nil }
            guard let bytes = try? await connection.image(path, ["mediaSourceId":source],duringPlayback:!browsing),
                  !Task.isCancelled,
                  let picture = CGImageSourceCreateWithData(bytes as CFData,nil),
                  let dimensions = CGImageSourceCopyPropertiesAtIndex(picture,0,nil) as? [CFString:Any],
                  let width = dimensions[kCGImagePropertyPixelWidth] as? Int,
                  let height = dimensions[kCGImagePropertyPixelHeight] as? Int,
                  width <= grid.Width*grid.TileWidth, height <= grid.Height*grid.TileHeight,
                  let bitmap = CGImageSourceCreateImageAtIndex(picture,0,[kCGImageSourceShouldCacheImmediately:true] as CFDictionary),
                  !Task.isCancelled else {
                if !Task.isCancelled { failedSheet = position.sheet }
                return nil
            }
            current = (position.sheet,bitmap)
        }
        let w = grid.Width, h = grid.Height
        let box = CGRect(x:position.column*w,y:position.row*h,width:w,height:h)
        guard !Task.isCancelled, let image = current?.picture, image.width >= Int(box.maxX), image.height >= Int(box.maxY),
              let cell = image.cropping(to:box),
              let copy = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,
                  space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        copy.draw(cell,in:CGRect(x:0,y:0,width:w,height:h))
        return copy.makeImage()
    }
}
