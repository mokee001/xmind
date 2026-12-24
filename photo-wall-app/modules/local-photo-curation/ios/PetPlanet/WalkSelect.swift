import Foundation
import CoreGraphics

@available(iOS 17.0, macOS 14.0, *)
extension PetPlanetTemplate {
    struct WalkProposal:Decodable {
        let id,proposalID,pose,species:String
        let score,confidence:Double
        let joints:Int
        let coveredByBorder:Bool
        let box:[Double]
    }
    struct WalkItem {
        let job:Job
        let part:Part
        let size,ratio,rating:Double
        let turned:Bool
    }
    struct WalkChoice {
        let hero:WalkProposal
        let prop:WalkItem
        let style:Int
        let base,sky:Candidate?
        let decor:[WalkItem]
        let wear:WalkItem?
        let orb:Bool
        let fit,story,first,second:Int
        var reserve=[WalkItem]()
        var ids:Set<String>{
            Set([hero.id,prop.job.photo]+[base?.origin,sky?.origin,wear?.job.photo].compactMap{$0}+decor.map{$0.job.photo})
        }
        var items:[WalkItem]{[prop]+decor+[wear].compactMap{$0}}
        var key:String {String(style)+"|"+hero.proposalID+"|"+prop.job.id}
        var stable:String {([key,base?.id ?? "",sky?.id ?? ""]+items.map{$0.job.id}).joined(separator:"/")}
    }
    static func walkItem(_ job:Job,_ photo:Photo,_ quality:Double)->WalkItem? {
        let bw=Double(photo.w)*(job.bbox[2]-job.bbox[0])/1000
        let bh=Double(photo.h)*(job.bbox[3]-job.bbox[1])/1000
        guard min(bw,bh)>45 else{return nil}
        let a=bw/bh
        let tags=words([job.name]+Array((job.labels ?? []).prefix(6)))
        let p:Part
        switch job.name {
        case "airplane","aircraft","plane","wing":p = .wing
        case "glasses","sunglasses","eyewear","eyeglasses":p = .glasses
        case "hat","headgear","party_hat","cap":p = .cap
        case "drum","musical_instrument","drumset","percussion":p = .drum
        case "package","bottle","packaging","ice_cream","wrapper","canister","carton","ice_cream_cone":p = .wrapper
        case "flower","floral","rose","blossom","bouquet","petal","bloom":p = .blossom
        case "cake","pastry","candy","dessert","chocolate","bakery":p = .confection
        case "fruit","lemon","orange","pear","apple","berry","grape":p = .fruit
        case "vehicle","car","train","boat","truck","airliner":p = .ride
        case "meal","plate","food","dish","bowl","tableware","cuisine","snack":p = .platter
        case "plant","leaf","foliage","moss","shrub":p = .greenery
        case "ornament","balloon","toy","gift","decoration","headphones","ball","lamp":p = .ornament
        default:
            if !tags.isDisjoint(with:["flower","blossom","bloom"]) {p = .blossom}
            else if !tags.isDisjoint(with:["car","truck","boat","automobile"]){p = .ride}
            else {return nil}
        }
        let q=job.score/100*0.48+min(1,min(bw,bh)/460)*0.34+quality*0.18
        let turned=p == .wrapper && a<0.92
        return WalkItem(job:job,part:p,size:max(bw,bh),ratio:turned ? 1/a:a,rating:q,turned:turned)
    }

    struct WalkSelector {
        let subjects:[WalkProposal]
        let items:[WalkItem]
        let skies:[Candidate]
        let grades:[String:Double]
        let context:[String:Set<String>]
        let excluded:Set<String>
        let banned:Set<String>
        let fixed:Bool

        func landscape(_ a:Candidate,_ i:Int,_ sky:Bool)->Double {
            let moods:[Set<String>]=[["mountain","sky","field","landscape","grass","hill"],["sunset","flower","garden","park"],["garden","tree","forest","outdoor","plant"],["night","stars","skyline","sunset","moon"]]
            let target=sky ? Set(["cloud","sky","clouds","horizon","sunrise","cloudy","sunset"]):moods[i]
            let bonus=(context[a.origin] ?? []).isDisjoint(with:target) ? 0.0:0.58
            return bonus+a.quality+a.sample.smoothTop*0.39+(sky ? a.sample.blue:a.sample.green)*0.16+(grades[a.origin] ?? 0)*0.14
        }

