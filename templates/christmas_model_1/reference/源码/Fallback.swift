import CoreGraphics
import Foundation

private enum FestivePrintError: Error {
    case badSlot(String), invalidSize, bitmap
}

// All measurements are relative to the short side. Artwork is generated at
// the actual size of each window, with no image files or font dependencies.
func makeFestiveCard(slot: String, width: Int, height: Int) throws -> CGImage {
    let names = ["image_bg"] + (1...8).map { "image_0\($0)" }
    guard let index = names.firstIndex(of: slot) else { throw FestivePrintError.badSlot(slot) }
    guard (1...8192).contains(width), (1...8192).contains(height) else {
        throw FestivePrintError.invalidSize
    }
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                              bytesPerRow: 4 * width, space: space,
                              bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue |
                                CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw FestivePrintError.bitmap }
    var seed = UInt64(211 + index * 319)
    func rand() -> CGFloat {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return CGFloat(seed >> 40) / 16777216
    }
    let scale = CGFloat(min(width, height)) / 100
    let w = CGFloat(width) / scale, h = CGFloat(height) / scale
    ctx.translateBy(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
    ctx.scaleBy(x: scale, y: -scale)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    let claret = 0x942630, cherry = 0xCE3636, vermilion = 0xE65B44
    let bottle = 0x123E35, spruce = 0x24634F, jade = 0x458366, sage = 0x88AB78
    let gold = 0xE4B558, honey = 0xB87C36, cream = 0xFFF1CC, white = 0xFFFBED
    func ink(_ color: Int, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat(color >> 16) / 255, green: CGFloat((color >> 8) & 255) / 255,
                blue: CGFloat(color & 255) / 255, alpha: alpha)
    }
    func at(_ x: CGFloat, _ y: CGFloat, _ angle: CGFloat, _ factor: CGFloat, _ draw: () -> Void) {
        ctx.saveGState()
        ctx.translateBy(x: x, y: y)
        ctx.rotate(by: angle)
        ctx.scaleBy(x: factor, y: factor)
        draw()
        ctx.restoreGState()
    }
    func box(_ x: CGFloat, _ y: CGFloat, _ a: CGFloat, _ b: CGFloat, _ color: Int) {
        ctx.setFillColor(ink(color))
        ctx.fill(CGRect(x: x, y: y, width: a, height: b))
    }
    func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ color: Int) {
        ctx.setFillColor(ink(color))
        ctx.fillEllipse(in: CGRect(x: x-r, y: y-r, width: 2*r, height: 2*r))
    }
    func path(_ xy: [CGFloat], _ color: Int, _ width: CGFloat = 0) {
        ctx.beginPath()
        ctx.move(to: CGPoint(x: xy[0], y: xy[1]))
        for i in stride(from: 2, to: xy.count, by: 2) {
            ctx.addLine(to: CGPoint(x: xy[i], y: xy[i+1]))
        }
        if width > 0 {
            ctx.setLineWidth(width)
            ctx.setStrokeColor(ink(color))
            ctx.strokePath()
        } else {
            ctx.setFillColor(ink(color))
            ctx.fillPath()
        }
    }
    func sparkle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ color: Int) {
        at(x,y,0,r) {
            path([0,-1.3,0.18,-0.21,1,0,0.18,0.21,0,1.3,-0.18,0.21,-1,0,-0.18,-0.21], color)
        }
    }
    func star(_ x: CGFloat, _ y: CGFloat, _ size: CGFloat) {
        at(x,y,0,size) {
            for i in 0..<5 {
                at(0,0,CGFloat(i) * .pi * 0.4,1) {
                    path([0,0,-0.25,-0.35,0,-1], cream)
                    path([0,0,0.25,-0.35,0,-1], gold)
                }
            }
        }
    }
    func crystal(_ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ color: Int) {
        at(x,y,0,size) {
            for i in 0..<6 {
                at(0,0,CGFloat(i) * .pi / 3,1) {
                    path([0,0,0,-1],color,0.056)
                    path([-0.18,-0.83,0,-0.65,0.18,-0.83],color,0.052)
                    path([-0.16,-0.55,0,-0.4,0.16,-0.55],color,0.05)
                    path([0,-0.32,0.23,-0.4,0.28,-0.16],color,0.04)
                    dot(0,-1,0.055,color)
                }
            }
        }
    }
    let papers = [0x123F36,claret,spruce,0x103E38,0x842A30,0xE9C985,0xC56B46,0x9E2D32,0xEDDAAD]
    box(-w/2,-h/2,w,h,papers[index])
    if index == 0 || index == 5 || index == 8 {
        ctx.saveGState()
        ctx.rotate(by: .pi / 4)
        let pitch: CGFloat = index == 0 ? 6.8 : 18
        for i in -20...20 {
            let p = CGFloat(i) * pitch
            ctx.setAlpha(index == 0 ? 0.13 : 0.12)
            box(p,-125,pitch/3,250,bottle)
            box(-125,p,250,pitch/3,bottle)
            ctx.setAlpha(index == 0 ? 0.20 : 0.52)
            box(p+pitch*0.7,-125,pitch/43,250,cream)
            box(-125,p+pitch*0.7,250,pitch/43,cream)
        }
        ctx.restoreGState()
    }
    ctx.saveGState()
    for i in 0..<(index == 0 ? 185 : 96) {
        let x = (rand()-0.5)*w, y = (rand()-0.5)*h
        let r: CGFloat = index == 0 ? 0.23 : 0.84
        ctx.setAlpha(0.32 + rand()*0.60)
        if i % 9 == 0 { sparkle(x,y,(1.6+rand()*2.2)*r,i % 2 == 0 ? cream : gold) }
        else { dot(x,y,(0.28+rand()*0.85)*r,white) }
    }
    ctx.restoreGState()
    switch index {
    case 0:
        for i in 0..<15 {
            let x = CGFloat(i)*7-48
            sparkle(x, (i % 2 == 0 ? -1 : 1) * (h/2-2-rand()*7), 0.4+rand()*0.8, gold)
        }
    case 1:
        path([0,-70,0,-24],gold,0.9)
        box(-5,-27,10,9,gold)
        for i in -1...1 { box(CGFloat(i)*3-0.5,-27,1,7,honey) }
        dot(0,7,29,honey)
        dot(0,6,28.5,gold)
        ctx.saveGState()
        ctx.addEllipse(in: CGRect(x:-28.5,y:-22.5,width:57,height:57))
        ctx.clip()
        box(-30,-5,60,22,cream)
        for i in -2...2 {
            let x = CGFloat(i)*14
            path([x-7,6,x,-3,x+7,6,x,15],cherry)
            path([x-3,6,x,2,x+3,6,x,10],cream)
        }
        for i in -3...3 {
            for y: CGFloat in [-10,22] { dot(8*CGFloat(i),y,1.65,cream) }
        }
        ctx.restoreGState()
        sparkle(-15,-12,5,white)
    case 2:
        for sign: CGFloat in [1,-1] {
            at(sign*2,1,-sign*0.48,1) {
                ctx.saveGState()
                ctx.scaleBy(x:sign,y:1)
                let cane = CGMutablePath()
                cane.move(to: CGPoint(x:0,y:34))
                cane.addLine(to: CGPoint(x:0,y:-23))
                cane.addArc(center: CGPoint(x:-10,y:-23),radius:10,startAngle:0,
                            endAngle:-CGFloat.pi,clockwise:true)
                cane.addLine(to: CGPoint(x:-20,y:-18))
                ctx.addPath(cane.copy(strokingWithWidth:10,lineCap:.round,lineJoin:.round,miterLimit:1))
                ctx.clip()
                box(-32,-42,42,85,cream)
                for i in -6...6 {
                    let y = CGFloat(i)*9
                    path([-31,y+13,10,y-7],cherry,3.7)
                }
                ctx.restoreGState()
            }
        }
        dot(0,1,4,gold)
    case 3:
        box(-4,23,8,14,honey)
        for layer in 0...3 {
            let y = CGFloat(layer)*12 + 29
            let r = CGFloat(layer)*(-6) + 32
            let top = CGFloat(-13-layer*7)
            let base = y-CGFloat(layer)*23
            path([-r,base-3,0,top,r,base-3,0,base+1],[spruce,jade,jade,sage][layer])
            path([0,top,r,base-3,0,base+1],[0x185642,spruce,spruce,jade][layer])
            path([-r,base-3,0,base+1,r,base-3],cream,0.9)
            for j in -3...3 where abs(j) < 4-layer {
                let x = CGFloat(j)*7
                dot(x,base-4-abs(x)*0.10,1.8,(j+layer)%2==0 ? gold : vermilion)
            }
        }
        star(0,-33,8)
        sparkle(-25,-19,4,cream)
        sparkle(27,-6,4,cream)
    case 4:
        for i in 0..<24 {
            at(0,0,CGFloat(i) * .pi / 12,1) {
                path([0,-30,0,-(i%2 == 0 ? 41 : 35)],gold,0.8)
            }
        }
        star(0,3,32)
    case 5:
        box(-25,-10,50,38,claret)
        box(-25,-7,50,35,cherry)
        box(-28,-17,56,11,vermilion)
        for i in -2...2 {
            for j in 0...2 { dot(CGFloat(i)*10,CGFloat(j)*10+1,1.3,cream) }
        }
        box(-4,-17,8,45,cream)
        for sign: CGFloat in [1,-1] {
            path([0,-17,sign*9,-31,sign*17,-33,sign*20,-25,sign*14,-19,0,-17],cream,3.6)
        }
        dot(0,-18,5,gold)
    case 6:
        dot(22,-18,14,cream)
        path([-90,25,-43,-8,-29,4,-4,-20,46,20,90,7,90,60,-90,60],0xD89968)
        path([-90,0,-42,20,10,4,84,23,84,58,-90,58],0xF1D6A4)
        for x: CGFloat in [-55,-40,-27,25,47,56] {
            at(x,27,0,0.45+rand()*0.65) {
                box(-1,0,2,8,bottle)
                for y: CGFloat in [-13,-7,0] { path([-9,y,0,y-21,9,y],bottle) }
            }
        }
        box(-19,5,32,22,claret)
        box(-15,-6,5,12,claret)
        path([-24,6,-3,-12,18,6],bottle)
        path([-24,6,-3,-12,18,6],white,3)
        for x: CGFloat in [-12,1] { box(x,11,7,9,cream) }
        path([-80,20,-20,26,24,24,80,19,80,60,-80,60],white)
    case 7:
        crystal(0,0,33,cream)
        crystal(-53,21,14,gold)
        crystal(49,-23,19,gold)
        sparkle(44,26,6,white)
    default:
        at(0,4,0.24,1) {
            path([0,-36,0,-44,6,-48,10,-43,10,-34],bottle,2.4)
            box(-9,-34,31,55,claret)
            path([-9,-13,22,-13,22,18,-37,18,-35,9,-9,0],cherry)
            dot(-27,20,14,cherry)
            box(-27,17,34,17,cherry)
            dot(7,19,15,cherry)
            dot(-28,20,14,cream)
            box(-31,6,10,28,cream)
            box(-14,-39,40,14,spruce)
            box(-14,-37,40,2,gold)
            crystal(6,-6,11,cream)
            path([-9,10,22,10],cream,1.4)
            path([-9,14,22,14],cream,1.4)
        }
    }
    // Neutral, deterministic grain gives the cards a printed finish.
    guard let data = ctx.data else { throw FestivePrintError.bitmap }
    let bytes = data.assumingMemoryBound(to: UInt8.self)
    for i in stride(from: 0, to: width*height*4, by: 4) {
        let delta = Int(rand()*21)-10
        for k in 0..<3 { bytes[i+k] = UInt8(clamping: Int(bytes[i+k])+delta) }
    }
    guard let cg = ctx.makeImage() else { throw FestivePrintError.bitmap }
    return cg
}
