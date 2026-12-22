import AppKit
import ImageIO

func color(_ hex: String) -> NSColor {
    let raw = UInt64(hex.trimmingCharacters(in: CharacterSet(charactersIn:"#")), radix:16) ?? 0
    return NSColor(srgbRed: CGFloat((raw >> 16) & 255)/255, green: CGFloat((raw >> 8) & 255)/255, blue: CGFloat(raw & 255)/255, alpha:1)
}
func font(_ size: Double) -> NSFont {
    NSFont(name:"HelveticaNeue-CondensedBlack", size:size) ?? NSFont.systemFont(ofSize:size, weight:.black)
}
func textLine(_ text: String, centerX: Double, top: Double, width: Double, size: Double, height: Double,
              ink: NSColor, canvasHeight: Double, stroke: Bool = false, expanded: Bool = false) {
    var selected = font(size)
    let measured = (text as NSString).size(withAttributes:[.font:selected]).width
    if measured > width { selected = font(max(12,size * width / measured)) }
    let paragraph = NSMutableParagraphStyle(); paragraph.alignment = .center
    var attrs: [NSAttributedString.Key:Any] = [.font:selected, .foregroundColor:ink, .paragraphStyle:paragraph]
    if stroke { attrs[.strokeColor] = NSColor.black; attrs[.strokeWidth] = -4.5 }
    let string = NSAttributedString(string:text, attributes:attrs)
    let bounds = CGRect(x:centerX-width/2,y:canvasHeight-top-height,width:width,height:height)
    if expanded, let ctx = NSGraphicsContext.current?.cgContext {
        ctx.saveGState(); ctx.translateBy(x:centerX,y:bounds.midY); ctx.scaleBy(x:1.28,y:0.85)
        string.draw(in:CGRect(x:-width/2,y:-height/2,width:width,height:height));ctx.restoreGState()
    } else { string.draw(in:bounds) }
}
func readPNG(_ url: URL) throws -> CGImage {
    guard let src = CGImageSourceCreateWithURL(url as CFURL,nil), let image = CGImageSourceCreateImageAtIndex(src,0,nil)
    else { throw Failure("RENDER_ASSET_MISSING: \(url.path)") }
    return image
}
func render(_ configURL: URL, _ planURL: URL, _ output: URL) throws {
    let config = try dict(configURL), plan = try dict(planURL)
    let canvas = config["canvas"] as! [String:Any]
    let w=n(canvas,"width"),h=n(canvas,"height"),scale=n(canvas,"exportScale",2)
    let ctx=try context(Int(w*scale),Int(h*scale)); ctx.scaleBy(x:scale,y:scale)
    let paper = color(plan["paper"] as? String ?? "#F2EF8B")
    let ink=color(config["ink"] as? String ?? "#201916")
    ctx.setFillColor(paper.cgColor);ctx.fill(CGRect(x:0,y:0,width:w,height:h))
    NSGraphicsContext.saveGraphicsState();NSGraphicsContext.current=NSGraphicsContext(cgContext:ctx,flipped:false)
    defer { NSGraphicsContext.restoreGraphicsState() }
    let title=plan["title"] as? [String] ?? ["Collection","of Various Friends"]
    let badge=plan["badge"] as? [String] ?? ["PET","CLUB"]
    for motif in config["motifs"] as! [[String:Any]] {
        let x=n(motif,"centerX"),y=n(motif,"top")
        textLine(title[0],centerX:x,top:y,width:345,size:42,height:48,ink:ink,canvasHeight:h)
        textLine(title[1],centerX:x,top:y+38,width:345,size:42,height:48,ink:ink,canvasHeight:h)
        let by=y+114.0
        ctx.setStrokeColor(ink.cgColor);ctx.setLineWidth(2.8)
        ctx.strokeEllipse(in:CGRect(x:x-41,y:h-by-47,width:82,height:47))
        textLine(badge[0],centerX:x,top:by+5,width:52,size:21,height:24,ink:ink,canvasHeight:h,expanded:true)
        textLine(badge[1],centerX:x,top:by+21,width:52,size:21,height:24,ink:ink,canvasHeight:h,expanded:true)
    }
    let assignments=plan["assignments"] as? [[String:Any]] ?? []
    let skeleton=plan["skeleton"] as? Bool ?? false
    for slot in config["photoSlots"] as! [[String:Any]] {
        let id=slot["id"] as! String
        let a=assignments.first { $0["slotID"] as? String == id }
        if a == nil && !skeleton { continue }
        let x=n(slot,"centerX"),y=n(slot,"centerY"),sw=n(slot,"width"),sh=n(slot,"height")
        ctx.saveGState();ctx.translateBy(x:x,y:h-y);ctx.rotate(by:-n(slot,"rotation") * .pi/180)
        let local=CGRect(x:-sw/2,y:-sh/2,width:sw,height:sh)
        ctx.setFillColor(ink.cgColor);ctx.fillEllipse(in:local)
        let border=n(config,"photoBorder",9.5),inner=local.insetBy(dx:border,dy:border)
        ctx.saveGState();ctx.addEllipse(in:inner);ctx.clip()
        ctx.setFillColor(color(a?["color"] as? String ?? "#E9E4BC").cgColor);ctx.fill(inner)
        if let a, let relative=a["cutout"] as? String {
            let image=try readPNG(planURL.deletingLastPathComponent().appendingPathComponent(relative))
            let crop=a["crop"] as! [Double]
            guard crop.count == 4, crop[2] > 0, crop[3] > 0 else { throw Failure("INVALID_CROP: \(id)") }
            // Preserve crop coordinates even when they extend beyond the original image.
            // Missing pixels stay transparent; clamping must not silently change magnification.
            let factor=inner.width / (crop[2]*Double(image.width))
            let drawW=Double(image.width)*factor,drawH=Double(image.height)*factor
            ctx.draw(image,in:CGRect(x:inner.minX-crop[0]*drawW,y:inner.maxY-(1-crop[1])*drawH,width:drawW,height:drawH))
        }
        ctx.restoreGState()
        if skeleton {
            textLine(id,centerX:0,top:-10,width:sw-24,size:24,height:32,ink:ink,canvasHeight:0)
        } else {
            let caption=a?["caption"] as? String ?? "hello"
            let captionTop=sh/2-39
            textLine("-"+caption,centerX:0,top:captionTop,width:sw-26,size:25,height:34,ink:.white,canvasHeight:0,stroke:true)
        }
        ctx.restoreGState()
    }
    guard let image=ctx.makeImage() else { throw Failure("RENDER_FAILED") }
    try writePNG(image,output)
}

