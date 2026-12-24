import Foundation
import ImageIO

@available(iOS 17.0, macOS 14.0, *)
extension PetPlanetTemplate {
    /// Runs synchronously off the main thread. All scratch images are scoped to this call.
    static func render(
        photos: [(id: String, url: URL)], work: URL, configURL: URL,
        progress: (Int, Int) -> Void = { _, _ in }
    ) throws -> (png: Data, state: String, used: [String]) {
        try Task.checkCancellation()
        let design: Design = try readJSON(configURL)
        try design.validate()
        let root = work.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let output = root.appendingPathComponent("result", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: output, withIntermediateDirectories: false)

        return try VisionAudit.withCounts {
            let manifest = root.appendingPathComponent("manifest.json")
            let originals = try inventory(photos, root: root)
            try put(originals, manifest)
            // Count a photo only after exclusion or the last discovery pass.
            let total = originals.count
            progress(0, total)
            try autoreleasepool {
                try Scan.run(manifest: manifest, folder: root.appendingPathComponent("scan"))
            }
            // The desktop build forks discovery workers. Preserve their deterministic
            // merge order, but run sequentially to bound an iPhone's peak memory.
            let folder = root.appendingPathComponent("discover", isDirectory: true)
            try autoreleasepool {
                let admitted = root.appendingPathComponent("admitted.json")
                let accepted: [[String: String]] = try readJSON(admitted)
                let excluded = total - accepted.count
                guard excluded >= 0 else { throw Problem.invalid }
                if excluded > 0 { progress(excluded, total) }
                try Pets.run(manifest: admitted, directory: folder, mode: "discover") { completed, _ in
                    progress(excluded + completed, total)
                }
                for (file, key) in [("proposals.json", "proposalID"), ("pet-checks.json", "id")] {
                    let url = folder.appendingPathComponent(file)
                    let records: [[String: Any]] = try raw(url)
                    guard records.allSatisfy({ $0[key] is String }) else { throw Problem.invalid }
                    try put(records.sorted { ($0[key] as? String ?? "") < ($1[key] as? String ?? "") }, url)
                }
            }
            try autoreleasepool { try Objects.run(root: root) }
            try Task.checkCancellation()
            let inputs = try Inputs(root, design)
            var trial = WalkReview(inputs: inputs, out: output)
            try trial.standard()
            guard trial.errors.isEmpty else { throw Problem.pending }
            try autoreleasepool { try trial.fallbackIfNeeded() }
            try Task.checkCancellation()
            try trial.report()
            return try verifiedOutput(output: output, originals: originals, summary: work.appendingPathComponent("summary.json"))
        }
    }

    private static func inventory(_ photos: [(id: String, url: URL)], root: URL) throws -> [[String: String]] {
        var rows = [[String: String]]()
        var digests = Set<String>(), shortIDs = Set<String>()
        var total = 0
        for photo in photos {
            try Task.checkCancellation()
            guard photo.url.isFileURL else { throw Problem.invalid }
            let info = try photo.url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize,
                  size > 0, size < 100_000_000, total + size < 3_000_000_000 else { throw Problem.invalid }
            total += size
            let hash = try autoreleasepool { try digest(photo.url) }
            guard hash == photo.id else { throw Problem.invalid }
            guard digests.insert(hash).inserted else { continue }
            let id = "p" + hash.prefix(16)
            guard shortIDs.insert(id).inserted else { throw Problem.invalid }
            rows.append(["id": id, "path": photo.url.path, "digest": hash, "sourceName": id])
        }
        try put(["input": photos.count, "unique": rows.count], root.appendingPathComponent("inventory.json"))
        return rows.sorted { ($0["id"] ?? "") < ($1["id"] ?? "") }
    }

    // The album may produce a series. Drop publishes only its first verified
    // poster, and reports only photos actually visible on that poster.
    private static func verifiedOutput(
        output: URL, originals: [[String: String]], summary: URL
    ) throws -> (png: Data, state: String, used: [String]) {
        let report: Row = try raw(output.appendingPathComponent("run.json"))
        guard let counts = report["counts"] as? Row, counts["pending"] as? Int == 0,
              let state = report["fullAlbumState"] as? String, ["C01","C02","C03","C04","C05"].contains(state),
              let posters = report["outputs"] as? [Row], let first = posters.first else { throw Problem.pending }
        let verified = try Dictionary(originals.map { row -> (String, String) in
            guard let id = row["id"], let hash = row["digest"] else { throw Problem.invalid }
            return (id, hash)
        }, uniquingKeysWith: { _, _ in throw Problem.invalid })
        var visible = Set<String>()
        for (index, poster) in posters.enumerated() {
            try Task.checkCancellation()
            guard let name = poster["file"] as? String,
                  name == (state == "C01" ? String(format: "standard-%02d.png", index+1) : state+".png"),
                  poster["version"] as? String == state, let slots = poster["slots"] as? [Row],
                  let ids = poster["sourceIDs"] as? [String],
                  Set(ids) == Set(slots.compactMap { $0["sourceID"] as? String }) else { throw Problem.invalid }
            let url = output.appendingPathComponent(name)
            guard try digest(url) == poster["sha256"] as? String,
                  let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  image.width == 1800, image.height == 2400 else { throw Problem.invalid }
            for slot in slots {
                guard let id = slot["sourceID"] as? String else { continue }
                guard let hash = verified[id], slot["sourceSHA256"] as? String == hash else { throw Problem.invalid }
                if index == 0 && slot["status"] as? String != "omitted_occluded" { visible.insert(hash) }
            }
        }
        guard (state == "C05") == visible.isEmpty, let name = first["file"] as? String else { throw Problem.invalid }
        let vision = VisionAudit.summary
        if ["C01","C02"].contains(state) {
            guard let requests = vision["requests"] as? [String: Int],
                  requests["VNGenerateForegroundInstanceMaskRequest", default: 0] > 0 else { throw Problem.pending }
        }
        var audit: Row = ["counts": counts, "state": state, "vision": vision, "selectedCount": visible.count]
        if state == "C01" || state == "C02" {
            guard let checks = first["checks"] as? Row,
                  let details = checks["composition"] as? Row, details["accepted"] as? Bool == true,
                  let layers = first["secondaryLayers"] as? Int, let score = first["displayPriority"] as? Double
            else { throw Problem.pending }
            // Local troubleshooting only. No asset IDs, file paths, thumbnails or original names.
            audit["leadComposition"] = details
            audit["secondaryLayers"] = layers
            let visibleDecor = (checks["decor"] as? [Row] ?? []).filter { $0["actual"] != nil }
            audit["visibleDecorCount"] = visibleDecor.count
            audit["derivedCharms"] = (checks["orbitCharms"] as? [Row] ?? []).count
            audit["displayPriority"] = score
        }
        try put(audit, summary)
        try Task.checkCancellation()
        return (try Data(contentsOf: output.appendingPathComponent(name)), state, visible.sorted())
    }
}
