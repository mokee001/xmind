import Foundation
import CoreGraphics

@available(iOS 17.0, macOS 14.0, *)
extension PetPlanetTemplate {
    // Only album pixels, lighting and frames are used. The texture of the orb is
    // projected from a selected landscape, never from a sample of a previous run.
    static func storyGlobe(_ sky:CGImage,_ land:CGImage,_ style:Int)->CGImage {
        let a=Canvas(sky,91,65),b=Canvas(land,91,65),out=Canvas(68,68)
        var samples=[Float]()
        for j in 0..<65 {for i in 0..<91 {
            samples.append(0.63*lum(a.at(i,j))+0.37*lum(b.at(i,j)))
        }}
        let threshold=samples.sorted()[samples.count*55/100]
        let sea=[rgb(27,158,249),rgb(218,68,237),rgb(31,201,241),rgb(31,139,249)][style]
        let field=[rgb(93,244,36),rgb(239,236,85),rgb(255,176,83),rgb(104,245,48)][style]
        for j in 0..<68 {for i in 0..<68 {
            let x=(Float(i)-33.5)/32,y=(Float(j)-33.5)/32
            let r=x*x+y*y
            if r>1 {continue}
            let z=sqrt(1-r)
            let u=Int(45+atan2(x,z)*25),v=Int(32+asin(y)*18)
            let l=samples[v*91+u]
            let tone=lerp(sea,field,smooth(0.48+(l-threshold)*64))
            let h=0.56+0.52*z-0.18*y-0.11*x
            let spec=exp(-pow(x+0.43,2)*48-pow(y+0.51,2)*62)
            let edge=lerp(rgb(12,30,88),tone*h,smooth((1-r)*5.6))
            out.put((j*68+i)*4,edge+Pixel(repeating:1.2*spec))
        }}
        return out.image
    }
    static func paperScene(_ source:CGImage,_ style:Int,_ sky:Bool,_ width:Int,_ height:Int)->CGImage {
        let sx=CGFloat(source.width),sy=CGFloat(source.height)
        let scale=max(CGFloat(width)/sx,CGFloat(height)/sy)
        let plate=Canvas(width,height)
        plate.place(source,CGFloat(width)/2,CGFloat(height)/2,sx*scale)
        let soft=plate.blur(sky ? 14:10)
        let mini=Canvas(soft.image,36,48)
        let values=(0..<(36*48)).map{lum(mini.rgbAt(4*$0))}.sorted()
        let middle=values[values.count/2],span=max(0.23,values[values.count*9/10]-values[values.count/10])
        let high=[rgb(68,100,192),rgb(69,57,152),rgb(20,87,176),rgb(19,12,83)][style]
        let low=[rgb(190,219,251),rgb(246,175,222),rgb(152,238,255),rgb(112,82,207)][style]
        let horizon=[rgb(136,195,61),rgb(250,173,212),rgb(116,202,93),rgb(103,94,206)][style]
        return soft.grade {p,x,y,a in
            let l=lum(p)
            let delta=max(-0.75,min(0.75,(l-middle)/span))
            let t=smooth(0.06+y*1.06+delta*0.23)
            let airy=lerp(high,low,t)
            let detail=(p-Pixel(repeating:l))*0.25+Pixel(repeating:delta*0.245)
            let vapour=smooth((delta-0.20)*2.4)*smooth(y*1.9+0.10)
            let white:Float=style==3 ? 0.24:0.72
            var result=lerp(airy+detail,milk,white*vapour)
            if !sky {
                let horizonMix=smooth((y-0.53)*2.97)
                let texture=lerp(horizon,p,style==1 ? 0.29:0.64)
                let landscape=texture+Pixel(repeating:delta*0.21)
                result=lerp(result,landscape,horizonMix)
            }
            return (result,a)
        }
    }
    static func glazedProp(_ src:CGImage,_ style:Int,_ quarter:Bool,_ family:String)->CGImage {
        let raw:CGImage
        if quarter {
            let c=Canvas(src.height,src.width)
            c.place(src,CGFloat(c.width)/2,CGFloat(c.height)/2,CGFloat(src.width),-90)
            raw=c.image
        } else {raw=src}
        let key=[rgb(162,250,29),rgb(255,198,68),rgb(255,210,27),rgb(243,55,177)][style]
        let dark=[rgb(0,102,82),rgb(174,66,97),rgb(203,82,6),rgb(39,15,106)][style]
        let strength:Float=family=="platter" ? 0.31:(family=="blossom" ? 0.57:0.61)
        return Canvas(raw).grade{p,_,y,a in
            let l=lum(p),s=max(p.x,p.y,p.z)-min(p.x,p.y,p.z)
            let dye=lerp(dark,key,smooth((l-0.01)*1.75))
            let glazed=lerp(dye,milk,0.79*smooth((l-0.56)*2.16))
            let natural=Pixel(repeating:l)+(p-Pixel(repeating:l))*1.25
            let tone=lerp(natural,glazed,strength*(1-0.21*s))
            let light=Float(0.055)*(1-y)-smooth((l-0.65)*2.84)*0.045
            return (tone+Pixel(repeating:light),a)
        }
    }
    // Shape the selected detail into five luminous lobes. Preserve variations in its
    // original alpha and tone while avoiding rectangular tile edges.
    static func storySpark(_ source:CGImage,_ tint:Pixel,_ count:Int)->CGImage {
        let sample=Canvas(source,52,100)
        let stamp=Canvas(62,108)
        for j in 0..<108 {for i in 0..<62 {
            let t=Float(j)/108
            let width=2+min(1,t*1.60)*28
            let q=(Float(i)-31)/width
            if abs(q)>=1 {continue}
            let k=(Int(t*99)*52+Int(25.5+q*25))*4
            let alpha=Float(sample.ptr[k+3])/255
            let p=sample.rgbAt(k)
            let v=lerp(tint,milk,lum(p)*0.23)
            stamp.put(4*(j*62+i),v,alpha)
        }}
        let out=Canvas(208,208)
        for i in 0..<count {
            let r=CGFloat(i)*CGFloat.pi*2/CGFloat(count)
            out.place(stamp.image,104+30*sin(r),104-30*cos(r),count==5 ? 83:54,CGFloat(i)*360/CGFloat(count),h:124)
        }
        return out.image
    }
    // A single exposure pass. It controls the series by scene intent, without
    // referring to any other output or performing manual post-selection.
    static func finishStory(_ im:CGImage,_ style:Int,_ face:CGPoint)->CGImage {
        let sample=Canvas(im,180,240)
        let y=(0..<43200).map{lum(sample.rgbAt(4*$0))}.sorted()
        let desired:[Float]=[0.69,0.698,0.67,0.505]
        let whites:[Float]=[0.218,0.20,0.17,0.138]
        let q=y[Int(Float(y.count)*(1-whites[style]))]
        let pivot=Float(0.904)
        let gain=max(-0.12,min(0.14,pivot-q))
        func lift(_ l:Float,_ exposure:Float)->Float{
            let near=smooth((l-0.18)/max(0.15,q-0.18))
            let taper=1-smooth((l-q)/max(0.02,1-q))
            let mids=sin(min(1,l/max(0.1,q))*Float.pi)
            return clamp(l+gain*near*taper+exposure*mids)
        }
        var a:Float = -0.155,b:Float = 0.155
        for _ in 0..<10 {
            let mid=(a+b)*0.5
            let mean=y.reduce(Float(0)){$0+lift($1,mid)}/Float(y.count)
            if mean<desired[style] {a=mid} else {b=mid}
        }
        let amount=(a+b)*0.5
        let mapped=(0...1024).map{lift(Float($0)/1024,amount)}
        return Canvas(im).grade { p,x,y,opacity in
            let l=clamp(lum(p)),target=mapped[Int(l*1024)]
            let dx=(x*1800-Float(face.x))/215,dy=(y*2400-Float(face.y))/184
            let protect=1-0.76*exp(-dx*dx-dy*dy)
            let bias=Pixel(repeating:(target-l)*protect)
            let shadows=Pixel(0.012,0.004,0.027)*pow(1-l,3)
            let vivid=(p-Pixel(repeating:l))*0.07
            return (p+bias+shadows+vivid,opacity)
        }
    }


