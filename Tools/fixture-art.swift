// Original drawings for the isolated simulator library. There is no network access.
import Foundation
import CoreGraphics
import ImageIO

let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory:true)
guard root.lastPathComponent == "media", FileManager.default.fileExists(atPath:root.appending(path:"Offset (2023)/Offset (2023).strm").path) else {
    fatalError("Expected the disposable simulator library")
}
let schemes:[[UInt32]] = [
    [0x07192b,0x53818b,0xfa9149,0xffdb92],
    [0x211c42,0x785385,0xf38f89,0xffe6c6],
    [0x321427,0xa81b31,0xec6a27,0xffedb5],
    [0x15220f,0x507252,0xb6b27b,0xf8e7ae],
    [0x0b2533,0x246673,0x41bdb1,0xfae7ca],
    [0x100b23,0x35336a,0x428da8,0xffc475],
    [0x291e1a,0x965437,0xe49246,0xffedbd],
    [0x121643,0x4334b5,0xc3b7ea,0xffcc88]
]
let dirs=try FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil).sorted { $0.path < $1.path }
for (n,dir) in dirs.enumerated() {
    guard dir.lastPathComponent.hasSuffix(")") else { continue }
    let palette = schemes[n % schemes.count].map { x in
        CGColor(red:CGFloat(x>>16)/255, green:CGFloat((x>>8)&255)/255, blue:CGFloat(x&255)/255, alpha:1)
    }
    for (name,w,h) in [("backdrop",1280,720),("poster",500,750)] {
        let c=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,
                        space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        let g=CGGradient(colorsSpace:CGColorSpaceCreateDeviceRGB(),colors:[palette[1],palette[2],palette[0]] as CFArray,locations:[0,0.44,1])!
        let width=Double(w),height=Double(h)
        c.drawLinearGradient(g,start:.zero,end:CGPoint(x:0,y:h),options:[])
        let x=width*(w>h ? 0.66 + 0.04*Double(n%4) : 0.5)
        let y=height*(0.5 + 0.045*Double(n%5)), r=height*(0.14+Double(n%4)*0.024)
        c.setFillColor(palette[3])
        c.fillEllipse(in:CGRect(x:x-r,y:y-r,width:r*2,height:r*2))
        if n%2==1 {
            c.setFillColor(palette[0].copy(alpha:0.91)!)
            c.fillEllipse(in:CGRect(x:x-r*1.35,y:y-r*0.68,width:r*1.94,height:r*1.94))
        }
        for i in 0..<4 {
            c.setFillColor(palette[0].copy(alpha:i==3 ? 1:0.43)!)
            c.beginPath(); c.move(to:.zero)
            for k in 0...120 {
                let t=Double(k)/120, phase=Double(3*i+n)
                let freq = 5.0+Double(n%5)
                let wave=sin(t*freq+phase)*0.095 + cos(t*16.1+phase)*0.045
                let sharp=abs(sin(t*22.2 + 0.9*phase))*0.038
                let value=0.46-Double(i)*0.078+wave+(n%3 == 0 ? sharp:0)
                c.addLine(to:CGPoint(x:t*width,y:height*value))
            }
            c.addLine(to:CGPoint(x:width,y:0)); c.closePath(); c.fillPath()
        }
        for i in 0..<64 {
            let tx=width*Double((173*i+41*n)%157)/157
            let ty=height*(0.72+0.28*Double((i*i+17*n)%149)/149)
            c.setFillColor(palette[3].copy(alpha:0.44)!)
            c.fillEllipse(in:CGRect(x:tx,y:ty,width:2,height:2))
        }
        let url=dir.appending(path:name+".png")
        let out=CGImageDestinationCreateWithURL(url as CFURL,"public.png" as CFString,1,nil)!
        CGImageDestinationAddImage(out,c.makeImage()!,nil)
        precondition(CGImageDestinationFinalize(out))
    }
}