        func options() -> [WalkChoice] {
            var choices=[WalkChoice]()
            let available=items.filter{ !banned.contains($0.job.id) }
            let order=(0..<4).map{ i in skies.sorted{ landscape($0,i,false)>landscape($1,i,false) }}
            let light=skies.sorted{landscape($0,0,true)>landscape($1,0,true)}
            let extras=available.filter{$0.rating>0.50}
            for h in subjects where !banned.contains(h.proposalID) && !h.coveredByBorder {
                for p in available where p.job.photo != h.id && p.part.surface != nil && p.size>=325 && p.ratio>=1.01 && p.ratio<4.5 {
                    if p.part == .wrapper && p.ratio<1.20 {continue}
                    for i in 0..<4 where !excluded.contains(String(i)+"|"+h.proposalID+"|"+p.job.id) {
                        let valid:(Candidate)->Bool={a in a.origin != h.id && a.origin != p.job.photo}
                        let ground=fixed ? nil:order[i].first(where:valid)
                        guard fixed || ground != nil else {continue}
                        let sky=fixed ? nil:(light.first{valid($0) && $0.id != ground?.id} ?? ground)
                        let wide=h.pose=="lie" || h.pose=="stand"
                        let span=min(1,p.ratio/(wide ? 1.55:1.34))
                        let safe=span>0.91 && p.ratio<3.45
                        let affinity=p.part.story[i]
                        let intent=affinity>=0.85
                        let eligible=extras.filter{ j in
                            j.job.photo != h.id && j.job.photo != ground?.origin && j.job.photo != sky?.origin && distinct(j.job,p.job)
                        }
                        let want:Part=i==0 ? .glasses:.cap
                        let wearable=(i<2 && !fixed) ? eligible.filter{$0.part==want && (i==0 ? $0.ratio>1.35:$0.ratio<1.18)}.max{$0.rating<$1.rating}:nil
                        let related=eligible.filter{compat(p.part,$0.part,i)>0}
                        func rating(_ j:WalkItem)->Double {compat(p.part,j.part,i)+j.rating*0.5}
                        let orb = !fixed && (related.isEmpty || (i==0 && [.wrapper,.ride].contains(p.part)) || (i==3 && [.ride,.drum].contains(p.part)))
                        var details=[WalkItem]()
                        if !fixed {
                            for extra in related.sorted(by:{rating($0)>rating($1)}) {
                                if details.count==2 {break}
                                if details.contains(where:{$0.job.photo==extra.job.photo || $0.part==extra.part}) || extra.job.photo==wearable?.job.photo {continue}
                                details.append(extra)
                            }
                        }
                        let posePref=(i==0 || i==2)==(h.pose=="stand")
                        var first=0
                        for flag in [h.joints>=18, h.score>0.57, p.rating>0.75, p.size>=520, !details.isEmpty, sky?.sample.smoothTop ?? 0>0.4] where flag {first+=1}
                        let shape=max(0,1-abs(p.ratio-1.86)*0.40)
                        // Prioritise broad, recognisable silhouettes over tangles of
                        // thin leaves. Nothing here overrides the post-render check.
                        let silhouette:Double
                        switch p.part {
                        case .ride,.wrapper,.drum: silhouette=0.19
                        case .platter,.confection,.blossom: silhouette=0.08
                        case .greenery: silhouette = -0.15
                        default: silhouette=0
                        }
                        let second=Int((h.score+affinity+p.rating+silhouette+shape*0.45+(posePref ? 0.14:0))*100)
                        choices.append(WalkChoice(hero:h,prop:p,style:i,base:ground,sky:sky,decor:details,wear:wearable,orb:orb,fit:safe ? 1:0,story:intent ? 1:0,first:first,second:second))
                    }
                }
            }
            return choices
        }

