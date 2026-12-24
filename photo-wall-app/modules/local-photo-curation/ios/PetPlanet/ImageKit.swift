import Foundation
import CoreGraphics
import ImageIO
import Accelerate

private let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
enum PetPlanetImageFailure:Error { case decode, write, crop }
typealias Pixel=SIMD3<Float>
func clamp(_ v:Float) -> Float {min(max(v,0),1)}
func smooth(_ v:Float)->Float{let t=clamp(v);return t*t*(3-2*t)}
func byte(_ value:Float)->UInt8{UInt8(clamp(value)*255+0.5)}
func lerp(_ a:Pixel,_ b:Pixel,_ t:Float)->Pixel{a+(b-a)*t}
func lum(_ v:Pixel)->Float{0.26*v.x+0.62*v.y+0.12*v.z}
func rgb(_ r:Float,_ g:Float,_ b:Float)->Pixel{Pixel(r,g,b)/255}
func color(_ p:Pixel,_ a:CGFloat=1)->CGColor{CGColor(srgbRed:CGFloat(p.x),green:CGFloat(p.y),blue:CGFloat(p.z),alpha:a)}
func read(_ path:String, maxSide:Int = 3600) throws ->CGImage{
    let url=URL(fileURLWithPath:path)
    guard let src=CGImageSourceCreateWithURL(url as CFURL,nil),
          let result=CGImageSourceCreateThumbnailAtIndex(src,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:maxSide] as CFDictionary)
    else { throw PetPlanetImageFailure.decode }
    return result
}
func save(_ im:CGImage,_ file:String) throws {
    guard let dst=CGImageDestinationCreateWithURL(URL(fileURLWithPath:file) as CFURL,(file.hasSuffix(".png") ? "public.png":"public.jpeg") as CFString,1,nil) else { throw PetPlanetImageFailure.write }
    CGImageDestinationAddImage(dst,im,[kCGImageDestinationLossyCompressionQuality:0.95] as CFDictionary)
    guard CGImageDestinationFinalize(dst) else { throw PetPlanetImageFailure.write }
}
final class Canvas {
    let context:CGContext
    let width:Int, height:Int
    let ptr:UnsafeMutablePointer<UInt8>
    init(_ w:Int,_ h:Int){
        width=w
        height=h
        context=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,space:space,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.interpolationQuality = .high
        ptr=context.data!.assumingMemoryBound(to:UInt8.self)
    }
    convenience init(_ im:CGImage,_ w:Int?=nil,_ h:Int?=nil){
        self.init(w ?? im.width,h ?? im.height)
        context.draw(im,in:CGRect(x:0,y:0,width:width,height:height))
    }
    var image:CGImage{context.makeImage()!}
    func rgbAt(_ k:Int)->Pixel {Pixel(Float(ptr[k]),Float(ptr[k+1]),Float(ptr[k+2])) / 255}
    func at(_ x:Int,_ y:Int)->Pixel{rgbAt(4*(min(max(y,0),height-1)*width+min(max(x,0),width-1)))}
    func put(_ k:Int,_ v:Pixel,_ a:Float=1) {
        ptr[k]=byte(clamp(v.x)*a)
        ptr[k+1]=byte(clamp(v.y)*a)
        ptr[k+2]=byte(clamp(v.z)*a)
        ptr[k+3]=byte(a)
    }
    func grade(_ f:(Pixel,Float,Float,Float)->(Pixel,Float))->CGImage{
        for y in 0..<height {for x in 0..<width {
            let k=4*(y*width+x), a=Float(ptr[k+3])/255
            if a>0 {
                let (v,b)=f(rgbAt(k)/a,Float(x)/Float(width),Float(y)/Float(height),a)
                put(k,v,b)
            }
        }}
        return image
    }
    func blur(_ radius:Float)->Canvas {
        let a=Canvas(width,height), b=Canvas(width,height)
        var src=vImage_Buffer(data:ptr,height:UInt(height),width:UInt(width),rowBytes:4*width)
        var mid=vImage_Buffer(data:a.ptr,height:UInt(height),width:UInt(width),rowBytes:4*width)
        var dst=vImage_Buffer(data:b.ptr,height:UInt(height),width:UInt(width),rowBytes:4*width)
        let size=UInt32(round(radius))*2+1
        let flags=vImage_Flags(kvImageEdgeExtend)
        vImageBoxConvolve_ARGB8888(&src,&mid,nil,0,0,size,size,nil,flags)
        vImageBoxConvolve_ARGB8888(&mid,&dst,nil,0,0,size,size,nil,flags)
        vImageBoxConvolve_ARGB8888(&dst,&mid,nil,0,0,size,size,nil,flags)
        return a
    }
    func place(_ im:CGImage,_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ deg:CGFloat=0,h:CGFloat?=nil,mirror:Bool=false,border:CGFloat=0,borderColor:Pixel=rgb(255,255,250),shadow:Pixel?=nil,amount:CGFloat=0.55,blur:CGFloat=22,dy:CGFloat=0,alpha:CGFloat=1,pixel:Bool=false){
        let c=context
        c.saveGState()
        c.setAlpha(alpha)
        c.translateBy(x:x,y:CGFloat(height)-y)
        c.rotate(by:-deg*CGFloat.pi/180)
        if mirror {c.scaleBy(x:-1,y:1)}
        if pixel {c.interpolationQuality = .none}
        let hi=h ?? (w*CGFloat(im.height)/CGFloat(im.width))
        let bounds=CGRect(x:-w/2,y:-hi/2,width:w,height:hi)
        if let tint=shadow {
            c.setShadow(offset:CGSize(width:0,height:-dy),blur:blur,color:color(tint,amount))
        }
        if border>0{
            c.setFillColor(color(borderColor))
            c.fill(bounds.insetBy(dx:-border,dy:-border))
            c.setShadow(offset:.zero,blur:0,color:nil)
        }
        c.draw(im,in:bounds)
        c.restoreGState()
    }
}


