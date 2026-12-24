import Foundation
import CoreGraphics

@available(iOS 17.0, macOS 14.0, *)
extension PetPlanetTemplate {
    // Coordinates are top left in the final raster. The solver and renderer share
    // the exact transforms, so drawing never recenters a tested support surface.
    private struct Point {
        let x,y:Double
        func rotate(_ deg:Double) -> Point {
            let t = deg*Double.pi/180
            return Point(x:x*cos(t)-y*sin(t),y:x*sin(t)+y*cos(t))
        }
    }
    struct Pair {
        let hero,base:[Double]
        let flipped:Bool
        let score:Double
    }
    private static func ext(_ w:Double,_ h:Double,_ deg:Double) -> Point {
        let t=deg*Double.pi/180
        return Point(x:(abs(w*cos(t))+abs(h*sin(t)))*0.5,y:(abs(h*cos(t))+abs(w*sin(t)))*0.5)
    }
    private static func fit(_ v:Double,_ lower:Double,_ upper:Double) -> Double {max(lower,min(upper,v))}
    static func solve(_ pet:Pet,_ soles:[[Double]],_ c:Candidate,_ scene:Int, surface:String?=nil) -> Pair? {
        guard c.supportQuality>=Candidate.minimumSupportQuality,
              (0..<4).contains(scene), pet.w>0, pet.h>0, pet.face.count==2,
              c.aspect.isFinite,c.aspect>0,!soles.isEmpty,
              soles.allSatisfy({$0.count==2 && (0...1).contains($0[0]) && (0...1).contains($0[1])})
            else {return nil}
        let span=(soles.map{$0[0]}.max()! - soles.map{$0[0]}.min()!)
        // One unsupported toe or several points clustered under a single limb
        // do not establish a broad stance. Keep the occasional valid leaning pose.
        if pet.pose=="stand" && (soles.count<3 || span<0.12) {return nil}
        if (pet.pose=="sit" || pet.pose=="lie") && (soles.count<2 || span<0.10) {return nil}
        let mass=c.supportMetrics["mainCoverage"] ?? 0
        let flip=(pet.face[0]>0.5) != [true,false,false,true][scene]
        let idealAngle=[-9.0,5,-5,-9][scene]
        let focusX=[957.0,860,858,942][scene],focusY=[908.0,967,921,970][scene]
        let targetWidth:Double
        switch pet.pose {
        case "stand": targetWidth=1320
        case "sit": targetWidth=1450
        case "lie": targetWidth=1530
        default: targetWidth=1390
        }
        let heroSize=min(targetWidth,1530*Double(pet.w)/Double(pet.h))
        let preferredSpan=[1630.0,1550,1610,1560][scene]
        let propAngle=[-14.0,7,-7,-12][scene]
        let ratio=Double(pet.h)/Double(pet.w)
        var optimum:Pair?
        // Find a supporting band by intersecting all paw constraints in prop space.
        // Require opaque area surrounding each toe, even when the object has holes.
        for zoom in [1.0,0.93,0.86] {
            let hw=heroSize*zoom,hh=hw*ratio
            // A narrow or very wide silhouette must still read as the main subject.
            if hw*hh<0.175*1800*2400 {continue}
            for a in [idealAngle,idealAngle+5,idealAngle-5,0.0] {
                let he=ext(hw,hh,a)
                if he.y>839 || he.x>811 {continue}
                let offsets=soles.map {Point(x:($0[0]-0.5)*hw*(flip ? -1:1), y:($0[1]-0.5)*hh).rotate(a)}
                for d in [propAngle,propAngle+7,propAngle-7,0.0,16.0,-16.0] {
                    let points=offsets.map{$0.rotate(-d)}
                    let mid=(points.map(\.x).min()!+points.map(\.x).max()!)/2
                    for proposed in [preferredSpan,1690,1450,1330] {
                        let flat=surface=="head" || surface=="disk" || surface=="seat"
                        let ph=min(flat ? 1110.0:1020.0,proposed/c.aspect)
                        let pw=ph*c.aspect
                        let area=mass*pw*ph/(1800*2400)
                        if pw<1050 || area<0.092 {continue}
                        let re=ext(pw,ph,d)
                        if re.x>893 || re.y>768 {continue}
                        for lateral in stride(from:-0.21,through:0.211,by:0.035) {
                            let u=mid+lateral*pw
                            var limit=Double.infinity
                            var spanOK=true
                            for foot in points {
                                let column=Int(((foot.x-u)/pw+0.5)*96)
                                guard column>=4 && column<=91 else {spanOK=false;break}
                                let top=c.sample.topProfile[(column-2)...(column+2)].max()!
                                if top>=94 {spanOK=false;break}
                                let row=(Double(top)/96-0.5)*ph
                                limit=min(limit,foot.y-row)
                            }
                            if !spanOK {continue}
                            for inset in [45.0,72,102,148] {
                                let v=limit-inset
                                let shift=Point(x:u,y:v).rotate(d)
                                let left=max(92+he.x,re.x+6-shift.x)
                                let right=min(1708-he.x,1794-re.x-shift.x)
                                let top=max(116+he.y,100+re.y-shift.y)
                                let bottom=min(1860-he.y,2380-re.y-shift.y)
                                if right<left || bottom<top {continue}
                                let x=fit(focusX,left,right),y=fit(focusY,top,bottom)
                                // Robustness ring tests around each paw in addition to its center.
                                var extra=0.0, totalDepth=0.0,valid=true
                                var deepest=0.0,shallowest=1.0
                                for p in points {
                                    let px=(p.x-u)/pw+0.5,py=(p.y-v)/ph+0.5
                                    if py>0.78 || py<0.02 {valid=false;break}
                                    // Restrict the usable band to the object's upward-facing region.
                                    let column=Int(px*96)
                                    let top=Double(c.sample.topProfile[column])/96
                                    let bottom=Double(c.sample.bottomProfile[column])/96
                                    let depth=(py-top)/max(0.02,bottom-top)
                                    let maximum=surface=="head" ? 0.48:(surface=="ridge" ? 0.56:0.70)
                                    if depth>maximum || depth<0.022 {valid=false;break}
                                    deepest=max(deepest,depth)
                                    shallowest=min(shallowest,depth)
                                    if !c.sample.contains(px,py) || !c.sample.contains(px,py+40/ph) {valid=false;break}
                                    for dx in [-30.0,0,30] {
                                        for dy in [-12.0,12,38] where !c.sample.contains(px+dx/pw,py+dy/ph) {valid=false}
                                    }
                                    if !valid {break}
                                    for dx in [-61.0,61] where c.sample.contains(px+dx/pw,py+18/ph) {extra+=0.5}
                                    totalDepth+=depth
                                }
                                if !valid {continue}
                                let n=Double(points.count)
                                let shiftCost=abs(x-focusX)/760+abs(y-focusY)/690
                                let tiltCost=abs(a-idealAngle)/54+abs(d-propAngle)/56
                                let depthTarget=surface=="ridge" ? 0.125 : (flat ? 0.23:0.17)
                                let depthCost=abs(totalDepth/n-depthTarget)+max(0,inset-72)/400
                                let sizeCost=(1-zoom)*2.7+abs(pw-preferredSpan)/1030
                                var quality=1-0.38*shiftCost-0.3*tiltCost-0.47*depthCost-0.46*sizeCost+0.18*extra/n
                                quality-=max(0,deepest-shallowest-0.20)*0.65
                                let yBottom=y+he.y
                                quality-=abs(yBottom-1580)/1170+max(0,1100-hw)/850
                                // Prefer a readable lower visual anchor with room for
                                // the rim, not a small object hidden behind the animal.
                                quality-=abs(y+shift.y-1650)/1450
                                quality-=max(0,2070-(y+shift.y+re.y))/710
                                quality-=max(0,0.18-area)*2.4
                                if quality>(optimum?.score ?? -.infinity) {
                                    let hero=[x,y,hw,hh,a].map{$0.rounded()}
                                    let base=[x+shift.x,y+shift.y,pw,ph,d].map{$0.rounded()}
                                    optimum=Pair(hero:hero,base:base,flipped:flip,score:quality)
                                }
                            }
                        }
                    }
                }
            }
        }
        return optimum
    }
}
