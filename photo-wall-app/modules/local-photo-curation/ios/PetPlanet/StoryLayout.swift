import Foundation
import CoreGraphics

@available(iOS 17.0, macOS 14.0, *)
extension PetPlanetTemplate {
    // Classify what a cutout may do, independently of whether it looks good.
    enum Part:String {
        case wrapper, blossom, drum, confection, greenery, platter, fruit, ride, wing, ornament, cap, glasses, unknown
        var idiom:String {
            switch self {
            case .wrapper:return "乘包装火箭掠过云海"
            case .blossom:return "踏上巨型花瓣"
            case .drum:return "登上鼓面演出"
            case .confection:return "坐上甜点花车"
            case .greenery:return "在漂浮花园里探险"
            case .platter:return "乘餐盘飞碟旅行"
            case .fruit:return "搭乘果实热气球"
            case .ride:return "驾车兜风"
            default:return "点缀场景"
            }
        }
        var surface:String? {
            switch self {
            case .wrapper,.ride:return "ridge"
            case .blossom,.greenery,.fruit:return "seat"
            case .drum,.confection:return "head"
            case .platter:return "disk"
            default:return nil
            }
        }
        var story:[Double] {
            // Four lighting and action intentions, in day / party / garden / night order.
            switch self {
            case .wrapper:return [1.00,0.37,0.21,0.68]
            case .blossom:return [0.60,0.86,1.00,0.53]
            case .drum:return [0.55,0.86,0.24,1.00]
            case .confection:return [0.50,1.00,0.55,0.59]
            case .greenery:return [0.36,0.52,0.88,0.37]
            case .platter:return [0.77,0.65,0.29,0.48]
            case .fruit:return [0.68,0.74,0.78,0.51]
            case .ride:return [0.9,0.39,0.32,0.91]
            default:return [0,0,0,0]
            }
        }
    }
    static func compat(_ a:Part,_ b:Part,_ scene:Int)->Double{
        guard b != .cap && b != .glasses && b != .unknown else{return 0}
        if (a == .drum && b == .drum) || (a == .blossom && b == .blossom) {return 0.96}
        if [Part.blossom,.greenery,.fruit].contains(a) && [Part.blossom,.greenery,.fruit].contains(b) {return 1}
        if b == .wing && (scene==0 || scene==3) {return 0.99}
        if b == .ornament && (scene==1 || scene==3) {return 0.86}
        if (a == .confection || a == .platter || a == .wrapper) && [Part.fruit,.blossom,.ornament].contains(b) {return 0.82}
        if b == .blossom && scene==1 {return 0.81}
        if (a == .wrapper || a == .ride) && b == .wing {return 0.89}
        return 0
    }
    static func distinct(_ a:Job,_ b:Job)->Bool {
        if a.photo != b.photo {return true}
        let x=a.bbox,y=b.bbox
        let overlap=max(0,min(x[2],y[2])-max(x[0],y[0]))*max(0,min(x[3],y[3])-max(x[1],y[1]))
        let small=min((x[2]-x[0])*(x[3]-x[1]),(y[2]-y[0])*(y[3]-y[1]))
        return a.id != b.id && overlap<0.19*small
    }
    static func turn(_ o:Candidate,_ source:CGImage)->Candidate {
        let img=Canvas(source.height,source.width)
        img.place(source,CGFloat(img.width)/2,CGFloat(img.height)/2,CGFloat(source.width),-90)
        return Candidate(id:o.id,origin:o.origin,category:o.category,sample:Sample(img.image),
                         aspect:1/o.aspect,quality:o.quality,record:o.record)
    }
}