        // Additional cutouts are proposed only after the original layout has won.
        // Keep the solver, main pair, scene, palette and first decorations stable.
        func detailPool(_ x:WalkChoice, _ scans:[String:Row], _ limit:Int)->[WalkItem] {
            guard !fixed else{return []}
            let primary=Set([x.hero.id,x.prop.job.photo]+[x.base?.origin,x.sky?.origin,x.wear?.job.photo].compactMap{$0})
            let base=x.prop.part
            let scene=x.style
            func affinity(_ item:WalkItem)->Double {
                let part=item.part
                let prior=compat(base,part,scene)
                if item.job.name=="balloon" {return max(prior,0.92)}
                if part == .ornament {return max(prior,0.78)}
                if [.ride,.wing,.wrapper].contains(base) {
                    if part == .glasses {return 0.90}
                    if part == .wing || part == .ride {return 0.88}
                    if part == .blossom {return 0.66}
                }
                if [.fruit,.blossom,.greenery].contains(base) && [.fruit,.blossom,.greenery].contains(part) {return 0.98}
                if [.confection,.platter,.wrapper].contains(base) && [.confection,.fruit,.blossom].contains(part) {return 0.88}
                if scene==1 && [.cap,.confection,.blossom].contains(part) {return 0.74}
                if scene==3 && [.glasses,.drum,.wing].contains(part) {return max(prior,0.76)}
                if scene==2 && [.blossom,.greenery,.fruit].contains(part) {return 0.80}
                // Related clusters for the outer orbit: garden, snacks, trips and music.
                if prior>0 {return prior}
                if [.fruit,.blossom,.greenery].contains(part) {return 0.56}
                if [.fruit,.blossom,.greenery].contains(base) && [.confection,.glasses,.wrapper].contains(part) {return 0.52}
                if [.ride,.wing,.wrapper].contains(base) && [.confection,.wrapper,.cap].contains(part) {return 0.54}
                if [.drum,.glasses,.cap].contains(part) && (scene==1 || scene==3) {return 0.52}
                return 0
            }
            var pool=[(item:WalkItem,score:Double)]()
            for j in items where !primary.contains(j.job.photo) && !banned.contains(j.job.id) {
                guard j.rating>=0.46,j.size>=148,j.ratio>0.25,j.ratio<3.7,
                      j.job.nearPerson != true,scans[j.job.photo]?["people"] as? Bool==false,
                      x.decor.allSatisfy({distinct($0.job,j.job)}) else {continue}
                // A weak accessory label on a photo of worn clothing can isolate
                // part of a person. Keep only independently supported objects.
                let bodyTags:Set<String>=["footwear","shoe","shoes","sock","leg","arm","skin","clothing","finger","hand","foot"]
                let source=context[j.job.photo] ?? []
                if !bodyTags.isDisjoint(with:source) {
                    let local=words(Array((j.job.labels ?? []).prefix(5)))
                    if !bodyTags.isDisjoint(with:local) || !local.contains(j.job.name) {continue}
                }
                let match=affinity(j)
                guard match>0 else {continue}
                let confidence=(j.job.labels ?? []).prefix(5).contains(j.job.name) ? 0.17:0
                let score=match+0.55*j.rating+confidence
                pool.append((j,score))
            }
            var selected=x.decor
            var extras=[WalkItem]()
            while !pool.isEmpty && extras.count<limit {
                let names=selected.map{$0.job.name}
                let photos=Set(selected.map{$0.job.photo})
                func rank(_ pair:(item:WalkItem,score:Double))->Double {
                    let repeats=names.filter{$0==pair.item.job.name}.count
                    return pair.score-0.29*Double(repeats)-(photos.contains(pair.item.job.photo) ? 0.36:0)
                }
                let best=pool.indices.max{ l,r in
                    let a=rank(pool[l]),b=rank(pool[r])
                    return a==b ? pool[l].item.job.id>pool[r].item.job.id : a<b
                }!
                let winner=pool.remove(at:best).item
                if !selected.allSatisfy({distinct($0.job,winner.job)}) {continue}
                if selected.filter({$0.job.photo==winner.job.photo}).count>=2 {continue}
                selected.append(winner); extras.append(winner)
            }
            return extras
        }

        // At each source keep non-dominated mappings. Each original can lead at most one poster.
        struct State:Hashable {
            let slots:Int, kinds:Set<String>, poses:Set<String>
        }
        func vector(_ row:[WalkChoice])->[Int] {
            let source=Set(row.flatMap{$0.ids})
            let known=source.sorted().compactMap{grades[$0]}
            let avg=known.isEmpty ? 0:Int((known.reduce(0,+)/Double(known.count)*10000).rounded())
            return [row.count,row.reduce(0){$0+$1.fit},row.reduce(0){$0+$1.story},
                    Set(row.map{$0.hero.pose}).count,Set(row.map{$0.prop.part.rawValue}).count,
                    Set(row.map{$0.style}).count,row.reduce(0){$0+$1.first},row.reduce(0){$0+$1.second},
                    1000*known.count/max(1,source.count),avg]
        }
        func dominates(_ a:[WalkChoice],_ b:[WalkChoice])->Bool {
            let va=vector(a), vb=vector(b)
            if va != vb {return vb.lexicographicallyPrecedes(va)}
            return a.map{$0.stable}.sorted().lexicographicallyPrecedes(b.map{$0.stable}.sorted())
        }
        func select(_ inputs:[WalkChoice],limit:Int)->[WalkChoice] {
            let groups=Dictionary(grouping:inputs,by:{$0.hero.id})
            var states=[State(slots:0,kinds:[],poses:[]):[WalkChoice]()]
            for id in groups.keys.sorted(){
                var next=states
                for v in groups[id]! {
                    let bit=1<<v.style
                    for (k,r) in states where r.count<limit && k.slots & bit == 0 && !r.contains(where:{$0.prop.job.id==v.prop.job.id}) {
                        let key=State(slots:k.slots|bit,kinds:k.kinds.union([v.prop.part.rawValue]),poses:k.poses.union([v.hero.pose]))
                        let proposal=r+[v]
                        if next[key]==nil || dominates(proposal,next[key]!) {next[key]=proposal}
                    }
                }
                states=next
            }
            var best=[WalkChoice]()
            for value in states.values where dominates(value,best) {best=value}
            return best.sorted{$0.style<$1.style}
        }
    }
}