    // Measure in a 3:4 thumbnail. The two mattes come from the actual transforms,
    // with no shadow, glow or decoration baked into their alpha.
    struct StoryVisibility {
        let w=180, h=240
        let prop:Canvas, body:Canvas
        let backgroundLuma:Float, propLuma:Float, correction:Float

        init(_ base:Canvas,_ support:Canvas,_ pet:Canvas) {
            prop=support
            body=Canvas(pet.image,w,h)
            let ground=Canvas(base.image,w,h)
            var foreground:Float=0, background:Float=0, count:Float=0
            for k in stride(from:0,to:4*w*h,by:4) where support.ptr[k+3]>185 && body.ptr[k+3]<80 {
                foreground+=lum(support.rgbAt(k))*255/Float(support.ptr[k+3])
                background+=lum(ground.rgbAt(k))
                count+=1
            }
            propLuma=foreground/max(1,count)
            backgroundLuma=background/max(1,count)
            // Negative for light-on-light, positive for dark-on-dark. Contrast is
            // local to the prop. Never replace the scene with a uniform colour.
            let collision=1-smooth((abs(backgroundLuma-propLuma)-0.04)/0.31)
            let darken = propLuma>=0.53 || (propLuma>0.40 && propLuma>=backgroundLuma)
            correction=collision*(darken ? -0.58:0.48)
        }

