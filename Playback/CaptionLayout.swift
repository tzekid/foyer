import AetherEngine
import CoreGraphics

/// A PGS or VobSub caption belongs to its source canvas. Keep the letterbox and
/// original line spacing, even when controls have to lift the entire group.
enum CaptionLayout {
    struct Placement {
        let picture: CGImage
        var bounds: CGRect
    }

    static func rects(_ images:[SubtitleImage],video:Track?,in size:CGSize,above:CGFloat) -> [Placement] {
        guard !images.isEmpty, size.width > 0, size.height > 0 else { return [] }
        let width = CGFloat(max(1,video?.Width ?? Int(size.width)))
        let height = CGFloat(max(1,video?.Height ?? Int(size.height)))
        let parts = video?.AspectRatio?.split(separator:":").compactMap { Double($0) } ?? []
        let aspect = parts.count == 2 && parts[0] > 0 && parts[1] > 0 ? parts[0]/parts[1] : width/height
        guard aspect.isFinite && aspect > 0 else { return [] }
        let w = min(size.width,size.height*aspect)
        let h = w/aspect
        let box = CGRect(origin:.zero,size:size)
        var lines: [Placement] = []
        var bottom: CGFloat = 0
        for image in images {
            let frame = image.position
            let canvas = image.canvasSize
            let high = canvas.width > 0 && canvas.height > 0 ? h * (width/height) * (canvas.height/canvas.width) : h
            let target = CGRect(x:(size.width-w)/2 + w*frame.minX,
                                y:size.height/2 + high*(frame.minY-0.5),
                                width:frame.width*w,height:frame.height*high)
            guard target.width.isFinite, target.height.isFinite, target.minX.isFinite,
                  target.minY.isFinite, target.intersects(box) else { continue }
            lines.append(Placement(picture:image.cgImage,bounds:target))
            bottom = max(bottom,target.maxY)
        }
        let move = max(0,bottom - (size.height-above))
        if move > 0 {
            let limit = max(0,(lines.map { $0.bounds.minY }.min() ?? 4)-4)
            for i in lines.indices { lines[i].bounds.origin.y -= min(limit,move) }
        }
        return lines
    }
}
