import Foundation
import CoreGraphics

@available(iOS 17.0, macOS 14.0, *)
extension PetPlanetTemplate {
    // C02, C04 and C05 share this locally drawn sky. No image lookup or Vision
    // request is required. Draw the low frequency colour field at 1/4 resolution.
    static func walkPaper(_ style:Int, _ w:Int, _ h:Int) -> CGImage {
        let i = min(3, max(0, style))
        let zenith = [rgb(40,76,187), rgb(58,31,142), rgb(16,61,159), rgb(14,9,63)][i]
        let sky = [rgb(93,155,238), rgb(127,88,215), rgb(31,156,228), rgb(57,30,147)][i]
        let horizon = [rgb(197,239,255), rgb(255,174,222), rgb(141,249,241), rgb(174,96,220)][i]
        let floor = [rgb(104,127,220), rgb(230,117,186), rgb(58,127,211), rgb(39,38,129)][i]
        let glow = [rgb(193,245,255), rgb(254,180,220), rgb(165,250,248), rgb(123,115,241)][i]
        let small = Canvas(max(2,w/4), max(2,h/4))
        func haze(_ x:Float, _ y:Float) -> Float {
            let a = sin(x*8.3 + y*6) + 0.55*cos(x*19 - y*13)
            let b = 0.3*sin(x*25 + y*17) + 0.17*cos(x*52 - y*19)
            return a + b + 0.1*sin(x*65 + y*93)
        }
        for row in 0..<small.height {
            let y = Float(row)/Float(small.height-1)
            for column in 0..<small.width {
                let x = Float(column)/Float(small.width-1)
                let vapour = haze(x, y)
                let v = y + (x-0.5)*0.15 + vapour*0.025
                var shade = lerp(zenith, sky, smooth(v*1.9))
                shade = lerp(shade, horizon, smooth((v-0.36)*2.35))
                shade = lerp(shade, floor, smooth((v-0.73)*3.7))
                let ribbon = (y - 0.56 + 0.31*x + 0.049*vapour)*7.2
                let glint = exp(-ribbon*ribbon)*(0.12 + smooth(vapour*0.38 + 0.5)*0.32)
                shade = lerp(shade, glow, glint)
                let band = (v - 0.747 + 0.024*haze(x*2.4, y*2))*18
                shade = lerp(shade, milk, exp(-band*band)*(i == 3 ? 0.11:0.26))
                small.put(4*(row*small.width+column), shade)
            }
        }
        return Canvas(small.image, w, h).image
    }

    // Tiny, nearest-neighbour luminous four- and five-point decorations. The
    // largest stars have the same icy rim light as the album projections.
    private static func paperSpark(_ rays:Int, _ gold:Bool, _ large:Bool = false) -> CGImage {
        let n = large ? 72:36
        let star = Canvas(n,n)
        let path = CGMutablePath()
        let radius = CGFloat(n)/2
        for k in 0..<(rays*2) {
            let theta = CGFloat(k)*CGFloat.pi/CGFloat(rays)-CGFloat.pi/2
            let r:CGFloat = k%2 == 0 ? 0.97:(rays == 4 ? 0.31:0.54)
            let pt = CGPoint(x:radius*(1+r*cos(theta)),y:radius*(1+r*sin(theta)))
            if k == 0 { path.move(to:pt) } else { path.addLine(to:pt) }
        }
        path.closeSubpath()
        let base = gold ? rgb(255,238,66):rgb(226,249,255)
        let edge = gold ? rgb(255,139,52):rgb(121,175,255)
        for row in 0..<n { for col in 0..<n {
            let p = CGPoint(x:CGFloat(col)+0.5,y:CGFloat(row)+0.5)
            if !path.contains(p) {continue}
            let x = Float(col)/Float(n), y = Float(row)/Float(n)
            let bevel = smooth((y+0.30*x-0.5)*2.1)
            let t = lerp(base,edge,bevel*(large ? 0.92:0.33))
            let hot = exp(-pow((x-0.37)*6,2)-pow((y-0.33)*5,2))
            let pixel = lerp(t,milk,clamp(hot+(large ? 0:0.2)))
            star.put((row*n+col)*4,pixel)
        }}
        return star.image
    }