        func separate(_ base:Canvas) {
            guard abs(correction)>0.008 else{return}
            let field=prop.blur(10), tone=correction<0 ? rgb(45,38,132):rgb(172,230,255)
            let gain=abs(correction)
            // A blurred alpha overlay keeps the silhouette soft and the distant paper edge intact.
            let layer=Canvas(w,h)
            for k in stride(from:0,to:4*w*h,by:4) {
                let amount=gain*smooth(Float(field.ptr[k+3])/132)
                if amount>0 { layer.put(k,tone,amount) }
            }
            base.place(layer.image,CGFloat(base.width)/2,CGFloat(base.height)/2,CGFloat(base.width))
        }

        // Find 8-connected components in thumbnail space. Measuring both the full
        // and visible prop avoids rewarding fragments joined by the pet or glow.
        private func largest(_ pixels:[Bool])->Int {
            var rest=pixels, pending=[Int](), best=0
            for start in rest.indices where rest[start] {
                rest[start]=false
                pending.append(start)
                var size=0
                while let k=pending.popLast() {
                    size+=1
                    let x=k%w, y=k/w
                    for j in max(0,y-1)...min(h-1,y+1) {
                        for i in max(0,x-1)...min(w-1,x+1) {
                            let m=j*w+i
                            if rest[m] { rest[m]=false;pending.append(m) }
                        }
                    }
                }
                best=max(best,size)
            }
            return best
        }

        func evaluate(_ image:CGImage)->[String:Any] {
            let picture=Canvas(image,w,h), n=w*h
            let solid=(0..<n).map{prop.ptr[4*$0+3]>=128}
            let pet=(0..<n).map{body.ptr[4*$0+3]>=114}
            let visible=(0..<n).map{solid[$0] && !pet[$0]}
            let count=visible.filter{$0}.count,total=solid.filter{$0}.count
            var edges=0,distinct=0,blown=0,lower=0
            var brightness=0.0,colour=0.0,background=0.0
            var minX=w,maxX = -1
            for i in 0..<n where visible[i] {
                let x=i%w,y=i/w
                minX=min(minX,x);maxX=max(maxX,x)
                if y>=h/2 {lower+=1}
                if lum(picture.rgbAt(4*i))>0.955 {blown+=1}
                if x<4 || x>=w-4 || y<4 || y>=h-4 {continue}
                // Compare a point just inside the shape with one outside the bloom.
                // Edges beside the animal and thin holes are excluded.
                for step in [-w,-1,1,w] {
                    guard visible[i-step],!solid[i+step],!pet[i+step],
                          !solid[i+2*step],!pet[i+2*step],!solid[i+3*step],!pet[i+3*step] else{continue}
                    let inner=picture.rgbAt(4*(i-step)),outer=picture.rgbAt(4*(i+3*step))
                    let light=abs(lum(inner)-lum(outer))
                    let delta=(inner-Pixel(repeating:lum(inner)))-(outer-Pixel(repeating:lum(outer)))
                    let chroma=sqrt((delta.x*delta.x+delta.y*delta.y+delta.z*delta.z)/3)
                    brightness+=Double(light);colour+=Double(chroma);background+=Double(lum(outer));edges+=1
                    if light>=0.10 || (light>=0.05 && chroma>=0.10) || chroma>=0.19 {distinct+=1}
                }
            }
            func share(_ a:Int,_ b:Int)->Double {Double(a)/Double(max(1,b))}
            let area=share(count,n),petArea=share(pet.filter{$0}.count,n)
            let span=share(max(0,maxX-minX+1),w),fraction=share(count,total)
            let connected=share(largest(visible),count),rawConnected=share(largest(solid),total)
            let edgeRatio=share(distinct,edges),hot=share(blown,count)
            let light=brightness/Double(max(1,edges)),color=colour/Double(max(1,edges))
            let lowerArea=share(lower,n)
            var reasons=[String]()
            if petArea<0.082 {reasons.append("pet_too_small")}
            if area<0.064 || span<0.42 || lowerArea<0.036 {reasons.append("prop_too_small")}
            if fraction<0.36 {reasons.append("prop_occluded")}
            if connected<0.60 || rawConnected<0.76 {reasons.append("prop_fragmented")}
            if edges<45 || edgeRatio<0.30 || (light<0.055 && color<0.090) {reasons.append("prop_low_contrast")}
            if hot>0.52 {reasons.append("prop_overexposed")}
            // Reward a readable silhouette across the frame. Subtract the two
            // thinnest tails of the distribution so a stray pixel cannot earn width.
            var columns=[Int](repeating:0,count:w)
            for i in 0..<n where pet[i] {columns[i%w]+=1}
            let trim=Int(0.02*Double(columns.reduce(0,+)))
            func trimmed(_ cols:[Int])->Int {
                var sum=0
                for (x,c) in cols.enumerated() {sum+=c;if sum>trim{return x}}
                return w
            }
            let petSpan=share(max(0,w-trimmed(columns)-trimmed(Array(columns.reversed()))),w)
            let mass=0.21*min(1,area/0.15)+0.14*min(1,petArea/0.19)+0.08*min(1,petSpan/0.62)
            let clarity=0.19*min(1,edgeRatio/0.72)+0.12*min(1,(light+0.55*color)/0.24)
            let score=mass+clarity+0.16*connected+0.10*(1-hot)
            return ["accepted":reasons.isEmpty,"reasons":reasons,"score":min(1,score),
                    "thumbnailSize":[w,h],"petArea":petArea,"petSpan":petSpan,"visiblePropArea":area,
                    "lowerPropArea":lowerArea,"propSpan":span,"visibleFraction":fraction,
                    "largestComponent":connected,"rawLargestComponent":rawConnected,
                    "edgeCount":edges,"distinctEdgeFraction":edgeRatio,"lumaContrast":light,
                    "colorContrast":color,"blownFraction":hot,"backgroundLuma":background/Double(max(1,edges)),
                    "originalBackdropLuma":backgroundLuma,"originalPropLuma":propLuma,"backgroundCorrection":correction]
        }
    }

