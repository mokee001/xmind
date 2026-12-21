import Foundation
import Vision
import CoreGraphics
import CoreImage
import ImageIO
import CryptoKit
func fail(_ s:String)throws -> Never {throw NSError(domain:"Echoo",code:1,userInfo:[NSLocalizedDescriptionKey:s])}
func load(_ path:String,_ size:Int)throws->CGImage {guard let s=CGImageSourceCreateWithURL(URL(fileURLWithPath:path) as CFURL,nil),let im=CGImageSourceCreateThumbnailAtIndex(s,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:size] as CFDictionary) else{try fail("IMAGE_DECODE_FAILED")};return im}
func json(_ x:Any,_ path:String)throws {try JSONSerialization.data(withJSONObject:x,options:[.prettyPrinted,.sortedKeys]).write(to:URL(fileURLWithPath:path))}
func rect(_ r:CGRect)->[Double]{[Double(r.minX),Double(1-r.maxY),Double(r.width),Double(r.height)]}
func ctx(_ w:Int,_ h:Int)->CGContext{CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!}
func save(_ im:CGImage,_ path:String)throws {guard let d=CGImageDestinationCreateWithURL(URL(fileURLWithPath:path) as CFURL,"public.png" as CFString,1,nil) else{try fail("PNG_CREATE_FAILED")};CGImageDestinationAddImage(d,im,nil);if !CGImageDestinationFinalize(d){try fail("PNG_WRITE_FAILED")}}
func facts(_ im:CGImage)throws->[String:Any]{
 let faces=VNDetectFaceRectanglesRequest(), quality=VNDetectFaceCaptureQualityRequest(), humans=VNDetectHumanRectanglesRequest(), full=VNDetectHumanRectanglesRequest(),classes=VNClassifyImageRequest(),pose=VNDetectHumanBodyPoseRequest()
 full.upperBodyOnly=false
 try VNImageRequestHandler(cgImage:im).perform([faces,quality,humans,full,classes,pose])
 let q=quality.results ?? []
 let f=(faces.results ?? []).map{v->[String:Any] in
 let best=q.max{a,b in a.boundingBox.intersection(v.boundingBox).width*a.boundingBox.intersection(v.boundingBox).height < b.boundingBox.intersection(v.boundingBox).width*b.boundingBox.intersection(v.boundingBox).height}
 return ["box":rect(v.boundingBox),"confidence":v.confidence,"roll":v.roll?.doubleValue ?? 0,"yaw":v.yaw?.doubleValue ?? 0,"quality":Double(best?.faceCaptureQuality ?? 0.2)]
 }
 let c=ctx(64,64);c.draw(im,in:CGRect(x:0,y:0,width:64,height:64));let b=c.data!.assumingMemoryBound(to:UInt8.self);var light=0.0,edge=0.0
 for y in 0..<64 {for x in 0..<64{let i=(y*64+x)*4;let v=(Double(b[i])+Double(b[i+1])+Double(b[i+2]))/765;light+=v;if x>0{edge+=abs(v-(Double(b[i-4])+Double(b[i-3])+Double(b[i-2]))/765)}}}
 var result:[String:Any]=[:]
 result["size"]=[im.width,im.height];result["faces"]=f
 var poses=[[String:[Double]]]()
 for observation in pose.results ?? [] {
  var joints=[String:[Double]]()
  for (name,key) in [("leftAnkle",VNHumanBodyPoseObservation.JointName.leftAnkle),("rightAnkle",.rightAnkle),("leftShoulder",.leftShoulder),("rightShoulder",.rightShoulder),("leftHip",.leftHip),("rightHip",.rightHip)] {
   if let point=try? observation.recognizedPoint(key){joints[name]=[Double(point.location.x),Double(1-point.location.y),Double(point.confidence)]}
  };poses.append(joints)
 }
 result["poses"]=poses
 result["humans"]=(humans.results ?? []).map{rect($0.boundingBox)}
 result["full_bodies"]=(full.results ?? []).filter{ !$0.upperBodyOnly }.map{rect($0.boundingBox)}
 var classification=[[String:Any]]()
 for item in (classes.results ?? []).prefix(30){classification.append(["label":item.identifier,"confidence":item.confidence])}
 result["classes"]=classification;result["brightness"]=light/4096;result["edge"]=edge/4096
 return result
}
let a=CommandLine.arguments
 do {
 if a[1]=="scan" {
  let items=try JSONSerialization.jsonObject(with:Data(contentsOf:URL(fileURLWithPath:a[2]))) as! [[String:String]]
  var results=[[String:Any]]()
  for (n,item) in items.enumerated(){try autoreleasepool{
   var r=try facts(load(item["path"]!,640));r["id"]=item["id"]!;r["relative"]=item["relative"]!;r["sha256"]=item["sha256"]!;results.append(r)
  };if (n+1)%20==0{print("analyzed \(n+1)/\(items.count)");fflush(stdout)}}
  try json(results,a[3]);print("scan complete: \(results.count)")
 } else if a[1]=="process" {
  let spec=try JSONSerialization.jsonObject(with:Data(contentsOf:URL(fileURLWithPath:a[2]))) as! [String:Any]
  let im=try load(spec["source"] as! String,3600),mode=spec["mode"] as! String
  var image=im
  let crop=spec["crop"] as! [Double]
  let cropBox=CGRect(x:crop[0]*Double(im.width),y:crop[1]*Double(im.height),width:crop[2]*Double(im.width),height:crop[3]*Double(im.height)).intersection(CGRect(x:0,y:0,width:im.width,height:im.height)).integral
  guard let cropped=im.cropping(to:cropBox) else{try fail("CROP_INVALID")};image=cropped
  var ids=[Int]();var instanceCount=0
  if mode != "photo" {
   let request=VNGenerateForegroundInstanceMaskRequest(),handler=VNImageRequestHandler(cgImage:cropped);try handler.perform([request]);guard let mask=request.results?.first else{try fail("VISION_EMPTY_RESULT")};instanceCount=mask.allInstances.count
   if instanceCount==0{try fail("VISION_NO_FOREGROUND")}
   var chosen=mask.allInstances
   if mode != "group" {
    let map=mask.instanceMask;CVPixelBufferLockBaseAddress(map,.readOnly)
    guard CVPixelBufferGetPixelFormatType(map)==kCVPixelFormatType_OneComponent8,let base=CVPixelBufferGetBaseAddress(map) else{CVPixelBufferUnlockBaseAddress(map,.readOnly);try fail("MASK_FORMAT_UNSUPPORTED")}
    let bytes=base.assumingMemoryBound(to:UInt8.self),w=CVPixelBufferGetWidth(map),h=CVPixelBufferGetHeight(map),stride=CVPixelBufferGetBytesPerRow(map)
    var scores=[Int:Double]()
    var target=[0.5,0.5]
    if let t=spec["target"] as? [Double]{target=[(t[0]-crop[0])/crop[2],(t[1]-crop[1])/crop[3]]}
    for y in 0..<h{for x in 0..<w{let id=Int(bytes[y*stride+x]);if id>0{let dx=Double(x)/Double(w)-target[0],dy=Double(y)/Double(h)-target[1];scores[id,default:0]+=exp(-(dx*dx+dy*dy)*12)}}}
    CVPixelBufferUnlockBaseAddress(map,.readOnly)
    guard let best=scores.max(by:{$0.value<$1.value})?.key else{try fail("MASK_EMPTY")};chosen=IndexSet(integer:best)
   }
   ids=Array(chosen);let buffer=try mask.generateMaskedImage(ofInstances:chosen,from:handler,croppedToInstancesExtent:false);let ci=CIImage(cvPixelBuffer:buffer);let context=CIContext();guard let masked=context.createCGImage(ci,from:ci.extent) else{try fail("MASK_RENDER_FAILED")}
   let c=ctx(masked.width,masked.height);c.draw(masked,in:CGRect(x:0,y:0,width:masked.width,height:masked.height));let b=c.data!.assumingMemoryBound(to:UInt8.self);var l=masked.width,t=masked.height,r=0,bot=0,area=0,cx=0.0,cy=0.0
   if mode == "food" {
    // Separate disconnected dishes; retain one largest connected foreground component.
    let total=masked.width*masked.height,w=masked.width,h=masked.height
    var labels=[Int32](repeating:0,count:total),queue=[Int32]();var next:Int32=0,best:Int32=0,bestSize=0,complete:Int32=0,completeSize=0
    for seed in 0..<total {
     if labels[seed] != 0 || b[seed*4+3]<=20 {continue}
     next+=1;queue.removeAll(keepingCapacity:true);queue.append(Int32(seed));labels[seed]=next;var head=0;var touches=false
     while head<queue.count {
      let idx=Int(queue[head]);head+=1;let x=idx%w,y=idx/w
      if x<3 || y<3 || x>=w-3 || y>=h-3{touches=true}
      func add(_ v:Int){if labels[v]==0 && b[v*4+3]>20{labels[v]=next;queue.append(Int32(v))}}
      if x>0{add(idx-1)};if x<w-1{add(idx+1)};if y>0{add(idx-w)};if y<h-1{add(idx+w)}
     }
     if queue.count>bestSize{bestSize=queue.count;best=next}
     if !touches && queue.count>completeSize && queue.count>total/100{complete=next;completeSize=queue.count}
    }
    if complete>0{best=complete}
    for index in 0..<total {if labels[index] != best {for channel in 0..<4{b[index*4+channel]=0}}}
   }
   for y in 0..<masked.height {for x in 0..<masked.width {if b[(y*masked.width+x)*4+3]>20{l=min(l,x);t=min(t,y);r=max(r,x);bot=max(bot,y);area+=1;cx+=Double(x);cy+=Double(y)}}}
   guard r>l && bot>t,let trim=c.makeImage()!.cropping(to:CGRect(x:l,y:t,width:r-l+1,height:bot-t+1)) else{try fail("MASK_EMPTY")};image=trim
   var metadata:[String:Any]=["model":"Apple Vision VNGenerateForegroundInstanceMaskRequest","revision":request.revision,"touches_crop_edges":[l<3,t<3,r>=masked.width-3,bot>=masked.height-3],"crop_pixel_size":[cropped.width,cropped.height],"instances_detected":instanceCount,"instances_selected":ids,"crop":crop,"trim_box":[l,t,r-l+1,bot-t+1],"size":[image.width,image.height],"alpha_centroid":[(cx/Double(area)-Double(l))/Double(r-l+1),(cy/Double(area)-Double(t))/Double(bot-t+1)]]
   if mode != "food" {let f=VNDetectFaceRectanglesRequest();try VNImageRequestHandler(cgImage:image).perform([f]);metadata["faces"]=(f.results ?? []).map{rect($0.boundingBox)}}
   if mode == "food" {
    let foodCheck=VNClassifyImageRequest();try VNImageRequestHandler(cgImage:image).perform([foodCheck])
    metadata["processed_food_confidence"]=(foodCheck.results ?? []).first{$0.identifier=="food"}?.confidence ?? 0
    metadata["processed_top_classes"]=(foodCheck.results ?? []).prefix(5).map{$0.identifier}
   }
   try json(metadata,a[3]+".json")
  } else {try json(["model":"ImageIO/CoreGraphics crop","crop":crop,"size":[image.width,image.height]],a[3]+".json")}
  try save(image,a[3]);print("processed \(mode): \(image.width)x\(image.height), instances \(ids)")
 } else {try fail("UNKNOWN_COMMAND")}
 }catch {fputs("ERROR: \(error.localizedDescription)\n",stderr);exit(2)}