    private static func paperStars(_ sheet:Canvas, _ i:Int, _ cover:Bool) {
        let white = paperSpark(5,false), warm = paperSpark(5,true)
        let sparkle = paperSpark(4,false)
        var seed:UInt64 = UInt64(911+i)
        func fraction() -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat(seed>>40)/16777216
        }
        var points:[CGPoint] = []
        for _ in 0..<560 {
            if points.count >= (cover ? 77:105) { break }
            let x = 56+1688*fraction(), y = 52+2296*fraction()
            let radial = hypot(x-900,y-1120)
            if radial < (cover ? 480:650) {continue}
            let k = points.count
            let major = k%6 == 0, yellowStar = k%9 == 0
            let span:CGFloat = (major ? 106:27) + fraction()*(major ? 63:54)
            if points.contains(where:{hypot($0.x-x,$0.y-y)<max(103,span*1.25)}) {continue}
            points.append(CGPoint(x:x,y:y))
            let image = yellowStar ? warm:(k%3 == 0 ? white:sparkle)
            sheet.place(image,x,y,span,fraction()*26-13,shadow:yellowStar ? yellow:ice,
                        amount:0.86,blur:major ? 44:26,alpha:major ? 1:0.94,pixel:true)
        }
    }

    // C03 = pet original plus independent background, C04 = original only,
    // C05 = no photos. All positions are measured in the 1800x2400 output.
    static func walkPortrait(_ original:CGImage?, _ background:CGImage?, _ style:Int) -> CGImage {
        let i = min(3,max(0,style))
        let page = Canvas(1800,2400)
        let rim = i == 1 || i == 3 ? pink:ice
        let plate = walkPaper(i,1800,2400)
        page.place(plate,900,1200,1800)
        if original != nil, let landscape = background {
            let ground = paperScene(landscape,i,false,1800,2400)
            page.place(ground,900,1200,1800,alpha:0.76)
        }
        let face:CGPoint
        if let photo = original {
            let ratio = CGFloat(photo.height)/CGFloat(photo.width)
            let degrees:CGFloat = [-8,7,8,-7][i]
            let theta = abs(degrees)*CGFloat.pi/180
            let c = cos(theta), s = sin(theta)
            // Reserve full rotated extents of the actual photo and its white
            // border. The visible contents never undergo a rectangular crop.
            let w = min(1580/(c+ratio*s),2120/(s+ratio*c))
            let h = w*ratio
            let cx:CGFloat = 900, cy:CGFloat = 1200
            let second = walkPaper((i+1)%4,900,1200)
            page.place(second,cx,cy,1480,-degrees*1.52,h:1780,border:25,
                       borderColor:milk,shadow:rim,amount:0.9,blur:49,alpha:0.72)
            paperStars(page,i,false)
            let badge = paperSpark(5,true,true)
            let shift = min(290,max(0,(1400-h)*0.52))
            let upperX:CGFloat = degrees>0 ? 1465:335
            page.place(badge,upperX,190+shift,231,13,shadow:yellow,amount:0.84,blur:56,pixel:true)
            page.place(badge,1800-upperX,2210-shift,176,-14,shadow:yellow,amount:0.78,blur:46,pixel:true)
            // Keep gradients in the brightest fur even after the film bloom.
            let resampled = Canvas(photo,max(1,Int(w.rounded())),max(1,Int(h.rounded())))
            let protected = resampled.grade {p,_,_,a in
                let l = lum(p)
                let t = smooth((l-0.48)*2.26)
                return (p*(1-0.138*t)+Pixel(0.019,0.012,0.04)*(1-l),a)
            }
            page.place(protected,cx,cy,w,degrees,h:h,border:26,borderColor:milk,
                       shadow:rim,amount:0.98,blur:51)
            face = CGPoint(x:cx,y:cy)
        } else {
            // Fixed zero-input artwork. Both sheets are colour fields with a
            // self-contained cluster of light, not empty photo placeholders.
            let dusk = walkPaper(1,1120,1376)
            page.place(dusk,892,1230,1420,13,h:1678,border:25,borderColor:milk,
                       shadow:pink,amount:0.89,blur:56,alpha:0.70)
            page.place(plate,896,1164,1455,-11,h:1674,border:26,borderColor:milk,
                       shadow:ice,amount:0.98,blur:52)
            paperStars(page,i,true)
            let sun = paperSpark(5,true,true)
            let flash = paperSpark(4,false)
            page.place(sun,895,1114,848,-11,shadow:yellow,amount:0.97,blur:126,pixel:true)
            page.place(flash,707,985,206,5,shadow:milk,amount:1,blur:44,pixel:true)
            page.place(flash,807,905,86,-8,shadow:milk,amount:0.97,blur:35,pixel:true)
            page.place(flash,1245,1356,166,6,shadow:milk,amount:0.95,blur:42,pixel:true)
            face = CGPoint(x:-2000,y:-2000)
        }
        return finishStory(film(page,faceXY:face),i,face)
    }
}
