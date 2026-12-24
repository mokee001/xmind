import Foundation
import Vision

// A Drop runs synchronously on a background thread. Scope these counters to
// that invocation even if another Drop is running on a different thread.
enum VisionAudit {
    private final class Counts {
        var batches = 0
        var requests: [String: Int] = [:]
        var operations: [String: Int] = [:]
        var subject = ""
    }
    private static let key = "petplanet_model_1.vision"
    private static var current: Counts? { Thread.current.threadDictionary[key] as? Counts }
    static var subject: String {
        get { current?.subject ?? "" }
        set { current?.subject = newValue }
    }

    static func withCounts<T>(_ block: () throws -> T) rethrows -> T {
        let dict = Thread.current.threadDictionary
        let previous = dict[key]
        dict[key] = Counts()
        defer { dict[key] = previous }
        return try block()
    }

    static var summary: [String: Any] {
        guard let counters = current else { return [:] }
        return ["performCalls": counters.batches, "requests": counters.requests,
                "requestCount": counters.requests.values.reduce(0,+), "resultOperations": counters.operations]
    }

    // Stage boundaries no longer persist a separate audit file per worker.
    static func finish() {}

    static func stop(_ action: String, _ error: Error) throws -> Never {
        if error is CancellationError { throw error }
        let problem = error as NSError
        throw NSError(domain: "PetPlanet.Vision", code: problem.code,
                      userInfo: ["operation": action, "origin": problem.domain])
    }

    static func missing(_ reason: String) throws -> Never {
        try stop(reason, NSError(domain: "PetPlanet.Vision", code: 1))
    }

    static func perform(_ handler: VNImageRequestHandler, _ requests: [VNRequest]) throws {
        try Task.checkCancellation()
        let names = requests.map { String(describing: type(of: $0)) }
        current?.batches += 1
        for name in names { current?.requests[name, default: 0] += 1 }
        do { try handler.perform(requests) }
        catch { try stop(names.joined(separator: ","), error) }
    }

    static func read<T>(_ operation: String, _ read: () throws -> T) throws -> T {
        try Task.checkCancellation()
        current?.operations[operation, default: 0] += 1
        do { return try read() }
        catch { try stop(operation, error) }
    }
}

extension VNImageRequestHandler {
    func auditedPerform(_ requests: [VNRequest]) throws {
        try VisionAudit.perform(self, requests)
    }
}
