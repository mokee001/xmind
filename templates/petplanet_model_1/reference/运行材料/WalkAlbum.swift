import Foundation
import Compression
import CryptoKit
import zlib

// The archive's entry names are evidence only. Only digest-based names ever reach disk.
struct Original: Codable { let id,path,digest,sourceName: String }
enum Issue: String, Error {
    case invalidZip = "ZIP 中央目录或数据损坏"
    case unsafePath = "ZIP 含不安全路径或无法解析的文件名"
    case unsafeSize = "单张图片须小于 100 MB，图片合计须小于 3 GB"
    case unreadable = "照片为空、压缩数据损坏或 CRC 校验失败"
    case unsupported = "仅支持普通照片目录或未加密的单卷 ZIP（Store 或 Deflate）"
    case outputFolder = "所选目录为输出目录或应用包，请指定原始图库"
    case duplicateID = "原片短标识冲突，无法可靠追溯"
}

let fm=FileManager.default
let formats=Set(["jpg","jpeg","heic","heif","png","webp"])
let packages=Set(["app","bundle","framework","photoslibrary","photolibrary","aplibrary","imovielibrary"])
func excluded(_ name:String)->Bool {
    name.hasPrefix(".") || name=="__MACOSX" || name.hasPrefix("PetPlanet-Output-") ||
    packages.contains((name as NSString).pathExtension.lowercased())
}

