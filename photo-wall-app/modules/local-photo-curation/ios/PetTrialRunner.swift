import Foundation
import Photos
import EchooCore
import EchooApple
import EchooGateway

private struct SyncedPetResource: PhotoPreviewProviding {
    let data: Data
    func preview(maxPixel: Int) async throws -> PreviewResult {
        .ready(try PreviewDecoder.from(data: data, maxPixel: maxPixel, maxJPEGBytes: 280_000))
    }
}
private struct PetCandidates: Decodable {
    struct Photo: Decodable { let id: String; let path: String }
    let photos: [Photo]
}

// Each event is written immediately, so failed/cancelled runs still have useful timings.
private final class PetTiming: @unchecked Sendable {
    let id = UUID().uuidString
    private let lock = NSLock()
    func record(_ stage: String, _ start: TimeInterval, hit: Bool = false, ok: Bool = true) {
        lock.lock(); defer { lock.unlock() }
        guard let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let file = root.appendingPathComponent("pet-generation-timings.json")
        var rows = ((try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [[String: Any]]) ?? []
        rows.append(["id": id, "stage": stage, "durationMs": Int((ProcessInfo.processInfo.systemUptime - start) * 1000), "cacheHit": hit, "outcome": ok ? "ok" : "error", "atMs": Int(Date().timeIntervalSince1970 * 1000)])
        if let data = try? JSONSerialization.data(withJSONObject: Array(rows.suffix(400))) { try? data.write(to: file, options: .atomic) }
    }
    func measure<T>(_ stage: String, _ work: () async throws -> T) async rethrows -> T {
        let start = ProcessInfo.processInfo.systemUptime
        do { let value = try await work(); record(stage, start); return value }
        catch { record(stage, start, ok: false); throw error }
    }
}

@available(iOS 17.0, *)
enum PetTrialRunner {
    static func run(base: String, token: String, selection: String, progress: @escaping (String) -> Void) async throws -> [String: String] {
        guard let root = URL(string: base), root.scheme == "https", root.host == "api.mokeedesign.cn", !token.isEmpty else {
            throw failure("请先绑定设备")
        }
        let permission = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard permission == .authorized || permission == .limited else { throw failure("请先开启照片访问权限") }
        let selectionOptions = (try? JSONSerialization.jsonObject(with: Data(selection.utf8))) as? [String: Any]
        let automatic = selectionOptions?["automatic"] as? Bool == true
        let remaining = min(600, max(0, ((selectionOptions?["deadlineAt"] as? Double).map { $0 / 1000 - Date().timeIntervalSince1970 }) ?? 600))
        let deadline = ProcessInfo.processInfo.systemUptime + remaining
        func checkDeadline() throws {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw failure("本次生成超过等待上限，已停止，请重试") }
        }
        try checkDeadline()
        let timing = PetTiming()
        let runStart = ProcessInfo.processInfo.systemUptime
        let cacheRoot = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("pet-preparation-v1")
        // Bump pet-pipeline whenever cloud prompts/models/moderation configuration change.
        // Local policy/template/OS revisions are included automatically; TTL bounds stale evidence.
        let version = ["pet-pipeline-v2-small-batch", PhotoPolicy().version, BlueSkySelector.version,
                       BlueSkySelector.strategyVersion, ApplePetCutout.revision, BlueSkyCutoutVerifier.version,
                       ProcessInfo.processInfo.operatingSystemVersionString].joined(separator: "|")
        let cache = PreparationCache(root: cacheRoot, scope: base + "|" + token + "|" + version)
        let endpoint = root.appendingPathComponent("api/selection/pet-trial")
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["X-Echo-Selection": selection]
        config.timeoutIntervalForResource = min(120, remaining)
        let session = URLSession(configuration: config)
        let timeout = DispatchWorkItem { session.invalidateAndCancel() }
        DispatchQueue.global().asyncAfter(deadline: .now() + remaining, execute: timeout)
        defer { timeout.cancel(); session.invalidateAndCancel() }
        func request(_ url: URL, body: Data? = nil) async throws -> Data {
            try checkDeadline()
            var req = URLRequest(url: url); req.timeoutInterval = 120
            req.setValue(token, forHTTPHeaderField: "X-Account-Token")
            if let body { req.httpMethod = "POST"; req.httpBody = body; req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                let detail = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                throw failure(detail?["detail"] as? String ?? "宠物模板服务暂不可用，请重试")
            }
            return data
        }
        progress("正在读取已同步的宠物照片…")
        let candidates = try JSONDecoder().decode(PetCandidates.self, from: await timing.measure("candidate_list") { try await request(endpoint.appendingPathComponent("photos")) })
        guard !candidates.photos.isEmpty else { throw failure("已同步相册中暂未发现宠物照片，请先同步相册") }
        let analyzer = try HTTPAnalysisGateway(baseURL: endpoint, session: session, sessionToken: { token })
        let engine = PhotoAnalysisEngine(nativeAnalyzer: AppleNativeAnalyzer(), remoteAnalyzer: analyzer)
        var results: [PhotoAnalysisResult] = []
        var resources: [String: any PhotoPreviewProviding] = [:]
        var scoring: [BlueSkyGatewayPhoto] = []
        for (index, photo) in candidates.photos.prefix(8).enumerated() {
            try checkDeadline()
            progress("正在识别宠物照片 \(index + 1)/\(min(8,candidates.photos.count))…")
            // Construct URLs from opaque IDs, never follow arbitrary server-provided URLs.
            guard photo.id.count == 64, photo.id.allSatisfy({ $0.isHexDigit }) else { throw failure("照片标识无效") }
            // Respect the server's no-store photo response; reuse derived analysis, not raw downloads.
            let data = try await timing.measure("photo_download") { try await request(endpoint.appendingPathComponent("photos").appendingPathComponent(photo.id)) }
            let resource = SyncedPetResource(data: data)
            let key = "analysis|" + photo.id + "|" + PreparationCache.digest(data)
            let started = ProcessInfo.processInfo.systemUptime
            let cached = cache.read(PhotoAnalysisResult.self, key: key).flatMap { value -> PhotoAnalysisResult? in
                guard value.admission.photoID == photo.id, value.assignment.photoID == photo.id,
                      value.admission.policyVersion == PhotoPolicy().version, value.admission.state == .passed,
                      value.assignment.themes.contains(.pets), value.issues.isEmpty else { return nil }
                return value
            }
            let result: PhotoAnalysisResult
            if let cached { result = cached }
            else { result = await engine.process(PhotoInput(id: photo.id, mediaKind: .image), source: resource) }
            timing.record("photo_analysis", started, hit: cached != nil)
            // Do not freeze transient failures or negative classifications out of future candidate pools.
            if result.admission.state == .passed && result.assignment.themes.contains(.pets) && result.issues.isEmpty { cache.write(result, key: key) }
            results.append(result)
            if result.admission.state == .passed && result.assignment.themes.contains(.pets) {
                resources[photo.id] = resource
                scoring.append(BlueSkyGatewayPhoto(photoID: photo.id,
                    preview: try PreviewDecoder.from(data: data, maxPixel: 2048, maxJPEGBytes: 280_000), nativePrivacyFinding: .unknown))
            }
        }
        try checkDeadline()
        guard !scoring.isEmpty else { throw failure("宠物照片识别暂未通过，请稍后重试；未生成空背景") }
        progress("正在选择同一只宠物的照片…")
        let original = try HTTPBlueSkyGateway(baseURL: endpoint, session: session, sessionToken: { token })
        let evidenceKey = "evidence|" + scoring.map { $0.photoID + ":" + PreparationCache.digest($0.preview.jpeg) }.sorted().joined(separator: "|")
        let evaluationStart = ProcessInfo.processInfo.systemUptime
        let cachedEvidence = cache.read(BlueSkyBatchEvidence.self, key: evidenceKey)
        let evidence: BlueSkyBatchEvidence
        if let cachedEvidence { evidence = cachedEvidence }
        else { evidence = try await timing.measure("template_evaluation_request") { try await original.evaluate(photos: scoring, admittedResults: results) }; if evidence.evaluations.allSatisfy({ $0.totalScore != nil && !$0.facts.values.contains(.unknown) }) && !evidence.identity.contains(where: { $0.relation == .unknown }) { cache.write(evidence, key: evidenceKey) } }
        timing.record("template_evaluation", evaluationStart, hit: cachedEvidence != nil)
        try checkDeadline()
        let verifier = try HTTPCutoutVerificationGateway(baseURL: endpoint, session: session, sessionToken: { token })
        let admittedResults = results
        progress("正在抠图并检查画面…")
        let generationStart = ProcessInfo.processInfo.systemUptime
        let output = try await BlueSkyGenerationEngine(extractor: { preview in
            let start = ProcessInfo.processInfo.systemUptime
            let key = "cutout|" + PreparationCache.digest(preview.jpeg)
            if let cached = cache.read(PetCutout.self, key: key) { timing.record("cutout", start, hit: true); return cached }
            do {
                let cutout = try ApplePetCutout.extract(preview)
                cache.write(cutout, key: key); timing.record("cutout", start); return cutout
            } catch { timing.record("cutout", start, ok: false); throw error }
        }).generate(
            album: ThemeAlbum(theme: .pets, photoIDs: scoring.map(\.photoID)),
            evaluations: evidence.evaluations, identities: evidence.identity, resources: resources,
            verify: { inputs in
                let photos = inputs.map { BlueSkyCutoutPhoto(photoID: $0.photoID,
                    original: $0.cutout.inspection.original, masked: $0.cutout.inspection.masked,
                    cutoutPNG: $0.cutout.png, nativePrivacyFinding: .unknown) }
                let key = "verification|" + photos.map { $0.photoID + ":" + PreparationCache.digest($0.cutoutPNG) + ":" + PreparationCache.digest($0.original.jpeg) + ":" + PreparationCache.digest($0.masked.jpeg) }.sorted().joined(separator: "|")
                let start = ProcessInfo.processInfo.systemUptime
                if let cached = cache.read([BlueSkyCutoutEvaluation].self, key: key) {
                    timing.record("cutout_verification", start, hit: true); return cached
                }
                let evaluations = try await timing.measure("cutout_verification") { try await verifier.verify(photos: photos, admittedResults: admittedResults).evaluations }
                if evaluations.allSatisfy({ !$0.facts.values.contains(.unknown) }) { cache.write(evaluations, key: key) }
                return evaluations
            })
        timing.record("selection_cutout_render", generationStart)
        guard !output.plan.selections.isEmpty else {
            if automatic && output.issues.allSatisfy({ $0 == "cutoutRejected" }) {
                return ["unsuitable": "true", "timingId": timing.id]
            }
            throw failure("这批照片暂无可用的宠物抠图，未发送空背景，请换一组照片再试")
        }
        try checkDeadline()
        progress("正在保存宠物拼贴…")
        let payload: [String: Any] = ["pngBase64": output.artwork.imageData.base64EncodedString(),
                                     "photoIDs": output.plan.selections.map(\.photoID), "moderation": "not-reviewed"]
        let wallData = try await timing.measure("artwork_save") { try await request(endpoint.appendingPathComponent("artwork"), body: JSONSerialization.data(withJSONObject: payload)) }
        guard let wall = try JSONSerialization.jsonObject(with: wallData) as? [String: Any],
              let id=wall["wall_id"] as? String, let path=wall["image_url"] as? String else { throw failure("服务未保存生成画面") }
        timing.record("generation_complete", runStart)
        return ["timingId": timing.id, "wallId": id, "imagePath": path, "title": "蓝天绿地 · 宠物拼贴", "moderation": "not-reviewed"]
    }
    static func failure(_ message: String) -> NSError {
        NSError(domain: "PetTrial", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
