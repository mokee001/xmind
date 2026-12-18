import CoreGraphics
import EchooApple
import Foundation

@available(iOS 17.0, *)
enum FivePetTrialRunner {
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
    let state: String
    let reason: String?
    let next: Photo?
    let assignments: [String: Placement]?
  }

  static func run(
    base: String, token: String, requestBody: String, progress: (String) -> Void
  ) async throws -> [String: String] {
    guard let root = URL(string: base), root.scheme == "https",
      root.host == "api.mokeedesign.cn", !token.isEmpty
    else { throw PetTrialRunner.failure("请先绑定测试设备") }
    let route = root.appendingPathComponent("api/selection/five-pet")
    let session = URLSession(configuration: .ephemeral)
    defer { session.invalidateAndCancel() }

    func request(_ url: URL, body: Data? = nil, contentType: String = "application/json")
      async throws -> Data
    {
      try Task.checkCancellation()
      var request = URLRequest(url: url, timeoutInterval: 180)
      request.setValue(token, forHTTPHeaderField: "X-Account-Token")
      request.setValue(
        "five-pet-\(FivePetRenderer.templateVersion)", forHTTPHeaderField: "X-Echo-Native-Renderer")
      if let body {
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
      }
      let (data, response) = try await session.data(for: request)
      try Task.checkCancellation()
      guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
        let detail = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        throw PetTrialRunner.failure(detail?["detail"] as? String ?? "模板二暂不可用")
      }
      return data
    }

    let decoder = JSONDecoder()
    progress("云端正在为五宠拼贴选片…")
    var job = try decoder.decode(Job.self, from: await request(route, body: Data(requestBody.utf8)))
    guard job.config_version == FivePetRenderer.templateVersion else {
      throw PetTrialRunner.failure("五宠拼贴版本不匹配，请更新 App")
    }
    guard UUID(uuidString: job.job_id) != nil else { throw PetTrialRunner.failure("任务标识无效") }
    let jobID = job.job_id
    let jobURL = route.appendingPathComponent(jobID)
    var masks: [String: Data] = [:]
    var processed = Set<String>()
    while let photo = job.next {
      guard job.state == "processing", processed.count < 12,
        processed.insert(photo.photo_id).inserted,
        photo.photo_id.count == 64, photo.photo_id.allSatisfy(\.isHexDigit),
        photo.target_bbox.count == 4
      else { throw PetTrialRunner.failure("云端选片方案无效") }
      progress("正在用 Vision 抠取入选宠物…")
      let photoURL = jobURL.appendingPathComponent("photo").appendingPathComponent(photo.photo_id)
      let data = try await request(photoURL)
      let b = photo.target_bbox
      let mask = try? ApplePetCutout.extractSelected(
        data, target: CGRect(x: b[0], y: b[1], width: b[2], height: b[3]))
      if let mask { masks[photo.photo_id] = mask }
      let reviewURL = jobURL.appendingPathComponent("review").appendingPathComponent(photo.photo_id)
      job = try decoder.decode(
        Job.self,
        from: await request(
          reviewURL, body: mask ?? Data(), contentType: "image/png"))
      guard job.job_id == jobID, job.config_version == FivePetRenderer.templateVersion else {
        throw PetTrialRunner.failure("云端返回了其他任务或模板版本")
      }
    }
    guard let assignments = job.assignments,
      job.state == "standard" && assignments.count == 5
        || job.state == "fallback" && (1...4).contains(assignments.count)
        || job.state == "background" && assignments.isEmpty
    else {
      throw PetTrialRunner.failure(
        job.state == "pending"
          ? "当前照片的选片条件或抠图结果尚无法确认，请换一组清晰照片后重试"
          : "宠物模板返回了未完成的选片方案，请重试")
    }

    progress("正在用原生渲染生成五宠拼贴…")
    var photos: [FivePetRenderer.Slot: FivePetRenderer.ReviewedPhoto] = [:]
    for (key, placement) in assignments {
      guard let slot = FivePetRenderer.Slot(rawValue: key),
        let png = masks[placement.photo_id], placement.alpha_bbox.count == 4
      else { throw PetTrialRunner.failure("云端复核方案缺少对应的抠图") }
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
    ]
  }
}