let milk=rgb(255,253,243)
let ice=rgb(139,250,255)
let violet=rgb(71,57,166)
let yellow=rgb(255,253,115)
let pink=rgb(255,159,232)

func normalizedCrop(_ im:CGImage, _ box:[Double]) throws ->CGImage {
    guard box.count==4 && box.allSatisfy({ $0>=0 && $0<=1000 }) else { throw PetPlanetImageFailure.crop }
    let x=Int(box[0]*Double(im.width)/1000), y=Int(box[1]*Double(im.height)/1000)
    let right=Int(box[2]*Double(im.width)/1000),bottom=Int(box[3]*Double(im.height)/1000)
    guard right>x, bottom>y, let cropped=im.cropping(to:CGRect(x:x,y:y,width:right-x,height:bottom-y)) else { throw PetPlanetImageFailure.crop }
    return cropped
}
func fill(_ canvas:Canvas,_ tone:Pixel) {
    canvas.context.setFillColor(color(tone))
    canvas.context.fill(CGRect(x:0,y:0,width:canvas.width,height:canvas.height))
}
func film(_ im:Canvas, faceXY:CGPoint)->CGImage {
    let w=im.width,h=im.height
    let soft=im.blur(4)
    let lens=im.blur(13)
    let light=Canvas(w,h)
    for i in 0..<(w*h) {
        let k=i*4,p=im.rgbAt(k)
        let power=smooth((lum(p)-0.54)*2.55)
        let lightness=max(p.x,max(p.y,p.z))
        light.put(k,p*(power*0.8+smooth((lightness-0.66)*2.94)*0.2))
    }
    let spill=light.blur(12)
    let corona=light.blur(42)
    let fog=light.blur(101)
    var state:UInt64=47
    func noise()->Float {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Float(state>>40)/16777216-0.5
    }
    let emulsion=Canvas(w,h)
    for i in 0..<(w*h) {
        let l=noise()+0.5
        emulsion.put(i*4,Pixel(l,noise()+0.5,noise()+0.5))
    }
    let fine=emulsion.blur(1)
    let grain=emulsion.blur(3)
    let photo=Canvas(w,h)
    let fx=Float(faceXY.x), fy=Float(faceXY.y)
    let center:Float=0.48
    for y in 0..<h{for x in 0..<w{
        let k=4*(y*w+x)
        let p=soft.rgbAt(k),m=lens.rgbAt(k)
        let offset=Pixel(soft.at(x-7,y+2).x,p.y,soft.at(x+6,y-2).z)
        let aberration=lerp(p,offset,0.48)
        let diffused=lerp(aberration,m,0.155)
        let source=im.rgbAt(k)
        let negative=lerp(diffused,source,0.087)
        let diffuse=spill.rgbAt(k)*0.67+corona.rgbAt(k)*0.50+fog.rgbAt(k)*0.23
        let blue=Pixel(0.88,1.03,1.18)
        let under=negative*Pixel(0.977,0.978,1.02)+Pixel(0.034,0.043,0.073)*(1-negative)
        let scatter=diffuse*(1-under)*blue
        let hot=pow(clamp(lum(negative)),3.1)
        let local=clamp(lum(corona.rgbAt(k)))
        let falloff:Float = 0.84 - 0.61 * smooth((local-0.32)/0.56)
        let paper=under+scatter*falloff+Pixel(repeating:0.088)*hot*(1-0.87*local)
        let y0=lum(paper)
        let v=lerp(Pixel(repeating:y0),paper,1.12)
        let luma=clamp(lum(negative))
        let shoulder=smooth((luma-0.65)*3.12)
        let burn=lerp(v,Pixel(0.99,0.99,0.97),shoulder*0.24)
        let s=emulsion.rgbAt(k)-0.5,f=fine.rgbAt(k)-0.5,g=grain.rgbAt(k)-0.5
        let scale=1-0.74*smooth((lum(burn)-0.72)*3.94)
        let noiseLayer=(s*0.027+f*0.101+g*0.104)*scale
        let texture=(s.x*0.04+f.x*0.16+g.x*0.12)*scale
        let face=exp(-pow((Float(x)-fx)/225,2)-pow((Float(y)-fy)/190,2))
        let detail=lerp(burn,(source-0.38)*1.11+0.38,center*face)
        let film=detail+noiseLayer+Pixel(repeating:texture)
        photo.put(k,film*Pixel(0.994,0.994,0.987))
    }}
    return photo.image
}

