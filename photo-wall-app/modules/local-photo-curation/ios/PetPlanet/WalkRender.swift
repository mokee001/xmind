import Foundation
import CoreGraphics
import Vision
import ImageIO

@available(iOS 17.0, macOS 14.0, *)
extension PetPlanetTemplate {
    private static let W:CGFloat=1800, H:CGFloat=2400
    private static func limit(_ x:CGFloat,_ a:CGFloat,_ b:CGFloat)->CGFloat {max(a,min(b,x))}
    private struct Original: Decodable {let id,path:String}
    private struct Asset: Decodable {
        let id,kind,origin:String
        let file:String?
        let box:[Double]?
        let name:String?
        let face,base:[CGFloat]?
    }
    private struct Placement: Decodable {
        let id:String
        let x,y,width,degrees:CGFloat
        let flip:Bool
        init(from decoder:Decoder)throws{
            var row=try decoder.unkeyedContainer()
            id=try row.decode(String.self)
            x=try row.decode(CGFloat.self)*W/1000
            y=try row.decode(CGFloat.self)*H/1000
            width=try row.decode(CGFloat.self)*W/1000
            degrees=try row.decode(CGFloat.self)
            flip=row.isAtEnd ? false : try row.decode(Bool.self)
        }
    }
    private struct Stage:Decodable {
        let hero,base:[CGFloat]
        let soles:[[CGFloat]]
        let style:Int
        let family:String?
    }
    private struct Accessory:Decodable {
        let id:String
        let at:[CGFloat]
        let width,angle:CGFloat
        let glasses:Bool
    }
    private struct Layout: Decodable {
        struct Plan: Decodable {
            let accessory:Accessory?
            let corner:[CGFloat]?
            let quarterTurn:Bool?
            let index:Int
            let title,back,inset,motif,palette:String
            let frame:[CGFloat]
            let pet,ride:Placement
            let decor:[Placement]
            let stage:Stage
        }
        let plans:[Plan]
    }
    private struct Theme {
        let top,mid,highlight,rim,accent:Pixel
        init(_ name:String){
            switch name {
            case "blush":
                (top,mid,highlight,rim,accent)=(rgb(61,42,155),rgb(159,100,221),rgb(255,178,210),pink,rgb(255,111,177))
            case "lagoon":
                (top,mid,highlight,rim,accent)=(rgb(25,66,164),rgb(56,141,194),rgb(155,247,235),ice,rgb(255,195,51))
            case "night":
                (top,mid,highlight,rim,accent)=(rgb(28,18,104),rgb(66,57,174),rgb(211,125,217),pink,rgb(116,85,235))
            default:
                (top,mid,highlight,rim,accent)=(rgb(50,72,164),rgb(96,137,219),rgb(181,214,248),ice,rgb(159,246,42))
            }
        }
    }
    private static func graded(_ im:CGImage,pet:Bool=false,_ theme:Theme)->CGImage{
        Canvas(im).grade{p,_,_,a in
            let l=lum(p), mid=4*l*(1-l)
            if pet{
                // Leave headroom for the light spill without crushing dark markings.
                let lift=(pow(l,0.74)-l)*0.64+0.023*mid
                let white=smooth((l-0.49)/0.48)
                let bias=Pixel(0.014,0.016,0.048)*(1-l)
                let color=p+bias+Pixel(repeating:lift*(1-white)-0.072*white)
                return (color,a)
            }
            let s=max(p.x,p.y,p.z)-min(p.x,p.y,p.z)
            let base=lerp(Pixel(repeating:l),p,1.34)+Pixel(0.035,0.022,0.059)
            let neon=lerp(theme.top,theme.accent,smooth((l-0.025)*1.72))
            let pearly=lerp(neon,milk,smooth((l-0.52)*2.25))
            return (lerp(base,pearly,0.57*(1-smooth(s*2.8))),a)
        }
    }
    // Share a cool shadow, a warm paper white and a limited set of midtones.
    // Measure only opaque pixels so a narrow cutout is not exposed as a dark photo.
    private static func unified(_ im:CGImage,_ style:Int,pet:Bool=false,background:Bool=false)->CGImage {
        let sample=Canvas(im,56,56)
        var mean:Float=0,weight:Float=0
        for i in 0..<(56*56) {
            let a=Float(sample.ptr[i*4+3])/255
            guard a>0.6 else{continue}
            mean+=lum(sample.rgbAt(i*4));weight+=a
        }
        let level=mean/max(1,weight)
        let lift=min(0.102,max(-0.081,((background ? 0.52:0.49)-level)*0.35))
        let shade=rgb(57,49,129), white=rgb(255,252,236)
        let ambient=[rgb(135,183,248),rgb(240,165,211),rgb(118,221,220),rgb(146,119,223)][style]
        let accent=[rgb(196,241,93),rgb(255,183,124),rgb(253,207,106),rgb(236,173,225)][style]
        return Canvas(im).grade { p,_,_,alpha in
            let source=lum(p)
            let mid=4*source*(1-source)
            let l=clamp(source+lift*mid+(pet ? 0.046:0.025)*mid)
            let neutral=Pixel(repeating:l)
            let shadow=shade-Pixel(repeating:lum(shade))
            let natural=p-Pixel(repeating:source)
            var result=neutral+natural*(pet ? 0.94:(background ? 0.9:1.04))
            let warmth=clamp((p.x-p.z)*2.3+0.30)
            let target=lerp(ambient,accent,warmth)
            let chroma=target-Pixel(repeating:lum(target))
            let amount:Float=pet ? 0.11:(background ? 0.17:0.43)
            result+=amount*mid*chroma
            let undertone:Float=pet ? 0.16:0.29
            result+=undertone*pow(1-l,2.2)*shadow
            result+=Pixel(repeating:0.042)*(1-l)
            let softWhite=smooth((l-0.72)/0.28)
            return (lerp(result,white,softWhite*0.65),alpha)
        }
    }

