import AppKit

func rgbaPixels(_ image: CGImage) throws -> [UInt8] {
    let c = try context(image.width,image.height)
    c.draw(image,in:CGRect(x:0,y:0,width:image.width,height:image.height))
    return Array(UnsafeBufferPointer(start:c.data!.assumingMemoryBound(to:UInt8.self),count:image.width*image.height*4))
}
func pixelImage(_ pixels: [UInt8], _ w: Int, _ h: Int) throws -> CGImage {
    let data = Data(pixels) as CFData
    guard let provider=CGDataProvider(data:data), let result=CGImage(width:w,height:h,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:w*4,space:srgb,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue),provider:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent) else { throw Failure("PIXEL_IMAGE_FAILED") }
    return result
}
func localMean(_ input:[Float], _ w:Int, _ h:Int, _ r:Int) -> [Float] {
    var temp=[Float](repeating:0,count:input.count),out=temp
    for y in 0..<h {
        var sum:Float=0
        for x in 0...min(r,w-1) { sum+=input[y*w+x] }
        for x in 0..<w {
            if x>0 { if x+r<w {sum+=input[y*w+x+r]};if x-r-1>=0 {sum-=input[y*w+x-r-1]} }
            temp[y*w+x]=sum/Float(min(w-1,x+r)-max(0,x-r)+1)
        }
    }
    for x in 0..<w {
        var sum:Float=0
        for y in 0...min(r,h-1) {sum+=temp[y*w+x]}
        for y in 0..<h {
            if y>0 {if y+r<h {sum+=temp[(y+r)*w+x]};if y-r-1>=0 {sum-=temp[(y-r-1)*w+x]} }
            out[y*w+x]=sum/Float(min(h-1,y+r)-max(0,y-r)+1)
        }
    }
    return out
}
func quantile(_ histogram:[Int],_ q:Double) -> Double {
    let target=max(1,Int(Double(histogram.reduce(0,+))*q));var total=0
    for (i,count) in histogram.enumerated() {total+=count;if total>=target {return Double(i)/255}}
    return 1
}
func enhancePhoto(_ source:CGImage,_ mask:CGImage,_ spec:[String:Any]) throws -> (CGImage,CGImage,CGImage,[String:Any]) {
    let w=source.width,h=source.height,count=w*h
    let rgb=try rgbaPixels(source),maskBytes=try rgbaPixels(mask)
    let settings=spec["processing"] as? [String:Any] ?? [:]
    let exposureEnabled=settings["exposureCorrection"] as? Bool ?? true
    let edgeEnabled=settings["edgeRefinement"] as? Bool ?? true
    var alpha=[Float](repeating:0,count:count),luma=alpha
    var subjectHistogram=[Int](repeating:0,count:256),backgroundHistogram=subjectHistogram
    let crop=spec["crop"] as? [Double] ?? [0,0,1,1]
    for i in 0..<count {
        alpha[i]=Float(maskBytes[4*i])/255
        luma[i]=(0.2126*Float(rgb[4*i])+0.7152*Float(rgb[4*i+1])+0.0722*Float(rgb[4*i+2]))/255
        if i%4==0 {
            let x=Double(i%w)/Double(w),y=Double(i/w)/Double(h)
            let inHead=x>=crop[0] && x<=crop[0]+crop[2] && y>=crop[1] && y<=crop[1]+crop[3]*0.8
            let bin=min(255,Int(luma[i]*255))
            if alpha[i]>0.98 && inHead {subjectHistogram[bin]+=1}
            if alpha[i]<0.02 {backgroundHistogram[bin]+=1}
        }
    }
    let low=quantile(subjectHistogram,0.05),mid=quantile(subjectHistogram,0.50),high=quantile(subjectHistogram,0.98),bg=quantile(backgroundHistogram,0.90)
    let haze=low>0.16 && high-low<0.62 && mid<0.68
    let backlit=bg-mid>0.25 && mid<0.5
    let tone=exposureEnabled && subjectHistogram.reduce(0,+)>100 && (haze || backlit)
    let black=tone && haze ? min(0.22,max(0,low-0.045)) : 0
    let white=tone ? max(0.72,min(1,high+0.06)) : 1
    let mappedMid=max(0.01,min(0.99,(mid-black)/(white-black)))
    let gamma=tone ? max(0.65,min(1.12,log(0.55)/log(mappedMid))) : 1
    func adjusted(_ value:Double) -> Double { tone ? pow(max(0,min(1,(value-black)/(white-black))),gamma) : value }
    var corrected=rgb
    for i in 0..<count {
        let y=Double(luma[i]),factor=adjusted(y)/max(y,0.0001)
        let maxChannel=Double(max(rgb[4*i],max(rgb[4*i+1],rgb[4*i+2])))/255
        let gain=min(factor,1/max(maxChannel,0.0001))
        for c in 0..<3 { corrected[4*i+c]=UInt8(max(0,min(255,(Double(rgb[4*i+c])*gain).rounded()))) }
    }
    var refined=alpha
    var nearest=[Int32](repeating:-1,count:count),distance=[UInt8](repeating:255,count:count)
    if edgeEnabled {
        // Edge-aware mask smoothing follows the source gradients, rather than blurring the whole silhouette.
        let r=2,meanI=localMean(luma,w,h,r),meanP=localMean(alpha,w,h,r)
        let corrI=localMean(luma.map{$0*$0},w,h,r),corrIP=localMean(zip(luma,alpha).map{$0*$1},w,h,r)
        var a=[Float](repeating:0,count:count),b=a
        for i in 0..<count {a[i]=(corrIP[i]-meanI[i]*meanP[i])/(max(0,corrI[i]-meanI[i]*meanI[i])+0.0006);b[i]=meanP[i]-a[i]*meanI[i]}
        let meanA=localMean(a,w,h,r),meanB=localMean(b,w,h,r)
        let core=localMean(alpha,w,h,5)
        for i in 0..<count {
            refined[i]=alpha[i]<0.005 ? 0 : max(0,min(1,0.65*(meanA[i]*luma[i]+meanB[i])+0.35*alpha[i]))
            if alpha[i]>0.995 && core[i]>0.995 {nearest[i]=Int32(i);distance[i]=0}
        }
        // Find nearby opaque foreground colors to remove the old background fringe from fractional-alpha hair.
        for y in 0..<h {for x in 0..<w {let i=y*w+x
            for j in [x>0 ? i-1 : -1,y>0 ? i-w : -1] where j>=0 {if distance[j]<12 && distance[j]+1<distance[i] {distance[i]=distance[j]+1;nearest[i]=nearest[j]}}
        }}
        for y in stride(from:h-1,through:0,by:-1) {for x in stride(from:w-1,through:0,by:-1) {let i=y*w+x
            for j in [x+1<w ? i+1 : -1,y+1<h ? i+w : -1] where j>=0 {if distance[j]<12 && distance[j]+1<distance[i] {distance[i]=distance[j]+1;nearest[i]=nearest[j]}}
        }}
    }
    var output=corrected,maskOut=rgb,edgePixels=0
    for i in 0..<count {
        let a=Double(refined[i]);let j=Int(nearest[i])
        var blend:Double=0
        if edgeEnabled && a>0 && j>=0 && distance[i]>0 && distance[i]<=12 {
            blend=min(0.7,(1-a)*0.8)
            if a>0.9 && Double(luma[i])-Double(luma[j])>0.10 {blend=max(blend,0.6)}
            if blend>0.01 {edgePixels+=1}
        }
        for c in 0..<3 {
            let value=Double(corrected[4*i+c])*(1-blend)+(j>=0 ? Double(corrected[4*j+c])*blend : 0)
            output[4*i+c]=UInt8(max(0,min(255,(value*a).rounded())))
            maskOut[4*i+c]=UInt8(max(0,min(255,(a*255).rounded())))
        }
        output[4*i+3]=UInt8(max(0,min(255,(a*255).rounded())));maskOut[4*i+3]=255
    }
    let massRatio=Double(refined.reduce(0,+))/max(0.001,Double(alpha.reduce(0,+)))
    guard massRatio>0.9 && massRatio<1.1 else {throw Failure("EDGE_REFINEMENT_CHANGED_SUBJECT_EXTENT")}
    let record:[String:Any]=["version":"photo-processing-0.2.0","exposureApplied":tone,"sourceHeadLuminance":["p05":low,"p50":mid,"p98":high],"backgroundP90":bg,"blackPoint":black,"whitePoint":white,"gamma":gamma,"correctedMedianEstimate":adjusted(mid),"edgeRefinement":edgeEnabled,"edgeColorPixels":edgePixels,"alphaMassRatio":massRatio,"method":"Original photo tone curve, source-guided alpha and nearby foreground edge-color recovery; no generated pixels or facial edits"]
    return (try pixelImage(output,w,h),try pixelImage(maskOut,w,h),try pixelImage(corrected,w,h),record)
}