func contacts(_ scanURL: URL, _ output: URL) throws {
    let data=try dict(scanURL),rows=data["records"] as! [[String:Any]]
    try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
    for page in 0..<max(1,(rows.count+35)/36) {
        let ctx=try context(1200,1440)
        ctx.setFillColor(NSColor.white.cgColor);ctx.fill(CGRect(x:0,y:0,width:1200,height:1440))
        NSGraphicsContext.saveGraphicsState();NSGraphicsContext.current=NSGraphicsContext(cgContext:ctx,flipped:false)
        for (j,row) in rows.dropFirst(page*36).prefix(36).enumerated() {
            let x=Double(j%6)*200,y=Double(j/6)*240
            if let path=row["thumbnail"] as? String {
                let image=try readPNG(scanURL.deletingLastPathComponent().appendingPathComponent(path))
                let factor=min(190/Double(image.width),196/Double(image.height))
                ctx.draw(image,in:CGRect(x:x+(200-Double(image.width)*factor)/2,y:1440-y-196,width:Double(image.width)*factor,height:Double(image.height)*factor))
            }
            let animals=row["animals"] as? [[String:Any]] ?? []
            let hint=animals.map { ($0["species"] as? String ?? "")+String(format:" %.2f",n($0,"confidence")) }.joined(separator:" ")
            textLine(String(format:"%03d",(row["index"] as? Int ?? 0))+" "+(row["relativePath"] as? String ?? ""),centerX:x+100,top:y+199,width:194,size:14,height:19,ink:.black,canvasHeight:1440)
            textLine(hint.isEmpty ? (row["status"] as? String ?? "") : hint,centerX:x+100,top:y+219,width:194,size:13,height:18,ink:animals.isEmpty ? .gray : .systemBlue,canvasHeight:1440)
        }
        NSGraphicsContext.restoreGraphicsState()
        try writePNG(ctx.makeImage()!,output.appendingPathComponent(String(format:"contact-%02d.png",page+1)))
    }
}