func run() throws {
    guard CommandLine.arguments.count==3 else {exit(64)}
    let source=URL(fileURLWithPath:CommandLine.arguments[1]).standardizedFileURL
    let work=URL(fileURLWithPath:CommandLine.arguments[2],isDirectory:true).standardizedFileURL
    let dir=work.appendingPathComponent("originals")
    try fm.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
    var index=[String:Original](),count=0,totalBytes=0
    func reserve(_ n:Int) throws {
        guard n>0 else{throw Issue.unreadable}
        guard n<100_000_000,totalBytes+n<3_000_000_000 else{throw Issue.unsafeSize}
        totalBytes+=n
    }
    func add(_ bytes:Data,_ relative:String) throws {
        let name=(relative as NSString).lastPathComponent
        count+=1
        let hash=SHA256.hash(data:bytes).map{String(format:"%02x",$0)}.joined()
        if index[hash] != nil {return}
        let suffix=(name as NSString).pathExtension.lowercased()
        let prefix=name.lowercased().range(of:#"screen[ _-]?(shot|capture)|截屏|截图|截圖|屏幕快照|螢幕快照"#,options:.regularExpression) == nil ? "" : "screenshot-"
        let id="p"+String(hash.prefix(16))
        let dest=dir.appendingPathComponent(prefix+id+"."+suffix)
        try bytes.write(to:dest,options:.withoutOverwriting)
        index[hash]=Original(id:id,path:dest.path,digest:hash,sourceName:relative)
    }
    let keys:Set<URLResourceKey>=[.isSymbolicLinkKey,.isRegularFileKey,.isDirectoryKey,.isPackageKey,.fileSizeKey]
    let root=try source.resourceValues(forKeys:keys)
    guard root.isSymbolicLink != true else {throw Issue.unsupported}
    if root.isDirectory==true {
        let resolvedWork=work.resolvingSymlinksInPath().path
        func visit(_ folder:URL,_ prefix:String) throws {
            if folder.resolvingSymlinksInPath().path==resolvedWork ||
               folder.lastPathComponent.hasPrefix("PetPlanet-Output-") ||
               fm.fileExists(atPath:folder.appendingPathComponent(".petplanet-output").path) {
                if prefix.isEmpty {throw Issue.outputFolder}
                return
            }
            let entries=try fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:Array(keys),options:.skipsHiddenFiles)
            for url in entries.sorted(by:{$0.lastPathComponent<$1.lastPathComponent}) {
                let name=url.lastPathComponent
                guard !excluded(name) else{continue}
                let info=try url.resourceValues(forKeys:keys)
                if info.isSymbolicLink==true || info.isPackage==true {continue}
                let relative=prefix+name
                if info.isDirectory==true {
                    try visit(url,relative+"/")
                } else if info.isRegularFile==true && formats.contains(url.pathExtension.lowercased()) {
                    try reserve(info.fileSize ?? 0)
                    try autoreleasepool {
                        let bytes=try Data(contentsOf:url,options:.mappedIfSafe)
                        guard bytes.count==info.fileSize else{throw Issue.unreadable}
                        try add(bytes,relative)
                    }
                }
            }
        }
        if root.isPackage==true || packages.contains(source.pathExtension.lowercased()){throw Issue.outputFolder}
        try visit(source,"")
    } else if root.isRegularFile==true && source.pathExtension.lowercased()=="zip" {
        let zip=try Data(contentsOf:source,options:.mappedIfSafe)
        guard zip.count>=22 else{throw Issue.invalidZip}
        func get(_ at:Int,_ n:Int=4)->Int {
            guard at>=0 && at+n<=zip.count else{return -1}
            var v=0; for k in 0..<n {v|=Int(zip[at+k])<<(8*k)};return v
        }
        guard let end=stride(from:zip.count-22,through:max(0,zip.count-65557),by:-1).first(where:{get($0)==0x06054b50 && $0+22+get($0+20,2)==zip.count}) else {throw Issue.invalidZip}
        let records=get(end+10,2),central=get(end+16)
        guard get(end+4)==0, get(end+8,2)==records,records<65535 else{throw Issue.unsupported}
        guard central+get(end+12)==end else{throw Issue.invalidZip}
        var at=central
        var files=[(Int,String)](),blocked=Set<String>()
        for _ in 0..<records {
            guard at+46<=end,get(at)==0x02014b50 else{throw Issue.invalidZip}
            let nameLength=get(at+28,2)
            let next=at+46+nameLength+get(at+30,2)+get(at+32,2)
            guard next<=end else {throw Issue.invalidZip}
            defer {at=next}
            guard let path=String(data:zip[(at+46)..<(at+46+nameLength)],encoding:.utf8),
                  !path.hasPrefix("/"),!path.contains("\\"),!path.contains("\0"),
                  path.range(of:#"^[A-Za-z]:"#,options:.regularExpression)==nil else{throw Issue.unsafePath}
            let parts=path.split(separator:"/").map(String.init).filter{$0 != "."}
            guard !parts.contains("..") else{throw Issue.unsafePath}
            guard !path.hasSuffix("/"),let name=parts.last else{continue}
            if name==".petplanet-output" {blocked.insert(parts.dropLast().joined(separator:"/"));continue}
            if parts.contains(where:excluded) || !formats.contains((name as NSString).pathExtension.lowercased()){continue}
            let type=get(at+40,2)&0xf000
            guard type==0 || type==0x8000 else{continue} // skip symbolic links and devices
            files.append((at,parts.joined(separator:"/")))
        }
        guard at==end else{throw Issue.invalidZip}
        guard !blocked.contains("") else{throw Issue.outputFolder}
        // Match the recursive directory order when the same bytes appear under several names.
        for (offset,relative) in files.sorted(by: {
            $0.1.split(separator:"/").lexicographicallyPrecedes($1.1.split(separator:"/"))
        }) {
            if blocked.contains(where:{relative.hasPrefix($0+"/")}){continue}
            try autoreleasepool {
                let method=get(offset+10,2),raw=get(offset+24),packed=get(offset+20),start=get(offset+42)
                guard (get(offset+8,2)&1)==0,get(start)==0x04034b50,start+30<=central,(get(start+6,2)&1)==0,get(start+8,2)==method else {throw Issue.unsupported}
                let pos=start+30+get(start+26,2)+get(start+28,2)
                try reserve(raw)
                guard pos+packed<=central,packed>0,packed<=101_000_000 else {throw Issue.invalidZip}
                let part=zip.subdata(in:pos..<(pos+packed))
                var bytes:Data
                if method==0 && raw==packed {bytes=part}
                else if method==8 {
                    bytes=Data(count:raw+1)
                    let n=bytes.withUnsafeMutableBytes { dst in part.withUnsafeBytes { src in
                        compression_decode_buffer(dst.bindMemory(to:UInt8.self).baseAddress!,raw+1,src.bindMemory(to:UInt8.self).baseAddress!,packed,nil,COMPRESSION_ZLIB)
                    }}
                    guard n==raw else{throw Issue.unreadable}
                    bytes.removeLast()
                } else{throw Issue.unsupported}
                let checksum=bytes.withUnsafeBytes{crc32(0,$0.bindMemory(to:UInt8.self).baseAddress,UInt32(raw))}
                guard checksum==get(offset+16) else{throw Issue.unreadable}
                try add(bytes,relative)
            }
        }
    } else{throw Issue.unsupported}
    let rows=index.values.sorted{$0.id<$1.id}
    guard Set(rows.map{$0.id}).count==rows.count else{throw Issue.duplicateID}
    let output=JSONEncoder()
    output.outputFormatting=[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
    try output.encode(rows).write(to:work.appendingPathComponent("manifest.json"),options:.withoutOverwriting)
    try output.encode(["input":count,"unique":rows.count]).write(to:work.appendingPathComponent("inventory.json"),options:.withoutOverwriting)
    print("Image entries \(count), unique \(rows.count)")
}
do { try run() }
catch {
    let message=(error as? Issue)?.rawValue ?? error.localizedDescription
    FileHandle.standardError.write(Data("album: \(message)\n".utf8))
    exit(1)
}
