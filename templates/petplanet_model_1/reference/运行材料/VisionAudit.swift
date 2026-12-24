import Foundation
import Vision

// Requests run synchronously. Each worker is a separate process and publishes
// its own totals. Count submitted VNRequests separately from perform() batches.
enum VisionAudit {
    private static let stage = URL(fileURLWithPath: CommandLine.arguments[0]).lastPathComponent
    private static var batches = 0
    private static var counts: [String: Int] = [:]
    private static var operations: [String: Int] = [:]
    static var subject = ""

    static func finish(error: [String: Any]? = nil) {
        guard let folder = ProcessInfo.processInfo.environment["PETPLANET_VISION_LOG_DIR"] else { return }
        let pid = ProcessInfo.processInfo.processIdentifier
        let name = "vision-\(stage)-\(pid).json"
        let url = URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(name)
        var report: [String: Any] = ["stage":stage, "pid":pid, "performCalls":batches,
            "requests":counts, "requestCount":counts.values.reduce(0,+), "resultOperations":operations]
        if let error = error { report["error"] = error }
        do {
            try JSONSerialization.data(withJSONObject:report, options:[.prettyPrinted,.sortedKeys])
                .write(to:url, options:.atomic)
        } catch {
            FileHandle.standardError.write(Data("Vision audit write failed (\(stage)): \(error)\n".utf8))
            exit(74)
        }
    }

    static func stop(_ action: String, _ error: Error) -> Never {
        let problem = error as NSError
        let detail = problem.localizedFailureReason ?? (problem.userInfo[NSDebugDescriptionErrorKey] as? String) ?? ""
        let reason = [problem.localizedDescription,detail].filter{!$0.isEmpty}.joined(separator:" — ")
        let evidence: [String:Any] = ["operation":action, "sourceID":subject, "domain":problem.domain,
            "code":problem.code, "reason":reason]
        let message = "Apple Vision 调用失败 [\(stage) \(subject)] \(action) [\(problem.domain) \(problem.code)] \(reason)\n"
        FileHandle.standardError.write(Data(message.utf8))
        finish(error:evidence)
        exit(70)
    }

    static func missing(_ reason:String) -> Never {
        stop("result", NSError(domain:"PetPlanet.Vision", code:1, userInfo:[NSLocalizedDescriptionKey:reason]))
    }

    static func perform(_ handler: VNImageRequestHandler, _ requests: [VNRequest]) {
        let names = requests.map { String(describing:type(of:$0)) }
        batches += 1
        for name in names { counts[name,default:0] += 1 }
        do { try handler.perform(requests) }
        catch { stop(names.joined(separator:","),error) }
    }

    static func read<T>(_ operation:String, _ read:() throws -> T) -> T {
        operations[operation,default:0] += 1
        do { return try read() }
        catch { stop(operation,error) }
    }
}

extension VNImageRequestHandler {
    func auditedPerform(_ requests:[VNRequest]) throws {
        VisionAudit.perform(self,requests)
    }
}