    private struct Box {
        var x,y,w,h,deg:CGFloat
        let mirror:Bool
        var rad:CGFloat {deg * .pi/180}
        var extX:CGFloat {(abs(cos(rad))*w+abs(sin(rad))*h)*0.5}
        var extY:CGFloat {(abs(sin(rad))*w+abs(cos(rad))*h)*0.5}
        mutating func fit(_ ww:CGFloat,_ hh:CGFloat){
            let scale=min(1,ww/(2*extX),hh/(2*extY))
            w*=scale; h*=scale
        }
        mutating func confine(_ margin:CGFloat){
            x=limit(x,extX+margin,W-extX-margin)
            y=limit(y,extY+margin,H-extY-margin)
        }
        func project(_ point:[CGFloat])->CGPoint {
            let u=(point[0]-0.5)*w*(mirror ? -1:1),v=(point[1]-0.5)*h
            return CGPoint(x:x+u*cos(rad)-v*sin(rad),y:y+v*cos(rad)+u*sin(rad))
        }
        var report:[Double] {[x,y,w,h,deg].map{Double($0.rounded())}}
        func draw(_ canvas:Canvas,_ im:CGImage,_ tint:Pixel?=nil,_ amount:CGFloat=0.9,_ blur:CGFloat=42,_ dy:CGFloat=0){
            canvas.place(im,x,y,w,deg,h:h,mirror:mirror,shadow:tint,amount:amount,blur:blur,dy:dy)
        }
        func drawRelative(to canvas:Canvas,_ image:CGImage,dx:CGFloat,dy:CGFloat) {
            canvas.place(image,x+dx,y+dy,w,deg,h:h,mirror:mirror)
        }
        static func fromPlan(_ b:[CGFloat],mirror:Bool=false)->Box {
            Box(x:b[0],y:b[1],w:b[2],h:b[3],deg:b[4],mirror:mirror)
        }
    }
    private static func contacts(_ canvas:Canvas,_ hero:Box,_ ride:Box,_ prop:CGImage,_ soles:[[CGFloat]],_ matte:Canvas) {
        // Multiply after the rim so contact remains legible. Intersect the projected
        // platform with the complement of the actual animal, never the bounding box.
        let scale=hero.w/1080,rad=ride.rad
        let ca=cos(rad),sa=sin(rad)
        for uv in soles {
            let paw=hero.project(uv)
            let x=Int(paw.x.rounded()),y=Int(paw.y.rounded())
            let rx=Int(ceil(152*scale)),ry=Int(ceil(86*scale))
            let patch=Canvas(2*rx,2*ry)
            ride.drawRelative(to:patch,prop,dx:CGFloat(rx-x),dy:CGFloat(ry-y))
            for j in 0..<patch.height {for i in 0..<patch.width {
                let k=4*(j*patch.width+i)
                let xx=x-rx+i,yy=y-ry+j
                guard patch.ptr[k+3]>0, xx>=0,yy>=0,xx<canvas.width,yy<canvas.height else {continue}
                let index=(yy*canvas.width+xx)*4
                let coverage=Float(patch.ptr[k+3])/255*(1-Float(matte.ptr[index+3])/255)
                if coverage<=0 {continue}
                let dx=(CGFloat(i-rx)-6)/scale,dy=CGFloat(j-ry)/scale
                let u=Float(dx*ca+dy*sa),v=Float(dy*ca-dx*sa)-5
                let fall=exp(-u*u/6700-v*v/1040)*0.25
                let core=exp(-u*u/1700-v*v/123)*0.56
                let paper=canvas.rgbAt(index)
                canvas.put(index,lerp(paper,paper*Pixel(0.15,0.08,0.32),coverage*(core+fall)))
            }}
        }
    }

