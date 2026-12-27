import SwiftUI

struct Timeline: View {
    let model: Screening
    let portrait: Bool
    @State private var stills: [Int:CGImage] = [:]
    @State private var dragging = false

    private var moving: Bool { model.phase == .preview || model.phase == .seeking }
    private var position: Int64 { moving ? model.target : model.position }
    private var fraction: CGFloat { min(1,max(0,CGFloat(position)/CGFloat(max(1,model.length)))) }

    var body: some View {
        GeometryReader { proxy in
            let width = max(1,proxy.size.width)
            let x = min(width-4,max(4,width*fraction))
            ZStack {
                if portrait {
                    HStack(spacing:2) {
                        ForEach(0..<6,id:\.self) { i in
                            Light.cold
                                .overlay {
                                    if let frame = stills[i] {
                                        Image(decorative:frame,scale:1).resizable().scaledToFill()
                                    }
                                }.clipped()
                        }
                    }
                    .clipShape(.rect(cornerRadius:6))
                    .opacity(stills.isEmpty ? 0.3 : 1)
                }
                VStack(spacing:0) {
                    if portrait { Spacer(minLength:0) }
                    ZStack(alignment:.leading) {
                        Capsule().fill(.white.opacity(0.35))
                        Capsule().fill(.white).frame(width:width*fraction)
                    }.frame(height:4)
                }
                Capsule().fill(.white)
                    .frame(width:portrait ? 4 : 7,height:portrait ? 54 : 18)
                    .shadow(color:.black.opacity(0.6),radius:3)
                    .position(x:x,y:proxy.size.height/2)
            }
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance:0,coordinateSpace:.local)
                .onChanged { value in
                    dragging = true
                    model.preview(at:Int64(min(1,max(0,value.location.x/width))*CGFloat(model.length)))
                }
                .onEnded { _ in
                    dragging = false
                    model.commit()
                })
            .overlay(alignment:.topLeading) {
                if model.phase == .preview {
                    let displayWidth = min(portrait ? 164 : 219,width-4)
                    VStack(spacing:4) {
                        Color.black
                            .aspectRatio(16/9,contentMode:.fit)
                            .overlay {
                                if let frame = model.previewImage {
                                    Image(decorative:frame,scale:1).resizable().scaledToFit()
                                } else { ProgressView().controlSize(.small) }
                            }
                            .clipShape(.rect(cornerRadius:6))
                        Text(FilmTime.stamp(position)).font(.body.monospacedDigit().weight(.semibold))
                    }
                    .frame(width:displayWidth-10)
                    .padding(5)
                    .background(.black.opacity(0.91),in:.rect(cornerRadius:10))
                    .overlay { RoundedRectangle(cornerRadius:10).stroke(.white.opacity(0.5)) }
                    .offset(x:min(width-displayWidth,max(0,x-displayWidth/2)),y:-(displayWidth*9/16+45))
                    .allowsHitTesting(false)
                }
            }
        }
        .frame(height:portrait ? 46 : 32)
        .accessibilityElement(children:.ignore)
        .accessibilityLabel("Timeline")
        .accessibilityValue(FilmTime.stamp(position) + " of " + FilmTime.stamp(model.length))
        .accessibilityAdjustableAction { direction in model.skip(direction == .increment ? 10 : -10) }
        .task(id:model.projection.map(ObjectIdentifier.init)) {
            stills = [:]
            guard portrait,let screen = model.projection else { return }
            for i in [3,0,5,1,4,2] {
                guard !Task.isCancelled,screen === model.projection else { return }
                let time = Int64(Double(model.length) * ((Double(i)+0.5)/6))
                let frame = await screen.frame(near:time,localOnly:true)
                guard !Task.isCancelled,screen === model.projection,!dragging else { return }
                if let frame { stills[i] = frame }
            }
        }
    }
}
