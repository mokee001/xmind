import CoreGraphics
import EchooApple
import Foundation

@available(iOS 17.0, *)
enum FivePetTrialRunner {
  // Keep terminal selection results distinct from transport failures across Expo.
  private enum SelectionFailure: String, Error {
    case noEligible = "no_eligible"
    case pending
    case analysisFailed = "analysis_failed"
    case invalidPlan = "invalid_plan"
  }

  private struct Job: Decodable {
    struct Photo: Decodable {
      let photo_id: String
      let target_bbox: [Double]
    }
    struct Placement: Decodable {
      let photo_id: String
      let alpha_bbox: [Int]
    }
    let job_id: String
    let config_version: String
    let total_candidates: Int
    let scanned_count: Int
    let batch: Int
    let retained_ids: [String]
    let state: String
    let reason: String?
    let next: Photo?
    let assignments: [String: Placement]?
  }

  static func run(
    base: String, token: String, requestBody: String, progress: (String) -> Void
  ) async throws -> [String: String] {
    do {
      return try await generate(base: base, token: token, requestBody: requestBody, progress: progress)
    } catch let failure as SelectionFailure {
      return ["petFailure": failure.rawValue]
    }
  }

  private static func generate(
    base: String, token: String, requestBody: String, progress: (String) -> Void
  ) async throws -> [String: String] {
    guard let root = URL(string: base), root.scheme == "https",
      root.host == "api.mokeedesign.cn", !token.isEmpty
    else { throw PetTrialRunner.failure("请先绑定测试设备") }
    let route = root.appendingPathComponent("api/selection/five-pet")
    let payload = Data(requestBody.utf8)
    let options = try JSONSerialization.jsonObject(with: payload) as? [String: Any]
    let deadline = (options?["deadlineAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
    let configuration = URLSessionConfiguration.ephemeral
    if let deadline { configuration.timeoutIntervalForResource = max(1, deadline.timeIntervalSinceNow) }
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }

    func request(_ url: URL, body: Data? = nil, contentType: String = "application/json")
      async throws -> Data
    {
      try Task.checkCancellation()
      let remaining = deadline?.timeIntervalSinceNow ?? 180
      guard remaining > 0 else { throw URLError(.timedOut) }
      var request = URLRequest(url: url, timeoutInterval: min(180, remaining))
      request.setValue(token, forHTTPHeaderField: "X-Account-Token")
      request.setValue("vision-batches-v1", forHTTPHeaderField: "X-Echo-Pet-Selection")
      request.setValue(
        "five-pet-\(FivePetRenderer.templateVersion)", forHTTPHeaderField: "X-Echo-Native-Renderer")
      if let body {
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
      }
      let (data, response) = try await session.data(for: request)
      try Task.checkCancellation()
      if let deadline, Date() >= deadline { throw URLError(.timedOut) }
      guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
        let detail = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let message = detail?["detail"] as? String ?? "模板二暂不可用"
        if ["五宠拼贴分析暂未完成", "选片证据不完整", "选片证据无法核验", "抠图复核未通过"].contains(message) {
          throw SelectionFailure.analysisFailed
        }
        throw PetTrialRunner.failure(message)
      }
      return data
    }

    // A matching layout version alone does not guarantee that the server exhausts the pool.
    func decodeJob(_ data: Data, after previous: Job? = nil) throws -> Job {
      guard let job = try? JSONDecoder().decode(Job.self, from: data),
        job.scanned_count >= 0, job.scanned_count <= job.total_candidates,
        job.batch >= 0, job.batch <= job.scanned_count,
        (job.next != nil) == (job.state == "processing")
      else { throw SelectionFailure.invalidPlan }
      if let previous {
        guard job.job_id == previous.job_id, job.config_version == previous.config_version else {
          throw PetTrialRunner.failure("云端返回了其他任务或模板版本")
        }
        let advancing = previous.state == "more"
        guard job.total_candidates == previous.total_candidates,
          job.batch == previous.batch + (advancing ? 1 : 0),
          advancing ? job.scanned_count > previous.scanned_count : job.scanned_count == previous.scanned_count
        else { throw SelectionFailure.invalidPlan }
      } else if job.batch != (job.total_candidates == 0 ? 0 : 1) {
        throw SelectionFailure.invalidPlan
      }
      return job
    }
    progress("云端正在为五宠拼贴选片…")
    var job = try decodeJob(await request(route, body: payload))
    guard job.config_version == FivePetRenderer.templateVersion else {
      throw PetTrialRunner.failure("五宠拼贴版本不匹配，请更新 App")
    }
    guard UUID(uuidString: job.job_id) != nil else { throw PetTrialRunner.failure("任务标识无效") }
    let jobID = job.job_id
    let jobURL = route.appendingPathComponent(jobID)
    var masks: [String: Data] = [:]
    var processed = Set<String>()
    while true {
      // Keep passed masks across reassignments, even if a different photo is next.
      let retained = Set(job.retained_ids)
      guard retained.count == job.retained_ids.count, retained.isSubset(of: masks.keys) else {
        throw SelectionFailure.invalidPlan
      }
      masks = masks.filter { retained.contains($0.key) }
      if job.state == "more" {
        guard job.scanned_count < job.total_candidates, job.assignments == nil else {
          throw SelectionFailure.invalidPlan
        }
        let url = jobURL.appendingPathComponent("advance").appendingPathComponent(String(job.batch))
        job = try decodeJob(await request(url, body: Data("{}".utf8)), after: job)
        continue
      }
      guard let photo = job.next else { break }
      guard job.assignments == nil, processed.count < job.scanned_count,
        processed.insert(photo.photo_id).inserted,
        photo.photo_id.count == 64, photo.photo_id.allSatisfy(\.isHexDigit),
        photo.target_bbox.count == 4
      else { throw SelectionFailure.invalidPlan }
      progress("正在用 Vision 抠取入选宠物…")
      let photoURL = jobURL.appendingPathComponent("photo").appendingPathComponent(photo.photo_id)
      let data = try await request(photoURL)
      let b = photo.target_bbox
      let mask = try? ApplePetCutout.extractSelected(
        data, target: CGRect(x: b[0], y: b[1], width: b[2], height: b[3]))
      if let mask { masks[photo.photo_id] = mask }
      let reviewURL = jobURL.appendingPathComponent("review").appendingPathComponent(photo.photo_id)
      job = try decodeJob(
        await request(reviewURL, body: mask ?? Data(), contentType: "image/png"), after: job)
    }
    guard job.state == "standard" || job.scanned_count == job.total_candidates else {
      throw SelectionFailure.invalidPlan
    }
    if ["no_eligible", "background"].contains(job.state), job.assignments?.isEmpty != false {
      throw SelectionFailure.noEligible
    }
    if job.state == "pending" { throw SelectionFailure.pending }
    guard let assignments = job.assignments,
      Set(assignments.values.map(\.photo_id)).count == assignments.count,
      job.state == "standard" && assignments.count == 5
        || job.state == "fallback" && (1...4).contains(assignments.count)
    else { throw SelectionFailure.invalidPlan }

    progress("正在用原生渲染生成五宠拼贴…")
    var photos: [FivePetRenderer.Slot: FivePetRenderer.ReviewedPhoto] = [:]
    for (key, placement) in assignments {
      guard let slot = FivePetRenderer.Slot(rawValue: key),
        let png = masks[placement.photo_id], placement.alpha_bbox.count == 4
      else { throw SelectionFailure.invalidPlan }
      photos[slot] = .init(
        id: placement.photo_id, sourceCutoutPNG: png, bounds: placement.alpha_bbox)
    }
    let artwork = try FivePetRenderer().renderReviewed(photos)
    let wallData = try await request(
      jobURL.appendingPathComponent("artwork"),
      body: artwork.imageData, contentType: "image/png")
    guard let wall = try JSONSerialization.jsonObject(with: wallData) as? [String: Any],
      let wallID = wall["wall_id"] as? String, let imagePath = wall["image_url"] as? String,
      wall["template"] as? String == artwork.templateID,
      wall["templateVersion"] as? String == FivePetRenderer.templateVersion
    else { throw PetTrialRunner.failure("云端未保存五宠拼贴成片") }
    return [
      "wallId": wallID, "imagePath": imagePath, "title": "五宠拼贴", "templateId": artwork.templateID,
      "selectedCount": String(photos.count),
    ]
  }
}
