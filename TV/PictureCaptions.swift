import UIKit
import AetherEngine

extension Projection {
    func drawCaptions(text: Captions, graphics: PictureCaptions, controls: Bool) {
        let frame = subtitles()
        text.text = frame.text
        graphics.display(frame.images,video:videoTrack,controls:controls)
    }
}

/// PGS and VobSub carry pictures, often on a slightly taller canvas than the video.
/// Keep their intended placement even for a cropped or anamorphic source.
final class PictureCaptions: Plane {
    private var samples: [SubtitleImage] = []
    private var controls = false

    func display(_ images: [SubtitleImage], video:Track?, controls:Bool) {
        if self.controls == controls, images.count == samples.count,
           zip(images,samples).allSatisfy({ a,b in a.cgImage === b.cgImage && a.position == b.position &&
                                            a.canvasSize == b.canvasSize }) { return }
        self.controls = controls
        samples = images
        subviews.forEach { $0.removeFromSuperview() }
        guard !images.isEmpty, bounds.width > 0 else { return }
        let width = CGFloat(max(1,video?.Width ?? Int(bounds.width)))
        let height = CGFloat(max(1,video?.Height ?? Int(bounds.height)))
        let parts = video?.AspectRatio?.split(separator:":").compactMap { Double($0) } ?? []
        let aspect = parts.count == 2 && parts[0] > 0 && parts[1] > 0 ? parts[0]/parts[1] : width/height
        let w = min(bounds.width,bounds.height * aspect)
        let h = w/aspect
        var bottom: CGFloat = 0
        for image in images {
            let frame = image.position
            let canvas = image.canvasSize
            let high = canvas.width > 0 && canvas.height > 0 ? h * (width/height) * (canvas.height/canvas.width) : h
            let target = CGRect(x:(bounds.width-w)/2 + w*frame.minX,
                                y:bounds.midY + high*(frame.minY-0.5),
                                width:frame.width*w,height:frame.height*high)
            guard target.width.isFinite, target.height.isFinite, target.minX.isFinite,
                  target.minY.isFinite, target.intersects(bounds) else { continue }
            let layer = UIImageView(image:UIImage(cgImage:image.cgImage))
            layer.frame = target
            addSubview(layer)
            bottom = max(bottom,target.maxY)
        }
        if controls && bottom > 708 {
            for layer in subviews { layer.frame.origin.y = max(4,layer.frame.minY-(bottom-708)) }
        }
    }
}