    // Transform the album plates into domed paper charms. Shading follows the
    // distance to the edge; the colour and surface variation come from the photos.
    enum OrbitArt {
        static func charm(_ source:CGImage,_ shape:Int,_ tint:Pixel,_ accent:Pixel)->CGImage {
            let n=160, plate=Canvas(source,n,n), result=Canvas(n,n)
            func field(_ x:Float,_ y:Float)->Float {
                let a=atan2(y,x)+Float.pi/2
                let r=hypot(x,y)
                if shape==0 {
                    let u=x*1.20,v = -y*1.24+0.10
                    let f=u*u+v*v-0.76
                    return (u*u*v*v*v-f*f*f)*1.7
                }
                if shape==1 {return 0.69+0.14*cos(6*a)-r}
                if shape==2 {return 0.62+0.17*cos(5*a)+0.034*cos(10*a)-r}
                if shape==3 {return 0.82-r}
                return 0.44+0.22*cos(4*a)+0.12*cos(8*a)-r
            }
            for j in 0..<n { for i in 0..<n {
                let k=4*(j*n+i)
                let x=(Float(i)-79.5)/80,y=(Float(j)-79.5)/80
                let d=field(x,y)
                if d < -0.025 {continue}
                let rim=smooth((0.035-d)*20)
                let r=hypot(x,y)
                let sheen=exp(-32*(x+0.32)*(x+0.32)-90*(y+0.42)*(y+0.42))
                let glint=exp(-220*((x+0.48)*(x+0.48)+(y+0.24)*(y+0.24)))
                let raw=plate.at(Int(80+68*x),Int(80+68*y))
                var v=lerp(tint,accent,clamp(0.41+y*0.55+x*0.22))
                let z=sqrt(clamp(d*2.55))
                v=v*(0.55+z*0.37-x*0.14-y*0.16)+0.30*(raw-Pixel(repeating:0.54))
                v=lerp(v,ice,0.32*exp(-240*(d-0.10)*(d-0.10)))
                var opacity:Float=1
                if shape==1 && r<0.26 {v=lerp(yellow,rgb(255,127,6),r*3.0)}
                if shape==3 {
                    let ring=smooth((r-0.52)/0.27)
                    let angle=atan2(x,y)
                    v=lerp(v,lerp(ice,pink,0.5+0.5*cos(angle*3)),0.64)
                    opacity=0.16+0.75*ring
                    let arc=exp(-880*(r-0.682)*(r-0.682))*smooth(-x-y)
                    v+=Pixel(repeating:arc); opacity+=arc
                }
                v=lerp(v,milk,rim*0.95)+Pixel(repeating:1.35*sheen+glint)
                result.put(k,v,smooth((d+0.025)*65)*clamp(opacity+sheen+glint))
            }}
            return result.image
        }

