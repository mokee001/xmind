import Foundation
import CoreGraphics
import CoreImage
import ImageIO
let root=URL(fileURLWithPath:CommandLine.arguments[1])
let out=URL(fileURLWithPath:CommandLine.arguments[2])
let config=try JSONSerialization.jsonObject(with:Data(contentsOf:root.appendingPathComponent("config.json"))) as! [String:Any]
let plan=try JSONSerialization.jsonObject(with:Data(contentsOf:out.appendingPathComponent("plan.json"))) as! [String:Any]
let choices=plan["slots"] as! [String:[String:Any]]
let border=config["border_px"] as! [String:Int]
let slots=config["slots"] as! [String:[Int]]
let fallbackBounds=config["fallback_bounds"] as! [String:[Double]]
let margins=config["layout_margin_px"] as! [String:Int]
let canvasHeight=2400
let cs=CGColorSpace(name:CGColorSpace.sRGB)!
func context(_ w:Int,_ h:Int)->CGContext {let c=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,space:cs,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!;c.interpolationQuality = .high;return c}
func load(_ url:URL)->CGImage {let src=CGImageSourceCreateWithURL(url as CFURL,nil)!;return CGImageSourceCreateImageAtIndex(src,0,nil)!}
func write(_ im:CGImage,_ url:URL){let dst=CGImageDestinationCreateWithURL(url as CFURL,"public.png" as CFString,1,nil)!;CGImageDestinationAddImage(dst,im,nil);CGImageDestinationFinalize(dst)}

// Measure visible color without counting transparent background or cutout edges.
func medianLuma(_ image: CGContext, in region: CGRect) -> Int? {
 let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
 let sample = region.integral.intersection(bounds)
 guard !sample.isEmpty else { return nil }
 let pixels = image.data!.assumingMemoryBound(to: UInt8.self)
 var histogram = [Int](repeating: 0, count: 256)
 var sampleCount = 0
 for y in stride(from: Int(sample.minY), to: Int(sample.maxY), by: 2) {
  for x in stride(from: Int(sample.minX), to: Int(sample.maxX), by: 2) {
   let offset = y * image.bytesPerRow + x * 4
   let alpha = Int(pixels[offset + 3])
   guard alpha >= 230 else { continue }
   let weighted = 54 * Int(pixels[offset]) + 183 * Int(pixels[offset + 1]) + 19 * Int(pixels[offset + 2])
   let luma = min(255, (weighted * 255 / alpha + 128) / 256)
   histogram[luma] += 1
   sampleCount += 1
  }
 }
 guard sampleCount >= 16 else { return nil }
 var cumulative = 0
 for (luma, frequency) in histogram.enumerated() {
  cumulative += frequency
  if cumulative * 2 >= sampleCount { return luma }
 }
 return nil
}

// Give dark photos a common midtone floor, with a shoulder that preserves highlights.
func liftDarkPhoto(_ image: CGContext, sampleRegions: [CGRect]) -> [String: Double] {
 let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
 let samples = sampleRegions.compactMap { region -> (CGRect, Int)? in
  medianLuma(image, in: region).map { (region, $0) }
 }
 guard let (region, before) = samples.min(by: { $0.1 < $1.1 })
         ?? medianLuma(image, in: bounds).map({ (bounds, $0) }) else { return [:] }
 let target = 110.0
 let input = Double(max(before, 1))
 let gain = min(3.6, max(1, target * (255 - input) / (input * (255 - target))))
 if gain > 1 {
  let curve = (0...255).map { code -> Int in
   let value = Double(code)
   return Int((gain * value / (1 + (gain - 1) * value / 255)).rounded())
  }
  let pixels = image.data!.assumingMemoryBound(to: UInt8.self)
  for y in 0..<image.height {
   for x in 0..<image.width {
    let offset = y * image.bytesPerRow + x * 4
    let alpha = Int(pixels[offset + 3])
    guard alpha > 0 else { continue }
    for channel in 0..<3 {
     let straight = min(255, (Int(pixels[offset + channel]) * 255 + alpha / 2) / alpha)
     pixels[offset + channel] = UInt8((curve[straight] * alpha + 127) / 255)
    }
   }
  }
 }
 let after = gain > 1 ? medianLuma(image, in: region) ?? before : before
 return ["sample_luma_before": Double(before), "sample_luma_after": Double(after), "gain": gain]
}

