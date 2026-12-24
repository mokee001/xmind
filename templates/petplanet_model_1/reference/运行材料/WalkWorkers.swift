import Foundation
typealias Dict=[String:Any]
enum Failure:Error {case badRun}
let w=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
func load(_ file:String)throws->[Dict] {try JSONSerialization.jsonObject(with:Data(contentsOf:w.appendingPathComponent(file))) as! [Dict]}
func store(_ list:[Dict],_ file:String)throws {try JSONSerialization.data(withJSONObject:list,options:[.sortedKeys]).write(to:w.appendingPathComponent(file),options:.atomic)}
let rows=try load("admitted.json")
let dir=w.appendingPathComponent("discover")
try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
let count=min(rows.count,4)
var processes=[Process]()
for i in 0..<count {
    let file="batch\(i).json"
    try store(rows.enumerated().filter{$0.offset%count==i}.map{$0.element},file)
    let p=Process()
    p.executableURL=w.appendingPathComponent("discover-cli")
    p.arguments=[w.appendingPathComponent(file).path,w.appendingPathComponent("discover/batch\(i)").path]
    do { try p.run() } catch {
        fputs("Cannot start discovery worker: \(error)\n",stderr)
        for worker in processes where worker.isRunning { worker.terminate() }
        for worker in processes { worker.waitUntilExit() }
        exit(71)
    }
    processes.append(p)
}
var failed: Int32 = 0
for (i,p) in processes.enumerated() {
    p.waitUntilExit()
    if p.terminationStatus != 0 {
        fputs("Discovery worker \(i) failed, exit \(p.terminationStatus)\n",stderr)
        if failed==0 {failed=p.terminationStatus}
    }
}
if failed != 0 {exit(failed)}
for name in ["proposals","pet-checks"] {
    var records=[Dict]()
    for i in 0..<count {records += try load("discover/batch\(i)/\(name).json")}
    records.sort{(($0["proposalID"] ?? $0["id"]) as! String)<(($1["proposalID"] ?? $1["id"]) as! String)}
    if name=="pet-checks" && Set(rows.map{$0["id"] as! String}) != Set(records.map{$0["id"] as! String}) {throw Failure.badRun}
    try store(records,"discover/\(name).json")
    print(name,records.count)
}