        // Two curved strips from the scenery, plus lights along a separate orbit.
        // The template uses top-left coordinates throughout.
        static func trails(_ canvas:Canvas,_ sky:CGImage,_ land:CGImage,_ style:Int) {
            let skyGrid=Canvas(sky,64,8), groundGrid=Canvas(land,64,8)
            let ctx=canvas.context
            ctx.saveGState()
            ctx.translateBy(x:0,y:2400)
            ctx.scaleBy(x:1,y:-1)
            let shade=[rgb(23,81,214),rgb(183,33,162),rgb(27,135,188),rgb(64,36,171)][style]
            let candy=[rgb(253,75,168),rgb(61,223,238),rgb(254,88,133),rgb(255,65,165)][style]
            for band in 0...1 {
                let gap:CGFloat=band==0 ? 66:54
                let cols=Int(1960/gap)+1
                func point(_ c:CGFloat,_ r:CGFloat)->CGPoint {
                    let x = -80+c*gap
                    let u=x/1800
                    let tilt:CGFloat=style==1 || style==2 ? 1-u:u
                    let y:CGFloat
                    if band==0 {y=2200-190*tilt+122*sin(tilt*5.2-0.46)}
                    else {y=550-420*tilt+88*sin(tilt*4.8+0.8)}
                    return CGPoint(x:x,y:y+(r-1.5)*gap)
                }
                ctx.setAlpha(band==0 ? 0.84:0.62)
                for row in 0..<3 {for col in 0..<cols {
                    let c=CGFloat(col),r=CGFloat(row)
                    let source=(band==0 ? groundGrid:skyGrid).at(col*2,row*2)
                    let ink=(row+col)%2==0 ? (band==0 ? candy:shade) : milk
                    let shadeColor=lerp(ink,source,0.17)
                    ctx.setFillColor(color(shadeColor))
                    ctx.beginPath();ctx.move(to:point(c,r))
                    ctx.addLine(to:point(c+1.02,r));ctx.addLine(to:point(c+1.02,r+1.02))
                    ctx.addLine(to:point(c,r+1.02));ctx.closePath();ctx.fillPath()
                }}
                for j:CGFloat in [0,3] {
                    ctx.setLineWidth(11);ctx.setStrokeColor(color(milk))
                    ctx.move(to:point(0,j))
                    for k in 1...cols {ctx.addLine(to:point(CGFloat(k),j))}
                    ctx.strokePath()
                }
            }
            ctx.setAlpha(0.88)
            for i in 0...1 {
                let tilt:CGFloat=i==0 ? -0.47:0.32
                let cx:CGFloat=i==0 ? 900:850
                let cy:CGFloat=i==0 ? 1220:1250
                func point(_ t:CGFloat)->CGPoint {
                    let x:CGFloat=(i==0 ? 980:1090)*cos(t)
                    let y:CGFloat=(i==0 ? 740:920)*sin(t)
                    return CGPoint(x:cx+x*cos(tilt)-y*sin(tilt),y:cy+x*sin(tilt)+y*cos(tilt))
                }
                ctx.setLineWidth(i==0 ? 10:5)
                ctx.setStrokeColor(color(i==0 ? ice:milk))
                ctx.setShadow(offset:.zero,blur:24,color:color(ice))
                ctx.move(to:point(0))
                for k in 1...240 {ctx.addLine(to:point(.pi*CGFloat(k)/120))}
                ctx.strokePath()
                ctx.setShadow(offset:.zero,blur:0,color:nil)
                for k in 0..<94 {
                    let p=point(.pi*CGFloat(k)/47)
                    let sz:CGFloat=k%5==0 ? 19:(i==0 ? 10:7)
                    ctx.setFillColor(color(k%5==0 ? (i==0 ? yellow:pink):milk))
                    ctx.fillEllipse(in:CGRect(x:p.x-sz,y:p.y-sz,width:sz*2,height:sz*2))
                }
            }
            ctx.restoreGState()
        }
    }
}