    // Reintroduce local contrast only in the opaque part of the animal. The
    // pre-film reference already includes any fitted accessories, so this cannot
    // replace lenses or a hat with fur. A feathered transition keeps outer bloom.
    private static func protectCoat(_ developed:CGImage,base:Canvas,matte:Canvas,face:CGPoint,hero:Box)->(CGImage,Row) {
        let out=Canvas(developed),soft=base.blur(2)
        let radius=max(130,Float(min(hero.w,hero.h))*0.22)
        var n=0,white=0,before=0,after=0
        for y in 0..<base.height { for x in 0..<base.width {
            let k=4*(y*base.width+x)
            guard matte.ptr[k+3]>92 else { continue }
            let alpha=Float(matte.ptr[k+3])/255
            let interior=smooth((alpha-0.36)/0.62)
            let ref=base.rgbAt(k),film=out.rgbAt(k)
            let l=lum(ref),hot=smooth((l-0.55)/0.31)
            let dx=(Float(x)-Float(face.x))/radius,dy=(Float(y)-Float(face.y))/(radius*0.88)
            let eyes=exp(-(dx*dx+dy*dy))
            let detail=lerp(soft.rgbAt(k),ref,0.32+0.46*eyes)
            let toward=max(0.67*hot,0.53*eyes)
            let result=lerp(film,detail,interior*toward)
            out.put(k,result)
            if alpha>0.91 {
                n+=1
                if l>=0.76 {white+=1}
                if lum(film)>0.978 {before+=1}
                if lum(result)>0.978 {after+=1}
            }
        }}
        let stats:Row=["opaquePixels":n,"lightPixels":white,"highlightsBefore":before,"highlightsAfter":after,"threshold":0.978]
        return (out.image,stats)
    }
    private static func bounds(_ mask:Canvas)->[Int]{
        var l=mask.width,r=0,t=mask.height,b=0
        for y in 0..<mask.height {for x in 0..<mask.width where mask.ptr[(y*mask.width+x)*4+3]>15{
            l=min(l,x);t=min(t,y);r=max(r,x);b=max(b,y)
        }}
        guard l<=r && t<=b else {return [0,0,0,0]}
        return [l,t,mask.width-r-1,mask.height-b-1]
    }
    private static func verify(_ image:CGImage) throws ->Row{
        let animal=VNRecognizeAnimalsRequest(), pose=VNDetectAnimalBodyPoseRequest()
        do {
            try VNImageRequestHandler(cgImage:image).auditedPerform([animal,pose])
            guard let animals=animal.results,let poses=pose.results else {
                try VisionAudit.missing("No response to the final animal and pose requests")
            }
            let labels=animals.compactMap{$0.labels.first?.identifier}
            let confidences=animals.compactMap{$0.labels.first?.confidence}
            let boxes=animals.filter{($0.labels.first?.confidence ?? 0)>=0.22}.map{$0.boundingBox}
            var distinct=[CGRect]()
            for box in boxes {
                let overlap=distinct.contains { old in
                    let common=old.intersection(box)
                    let area=common.isNull ? 0:common.width*common.height
                    let union=old.width*old.height+box.width*box.height-area
                    return area>0.58*union
                }
                if !overlap {distinct.append(box)}
            }
            let joints=try poses.map{ observation in
                try VisionAudit.read("animalPoints") { try observation.recognizedPoints(.all) }.values.filter{$0.confidence>0.05}.count
            }
            let count=joints.filter{$0>=10}.count
            return ["status":"ok","labels":labels,"joints":joints,"confidences":confidences,
                    "animalCount":distinct.count,"poseCount":count,"multipleAnimals":distinct.count>1 || count>1]
        }catch{try VisionAudit.stop("render recognition",error)}
    }
    private static func verifyIsolated(_ source:CGImage) throws ->Row{
        let ratio=min(1,1024/CGFloat(max(source.width,source.height)))
        let w=Int((CGFloat(source.width)*ratio).rounded()),h=Int((CGFloat(source.height)*ratio).rounded())
        let pad=max(36,max(w,h)/12)
        let flat=Canvas(w+2*pad,h+2*pad)
        fill(flat,rgb(172,174,178))
        flat.place(source,CGFloat(flat.width)/2,CGFloat(flat.height)/2,CGFloat(w))
        return try verify(flat.image)
    }
    private static func render(_ plan:Layout.Plan, _ table:[String:Asset], _ source:[String:String], _ folder:URL,_ dest:URL) throws ->Row{
        let theme=Theme(plan.palette)
        let canvas=Canvas(1800,2400)
        var provenance=[String:String]()
        func asset(_ id:String) throws -> CGImage {
            guard let a=table[id] else {throw Problem.invalid}
            provenance[id]=a.origin
            if let box=a.box {
                guard let input=source[a.origin] else {throw Problem.invalid}
                return try normalizedCrop(read(input),box)
            }
            guard let file=a.file else {throw Problem.invalid}
            return try read(folder.appendingPathComponent(file).path)
        }
        func harmonize(_ image:CGImage,pet:Bool=false,background:Bool=false)->CGImage {
            let stage=plan.stage
            return unified(image,stage.style,pet:pet,background:background)
        }
        let style=plan.stage.style
        let fixed=plan.back=="fixed" && plan.inset=="fixed"
        let ground=fixed ? walkPaper(style,1800,2400):(try asset(plan.back))
        let skyPhoto=fixed ? ground:(try asset(plan.inset))
        let back=fixed ? ground:paperScene(ground,style,false,1800,2400)
        canvas.place(back,900,1200,1800)
        let f=plan.frame
        let pw=limit(f[2],620,995)*1.8,ph=limit(f[3],485,850)*2.4
        let inset=fixed ? walkPaper(style,Int(pw),Int(ph)):paperScene(skyPhoto,style,true,Int(pw),Int(ph))
        if style==1 || style==0 {
            canvas.place(inset,style==1 ? 1185:1210,style==1 ? 1210:900,pw*0.96,style==1 ? 11:19,h:ph*0.94,border:25,borderColor:milk,shadow:ice,amount:0.86,blur:40,alpha:0.69)
        }
        canvas.place(inset,f[0]*1.8,f[1]*2.4,pw,f[4],h:ph,border:26,borderColor:milk,shadow:theme.rim,amount:0.95,blur:45,alpha:0.95)
        if !fixed {OrbitArt.trails(canvas,skyPhoto,ground,style)}
        let material=try asset(fixed ? plan.ride.id:plan.motif)
        let sparks=[storySpark(material,milk,5),storySpark(material,yellow,5),storySpark(material,milk,4)]
        var state=UInt64(17+plan.index)
        func rand()->CGFloat{
            state=state &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat(state>>40)/16777216
        }
        var points:[CGPoint]=[]
        for _ in 0..<(fixed ? 170:520){
            if points.count==(fixed ? 34:86){break}
            let p=CGPoint(x:54+rand()*1692,y:52+rand()*2260)
            if fixed && p.x>380 && p.x<1420 && p.y>350 && p.y<1740 {continue}
            if points.contains(where:{hypot(p.x-$0.x,p.y-$0.y)<(fixed ? 153:106)}) {continue}
            let i=points.count%6==0 ? 1:(points.count%4==0 ? 2:0)
            let size=(i==1 ? 111:46)+rand()*84
            if !fixed && points.count%3==1 {
                canvas.place(sparks[2],p.x+55,p.y+33,65,-5,shadow:ice,amount:0.92,blur:18)
            }
            canvas.place(sparks[i],p.x,p.y,size,rand()*36-18,shadow:i==1 ? yellow:milk,amount:0.95,blur:24)
            points.append(p)
        }
        if !fixed,let slot=plan.corner, slot.count==3 {
            let orb=storyGlobe(skyPhoto,ground,style)
            canvas.place(orb,slot[0]*1.8,slot[1]*2.4,slot[2]*1.8,shadow:ice,amount:0.97,blur:66,pixel:true)
        }
        let isolatedImage=try asset(plan.pet.id)
        let isolated=try verifyIsolated(isolatedImage)
        let pet=graded(isolatedImage,pet:true,theme)
        let spec=plan.pet
        let hero=Box.fromPlan(plan.stage.hero,mirror:spec.flip)
        let face=hero.project(table[spec.id]!.face!)
        let mask=Canvas(1800,2400)
        hero.draw(mask,pet)
        let margins=bounds(mask)
        // A failed placement is a candidate rejection. Keep the evidence for the
        // planner to try other solutions instead of terminating the whole batch.
        let r=plan.ride
        let prop=glazedProp(try asset(r.id),style,plan.quarterTurn ?? false,plan.stage.family ?? "")
        let ride=Box.fromPlan(plan.stage.base)
        let thumb=Canvas(180,240)
        thumb.place(prop,ride.x/10,ride.y/10,ride.w/10,ride.deg,h:ride.h/10)
        var decorations=[Row]()
        var reserved=[(CGFloat,CGFloat,CGFloat)]()
        if let slot=plan.corner,slot.count==3 {
            reserved.append((slot[0]*1.8,slot[1]*2.4,slot[2]*0.9))
        }
        for d in plan.decor{
            let item=harmonize(graded(try asset(d.id),theme))
            let w=limit(d.width,138,510)
            var tile=Box(x:d.x,y:d.y,w:w,h:w*CGFloat(item.height)/CGFloat(item.width),deg:d.degrees,mirror:false)
            tile.fit(486,462)
            tile.confine(30)
            // Reserve visible space around the face, the platform and existing accents.
            // Test the visible cutout on the final silhouette, including slim areas
            // near the paws. Shadows may overlap, physical stickers stay separate.
            let dots=Canvas(item,18,18)
            var solid=[[CGFloat]]()
            for yy in 0..<18 {for xx in 0..<18 where dots.ptr[4*(yy*18+xx)+3]>90 {
                solid.append([(CGFloat(xx)+0.5)/18,(CGFloat(yy)+0.5)/18])
            }}
            func visible(_ box:Box)->Bool{
                guard solid.count>=12,hypot(face.x-box.x,face.y-box.y)>max(220,box.extX+78) else{return false}
                let radius=0.84*max(box.extX,box.extY)
                for (x,y,r) in reserved where hypot(box.x-x,box.y-y)<r*0.84+radius+10 {return false}
                var hit=0
                for uv in solid {
                    let p=box.project(uv)
                    guard p.x>=0,p.y>=0,p.x<W,p.y<H else{return false}
                    let k=(Int(p.y)*1800+Int(p.x))*4
                    let t=(Int(p.y/10)*180+Int(p.x/10))*4
                    if mask.ptr[k+3]>40 || thumb.ptr[t+3]>104 {hit+=1}
                }
                return hit*100<=solid.count*17
            }
            if !visible(tile){
                let start=tile
                let edge:CGFloat=start.x<900 ? 215:1585
                let other:CGFloat=1800-edge
                let positions:[(CGFloat,CGFloat)] = [
                    (edge,2160),(edge,1630),(other,2140),(edge,290),(other,340),
                    (edge,950),(other,1060),(other,1810),(900,2190),
                    (edge,1260),(other,1320),(edge,660),(other,630),(900,185),
                    (510,2200),(1290,2200),(550,188),(1250,188),
                    (148,550),(1650,1480),(472,410),(1320,466),(822,2110),
                    (138,1080),(1660,770),(224,1880),(1550,1980),(1120,2280),
                    (610,2280),(110,1360),(1640,530),(1130,144)]
                let ranked=positions.sorted{ hypot($0.0-start.x,$0.1-start.y)<hypot($1.0-start.x,$1.1-start.y) }
                search: for factor:CGFloat in [1.0,0.84,0.68,0.54] {
                    for (x,y) in ranked {
                        tile=start
                        tile.x=x;tile.y=y;tile.w*=factor;tile.h*=factor
                        tile.confine(38)
                        if visible(tile){break search}
                    }
                }
            }
            if !visible(tile){
                // A sampled star motif remains an input even when its cutout has no free spot.
                if d.id != plan.motif && d.id != plan.ride.id {provenance.removeValue(forKey:d.id)}
                decorations.append(["id":d.id,"status":"occluded"])
                continue
            }
            let tileTone=Canvas(item,28,28)
            var level:Float=0,weight:Float=0
            for k in stride(from:0,to:28*28*4,by:4) {
                level+=lum(tileTone.rgbAt(k));weight+=Float(tileTone.ptr[k+3])/255
            }
            let pale=level/max(1,weight)>0.59 && lum(canvas.at(Int(tile.x),Int(tile.y)))>0.55
            // A light paper lip keeps small cutouts readable in the busy field.
            let matte=Canvas(item,164,164).grade{_,_,_,a in (milk,a)}
            let lip=max(5,min(10,tile.w*0.03))
            for n in 0..<10 {
                let phi=CGFloat(n)*CGFloat.pi/5
                canvas.place(matte,tile.x+lip*cos(phi),tile.y+lip*sin(phi),tile.w,tile.deg,h:tile.h,alpha:0.80)
            }
            tile.draw(canvas,item,pale ? violet:theme.rim,0.88,0.12*tile.w+12)
            reserved.append((tile.x,tile.y,max(tile.extX,tile.extY)))
            decorations.append(["id":d.id,"actual":tile.report])
        }
        // Interleave smaller charms with actual photos. Use a low-resolution
        // occupancy map so the perimeter becomes dense even for a narrow pose.
        var ornaments=[Row]()
        if !fixed {
            let hue:[Pixel]=[rgb(253,41,143),rgb(6,222,234),rgb(255,184,12),
                             rgb(178,240,22),rgb(158,90,254),rgb(255,89,54)]
            let light:[Pixel]=[rgb(255,143,202),rgb(43,118,249),yellow,
                               rgb(39,183,135),pink,rgb(255,191,50)]
            let names=["heart","flower","star","bubble","flash"]
            let body=Canvas(mask.image,180,240)
            var field=[Bool](repeating:false,count:180*240)
            for i in 0..<field.count {field[i]=body.ptr[i*4+3]>62 || thumb.ptr[i*4+3]>105}
            let anchors:[(CGFloat,CGFloat)] = [(168,1430),(1550,1870),(890,2260),(1520,685),
                            (103,885),(720,120),(1560,2280),(1770,1170),(180,2220),
                            (1000,165),(1510,1670),(90,300),(490,2160),(1680,340)]
            let kinds=[0,1,2,3,0,4,1,2,3,1,0,4,2,3,1,4,0,2,3,4,1,0,4,2,3,4]
            let radii:[CGFloat]=[154,144,131,128,112,104,100,96,91,90,84,83,81,79,74,71,68,65,63,61,56,54,51,50,46,43]
            var visited=[(CGFloat,CGFloat,CGFloat)]()
            for k in 0..<kinds.count {
                let kind=kinds[k],r=radii[k]
                let anchor=anchors[(k+style*3)%anchors.count]
                var best:CGFloat = -.infinity, px:CGFloat=0,py:CGFloat=0
                let margin:CGFloat=(k%6==1 || k%7==4) ? 0.48:0.96
                for _ in 0..<320 {
                    let x=rand()*1800,y=rand()*2400
                    if min(x,1800-x,y,2400-y)<margin*r {continue}
                    if hypot(face.x-x,face.y-y)<235+r {continue}
                    if reserved.contains(where:{hypot($0.0-x,$0.1-y)<(0.81*$0.2+r)}) {continue}
                    if visited.contains(where:{hypot($0.0-x,$0.1-y)<(0.94*$0.2+r)}) {continue}
                    var hit=0,inside=0
                    for a in -2...2 { for b in -2...2 where a*a+b*b<=5 {
                        let u=Int((x+CGFloat(a)*r*0.41)/10)
                        let v=Int((y+CGFloat(b)*r*0.41)/10)
                        if u>=0 && v>=0 && u<180 && v<240 {
                            inside+=1
                            if field[v*180+u] {hit+=1}
                        }
                    }}
                    if hit*5>inside || inside<12 {continue}
                    let target=hypot(anchor.0-x,anchor.1-y)
                    let spread=visited.map{hypot($0.0-x,$0.1-y)-$0.2}.min() ?? 500
                    let score=min(430,spread)*0.24-target*0.34-CGFloat(hit)*21
                    if score>best {best=score;px=x;py=y}
                }
                guard best.isFinite else{continue}
                let pal=(k*5+style*2+k/6)%hue.count
                let sky=k%2==0
                let gem=OrbitArt.charm(sky ? skyPhoto:ground,kind,hue[pal],light[pal])
                let width=r*2.35,angle=rand()*60-30
                canvas.place(gem,px,py,width,angle,shadow:violet,amount:0.92,blur:r*0.21,dy:8)
                canvas.place(gem,px,py,width,angle,shadow:light[pal],amount:0.55,blur:r*0.22)
                if k%3 != 1 {
                    canvas.place(sparks[2],px-r*0.46,py-r*0.54,r*0.81,-6,shadow:milk,amount:0.9,blur:18)
                }
                visited.append((px,py,r))
                ornaments.append(["plate":sky ? "inset":"back","shape":names[kind],
                                  "placement":[px,py,width,angle]])
            }
        }
        let visibility=StoryVisibility(canvas,thumb,mask)
        visibility.separate(canvas)
        let shadow=visibility.correction < -0.12 ? rgb(62,40,139):theme.rim
        ride.draw(canvas,prop,shadow,0.78,65,18)
        hero.draw(canvas,pet,violet,0.49,35,12)
        hero.draw(canvas,pet,theme.rim,0.44,24)
        contacts(canvas,hero,ride,prop,plan.stage.soles,mask)
        if let a=plan.accessory {
            let item=try asset(a.id)
            let point=hero.project(a.at)
            let w=hero.w*a.width
            let height=w*CGFloat(item.height)/CGFloat(item.width)
            let y=point.y-(a.glasses ? 0:height*0.35)
            canvas.place(item,point.x,y,w,hero.deg+(hero.mirror ? -a.angle:a.angle),mirror:hero.mirror,shadow:theme.rim,amount:0.55,blur:16,alpha:a.glasses ? 0.78:1)
        }
        try Task.checkCancellation()
        let developed=finishStory(film(canvas,faceXY:face),style,face)
        let (final,exposure)=protectCoat(developed,base:canvas,matte:mask,face:face,hero:hero)
        let slug=String(format:"scene-%02d",plan.index)
        let small=Canvas(final,750,1000).image
        try save(final,dest.appendingPathComponent(slug+".png").path)
        let full=try verify(final),thumbnail=try verify(small)
        let multi=[full,thumbnail,isolated].contains{($0["multipleAnimals"] as? Bool)==true}
        var report:Row=["file":slug+".png","title":plan.title,"marginsLTRB":margins,"pet":hero.report,
                "ride":ride.report,"decor":decorations,"sources":provenance,
                "full":full,"thumbnail":thumbnail,"isolated":isolated,
                "multipleAnimals":multi,"fixedSky":fixed,"coatExposure":exposure,
                "withinMargins":margins.allSatisfy{$0>70}]
        if !fixed {report["orbitCharms"]=ornaments}
        let proof=Canvas(1800,2400)
        ride.draw(proof,prop)
        report["composition"]=visibility.evaluate(final)
        report["supportChecks"]=plan.stage.soles.map { uv -> Row in
            let foot=hero.project(uv)
            var hits=0,near=0
            for j in 8...36 {for i in -12...12 {
                let x=Int(foot.x.rounded())+i,y=Int(foot.y.rounded())+j
                if x>=0 && x<1800 && y>=0 && y<2400 && proof.ptr[(y*1800+x)*4+3]>=128 {
                    hits+=1
                    if j<=15 {near+=1}
                }
            }}
            var pawPixels=0
            for j in -20...4 { for i in -12...12 {
                let x=Int(foot.x.rounded())+i,y=Int(foot.y.rounded())+j
                if x>=0 && x<1800 && y>=0 && y<2400 && mask.ptr[(y*1800+x)*4+3]>=128 {
                    pawPixels+=1
                }
            }}
            let supported=hits*100>=725*65 && near>=100 && pawPixels>=12
            return ["point":[foot.x,foot.y],"occupied":hits,"total":725,
                    "petOpaquePixels":pawPixels,"nearSupport":near,"supported":supported]
        }
        return report
    }
    static func renderStage(_ root:URL) throws {
        func parse<T:Decodable>(_ file:String)throws->T{
            try JSONDecoder().decode(T.self,from:Data(contentsOf:root.appendingPathComponent(file)))
        }
        let catalog:[Original]=try parse("manifest.json")
        let source=Dictionary(uniqueKeysWithValues:catalog.map{($0.id,$0.path)})
        let pool:[Asset]=try parse("pool.json")
        let lookup=Dictionary(uniqueKeysWithValues:pool.map{($0.id,$0)})
        let scenes:Layout=try parse("layout.json")
        guard (1...4).contains(scenes.plans.count),Set(scenes.plans.map{$0.index}).count==scenes.plans.count,
              scenes.plans.allSatisfy({ plan in
                  guard plan.index>0,(0..<4).contains(plan.stage.style),plan.frame.count==5,
                        (plan.back=="fixed")==(plan.inset=="fixed"),plan.stage.hero.count==5,
                        plan.stage.base.count==5,!plan.stage.soles.isEmpty,
                        plan.stage.soles.allSatisfy({$0.count==2}),
                        lookup[plan.pet.id]?.face?.count==2 else {return false}
                  var used=[plan.pet.id,plan.ride.id]+plan.decor.map{$0.id}
                  if plan.back != "fixed" {used += [plan.back,plan.inset,plan.motif]}
                  if let a=plan.accessory {
                      guard a.at.count==2 else {return false}
                      used.append(a.id)
                  }
                  return used.allSatisfy { id in
                      guard let entry=lookup[id],source[entry.origin] != nil else {return false}
                      return entry.box?.count==4 || entry.file != nil
                  }
              }) else {throw Problem.invalid}
        let dest=root.appendingPathComponent("result",isDirectory:true)
        try FileManager.default.createDirectory(at:dest,withIntermediateDirectories:true)
        var checks=[Row]()
        for plan in scenes.plans {
            try Task.checkCancellation()
            let check = try autoreleasepool { try render(plan,lookup,source,root,dest) }
            checks.append(check)
        }
        try put(checks,dest.appendingPathComponent("checks.json"))
    }
}
