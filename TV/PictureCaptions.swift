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
        for frame in CaptionLayout.rects(images,video:video,in:bounds.size,above:controls ? max(0,bounds.height-708) : 0) {
            let layer = UIImageView(image:UIImage(cgImage:frame.picture))
            layer.frame = frame.bounds
            addSubview(layer)
        }
    }
}
