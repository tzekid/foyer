// Run from the project root using swift Tools/MakeAssets.swift
import AppKit

let root = URL(fileURLWithPath: "App/Assets.xcassets")
let brand = root.appending(path: "Foyer.brandassets")
let fm = FileManager.default
func write(_ whereTo: URL, _ payload: [String: Any] = [:]) throws {
    try fm.createDirectory(at: whereTo, withIntermediateDirectories: true)
    var d = payload
    d["info"] = ["version": 1, "author": "xcode"] as [String: Any]
    try JSONSerialization.data(withJSONObject: d, options: [.prettyPrinted, .sortedKeys])
        .write(to: whereTo.appending(path: "Contents.json"))
}

func paint(_ w: Int, _ h: Int, _ layer: String, _ url: URL) throws {
    let c = CGContext(
        data: nil,
        width: w,
        height: h,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: (layer == "Phone" ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue
    )!
    func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor { CGColor(
        red: r / 255,
        green: g / 255,
        blue: b / 255,
        alpha: 1
    ) }
    let shelf = layer == "Shelf" || layer == "Phone"
    let width = CGFloat(w), height = CGFloat(h)
    if layer == "Back" || shelf {
        let grad = CGGradient(
            colorsSpace: c.colorSpace,
            colors: [color(11, 28, 34), color(21, 66, 74), color(12, 33, 39)] as CFArray,
            locations: [0, 0.65, 1]
        )!
        c.drawLinearGradient(grad, start: CGPoint(x: 0, y: 0), end: CGPoint(x: width, y: height), options: [])
    }
    if layer == "Hills" || shelf {
        for j in 0 ..< 3 {
            c.setFillColor([color(24, 78, 79), color(17, 54, 60), color(8, 33, 42)][j])
            c.beginPath()
            c.move(to: .zero)
            for i in 0 ... 90 {
                let x = CGFloat(i) / 90
                let t = 0.35 + 0.08 * sin(x * 9.1 + CGFloat(j)) + 0.04 * cos(x * 23.4) - CGFloat(j) * 0.085
                c.addLine(to: CGPoint(x: x * width, y: t * height))
            }
            c.addLine(to: CGPoint(x: width, y: 0))
            c.closePath()
            c.fillPath()
        }
    }
    if layer == "Mark" || shelf {
        c.setStrokeColor(color(255, 235, 194))
        c.setFillColor(color(255, 207, 127))
        c.setLineWidth(height * 0.044)
        c.setLineCap(.round)
        let cx = width / 2
        for radius in [height * 0.227, height * 0.139] {
            c.beginPath()
            c.move(to: CGPoint(x: cx - radius, y: height * 0.265))
            c.addArc(center: CGPoint(x: cx, y: height * 0.538), radius: radius, startAngle: .pi, endAngle: 0, clockwise: true)
            c.addLine(to: CGPoint(x: cx + radius, y: height * 0.265))
            c.strokePath()
        }
        c.fillEllipse(in: CGRect(x: cx - 0.052 * height, y: height * 0.36, width: 0.104 * height, height: 0.104 * height))
    }
    let png = NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
    try png.write(to: url)
}

try write(root)
try write(brand)
var assets = [[String: String]]()
for (label, w, h) in [("Small", 400, 240), ("Large", 1280, 768), ("Shelf", 1920, 720), ("Wide", 2320, 720)] {
    let icon = h != 720
    let name = label + (icon ? ".imagestack" : ".imageset")
    let folder = brand.appending(path: name)
    assets.append([
        "filename": name,
        "idiom": "tv",
        "size": "\(w)x\(h)",
        "role": icon ? "primary-app-icon" : label == "Wide" ? "top-shelf-image-wide" : "top-shelf-image"
    ])
    let layers = icon ? ["Mark", "Hills", "Back"] : ["Shelf"]
    if icon { try write(folder, ["layers": layers.map { ["filename": $0 + ".imagestacklayer"] }]) }
    for layer in layers {
        let d = icon ? folder.appending(path: layer + ".imagestacklayer") : folder
        try write(d)
        let target = icon ? d.appending(path: "Contents.imageset") : d
        let scales = w == 1280 ? [1] : [1, 2]
        try write(target, ["images": scales.map { ["idiom": "tv", "filename": "\($0).png", "scale": "\($0)x"] }])
        for scale in scales { try paint(w * scale, h * scale, layer, target.appending(path: "\(scale).png")) }
    }
}

try write(brand, ["assets": assets])

let remote = URL(fileURLWithPath:"Companion/Assets.xcassets")
let icon = remote.appending(path:"RemoteIcon.appiconset")
try write(remote)
try write(icon, ["images":[["filename":"Remote.png","idiom":"universal","platform":"ios","size":"1024x1024"]]])
try paint(1024,1024,"Phone",icon.appending(path:"Remote.png"))