// Exact squared Euclidean distance transform: expand silhouette with a circular radius.
func edt(_ f:[Double])->[Double] {
 let n=f.count;var v=[Int](repeating:0,count:n);var z=[Double](repeating:0,count:n+1);var d=[Double](repeating:0,count:n);var k=0
 z[0] = -Double.infinity;z[1] = Double.infinity
 for q in 1..<n {
  var s:Double=0
  while true {let p=v[k];s=((f[q]+Double(q*q))-(f[p]+Double(p*p)))/Double(2*(q-p));if s>z[k] || k==0 {break};k-=1}
  k+=1;v[k]=q;z[k]=s;z[k+1] = Double.infinity
 }
 k=0
 for q in 0..<n {while z[k+1]<Double(q){k+=1};let delta=q-v[k];d[q]=Double(delta*delta)+f[v[k]]}
 return d
}
let canvas=context(1800,2400)
canvas.draw(load(root.appendingPathComponent("assets/background.png")),in:CGRect(x:0,y:0,width:1800,height:2400))
let texture=load(root.appendingPathComponent("assets/silver-glitter.png"))
var metrics:[[String:Any]]=[]
for name in ["photo1", "photo3", "photo4", "photo5"] {
 let frame=slots[name]!
 let (x,y,w,h)=(frame[0],frame[1],frame[2],frame[3])
 let box=CGRect(x:x,y:canvasHeight-y-h,width:w,height:h)
 let item=choices[name]!
 if item["status"] as! String == "fallback" {
  let b=fallbackBounds[name]!
  canvas.draw(load(URL(fileURLWithPath:item["path"] as! String)),in:CGRect(x:b[0],y:Double(canvasHeight)-b[1]-b[3],width:b[2],height:b[3]));continue
 }
 let radius=border[name]!,im=load(URL(fileURLWithPath:item["path"] as! String))
 let margin=margins[name]!
 let inside=CGRect(x:margin,y:margin,width:w-2*margin,height:h-2*margin)
 let subject=context(w,h);subject.saveGState();subject.clip(to:inside)
 let faces=(item["meta"] as? [String:Any])?["faces"] as? [[Double]]
 let dest: CGRect
 if name == "photo1" {
  // Fill the height without ever widening the subject relative to that height.
  let naturalWidth=CGFloat(im.width)*(inside.height/CGFloat(im.height))
  let width=min(inside.width,naturalWidth)
  dest=CGRect(x:inside.midX-width/2,y:inside.minY,width:width,height:inside.height)
 } else {
  let imageWidth=CGFloat(im.width),imageHeight=CGFloat(im.height)
  var scale=max(inside.width/imageWidth,inside.height/imageHeight)
  if let faces {
   let bottom=faces.map{$0[1]+$0[3]}.max() ?? 1
   scale=min(scale,inside.height/(imageHeight*CGFloat(bottom+0.05)))
  }
  let width=imageWidth*scale,height=imageHeight*scale
  dest=CGRect(x:inside.midX-width/2,y:inside.maxY-height,width:width,height:height)
 }
 subject.draw(im,in:dest);subject.restoreGState()
 let faceRegions=(faces ?? []).filter { $0.count == 4 }.map { face in
  let rect=CGRect(x:dest.minX+face[0]*dest.width,y:CGFloat(h)-dest.maxY+face[1]*dest.height,
                  width:face[2]*dest.width,height:face[3]*dest.height)
  return rect.insetBy(dx:rect.width*0.12,dy:rect.height*0.10)
 }
 let brightness=liftDarkPhoto(subject,sampleRegions:faceRegions)
 let photo=subject.makeImage()!
 let pixels=subject.data!.assumingMemoryBound(to:UInt8.self),count=w*h
 var binary=[Bool](repeating:false,count:count)
 for i in 0..<count {binary[i]=pixels[i*4+3]>20}
 // Flood exterior background; unvisited empty pixels are enclosed holes.
 var exterior=[Bool](repeating:false,count:count),queue=[Int]();queue.reserveCapacity(count)
 func push(_ i:Int){if !binary[i] && !exterior[i]{exterior[i]=true;queue.append(i)}}
 for xx in 0..<w {push(xx);push((h-1)*w+xx)}
 for yy in 0..<h {push(yy*w);push(yy*w+w-1)}
 var head=0
 while head<queue.count {let i=queue[head];head+=1;let xx=i%w,yy=i/w;if xx>0{push(i-1)};if xx<w-1{push(i+1)};if yy>0{push(i-w)};if yy<h-1{push(i+w)}}
 var holes=0
 for i in 0..<count {if !binary[i] && !exterior[i]{binary[i]=true;holes+=1}}
 var dist=[Double](repeating:0,count:count)
 for yy in 0..<h {let d=edt((0..<w).map{binary[yy*w+$0] ? 0 : 1e12});for xx in 0..<w{dist[yy*w+xx]=d[xx]}}
 for xx in 0..<w {let d=edt((0..<h).map{dist[$0*w+xx]});for yy in 0..<h{dist[yy*w+xx]=d[yy]}}
 let maskCtx=context(w,h),mp=maskCtx.data!.assumingMemoryBound(to:UInt8.self)
 for i in 0..<count {let a:UInt8=dist[i]<=Double(radius*radius) ? 255:0;mp[i*4]=a;mp[i*4+1]=a;mp[i*4+2]=a;mp[i*4+3]=a}
 let mask=maskCtx.makeImage()!,sticker=context(w,h)
 sticker.saveGState();sticker.clip(to:CGRect(x:0,y:0,width:w,height:h),mask:mask)
 // Original texture at a common 1:1 pixel scale; never stretch with the portrait.
 for tx in stride(from:0,to:w,by:texture.width){for ty in stride(from:0,to:h,by:texture.height){sticker.draw(texture,in:CGRect(x:tx,y:ty,width:texture.width,height:texture.height))}}
 sticker.restoreGState();sticker.draw(photo,in:CGRect(x:0,y:0,width:w,height:h))
 let final=sticker.makeImage()!;write(final,out.appendingPathComponent(name+"-sticker.png"))
 canvas.saveGState();canvas.clip(to:box);canvas.draw(final,in:box);canvas.restoreGState()
 metrics.append(["slot":name,"border_px":radius,"holes_filled_pixels":holes,"input_size":[im.width,im.height],"rendered_subject_size":[dest.width,dest.height],"clip_to_frame":true,"brightness":brightness])
}
let item=choices["photo2"]!
let photoFrame=slots["photo2"]!
let box=CGRect(x:photoFrame[0],y:canvasHeight-photoFrame[1]-photoFrame[3],width:photoFrame[2],height:photoFrame[3])
let im=load(URL(fileURLWithPath:item["path"] as! String))
let scale=max(box.width/CGFloat(im.width),box.height/CGFloat(im.height))
let photo2=context(photoFrame[2],photoFrame[3])
let photo2Bounds=CGRect(x:0,y:0,width:box.width,height:box.height)
let drawnWidth=CGFloat(im.width)*scale,drawnHeight=CGFloat(im.height)*scale
photo2.draw(im,in:CGRect(x:photo2Bounds.midX-drawnWidth/2,y:photo2Bounds.midY-drawnHeight/2,width:drawnWidth,height:drawnHeight))
if item["status"] as? String == "generated" {
 let center=photo2Bounds.insetBy(dx:box.width*0.22,dy:box.height*0.20)
 let brightness=liftDarkPhoto(photo2,sampleRegions:[center])
 metrics.append(["slot":"photo2","input_size":[im.width,im.height],"rendered_subject_size":[drawnWidth,drawnHeight],"clip_to_frame":true,"brightness":brightness])
}
canvas.draw(photo2.makeImage()!,in:box)
let final=canvas.makeImage()!;write(final,out.appendingPathComponent("poster.png"))
let small=context(1200,1600);small.draw(final,in:CGRect(x:0,y:0,width:1200,height:1600));write(small.makeImage()!,out.appendingPathComponent("preview.png"))
try JSONSerialization.data(withJSONObject:metrics,options:.prettyPrinted).write(to:out.appendingPathComponent("render-metrics.json"))
print("Rendered sticker sample with configured glitter borders, filled holes and frame clipping.")
